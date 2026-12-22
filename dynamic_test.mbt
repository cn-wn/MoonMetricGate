///|
test "YAML expands target and replacement from one match and skips nonmatches" {
  let yaml =
    #|scrape_configs:
    #|  - job_name: orders
    #|    metric_relabel_configs:
    #|      - source_labels: [status, route]
    #|        regex: '(?P<code>503);(.*)'
    #|        target_label: 'http_${code}_route'
    #|        replacement: '$2'
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    yaml_policy(),
    inline_baseline(),
    yaml,
    job="orders",
  )
  let result = @moonmetricgate.evaluate(config, input())
  assert_true(
    result.to_json() is { "added": [String(key)], "mapping_changes": [_], .. } &&
    key.contains("http_503_route=\"orders\""),
  )
}

///|
test "dynamic deletion is visible to subsequent rules" {
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["instance"],"regex":"(.*)","target_label":"$1","replacement":""},{"action":"keep","source_labels":["instance"],"regex":""}]
    ),
    "[]",
    1,
  )
  assert_eq(
    @moonmetricgate.evaluate(config, target_capture("instance")).lineage()[0].candidate,
    Some("test_requests"),
  )
}

///|
test "invalid dynamic targets fail locally and later runs recover" {
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["instance"],"target_label":"$1","replacement":"ok"}]
    ),
    "[]",
    1,
  )
  for name in ["2bad", "__reserved", "a.b", "", "a".repeat(257)] {
    let bad = Ok(
      @moonmetricgate.evaluate_targets(config, [("a", target_capture(name))]),
    ) catch {
      e => Err(e)
    }
    assert_true(
      bad
      is Err(
        @moonmetricgate.InvalidInput(
          "targets[\"a\"].$.candidate[0].target_label",
          _,
        ),
      ),
    )
  }
  assert_true(
    @moonmetricgate.evaluate(config, target_capture("x".repeat(256))).verdict ==
    Pass,
  )
  assert_eq(
    @moonmetricgate.evaluate(config, target_capture("__name__")).lineage()[0].candidate,
    Some("ok{instance=\"__name__\"}"),
  )
}

///|
test "invalid template literals and incomplete references fail before replay" {
  for name in ["$1-foo", "${bad", "$$", "1$1"] {
    let bad = Ok(
      plan(
        "[{\"action\":\"replace\",\"target_label\":\"" + name + "\"}]",
        "[]",
        1,
      ),
    ) catch {
      e => Err(e)
    }
    assert_true(
      bad is Err(@moonmetricgate.InvalidInput("$.candidate[0].target_label", _)),
    )
  }
}
