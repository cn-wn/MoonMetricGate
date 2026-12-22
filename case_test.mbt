///|
test "simple uppercase preserves sharp s and maps Greek and supplementary characters" {
  let config = plan(
    (
      #|[{"action":"uppercase","source_labels":["instance","missing"],"separator":"/","target_label":"site"}]
    ),
    "[]",
    1,
  )
  let result = @moonmetricgate.evaluate(
    config.with_trace(),
    target_capture("aßς𐐨台"),
  )
  guard result.lineage()[0].candidate is Some(key) else { fail("lost series") }
  assert_true(key.contains("site=\"AßΣ𐐀台/\""))
  assert_true(
    result.to_json()
    is {
      "trace": { "candidate": [{ "action": String("uppercase"), .. }], .. },
      ..
    },
  )
}

///|
test "YAML lowercase merges replicas and leaves their original identities intact" {
  let yaml = "scrape_configs: [{job_name: orders, metric_relabel_configs: [{action: lowercase, source_labels: [instance], target_label: instance}]}]"
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    yaml_policy(),
    inline_baseline(),
    yaml,
    job="orders",
  )
  let result = @moonmetricgate.evaluate_targets(config, [
    ("a", target_capture("İΣÉ")),
    ("b", target_capture("iσé")),
  ])
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is { "baseline_series": Number(2, ..), "candidate_collisions": [_], .. },
  )
}

///|
test "empty case input deletes labels and invalid metric names are rejected" {
  let remove = plan(
    "[{\"action\":\"uppercase\",\"target_label\":\"instance\"}]", "[]", 1,
  )
  assert_eq(
    @moonmetricgate.evaluate(remove, target_capture("x")).lineage()[0].candidate,
    Some("test_requests"),
  )
  let rename = plan(
    "[{\"action\":\"lowercase\",\"source_labels\":[\"instance\"],\"target_label\":\"__name__\"}]",
    "[]", 1,
  )
  let bad = Ok(@moonmetricgate.evaluate(rename, target_capture("1A"))) catch {
    e => Err(e)
  }
  assert_true(
    bad is Err(@moonmetricgate.InvalidInput("$.candidate[0].target_label", _)),
  )
}

///|
test "case action rejects ignored fields and enforces UTF-16 expansion limits" {
  let bad = Ok(
    plan(
      "[{\"action\":\"uppercase\",\"regex\":\".*\",\"target_label\":\"key\"}]", "[]",
      1,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    bad is Err(@moonmetricgate.InvalidInput("$.candidate[0].regex", _)),
  )
  let config = plan(
    "[{\"action\":\"uppercase\",\"source_labels\":[\"instance\"],\"target_label\":\"x\"}]",
    "[]", 1,
  )
  let exact = "𐐨".repeat(2048)
  assert_true(
    @moonmetricgate.evaluate(config, target_capture(exact)).verdict == Pass,
  )
  let over = Ok(@moonmetricgate.evaluate(config, target_capture(exact + "a"))) catch {
    e => Err(e)
  }
  assert_true(
    over is Err(@moonmetricgate.InvalidInput("$.candidate[0].target_label", _)),
  )
}
