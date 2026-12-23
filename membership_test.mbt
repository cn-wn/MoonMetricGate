///|
fn rolling(extra : String) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"dynamic_targets\":true,\"baseline\":[],\"candidate\":[{\"action\":\"labeldrop\",\"regex\":\"instance\"}],\"required_metrics\":[],\"max_series\":3" +
    extra +
    "}",
  )
}

///|
test "a rollout can hand off stable series and bring targets back" {
  let a = ("blue", target_capture("one"))
  let b = ("green", target_capture("two"))
  let data = [("a", [a]), ("b", [b]), ("c", [a])]
  let config = rolling("")
  let history = @moonmetricgate.evaluate_windows(config, data)
  assert_true(history.verdict == Pass)
  let rows = history.windows()
  assert_true(
    rows[1].1.to_json()
    is {
      "baseline_handoffs": { "count": Number(0, ..), .. },
      "candidate_handoffs": {
        "events": [{ "from": String("blue"), "to": String("green"), .. }],
        ..
      },
      ..
    },
  )
  assert_true(
    rows[2].1.to_json()
    is { "target_membership": { "returned": [String("blue")], .. }, .. },
  )
  let small = @moonmetricgate.evaluate_windows(config.with_summary(), data)
  assert_true(
    small.windows()[2].1.to_json()
    is { "candidate_handoffs": { "count": Number(1, ..), .. }, .. },
  )
}

///|
test "overlap is a collision not an inferred handoff" {
  let a = ("blue", target_capture("one"))
  let b = ("green", target_capture("two"))
  let config = rolling(",\"target_labels\":{\"blue\":{},\"green\":{}}")
  let first = @moonmetricgate.evaluate_windows(config, [
    ("a", [a]),
    ("b", [a, b]),
    ("c", [b]),
  ])
  let second = @moonmetricgate.evaluate_windows(config, [
    ("a", [a]),
    ("b", [b, a]),
    ("c", [b]),
  ])
  assert_true(first.verdict == Block)
  assert_eq(first.to_json().stringify(), second.to_json().stringify())
  for item in first.windows() {
    assert_true(
      item.1.to_json()
      is { "candidate_handoffs": { "count": Number(0, ..), .. }, .. },
    )
  }
}

///|
test "dynamic membership does not waive target coverage and missing budgets" {
  let a = ("blue", target_capture("one"))
  let b = ("green", target_capture("two"))
  let config = rolling(",\"target_labels\":{\"blue\":{},\"green\":{}}")
  for data in [[("a", [a]), ("b", [a])], [("a", [a]), ("b", [("other", b.1)])]] {
    let result = Ok(@moonmetricgate.evaluate_windows(config, data)) catch {
      e => Err(e)
    }
    assert_true(result is Err(_))
  }
  let bad = Ok(@moonmetricgate.evaluate_targets(config, [a, b])) catch {
    e => Err(e)
  }
  assert_true(bad is Err(_))
  let limited = rolling(",\"target_series_limits\":{\"blue\":1}")
  assert_true(
    @moonmetricgate.evaluate_windows(limited, [("a", [a]), ("b", [b])]).verdict ==
    Inconclusive,
  )
}
