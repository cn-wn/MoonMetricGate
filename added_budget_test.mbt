///|
test "added-series budget blocks churn at unchanged cardinality" {
  let text =
    #|{"version":1,"baseline":[],"candidate":[{"action":"replace","source_labels":["__name__"],"regex":"test_queue","target_label":"__name__","replacement":"queue_pending"}],"required_metrics":[],"max_series":3
  let blocked = @moonmetricgate.Plan::parse(text + ",\"max_added_series\":0}")
  let result = @moonmetricgate.evaluate(blocked, input())
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "over_budget": False,
      "over_added_budget": True,
      "added_series": Number(1, ..),
      ..
    },
  )
  let allowed = @moonmetricgate.Plan::parse(text + ",\"max_added_series\":1}")
  assert_true(
    @moonmetricgate.evaluate_targets(allowed, [("edge", input())]).verdict ==
    Pass,
  )
  let legacy = @moonmetricgate.Plan::parse(text + "}")
  guard @moonmetricgate.evaluate(legacy, input()).to_json() is Object(fields) else {
    fail("expected report")
  }
  assert_false(fields.contains("over_added_budget"))
}

///|
test "added-series limit validates invalid values at the policy field" {
  let text = "{\"version\":1,\"baseline\":[],\"candidate\":[],\"required_metrics\":[],\"max_series\":3,\"max_added_series\":"
  for limit in ["-1", "1.5", "100001", "null"] {
    let parsed = Ok(@moonmetricgate.Plan::parse(text + limit + "}")) catch {
      e => Err(e)
    }
    assert_true(
      parsed is Err(@moonmetricgate.InvalidInput("$.max_added_series", _)),
    )
  }
  let fleet = @moonmetricgate.Plan::parse(text + "20001}")
  let single = Ok(@moonmetricgate.evaluate(fleet, input())) catch {
    e => Err(e)
  }
  assert_true(
    single is Err(@moonmetricgate.InvalidInput("$.max_added_series", _)),
  )
  assert_true(
    @moonmetricgate.evaluate_targets(fleet, [("a", input())]).verdict == Pass,
  )
}
