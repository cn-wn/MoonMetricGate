///|
test "trace shows intermediate destinations and stops at the first drop" {
  let rules =
    #|[{"action":"drop","source_labels":["status"],"regex":"503"},{"action":"drop"},{"action":"keep"}]
  let config = plan(rules, "[]", 3)
  let report = @moonmetricgate.evaluate(config.with_trace(), input())
  assert_true(
    report.to_json()
    is {
      "trace": {
        "baseline": [],
        "candidate": [
          {
            "reached": Number(3, ..),
            "dropped": Number(1, ..),
            "events": [_, _, { "after": Null, .. }],
            ..
          },
          { "reached": Number(2, ..), "dropped": Number(2, ..), .. },
          { "reached": Number(0, ..), "events": [], .. },
        ],
        ..
      },
      ..
    },
  )
  guard @moonmetricgate.evaluate(config, input()).to_json() is Object(fields) else {
    fail("object")
  }
  assert_false(fields.contains("trace"))
}

///|
test "trace attributes a cross-target merge once even if it is later dropped" {
  let rules =
    #|[{"action":"labeldrop","regex":"instance"},{"action":"keep"},{"action":"drop"}]
  let config = plan(rules, "[]", 2).with_trace()
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  let report = @moonmetricgate.evaluate_targets(config, [b, a])
  assert_true(report.verdict == Pass)
  assert_true(
    report.to_json()
    is {
      "trace": {
        "candidate": [
          {
            "changed": Number(2, ..),
            "merged_outputs": [String("test_requests")],
            "events": [{ "target": String("a"), .. }, _],
            ..
          },
          { "merged_outputs": [], .. },
          { "dropped": Number(2, ..), .. },
        ],
        ..
      },
      ..
    },
  )
  assert_eq(
    report.to_json().stringify(),
    @moonmetricgate.evaluate_targets(config, [a, b]).to_json().stringify(),
  )
}

///|
test "traced YAML records both rule pipelines" {
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    "{\"version\":1,\"max_series\":1,\"required_metrics\":[]}",
    selected_replica("a"),
    selected_replica("b"),
    job="orders",
  )
  let result = @moonmetricgate.evaluate(
    config.with_trace(),
    target_capture("a"),
  )
  assert_true(
    result.to_json()
    is {
      "trace": {
        "baseline": [
          _,
          {
            "index": Number(1, ..),
            "events": [{ "after": String("test_requests"), .. }],
            ..
          },
        ],
        "candidate": [
          { "events": [{ "after": Null, .. }], .. },
          { "events": [], .. },
        ],
        ..
      },
      ..
    },
  )
}

///|
test "trace event budget accepts its boundary and resets on retry" {
  let rules = Array::make(40, "{\"action\":\"keep\"}").join(",")
  let config = plan("[" + rules + "]", "[]", 501)
  let capture = StringBuilder()
  capture.write_string("# TYPE probe gauge\n")
  for i in 0..<500 {
    capture.write_string("probe{id=\"\{i}\"} 1\n")
  }
  let exact = capture.to_string() + "# EOF\n"
  let too_many = capture.to_string() + "probe{id=\"500\"} 1\n# EOF\n"
  let traced = config.with_trace()
  let bad = Ok(@moonmetricgate.evaluate(traced, too_many)) catch { e => Err(e) }
  assert_true(bad is Err(@moonmetricgate.InvalidInput("trace", _)))
  assert_true(@moonmetricgate.evaluate(config, too_many).verdict == Pass)
  assert_true(@moonmetricgate.evaluate(traced, exact).verdict == Pass)
}

///|
test "identity text limit applies even with few trace events" {
  let rules = Array::make(43, "{\"action\":\"keep\"}").join(",")
  let config = plan("[" + rules + "]", "[]", 1)
  let capture = target_capture(Array::make(32768, "a").join(""))
  assert_true(@moonmetricgate.evaluate(config, capture).verdict == Pass)
  let bad = Ok(@moonmetricgate.evaluate(config.with_trace(), capture)) catch {
    e => Err(e)
  }
  assert_true(bad is Err(@moonmetricgate.InvalidInput("trace", _)))
}
