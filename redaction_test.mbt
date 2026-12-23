///|
test "redaction excludes selector and trace witnesses without editing the full report" {
  let raw = target_capture("secret-value")
  let cfg = @moonmetricgate.Plan::parse(
      (
        #|{"version":1,"baseline":[],"candidate":[{"action":"drop"}],"max_series":1,"required_metrics":["secret_metric"],"required_series":[{"metric":"test_requests","labels":{"instance":"secret-value"}}]}
      ),
    )
    .with_trace()
    .with_cardinality()
  let report = @moonmetricgate.evaluate(cfg, raw)
  let before = report.to_json().stringify()
  let clean = report.redacted()
  assert_true(
    clean is { "verdict": String("block"), "removed_series": Number(1, ..), .. },
  )
  assert_false(clean.stringify().contains("secret"))
  assert_false(clean.stringify().contains("test_requests"))
  assert_eq(report.to_json().stringify(), before)
  assert_eq(@json.parse(clean.stringify()), clean)
}

///|
test "window redaction preserves breach position and strips IDs" {
  let history = @moonmetricgate.evaluate_windows(timeline("1"), [
    ("secret-am", [("secret-host", target_capture("secret-a"))]),
    ("secret-pm", [("secret-host", target_capture("secret-b"))]),
  ])
  assert_true(
    history.redacted()
    is { "first_over_budget_index": Number(1, ..), "windows": [_, _], .. },
  )
  assert_false(history.redacted().stringify().contains("secret"))
}
