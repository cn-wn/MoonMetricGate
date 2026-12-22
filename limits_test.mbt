///|
fn limits_json(n : String) -> String {
  "{\"version\":1,\"baseline\":[],\"candidate\":[],\"required_metrics\":[],\"max_series\":" +
  n +
  "}"
}

///|
test "exact integers survive decimal notation but rounding cannot grant a budget" {
  for
    n in [
      "2.999999999999999999", "3.000000000000000001", "1e-400", "-1e-400", "100001",
    ] {
    let parsed = Ok(@moonmetricgate.Plan::parse(limits_json(n))) catch {
      e => Err(e)
    }
    assert_true(parsed is Err(@moonmetricgate.InvalidInput("$.max_series", _)))
  }
  for
    n in [
      "3", "3.0", "30e-1", "0.003E+3", "3000000000000000000000000000000e-30",
    ] {
    let config = @moonmetricgate.Plan::parse(limits_json(n))
    assert_true(@moonmetricgate.evaluate(config, input()).verdict == Pass)
  }
  let zero = @moonmetricgate.Plan::parse(limits_json("-0.00"))
  assert_true(@moonmetricgate.evaluate(zero, input()).verdict == Block)
}

///|
test "fleet limits extend to 100000 while per-capture limits stay bounded" {
  for n in ["20001", "100000"] {
    let config = @moonmetricgate.Plan::parse(limits_json(n))
    let single = Ok(@moonmetricgate.evaluate(config, input())) catch {
      e => Err(e)
    }
    assert_true(single is Err(@moonmetricgate.InvalidInput("$.max_series", _)))
    assert_true(
      @moonmetricgate.evaluate_targets(config, [("node", input())]).verdict ==
      Pass,
    )
  }
  for n in ["20001", "1.0000000000000000001"] {
    let parsed = Ok(target_budget_plan("{\"node\":" + n + "}")) catch {
      e => Err(e)
    }
    assert_true(
      parsed
      is Err(
        @moonmetricgate.InvalidInput("$.target_series_limits[\"node\"]", _),
      ),
    )
  }
}

///|
test "YAML policy also checks exact version and added limit" {
  let yaml = "scrape_configs: [{job_name: edge}]\n"
  for
    (field, path) in [
      ("1.00000000000000001,\"max_added_series\":0", "$.version"),
      ("1,\"max_added_series\":0.999999999999999999", "$.max_added_series"),
    ] {
    let policy = "{\"version\":" +
      field +
      ",\"max_series\":2,\"required_metrics\":[]}"
    let parsed = Ok(
      @moonmetricgate.Plan::from_prometheus_yaml(policy, yaml, yaml, job="edge"),
    ) catch {
      e => Err(e)
    }
    guard parsed is Err(@moonmetricgate.InvalidInput(location, _)) else {
      fail("rounded number accepted")
    }
    assert_eq(location, path)
  }
}
