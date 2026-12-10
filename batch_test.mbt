///|
fn target_capture(instance : String) -> String {
  "# TYPE test_requests gauge\ntest_requests{instance=\"" +
  instance +
  "\"} 1\n# EOF\n"
}

///|
fn fleet_plan(rules : String, limit : Int32) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"baseline\":[],\"candidate\":" +
    rules +
    ",\"required_metrics\":[\"test_requests\"],\"max_series\":" +
    limit.to_string() +
    "}",
  )
}

///|
test "fleet budgets count both replicas with distinct final labels" {
  let captures = [
    ("edge-a", target_capture("a")),
    ("edge-b", target_capture("b")),
  ]
  let report = @moonmetricgate.evaluate_targets(fleet_plan("[]", 2), captures)
  assert_true(report.verdict == Pass)
  assert_true(
    report.to_json()
    is {
      "baseline_series": Number(2, ..),
      "candidate_series": Number(2, ..),
      ..
    },
  )
  assert_true(
    @moonmetricgate.evaluate_targets(fleet_plan("[]", 1), captures).verdict ==
    Block,
  )
}

///|
test "label removal can cause collisions across targets and preserves both origins" {
  let config = fleet_plan(
    "[{\"action\":\"labeldrop\",\"regex\":\"instance\"}]", 2,
  )
  let a = ("edge-a", target_capture("a"))
  let b = ("edge-b", target_capture("b"))
  let report = @moonmetricgate.evaluate_targets(config, [b, a])
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json()
    is {
      "candidate_series": Number(1, ..),
      "candidate_collisions": [
        {
          "output": String("test_requests"),
          "inputs": [
            { "target": String("edge-a"), .. },
            { "target": String("edge-b"), .. },
          ],
          ..
        },
      ],
      ..
    },
  )
  assert_eq(
    report.to_json().stringify(),
    @moonmetricgate.evaluate_targets(config, [a, b]).to_json().stringify(),
  )
}

///|
test "batch diagnoses duplicate target IDs and scopes malformed capture errors" {
  let config = fleet_plan("[]", 2)
  let a = ("edge-a", target_capture("a"))
  let duplicate = Ok(@moonmetricgate.evaluate_targets(config, [a, a])) catch {
    e => Err(e)
  }
  assert_true(
    duplicate is Err(@moonmetricgate.InvalidInput("targets[\"edge-a\"]", _)),
  )
  let malformed = Ok(
    @moonmetricgate.evaluate_targets(config, [a, ("edge-b", "invalid")]),
  ) catch {
    e => Err(e)
  }
  guard malformed is Err(@moonmetricgate.InvalidInput(location, _)) else {
    fail("expected capture diagnostic")
  }
  assert_true(location.has_prefix("targets[\"edge-b\"]."))
  let good = @moonmetricgate.evaluate_targets(config, [a])
  assert_true(good.verdict == Pass)
}
