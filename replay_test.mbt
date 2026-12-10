///|
fn input(
  first~ : String = "test_http{route=\"orders\",status=\"200\"} 8",
  second~ : String = "test_http{route=\"orders\",status=\"503\"} 1",
) -> String {
  "# HELP test_http Requests.\n# TYPE test_http gauge\n" +
  first +
  "\n" +
  second +
  "\n" +
  "# HELP test_queue Pending jobs.\n# TYPE test_queue gauge\ntest_queue 9\n# EOF\n"
}

///|
fn plan(
  candidate : String,
  required : String,
  max : Int32,
) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"baseline\":[],\"candidate\":" +
    candidate +
    ",\"required_metrics\":" +
    required +
    ",\"max_series\":" +
    max.to_string() +
    "}",
  )
}

///|
test "label removal reports deterministic collision witnesses" {
  let config = plan(
    "[{\"action\":\"labeldrop\",\"regex\":\"status\"}]", "[\"test_http\"]", 3,
  )
  let report = @moonmetricgate.evaluate(config, input())
  assert_true(report.verdict == Block)
  let json = report.to_json()
  guard json
    is {
      "candidate_collisions": [
        { "inputs": [String(first), String(second)], .. },
      ],
      ..
    } else {
    fail("expected one collision with two witnesses")
  }
  assert_true(first < second)
  let reordered = input(
    first="test_http{status=\"503\",route=\"orders\"} 15",
    second="test_http{status=\"200\",route=\"orders\"} 14",
  )
  assert_eq(
    @moonmetricgate.evaluate(config, reordered).to_json().stringify(),
    json.stringify(),
  )
  assert_eq(@json.parse(json.stringify(), reject_duplicate_keys=true), json)
}

///|
test "exact budgets pass and a lower budget blocks" {
  assert_true(
    @moonmetricgate.evaluate(plan("[]", "[]", 3), input()).verdict == Pass,
  )
  assert_true(
    @moonmetricgate.evaluate(plan("[]", "[]", 2), input()).verdict == Block,
  )
  assert_true(
    @moonmetricgate.evaluate(plan("[]", "[]", 0), input()).verdict == Block,
  )
}

///|
test "drop can meet the budget but still block a required sample" {
  let rules = "[{\"action\":\"drop\",\"source_labels\":[\"__name__\"],\"regex\":\"test_queue\"}]"
  assert_true(
    @moonmetricgate.evaluate(plan(rules, "[]", 2), input()).verdict == Pass,
  )
  let report = @moonmetricgate.evaluate(
    plan(rules, "[\"test_queue\"]", 2),
    input(),
  )
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json() is { "missing_required": [String("test_queue")], .. },
  )
}

///|
test "keep executes in order and a removed source label reads as empty" {
  let rules = "[{\"action\":\"labeldrop\",\"regex\":\"status\"},{\"action\":\"keep\",\"source_labels\":[\"status\"],\"regex\":\"\"}]"
  assert_true(
    @moonmetricgate.evaluate(plan(rules, "[]", 3), input()).verdict == Block,
  )
  let reversed = "[{\"action\":\"keep\",\"source_labels\":[\"status\"],\"regex\":\"\"},{\"action\":\"labeldrop\",\"regex\":\"status\"}]"
  assert_true(
    @moonmetricgate.evaluate(plan(reversed, "[\"test_queue\"]", 3), input()).verdict ==
    Pass,
  )
}

///|
test "an unobserved required metric needs new evidence" {
  let report = @moonmetricgate.evaluate(
    plan("[]", "[\"test_missing\"]", 3),
    input(),
  )
  assert_true(report.verdict == Inconclusive)
  assert_true(
    report.to_json() is { "unobserved_required": [String("test_missing")], .. },
  )
}

///|
test "candidate recalculates from the unmodified capture" {
  let config = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[{"action":"labeldrop","regex":"status"}],"candidate":[],"required_metrics":["test_http"],"max_series":3}
    ),
  )
  let report = @moonmetricgate.evaluate(config, input())
  assert_true(report.verdict == Pass)
  assert_true(
    report.to_json()
    is {
      "baseline_series": Number(2, ..),
      "candidate_series": Number(3, ..),
      "baseline_collisions": [_],
      "candidate_collisions": [],
      ..
    },
  )
}

///|
test "invalid plans and captures fail explicitly and a later replay still works" {
  let bad = Ok(
    plan(
      "[{\"action\":\"drop\",\"source_labels\":[\"__name__\"],\"regex\":\"(?=test).*\"}]",
      "[]", 2,
    ),
  ) catch {
    error => Err(error)
  }
  assert_true(
    bad is Err(@moonmetricgate.InvalidInput("$.candidate[0].regex", _)),
  )
  let repeated = Ok(
    @moonmetricgate.Plan::parse("{\"version\":1,\"version\":1}"),
  ) catch {
    error => Err(error)
  }
  assert_true(repeated is Err(@moonmetricgate.InvalidInput("$", _)))
  let config = plan("[]", "[]", 3)
  let malformed = Ok(@moonmetricgate.evaluate(config, "not-metrics")) catch {
    error => Err(error)
  }
  assert_true(malformed is Err(_))
  let ambiguous = Ok(
    @moonmetricgate.evaluate(
      config,
      input(first="test_http{x=\"\"} 1", second="test_http 2"),
    ),
  ) catch {
    error => Err(error)
  }
  assert_true(ambiguous is Err(_))
  assert_true(@moonmetricgate.evaluate(config, input()).verdict == Pass)
}
