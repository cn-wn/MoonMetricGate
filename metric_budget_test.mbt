///|
fn metric_plan(settings : String) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"max_series\":3,\"required_metrics\":[],\"baseline\":[],\"candidate\":[],\"metric_limits\":{\"test_requests\":" +
    settings +
    "}}",
  )
}

///|
test "metric budgets count distinct fleet outputs and allow the exact boundary" {
  let config = metric_plan("{\"max_series\":1}")
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  assert_true(@moonmetricgate.evaluate_targets(config, [a]).verdict == Pass)
  let multi = @moonmetricgate.evaluate_targets(config, [a, b])
  assert_true(
    multi.verdict == Block &&
    multi.to_json()
    is {
      "over_budget": False,
      "metric_budgets": [
        { "candidate_series": Number(2, ..), "status": String("exceeded"), .. },
      ],
      ..
    },
  )
  let clash = @moonmetricgate.evaluate_targets(config, [a, ("other", a.1)])
  assert_true(
    clash.verdict == Block &&
    clash.to_json()
    is {
      "metric_budgets": [
        {
          "candidate_series": Number(1, ..),
          "status": String("within_limit"),
          ..
        },
      ],
      ..
    },
  )
}

///|
test "YAML per-metric churn is blocked despite a stable count and missing evidence" {
  let policy =
    #|{"version":1,"max_series":2,"required_metrics":["unknown"],"metric_limits":{"test_requests":{"max_series":1,"max_added_series":0}}}
  let yaml = "scrape_configs: [{job_name: orders, metric_relabel_configs: [{target_label: site, replacement: east}]}]"
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    policy,
    inline_baseline(),
    yaml,
    job="orders",
  )
  let result = @moonmetricgate.evaluate(config, target_capture("a"))
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "metric_budgets": [
        {
          "added_series": Number(1, ..),
          "removed_series": Number(1, ..),
          "over_budget": False,
          "over_added_budget": True,
          ..
        },
      ],
      ..
    },
  )
}

///|
test "missing metrics differ from fully filtered metrics" {
  let cfg = metric_plan("{\"max_series\":0}")
  assert_true(@moonmetricgate.evaluate(cfg, input()).verdict == Inconclusive)
  let filtered = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"max_series":3,"required_metrics":[],"baseline":[{"action":"drop"}],"candidate":[{"action":"drop"}],"metric_limits":{"test_http":{"max_series":0}}}
    ),
  )
  assert_true(@moonmetricgate.evaluate(filtered, input()).verdict == Pass)
}

///|
test "metric budgets reject approximate limits, unknown fields and single-target overflow" {
  for
    bad in [
      "null", "{}", "{\"max_series\":1.00000000000000001}", "{\"max_series\":1,\"max_added_series\":-1}",
      "{\"max_series\":1,\"extra\":1}",
    ] {
    let parsed = Ok(metric_plan(bad)) catch { e => Err(e) }
    assert_true(parsed is Err(_))
  }
  let cfg = metric_plan("{\"max_series\":100000}")
  let bad = Ok(@moonmetricgate.evaluate(cfg, target_capture("x"))) catch {
    e => Err(e)
  }
  assert_true(
    bad
    is Err(
      @moonmetricgate.InvalidInput(
        "$.metric_limits[\"test_requests\"].max_series",
        _,
      ),
    ),
  )
  assert_true(
    @moonmetricgate.evaluate_targets(cfg, [("x", target_capture("x"))]).verdict ==
    Pass,
  )
}
