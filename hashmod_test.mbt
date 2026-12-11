///|
test "hashmod follows Prometheus UTF-8 concatenation and big-endian digest tail" {
  let config = plan(
    (
      #|[{"action":"hashmod","source_labels":["route","status"],"target_label":"shard","modulus":7},{"action":"keep","source_labels":["shard"],"regex":"3"}]
    ),
    "[]",
    3,
  )
  let capture = "# TYPE test_http gauge\ntest_http{route=\"é\",status=\"200\"} 1\n# EOF\n"
  let result = @moonmetricgate.evaluate(config, capture)
  assert_true(
    result.to_json() is { "added": [String(identity)], .. } &&
    identity.contains("shard=\"3\""),
  )
}

///|
test "YAML hashmod preserves the complete unsigned modulus" {
  let candidate =
    #|scrape_configs:
    #|  - job_name: orders
    #|    metric_relabel_configs:
    #|      - action: hashmod
    #|        source_labels: [route]
    #|        target_label: shard
    #|        modulus: 18446744073709551615
  let policy = "{\"version\":1,\"required_metrics\":[],\"max_series\":3}"
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    policy,
    inline_baseline(),
    candidate,
    job="orders",
  )
  let capture = "# TYPE test_http gauge\ntest_http{route=\"abc\"} 1\n# EOF\n"
  let result = @moonmetricgate.evaluate(config, capture)
  assert_true(
    result.to_json() is { "added": [String(identity)], .. } &&
    identity.contains("shard=\"15462616177412505458\""),
  )
}

///|
test "hashmod rejects invalid or overflowing modulus values" {
  for modulus in ["0", "-2", "1.5", "2e2", "18446744073709551616"] {
    let rules = "[{\"action\":\"hashmod\",\"target_label\":\"shard\",\"modulus\":" +
      modulus +
      "}]"
    let config = Ok(plan(rules, "[]", 3)) catch { error => Err(error) }
    assert_true(
      config is Err(@moonmetricgate.InvalidInput("$.candidate[0].modulus", _)),
    )
  }
}
