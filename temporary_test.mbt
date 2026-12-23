///|
test "scratch labels flow through labelmap, case conversion, equality and cleanup" {
  let rules =
    #|[{"action":"labelmap","regex":"(instance)","replacement":"__tmp_$1"},
    #| {"action":"uppercase","source_labels":["__tmp_instance"],"target_label":"normalized"},
    #| {"action":"keepequal","source_labels":["instance"],"target_label":"__tmp_instance"},
    #| {"action":"labeldrop","regex":"__tmp.*"}]
  let config = fleet_plan(rules, 1).with_trace()
  let report = @moonmetricgate.evaluate(config, target_capture("east"))
  assert_true(report.verdict == Pass)
  assert_true(report.to_json().stringify().contains("__tmp_instance"))
  assert_eq(
    report.lineage()[0].candidate,
    Some("test_requests{instance=\"east\",normalized=\"EAST\"}"),
  )
}

///|
test "YAML actions accept mixed case and preserve upstream hashmod vectors" {
  // Expected shard numbers adapted from prometheus/prometheus v3.17.0
  // model/relabel/relabel_test.go lines 236-275, Apache-2.0.
  let yaml =
    #|scrape_configs:
    #|  - job_name: orders
    #|    metric_relabel_configs:
    #|      - {action: HashMod, source_labels: [instance], modulus: 1000, target_label: __tmp_shard}
    #|      - {source_labels: [__tmp_shard], target_label: shard}
    #|      - {action: LABELDROP, regex: '__tmp.*'}
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    "{\"version\":1,\"required_metrics\":[],\"max_series\":2}",
    inline_baseline(),
    yaml,
    job="orders",
  )
  for pair in [("baz", "976"), ("foo\\nbar", "734")] {
    let report = @moonmetricgate.evaluate(config, target_capture(pair.0))
    assert_true(
      report.lineage()[0].candidate is Some(key) &&
      key.contains("shard=\"" + pair.1 + "\"") &&
      !key.contains("__tmp"),
    )
  }
}

///|
test "temporary writes cannot escape a pipeline or contaminate retries" {
  let rules =
    #|[{"action":"replace","source_labels":["instance"],"regex":"(east)","target_label":"__tmp_$1","replacement":"value"}]
  let config = fleet_plan(rules, 2)
  let bad = Ok(
    @moonmetricgate.evaluate_windows(config, [
      frame("am", "west"),
      frame("pm", "east"),
    ]),
  ) catch {
    e => Err(e)
  }
  assert_true(
    bad is Err(@moonmetricgate.InvalidInput(path, message)) &&
    path == "windows[\"pm\"].targets[\"edge\"].$.candidate" &&
    message.contains("__tmp_east") &&
    message.contains("labeldrop"),
  )
  let good = @moonmetricgate.evaluate(config, target_capture("west"))
  assert_true(good.verdict == Pass)
  let dropped =
    #|[{"action":"replace","target_label":"__tmp","replacement":"value"},{"action":"drop","source_labels":["__tmp"],"regex":"value"}]
  assert_true(
    @moonmetricgate.evaluate(plan(dropped, "[]", 1), target_capture("east")).lineage()[0].candidate
    is None,
  )
}

///|
test "reserved labels outside the scratch namespace remain invalid" {
  for name in ["__meta_job", "__address__", "__TMP_invalid", "__tmp-bad"] {
    let rules = "[{\"action\":\"replace\",\"target_label\":\"" + name + "\"}]"
    let result = Ok(plan(rules, "[]", 3)) catch { e => Err(e) }
    assert_true(result is Err(_))
  }
  let raw = Ok(
    @moonmetricgate.evaluate(
      plan("[]", "[]", 1),
      "# TYPE probe gauge\nprobe{__tmp_id=\"x\"} 1\n# EOF\n",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(raw is Err(_))
}
