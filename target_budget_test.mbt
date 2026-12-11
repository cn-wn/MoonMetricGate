///|
fn target_budget_plan(limits : String) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"baseline\":[],\"candidate\":[],\"required_metrics\":[],\"max_series\":3,\"target_series_limits\":" +
    limits +
    "}",
  )
}

///|
test "a target can exceed its budget while the aggregate stays within its limit" {
  let config = target_budget_plan("{\"edge-a\":0,\"edge-b\":1}")
  let captures = [
    ("edge-b", target_capture("b")),
    ("edge-a", target_capture("a")),
  ]
  let result = @moonmetricgate.evaluate_targets(config, captures)
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "over_budget": False,
      "target_budgets": [
        {
          "target": String("edge-a"),
          "candidate_series": Number(1, ..),
          "status": String("exceeded"),
          ..
        },
        {
          "target": String("edge-b"),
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
test "a missing budgeted target is inconclusive and unnamed captures cannot bypass limits" {
  let config = target_budget_plan("{\"edge-b\":1}")
  let capture = target_capture("a")
  let result = @moonmetricgate.evaluate_targets(config, [("edge-a", capture)])
  assert_true(result.verdict == Inconclusive)
  assert_true(
    result.to_json()
    is {
      "target_budgets": [
        { "candidate_series": Null, "status": String("unobserved"), .. },
      ],
      ..
    },
  )
  let unnamed = Ok(@moonmetricgate.evaluate(config, capture)) catch {
    e => Err(e)
  }
  assert_true(
    unnamed is Err(@moonmetricgate.InvalidInput("$.target_series_limits", _)),
  )
}
