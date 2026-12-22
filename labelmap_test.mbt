///|
test "labelmap snapshots sources and later rules see copies including the metric name" {
  let config = plan(
    (
      #|[{"action":"labelmap","regex":"(?P<key>instance|copy_instance|__name__)","replacement":"copy_$key"},
      #|{"action":"keep","source_labels":["copy_instance","copy_copy_instance","copy___name__"],"regex":"a;old;probe"}]
    ),
    "[]",
    1,
  )
  let capture = "# TYPE probe gauge\nprobe{copy_instance=\"old\",instance=\"a\"} 1\n# EOF\n"
  let result = @moonmetricgate.evaluate(config.with_trace(), capture)
  assert_true(
    result.to_json()
    is {
      "candidate_series": Number(1, ..),
      "trace": { "candidate": [{ "action": String("labelmap"), .. }, _], .. },
      ..
    },
  )
  guard result.lineage()[0].candidate is Some(key) else { fail("lost copies") }
  assert_true(
    key.contains("instance=\"a\"") && key.contains("copy_copy_instance=\"old\""),
  )
}

///|
test "YAML labelmap can overwrite a label and expose a collision" {
  let yaml = "scrape_configs: [{job_name: orders, metric_relabel_configs: [{action: labelmap, regex: route, replacement: status}]}]"
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    yaml_policy(),
    inline_baseline(),
    yaml,
    job="orders",
  )
  assert_true(@moonmetricgate.evaluate(config, input()).verdict == Block)
}

///|
test "labelmap rejects invalid names and ambiguous writes with a rule path" {
  for replacement in ["", "1bad", "__meta", "single"] {
    let config = plan(
      "[{\"action\":\"labelmap\",\"regex\":\"route|status\",\"replacement\":\"" +
      replacement +
      "\"}]",
      "[]",
      3,
    )
    let bad = Ok(@moonmetricgate.evaluate(config, input())) catch {
      e => Err(e)
    }
    assert_true(
      bad is Err(@moonmetricgate.InvalidInput("$.candidate[0].replacement", _)),
    )
    assert_true(
      @moonmetricgate.evaluate(config, target_capture("ok")).verdict == Pass,
    )
  }
}

///|
test "labelmap default is identity and generated names do not cascade" {
  let identity = plan("[{\"action\":\"labelmap\"}]", "[]", 3)
  assert_true(
    @moonmetricgate.evaluate(identity, input()).to_json()
    is { "mapping_changes": [], .. },
  )
  let config = plan(
    "[{\"action\":\"labelmap\",\"replacement\":\"copy_$1\"}]", "[]", 1,
  )
  guard @moonmetricgate.evaluate(config, target_capture("a")).lineage()[0].candidate
    is Some(key) else {
    fail("lost source")
  }
  assert_true(key.contains("copy_instance") && !key.contains("copy_copy"))
}
