///|
test "later rules and required metrics see the rewritten sample name" {
  let config = plan(
    (
      #|[{"action":"replace","source_labels":["__name__"],"regex":"test_queue","replacement":"queue_pending","target_label":"__name__"},{"action":"keepequal","source_labels":["__name__"],"target_label":"__name__"},{"action":"keep","source_labels":["__name__"],"regex":"queue_pending"}]
    ),
    "[\"queue_pending\"]",
    1,
  )
  let result = @moonmetricgate.evaluate(config, input())
  assert_true(result.verdict == Pass)
  assert_true(
    result.to_json()
    is { "added": [String("queue_pending")], "unobserved_required": [], .. },
  )
}

///|
test "two input metric names rewritten to one identity produce a collision" {
  let config = plan(
    (
      #|[{"action":"replace","target_label":"__name__","replacement":"test_joined"}]
    ),
    "[]",
    2,
  )
  let capture = "# TYPE test_a gauge\ntest_a 1\n# TYPE test_b gauge\ntest_b 2\n# EOF\n"
  let result = @moonmetricgate.evaluate(config, capture)
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "candidate_collisions": [
        {
          "output": String("test_joined"),
          "inputs": [String("test_a"), String("test_b")],
          ..
        },
      ],
      ..
    },
  )
}

///|
test "fleet reports a missing required metric demonstrated only by the baseline rename" {
  let config = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[{"action":"replace","source_labels":["__name__"],"regex":"test_queue","target_label":"__name__","replacement":"queue_pending"}],"candidate":[],"required_metrics":["queue_pending"],"max_series":3}
    ),
  )
  let result = @moonmetricgate.evaluate_targets(config, [("edge-a", input())])
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "missing_required": [String("queue_pending")],
      "unobserved_required": [],
      ..
    },
  )
}

///|
test "invalid rewritten names point to the replacement and the capture target" {
  for value in ["", "0bad", "bad.name"] {
    let rule : Json = {
      "action": Json("replace"),
      "target_label": Json("__name__"),
      "replacement": Json(value),
    }
    let config = plan(Json([rule]).stringify(), "[]", 3)
    let result = Ok(
      @moonmetricgate.evaluate_targets(config, [("edge-a", input())]),
    ) catch {
      e => Err(e)
    }
    assert_true(
      result
      is Err(
        @moonmetricgate.InvalidInput(
          "targets[\"edge-a\"].$.candidate[0].replacement",
          _,
        ),
      ),
    )
  }
}
