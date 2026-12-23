///|
test "large gauges keep validation across chunk boundaries and family headers" {
  let config = plan("[]", "[]", 130).with_summary()
  let text = StringBuilder()
  text.write_string("# TYPE depth gauge\n")
  for i in 0..<129 {
    text.write_string("depth{id=\"\{i}\"} 1\n")
  }
  let prefix = text.to_string()
  for
    suffix in [
      "depth{id=\"0\"} 2\n# EOF\n", "depth{_bad=\"x\"} 2\n# EOF\n", "depth{id=\"late\"} 2 123\n# EOF\n",
      "",
    ] {
    let result = Ok(@moonmetricgate.evaluate(config, prefix + suffix)) catch {
      e => Err(e)
    }
    assert_true(result is Err(_))
  }
  let report = @moonmetricgate.evaluate(config, prefix + "# EOF\n")
  assert_true(
    report.verdict == Pass &&
    report.to_json() is { "candidate_series": Number(129, ..), .. },
  )
}

///|
fn compare_counts(
  full : @moonmetricgate.Report,
  small : @moonmetricgate.Report,
) -> Unit raise {
  assert_true(full.verdict == small.verdict)
  assert_eq(full.lineage(), small.lineage())
  guard full.to_json() is Object(original) &&
    small.to_json() is Object(compact) &&
    compact["summary"] is Object(counts) else {
    fail("expected summary")
  }
  for
    name in [
      "added", "removed", "mapping_changes", "baseline_collisions", "candidate_collisions",
    ] {
    guard original[name] is Array(items) else { fail(name) }
    assert_eq(counts[name], Json(items.length()))
    original.remove(name)
  }
  original.remove("reassignments")
  original.remove("collision_changes")
  compact.remove("summary")
  assert_eq(Json::object(original), Json::object(compact))
}

///|
test "summary preserves evidence checks and unchanged-output ownership swaps" {
  for
    config in [
      swap_plan("0"),
      swap_plan("2"),
      plan("[]", "[\"absent\"]", 3),
      plan("[{\"action\":\"drop\"}]", "[\"test_http\"]", 0),
    ] {
    let full = @moonmetricgate.evaluate(config, input())
    let small = @moonmetricgate.evaluate(config.with_summary(), input())
    compare_counts(full, small)
    assert_eq(
      @moonmetricgate.evaluate(config, input()).to_json(),
      full.to_json(),
    )
  }
}

///|
test "compact ownership agrees with detailed output across filters and many-to-one routes" {
  let rules = [
    "[]",
    (
      #|[{"action":"labeldrop","regex":"instance"}]
    ),
    (
      #|[{"action":"drop","source_labels":["instance"],"regex":"a"}]
    ),
    (
      #|[{"action":"replace","target_label":"instance","replacement":"a"}]
    ),
    (
      #|[{"action":"keep","source_labels":["instance"],"regex":"b"},{"action":"labeldrop","regex":"instance"}]
    ),
  ]
  let captures = [
    ("x", target_capture("b")),
    ("y", target_capture("a")),
    ("z", target_capture("a")),
  ]
  for old in rules {
    for current in rules {
      let config = @moonmetricgate.Plan::parse(
        "{\"version\":1,\"baseline\":" +
        old +
        ",\"candidate\":" +
        current +
        ",\"required_metrics\":[],\"max_series\":2,\"max_added_series\":0,\"required_series\":[{\"metric\":\"test_requests\",\"target\":\"x\"}],\"metric_limits\":{\"test_requests\":{\"max_series\":1}}}",
      ).with_cardinality()
      compare_counts(
        @moonmetricgate.evaluate_targets(config, captures),
        @moonmetricgate.evaluate_targets(config.with_summary(), captures),
      )
    }
  }
}

///|
test "compact windows count returns separately from first appearances" {
  let w = [frame("a", "x"), frame("b", "y"), frame("c", "x"), frame("d", "x")]
  let result = @moonmetricgate.evaluate_windows(timeline("1").with_summary(), w)
  assert_true(
    result.verdict == Block &&
    result.to_json()
    is {
      "first_over_budget": String("b"),
      "windows": [
        { "candidate": { "departed_count": Number(0, ..), .. }, .. },
        _,
        {
          "candidate": {
            "first_seen_count": Number(0, ..),
            "returned_count": Number(1, ..),
            "departed_count": Number(1, ..),
            ..
          },
          ..
        },
        {
          "candidate": {
            "returned_count": Number(0, ..),
            "departed_count": Number(0, ..),
            ..
          },
          ..
        },
      ],
      ..
    },
  )
}
