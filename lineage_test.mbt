///|
test "lineage includes every input even when one or both versions drop it" {
  let policy = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[{"action":"drop","source_labels":["status"],"regex":"200|"}],"candidate":[{"action":"drop","source_labels":["status"],"regex":"503|"}],"required_metrics":[],"max_series":3}
    ),
  )
  let report = @moonmetricgate.evaluate(policy, input())
  let rows = report.lineage()
  assert_eq(rows.length(), 3)
  assert_true(
    rows[1].input.contains("200") &&
    rows[1].baseline is None &&
    rows[1].candidate == Some(rows[1].input),
  )
  assert_true(
    rows[2].input.contains("503") &&
    rows[2].candidate is None &&
    rows[2].baseline == Some(rows[2].input),
  )
  assert_true(rows[0].baseline is None && rows[0].candidate is None)
  rows.clear()
  assert_eq(report.lineage().length(), 3)
  let expanded = report.with_lineage()
  assert_true(
    expanded
    is {
      "lineage": [
        {
          "target": Null,
          "input": String("test_queue"),
          "baseline": Null,
          "candidate": Null,
          ..
        },
        _,
        _,
      ],
      ..
    },
  )
  assert_eq(@json.parse(expanded.stringify()), expanded)
  guard report.to_json() is Object(fields) else { fail("expected object") }
  assert_false(fields.contains("lineage"))
}

///|
test "equal inputs across targets retain both sources in sorted order" {
  let config = fleet_plan("[]", 2)
  let a = ("a", target_capture("same"))
  let b = ("b", target_capture("same"))
  let report = @moonmetricgate.evaluate_targets(config, [b, a])
  let routes = report.lineage()
  assert_eq(routes[0].target, Some("a"))
  assert_eq(routes[1].target, Some("b"))
  assert_eq(routes[0].input, routes[1].input)
  assert_eq(
    report.with_lineage().stringify(),
    @moonmetricgate.evaluate_targets(config, [a, b]).with_lineage().stringify(),
  )
}
