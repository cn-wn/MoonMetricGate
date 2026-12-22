///|
fn attached_plan(labels : String) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"baseline\":[],\"candidate\":[],\"candidate_honor_labels\":true,\"required_metrics\":[],\"max_series\":2,\"target_labels\":" +
    labels +
    "}",
  )
}

///|
test "target conflict chains preserve original labels and prioritize shorter names" {
  let config = attached_plan(
    (
      #|{"a":{"exported_job":"outer","job":"orders","instance":"a"}}
    ),
  )
  let raw = "# TYPE probe gauge\nprobe{job=\"origin\",exported_job=\"first\",exported_exported_job=\"second\"} 1\n# EOF\n"
  let result = @moonmetricgate.evaluate_targets(config, [("a", raw)])
  guard result.lineage()
    is [{ input, baseline: Some(old), candidate: Some(current), .. }] else {
    fail("missing lineage")
  }
  assert_false(input.contains("instance"))
  assert_true(
    old.contains("job=\"orders\"") &&
    old.contains("exported_job=\"outer\"") &&
    old.contains("exported_exported_exported_job=\"origin\"") &&
    old.contains("exported_exported_exported_exported_job=\"first\""),
  )
  assert_true(
    current.contains("job=\"origin\"") &&
    current.contains("instance=\"a\"") &&
    !current.contains("orders"),
  )
}

///|
test "YAML honor_labels takes effect before the first filter on raw inputs" {
  let yaml =
    #|scrape_configs:
    #|  - job_name: orders
    #|    honor_labels: true
    #|    metric_relabel_configs:
    #|      - {action: keep, source_labels: [instance], regex: exporter}
  let policy =
    #|{"version":1,"required_metrics":[],"max_series":2,"target_labels":{"a":{"instance":"server"}}}
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    policy,
    inline_baseline(),
    yaml,
    job="orders",
  )
  let result = @moonmetricgate.evaluate_targets(config, [
    ("a", target_capture("exporter")),
  ])
  guard result.lineage()[0]
    is { baseline: Some(old), candidate: Some(current), .. } else {
    fail("filter ran before merge")
  }
  assert_true(
    old.contains("exported_instance=\"exporter\"") &&
    old.contains("instance=\"server\""),
  )
  assert_eq(current, "test_requests{instance=\"exporter\"}")
  let missing = @moonmetricgate.Plan::from_prometheus_yaml(
    yaml_policy(),
    inline_baseline(),
    yaml,
    job="orders",
  )
  let bad = Ok(@moonmetricgate.evaluate(missing, input())) catch { e => Err(e) }
  assert_true(bad is Err(@moonmetricgate.InvalidInput("$.target_labels", _)))
}

///|
test "explicit target coverage rejects missing evidence, extra IDs and invalid labels" {
  for
    labels in [
      "{}", "{\"a\":{\"__name__\":\"a\"}}", "{\"a\":{\"x\":null}}", "{\"a\":{\"x\":\"\"}}",
    ] {
    let bad = Ok(attached_plan(labels)) catch { e => Err(e) }
    assert_true(bad is Err(_))
  }
  let config = attached_plan("{\"a\":{}}")
  let bad = Ok(@moonmetricgate.evaluate_targets(config, [("b", input())])) catch {
    e => Err(e)
  }
  assert_true(bad is Err(@moonmetricgate.InvalidInput("$.target_labels", _)))
  let good = @moonmetricgate.evaluate_targets(config, [
    ("a", target_capture("raw")),
  ])
  assert_true(good.to_json() is { "mapping_changes": [], .. })
}

///|
test "equal values still cause an exported label when honor_labels is off" {
  let config = attached_plan("{\"a\":{\"instance\":\"same\"}}")
  let result = @moonmetricgate.evaluate_targets(config, [
    ("a", target_capture("same")),
  ])
  assert_true(
    result.lineage()[0].baseline is Some(key) &&
    key.contains("exported_instance=\"same\""),
  )
}
