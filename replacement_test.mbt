///|
test "numeric replacement captures follow rule order and preserve nonmatches" {
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["status"],"regex":"(5)([0-9]+)","target_label":"status","replacement":"$2-${1}-$$-$0"},{"action":"keep","source_labels":["status"],"regex":"200|03-5-\\$-503"}]
    ),
    "[\"test_http\"]",
    2,
  )
  let report = @moonmetricgate.evaluate(config, input())
  assert_true(report.verdict == Pass)
  guard report.to_json()
    is { "added": [String(series)], "candidate_series": Number(2, ..), .. } else {
    fail("expected one rewired label and one unchanged matching status")
  }
  assert_true(series.contains("status=\"03-5-$-503\""))
}

///|
test "empty and unmatched replacements erase the target label and retain collision evidence" {
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["status"],"regex":"[0-9]+(x)?","target_label":"status","replacement":"$1$99"}]
    ),
    "[]",
    3,
  )
  let report = @moonmetricgate.evaluate(config, input())
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json()
    is {
      "candidate_collisions": [
        {
          "output": String("test_http{route=\"orders\"}"),
          "inputs": [_, _],
          ..
        },
      ],
      ..
    },
  )
}

///|
test "replacement group precedence and defaults match Prometheus expansion" {
  let defaulted = plan(
    (
      #|[{"action":"replace","source_labels":["route"],"target_label":"copy"}]
    ),
    "[]",
    3,
  )
  let simple = "# TYPE test_http gauge\ntest_http{route=\"ab\"} 1\n# EOF\n"
  assert_true(
    @moonmetricgate.evaluate(defaulted, simple).to_json()
    is { "added": [String(series)], .. } &&
    series.contains("copy=\"ab\""),
  )
  let grouped = plan(
    (
      #|[{"action":"replace","source_labels":["route"],"regex":"(a|ab)(b?)","target_label":"copy","replacement":"$1-$2"}]
    ),
    "[]",
    3,
  )
  assert_true(
    @moonmetricgate.evaluate(grouped, simple).to_json()
    is { "added": [String(series)], .. } &&
    series.contains("copy=\"a-b\""),
  )
}

///|
test "invalid expansion fails locally and oversized output identifies the rule and target" {
  let malformed = Ok(
    plan(
      (
        #|[{"action":"replace","target_label":"group","replacement":"$1suffix"}]
      ),
      "[]",
      3,
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    malformed
    is Err(@moonmetricgate.InvalidInput("$.candidate[0].replacement", _)),
  )
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["route"],"target_label":"copy","replacement":"$1$1"}]
    ),
    "[]",
    3,
  )
  let filler = "a".repeat(3000)
  let capture = "# TYPE test_http gauge\ntest_http{route=\"" +
    filler +
    "\"} 1\n# EOF\n"
  let oversized = Ok(
    @moonmetricgate.evaluate_targets(config, [("edge-a", capture)]),
  ) catch {
    e => Err(e)
  }
  assert_true(
    oversized
    is Err(
      @moonmetricgate.InvalidInput(
        "targets[\"edge-a\"].$.candidate[0].replacement",
        _,
      ),
    ),
  )
  assert_true(@moonmetricgate.evaluate(config, input()).verdict == Pass)
}

///|
test "Go and angle-bracket capture names coexist with numeric groups" {
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["route"],"regex":"😀(?P<area>a{2})(?<section>b)?","target_label":"copy","replacement":"${area}_$section/$1-$2-$missing"}]
    ),
    "[]",
    3,
  )
  let scrape = "# TYPE test_http gauge\ntest_http{route=\"😀aa\"} 1\n# EOF\n"
  guard @moonmetricgate.evaluate(config, scrape).to_json()
    is { "added": [String(series)], .. } else {
    fail("expected a rewritten series")
  }
  assert_true(series.contains("copy=\"aa_/aa--\""))
}

///|
test "duplicate or unsupported capture names are rejected before replay" {
  for
    pattern in [
      "(?P<same>a)(?<same>b)", "(?<1>a)", "(?P<na-me>a)", "(?<unterminated",
    ] {
    let rule : Json = { "action": Json("drop"), "regex": Json(pattern) }
    let result = Ok(plan(Json([rule]).stringify(), "[]", 3)) catch {
      e => Err(e)
    }
    assert_true(
      result is Err(@moonmetricgate.InvalidInput("$.candidate[0].regex", _)),
    )
  }
}
