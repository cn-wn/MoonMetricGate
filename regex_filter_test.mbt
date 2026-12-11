///|
test "regex filters match the whole concatenation in declared source order" {
  let config = plan(
    (
      #|[{"action":"drop","source_labels":["route","status"],"separator":":","regex":"(orders|items):5\\d\\d"}]
    ),
    "[\"test_http\"]",
    2,
  )
  let report = @moonmetricgate.evaluate(config, input())
  assert_true(report.verdict == Pass)
  assert_true(report.to_json() is { "candidate_dropped": Number(1, ..), .. })
  let partial = plan(
    (
      #|[{"action":"drop","source_labels":["status"],"regex":"50"}]
    ),
    "[]",
    3,
  )
  assert_true(
    @moonmetricgate.evaluate(partial, input()).to_json()
    is { "candidate_dropped": Number(0, ..), .. },
  )
}

///|
test "regex label filters preserve the metric name and retain collision witnesses" {
  let config = plan(
    (
      #|[{"action":"labelkeep","regex":"__name__|route"}]
    ),
    "[]",
    3,
  )
  assert_true(
    @moonmetricgate.evaluate(config, input()).to_json()
    is { "candidate_collisions": [_], .. },
  )
  let invalid = Ok(
    plan("[{\"action\":\"labelkeep\",\"regex\":\"route\"}]", "[]", 3),
  ) catch {
    e => Err(e)
  }
  assert_true(
    invalid is Err(@moonmetricgate.InvalidInput("$.candidate[0].regex", _)),
  )
}

///|
test "regex alternation is anchored and the wildcard includes newline" {
  let config = plan(
    (
      #|[{"action":"keep","source_labels":["route"],"regex":"a.b|order"}]
    ),
    "[]",
    3,
  )
  let capture = input(
    first="test_http{route=\"a\\nb\"} 8",
    second="test_http{route=\"orders\"} 1",
  )
  let report = @moonmetricgate.evaluate(config, capture)
  assert_true(report.to_json() is { "candidate_series": Number(1, ..), .. })
}

///|
test "invalid or unsupported regex syntax returns a rule-local diagnostic" {
  for
    pattern in [
      "[", "(?=x)", "\\1", "a{257}", "[\\d]", "abc\\", "x)|y(?:", "a{4,2}", "a{2",
      "(a{256}){256}",
    ] {
    let rule : Json = { "action": Json("drop"), "regex": Json(pattern) }
    let parsed = Ok(plan(Json([rule]).stringify(), "[]", 3)) catch {
      e => Err(e)
    }
    assert_true(
      parsed is Err(@moonmetricgate.InvalidInput("$.candidate[0].regex", _)),
    )
  }
}

///|
test "counted regex bounds and nested repetitions are anchored" {
  for
    case in [
      ("a{2,4}", "a", "aaaa"),
      ("a{3,}", "aa", "aaa"),
      ("(ab{2}){2}", "abb", "abbabb"),
      ("a{256}", "a".repeat(255), "a".repeat(256)),
      ("a\\{2\\}", "aa", "a{2}"),
    ] {
    let (pattern, below, matches) = case
    let rule : Json = {
      "action": Json("keep"),
      "source_labels": Json(["route"]),
      "regex": Json(pattern),
    }
    let config = plan(Json([rule]).stringify(), "[]", 3)
    let capture = input(
      first="test_http{route=\"\{below}\"} 8",
      second="test_http{route=\"\{matches}\"} 1",
    )
    assert_true(
      @moonmetricgate.evaluate(config, capture).to_json()
      is {
        "candidate_series": Number(1, ..),
        "removed": [String(removed), String(_)],
        ..
      } &&
      (removed.contains(below) || removed.contains("test_queue")),
    )
  }
}
