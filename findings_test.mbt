///|
test "typed findings preserve evidence gaps and confirmed failures together" {
  let cfg = plan(
    "[{\"action\":\"labeldrop\",\"regex\":\"status\"}]", "[\"missing\"]", 1,
  )
  let result = @moonmetricgate.evaluate(cfg, input())
  assert_eq(result.counts.baseline, 3)
  assert_eq(result.counts.candidate, 2)
  assert_eq(result.counts.collisions, 1)
  let findings = result.findings()
  assert_true(
    findings.contains(Collision) &&
    findings.contains(SeriesBudget) &&
    findings.contains(UnobservedMetric),
  )
  assert_eq(findings.filter(f => f.blocks()).length(), 2)
  findings.clear()
  let small = @moonmetricgate.evaluate(cfg.with_summary(), input())
  assert_eq(small.counts, result.counts)
  assert_eq(small.findings(), result.findings())
  assert_eq(result.findings().length(), 3)
}

///|
test "window-only block is separate from typed batch findings" {
  let result = @moonmetricgate.evaluate_windows(timeline("1"), [
    frame("am", "east"),
    frame("pm", "west"),
  ])
  assert_eq(result.first_over_budget, Some("pm"))
  assert_eq(result.unique_series, 2)
  assert_eq(result.peak_series, 1)
  assert_true(result.windows().all(w => w.1.findings().is_empty()))
  assert_true(result.verdict == Block)
}
