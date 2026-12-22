///|
fn compare_members(
  old : String,
  current : String,
) -> @moonmetricgate.Report raise {
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    "{\"version\":1,\"required_metrics\":[],\"max_series\":3}",
    selected_replica(old),
    selected_replica(current),
    job="orders",
  )
  @moonmetricgate.evaluate_targets(config, [
    ("c", target_capture("c")),
    ("a", target_capture("a")),
    ("b", target_capture("b")),
  ])
}

///|
test "collision statuses reflect source membership and preserve the blocking policy" {
  for
    (old, current, expected) in [
      ("a", "a|b", "new"),
      ("a|b", "a", "resolved"),
      ("a|b", "a|b", "unchanged"),
      ("a|b", "a|b|c", "expanded"),
      ("a|b|c", "a|c", "reduced"),
      ("a|b", "b|c", "changed"),
      ("d", "a|c", "new"),
      ("a|c", "d", "resolved"),
    ] {
    let result = compare_members(old, current)
    guard result.to_json()
      is {
        "collision_changes": [
          { "output": String("test_requests"), "status": String(status), .. },
        ],
        ..
      } else {
      fail("expected one collision classification")
    }
    assert_eq(status, expected)
    assert_eq(result.verdict, if expected == "resolved" { Pass } else { Block })
  }
}

///|
test "same-size collision substitution retains both target IDs and counts" {
  let result = compare_members("a|b", "b|c")
  assert_true(
    result.to_json()
    is {
      "collision_changes": [
        {
          "joined": [{ "target": String("c"), .. }],
          "left": [{ "target": String("a"), .. }],
          "baseline_count": Number(2, ..),
          "candidate_count": Number(2, ..),
          ..
        },
      ],
      "reassignments": [],
      "added": [],
      "removed": [],
      ..
    },
  )
}

///|
test "single capture keeps legacy witnesses alongside the new classification" {
  let config = plan(
    "[{\"action\":\"labeldrop\",\"regex\":\"status\"}]", "[]", 2,
  )
  let json = @moonmetricgate.evaluate(config, input()).to_json()
  assert_true(
    json
    is {
      "candidate_collisions": [{ "inputs": [String(_), String(_)], .. }],
      "collision_changes": [
        {
          "status": String("new"),
          "joined": [{ "target": Null, .. }, _],
          "left": [],
          ..
        },
      ],
      ..
    },
  )
  assert_eq(@json.parse(json.stringify(), reject_duplicate_keys=true), json)
}

///|
test "identical series from different targets remain an unchanged collision" {
  let capture = target_capture("shared")
  let report = @moonmetricgate.evaluate_targets(fleet_plan("[]", 2), [
    ("a", capture),
    ("b", capture),
  ])
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json()
    is {
      "collision_changes": [
        { "status": String("unchanged"), "joined": [], "left": [], .. },
      ],
      "mapping_changes": [],
      ..
    },
  )
}
