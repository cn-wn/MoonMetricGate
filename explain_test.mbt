///|
test "single omissions separate drops from a blocking merge and leave the plan unchanged" {
  let rules =
    #|[{"action":"drop","source_labels":["__name__"],"regex":"test_queue"},{"action":"labeldrop","regex":"status"}]
  let config = plan(rules, "[]", 3)
  let plain = @moonmetricgate.evaluate(config, input())
  let detailed = @moonmetricgate.evaluate(config.with_explanations(), input())
  assert_true(
    detailed.verdict == Block &&
    detailed.to_json()
    is {
      "without_candidate_rule": [
        { "verdict": String("block"), "restored_inputs": Number(1, ..), .. },
        { "verdict": String("pass"), "changed_routes": Number(2, ..), .. },
      ],
      ..
    },
  )
  assert_eq(detailed.lineage(), plain.lineage())
  guard detailed.to_json() is Object(data) else { fail("expected object") }
  data.remove("without_candidate_rule")
  assert_eq(Json::object(data), plain.to_json())
}

///|
test "invalid omissions are evidence, not a verdict for the original" {
  let rules =
    #|[{"action":"replace","target_label":"__tmp","replacement":"x"},{"action":"labeldrop","regex":"__tmp"}]
  let config = fleet_plan(rules, 2).with_explanations()
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  let x = @moonmetricgate.evaluate_targets(config, [a, b])
  assert_true(
    x.verdict == Pass &&
    x.to_json()
    is {
      "without_candidate_rule": [_, { "verdict": String("invalid"), .. }],
      ..
    },
  )
  assert_eq(
    x.to_json().stringify(),
    @moonmetricgate.evaluate_targets(config, [b, a]).to_json().stringify(),
  )
}

///|
test "bounded replay rejects excessive work and can retry" {
  let rules = "[" + Array::make(64, "{\"action\":\"keep\"}").join(",") + "]"
  let config = plan(rules, "[]", 400).with_explanations()
  let raw = StringBuilder()
  raw.write_string("# TYPE a gauge\n")
  for i in 0..<313 {
    raw.write_string("a{x=\"\{i}\"} 1\n")
  }
  raw.write_string("# EOF\n")
  let result = Ok(@moonmetricgate.evaluate(config, raw.to_string())) catch {
    e => Err(e)
  }
  assert_true(result is Err(@moonmetricgate.InvalidInput("$.explain_rules", _)))
  assert_true(@moonmetricgate.evaluate(config, input()).verdict == Pass)
}
