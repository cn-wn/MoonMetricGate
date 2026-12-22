///|
test "projections include missing labels and agree with independent labeldrop replays" {
  let text =
    #|# TYPE probe gauge
    #|probe{a="1",b="x",c="Z"} 1
    #|probe{a="1",c="Z"} 1
    #|probe{a="1",b="y",c="Z"} 1
    #|probe{b="x",a="2",c="Y"} 1
    #|probe{a="2",b="x",c="Z"} 1
    #|probe{a="2",c="Z",b=""} 1
    #|# EOF
    #|
  let result = @moonmetricgate.evaluate(
    plan("[]", "[]", 6).with_cardinality(),
    text,
  )
  guard result.to_json()
    is { "cardinality": [{ "labels": Array(rows), .. }], .. } else {
    fail("missing dimensions")
  }
  assert_eq(rows.length(), 3)
  for row in rows {
    guard row
      is {
        "label": String(key),
        "candidate": {
          "without_label": Number(n, ..),
          "would_merge": Number(loss, ..),
          ..
        },
        ..
      } else {
      fail("missing projection")
    }
    let drop = plan(
      "[{\"action\":\"labeldrop\",\"regex\":\"" + key + "\"}]",
      "[]",
      6,
    )
    let actual = @moonmetricgate.evaluate(drop, text)
    assert_true(
      actual.to_json() is { "candidate_series": Number(count, ..), .. } &&
      count == n,
    )
    assert_eq(n + loss, 6.0)
    if key == "b" {
      assert_eq(n, 3.0)
    }
  }
}

///|
test "correlated labels do not predict savings and a constant value can distinguish absence" {
  let raw = "# TYPE p gauge\np{a=\"1\",b=\"x\"} 1\np{a=\"2\",b=\"y\"} 1\np{a=\"2\",b=\"y\",c=\"yes\"} 1\n# EOF\n"
  let config = plan("[]", "[]", 3)
  let report = @moonmetricgate.evaluate(config.with_cardinality(), raw)
  assert_true(
    report.to_json()
    is {
      "cardinality": [
        {
          "labels": [
            {
              "candidate": {
                "distinct_values": Number(2, ..),
                "would_merge": Number(0, ..),
                ..
              },
              ..
            },
            { "candidate": { "would_merge": Number(0, ..), .. }, .. },
            {
              "candidate": {
                "distinct_values": Number(1, ..),
                "would_merge": Number(1, ..),
                ..
              },
              ..
            },
          ],
          ..
        },
      ],
      ..
    },
  )
  guard @moonmetricgate.evaluate(config, raw).to_json() is Object(fields) else {
    fail("missing object")
  }
  assert_false(fields.contains("cardinality"))
}

///|
test "YAML policy measures the fleet union after collisions" {
  let policy =
    #|{"version":1,"max_series":2,"required_metrics":[],"analyze_cardinality":true}
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    policy,
    inline_baseline(),
    selected_replica("a|b"),
    job="orders",
  )
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  let report = @moonmetricgate.evaluate_targets(config, [a, b])
  assert_true(
    report.to_json()
    is {
      "cardinality": [
        {
          "baseline_series": Number(2, ..),
          "candidate_series": Number(1, ..),
          "labels": [
            { "label": String("instance"), "merge_delta": Number(-1, ..), .. },
          ],
          ..
        },
      ],
      ..
    },
  )
  assert_eq(
    report.to_json().stringify(),
    @moonmetricgate.evaluate_targets(config, [b, a]).to_json().stringify(),
  )
}
