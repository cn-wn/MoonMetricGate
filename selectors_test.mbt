///|
fn selector_plan(selector : String) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"baseline\":[],\"candidate\":[],\"required_metrics\":[],\"max_series\":4,\"required_series\":[" +
    selector +
    "]}",
  )
}

///|
test "selectors preserve conjunction, policy order and precedence over incomplete evidence" {
  let config = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[],"candidate":[{"action":"drop","source_labels":["status"],"regex":"503"}],"max_series":3,"required_metrics":["test_http"],"required_series":[
      #|{"metric":"test_queue","labels":{"zone":""}},
      #|{"metric":"test_http","labels":{"route":"orders"},"regex":{"status":"5[0-9]{2}"}},
      #|{"metric":"test_http","regex":{"status":"50"}},
      #|{"metric":"test_http","labels":{"route":"billing","status":"200"}}]}
    ),
  )
  let result = @moonmetricgate.evaluate(config, input())
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "missing_required": [],
      "series_checks": [
        { "status": String("present"), .. },
        {
          "index": Number(1, ..),
          "status": String("missing"),
          "candidate": Null,
          "baseline": String(key),
          ..
        },
        { "status": String("unobserved"), .. },
        { "status": String("unobserved"), .. },
      ],
      ..
    } &&
    key.contains("503"),
  )
}

///|
test "a target-specific selector cannot be satisfied by another replica" {
  let config = selector_plan(
    "{\"metric\":\"test_requests\",\"target\":\"b\",\"labels\":{\"instance\":\"a\"}}",
  )
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  assert_true(
    @moonmetricgate.evaluate_targets(config, [b, a]).verdict == Inconclusive,
  )
  assert_true(
    @moonmetricgate.evaluate_targets(config, [a]).verdict == Inconclusive,
  )
  let bad = Ok(@moonmetricgate.evaluate(config, a.1)) catch { e => Err(e) }
  assert_true(bad is Err(@moonmetricgate.InvalidInput("$.required_series", _)))
}

///|
test "selectors can depend on a baseline-only rewrite or an attached label" {
  let policy =
    #|{"version":1,"required_metrics":[],"max_series":3,"target_labels":{"a":{"site":"east"}},"required_series":[
    #|{"metric":"test_requests","labels":{"tier":"prod"}},{"metric":"test_requests","labels":{"site":"east"}}]}
  let old = "scrape_configs: [{job_name: orders, metric_relabel_configs: [{target_label: tier, replacement: prod}]}]"
  let new_yaml = "scrape_configs: [{job_name: orders, metric_relabel_configs: [{action: labeldrop, regex: site}]}]"
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    policy,
    old,
    new_yaml,
    job="orders",
  )
  let result = @moonmetricgate.evaluate_targets(config, [
    ("a", target_capture("a")),
  ])
  assert_true(
    result.to_json()
    is {
      "series_checks": [
        { "status": String("missing"), "observed_before_rules": False, .. },
        { "status": String("missing"), "observed_before_rules": True, .. },
      ],
      ..
    },
  )
}

///|
test "selectors reject conflicting predicates, unsupported patterns and bad labels" {
  for
    part in [
      "\"labels\":{\"x\":\"1\"},\"regex\":{\"x\":\"2\"}", "\"regex\":{\"x\":\"(?=bad)\"}",
      "\"labels\":{\"__name__\":\"x\"}", "\"target\":null", "\"labels\":{}",
    ] {
    let err = Ok(selector_plan("{\"metric\":\"test_http\"," + part + "}")) catch {
      e => Err(e)
    }
    assert_true(err is Err(_))
  }
  let config = selector_plan(
    "{\"metric\":\"test_http\",\"regex\":{\"status\":\".+\"}}",
  )
  let reversed = input(
    first="test_http{status=\"503\",route=\"orders\"} 1",
    second="test_http{status=\"200\",route=\"orders\"} 1",
  )
  assert_eq(
    @moonmetricgate.evaluate(config, input()).to_json().stringify(),
    @moonmetricgate.evaluate(config, reversed).to_json().stringify(),
  )
}
