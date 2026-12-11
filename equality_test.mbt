///|
test "literal equality uses the ordered join and runs after rewrites" {
  let config = plan(
    (
      #|[{"action":"replace","target_label":"chosen","replacement":"orders;200"},{"action":"keepequal","source_labels":["route","status"],"target_label":"chosen"},{"action":"labeldrop","regex":"chosen"}]
    ),
    "[\"test_http\"]",
    1,
  )
  let report = @moonmetricgate.evaluate(config, input())
  assert_true(report.verdict == Pass)
  assert_true(
    report.to_json() is { "candidate_dropped": Number(2, ..), "added": [], .. },
  )
}

///|
test "dropequal treats a missing label as empty and supports the metric name" {
  let config = plan(
    (
      #|[{"action":"dropequal","source_labels":["status"],"target_label":"missing"}]
    ),
    "[]",
    3,
  )
  assert_true(
    @moonmetricgate.evaluate(config, input()).to_json()
    is { "candidate_dropped": Number(1, ..), .. },
  )
  let names = plan(
    (
      #|[{"action":"dropequal","source_labels":["__name__"],"target_label":"__name__"}]
    ),
    "[]",
    0,
  )
  assert_true(
    @moonmetricgate.evaluate(names, input()).to_json()
    is { "candidate_series": Number(0, ..), .. },
  )
}

///|
test "equality rejects an unsupported custom separator with a field diagnostic" {
  let invalid = Ok(
    plan(
      (
        #|[{"action":"keepequal","target_label":"status","separator":":"}]
      ),
      "[]",
      3,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    invalid is Err(@moonmetricgate.InvalidInput("$.candidate[0].separator", _)),
  )
}
