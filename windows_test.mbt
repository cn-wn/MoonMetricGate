///|
fn frame(id : String, value : String) -> (String, Array[(String, String)]) {
  (id, [("edge", target_capture(value))])
}

///|
fn timeline(limit : String) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"baseline\":[],\"candidate\":[],\"required_metrics\":[],\"max_series\":1,\"max_window_series\":" +
    limit +
    "}",
  )
}

///|
test "cumulative limit counts a returning identity once, even with a flat peak" {
  let windows = [frame("late", "a"), frame("early", "b"), frame("last", "a")]
  let history = @moonmetricgate.evaluate_windows(timeline("1"), windows)
  assert_true(history.verdict == Block)
  assert_true(history.windows().all(w => w.1.verdict == Pass))
  let json = history.to_json(lineage=true)
  assert_true(
    json
    is {
      "candidate": {
        "unique_series": Number(2, ..),
        "peak_series": Number(1, ..),
        "longest_growth_steps": Number(0, ..),
        ..
      },
      "first_over_budget": String("early"),
      "windows": [
        {
          "id": String("late"),
          "candidate": { "first_seen": [String(first)], "departed": [], .. },
          "report": { "lineage": [_], .. },
          ..
        },
        {
          "candidate": { "first_seen": [_], "departed": [String(gone)], .. },
          ..
        },
        {
          "candidate": { "first_seen": [], "returned": [String(back)], .. },
          ..
        },
      ],
      ..
    } &&
    first == gone &&
    gone == back,
  )
  assert_eq(@json.parse(json.stringify(), reject_duplicate_keys=true), json)
  let exact = @moonmetricgate.evaluate_windows(timeline("2"), windows)
  assert_true(
    exact.verdict == Pass &&
    exact.to_json() is { "first_over_budget": Null, .. },
  )
}

///|
test "window policies cannot be bypassed through other evaluators" {
  let config = timeline("1")
  let single = Ok(@moonmetricgate.evaluate(config, target_capture("a"))) catch {
    e => Err(e)
  }
  let batch = Ok(@moonmetricgate.evaluate_targets(config, frame("w", "a").1)) catch {
    e => Err(e)
  }
  assert_true(
    single is Err(@moonmetricgate.InvalidInput("$.max_window_series", _)),
  )
  assert_true(
    batch is Err(@moonmetricgate.InvalidInput("$.max_window_series", _)),
  )
  for bad in ["-1", "1.00000000000000001", "100001", "null"] {
    let parsed = Ok(timeline(bad)) catch { e => Err(e) }
    assert_true(
      parsed is Err(@moonmetricgate.InvalidInput("$.max_window_series", _)),
    )
  }
}

///|
test "target order is irrelevant but missing targets and duplicate windows are rejected" {
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  let config = fleet_plan("[]", 2)
  let x = @moonmetricgate.evaluate_windows(config, [
    ("w1", [a, b]),
    ("w2", [b, a]),
  ])
  let y = @moonmetricgate.evaluate_windows(config, [
    ("w1", [b, a]),
    ("w2", [a, b]),
  ])
  assert_eq(x.to_json().stringify(), y.to_json().stringify())
  for
    invalid in [
      [("w1", [a, b]), ("w2", [b])],
      [("w1", [a]), ("w1", [b])],
      [("w1", [a])],
      [("w1", [a, a]), ("w2", [a, a])],
    ] {
    let bad = Ok(@moonmetricgate.evaluate_windows(config, invalid)) catch {
      e => Err(e)
    }
    assert_true(bad is Err(_))
  }
}

///|
test "malformed late input identifies the window and target, and retry starts clean" {
  let config = timeline("2")
  let a = frame("one", "a")
  let bad = Ok(
    @moonmetricgate.evaluate_windows(config, [a, ("two", [("edge", "bad")])]),
  ) catch {
    e => Err(e)
  }
  assert_true(
    bad is Err(@moonmetricgate.InvalidInput(location, _)) &&
    location.has_prefix("windows[\"two\"].targets[\"edge\"]"),
  )
  let retry = @moonmetricgate.evaluate_windows(config, [a, frame("two", "b")])
  assert_true(retry.verdict == Pass)
  assert_eq(
    retry.to_json().stringify(),
    @moonmetricgate.evaluate_windows(timeline("2"), [a, frame("two", "b")])
    .to_json()
    .stringify(),
  )
}

///|
test "the peak and longest consecutive growth are calculated per pipeline" {
  let one = "# TYPE p gauge\np{x=\"1\"} 1\n"
  let two = one + "p{x=\"2\"} 1\n"
  let three = two + "p{x=\"3\"} 1\n"
  let windows = [one, two, three, three, two, three].mapi((i, text) => {
    (i.to_string(), [("east", text + "# EOF\n")])
  })
  let config = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[{"action":"keep","source_labels":["x"],"regex":"1"}],"candidate":[],"required_metrics":[],"max_series":3}
    ),
  )
  let report = @moonmetricgate.evaluate_windows(config, windows)
  assert_true(
    report.verdict == Pass &&
    report.to_json()
    is {
      "baseline": {
        "longest_growth_steps": Number(0, ..),
        "peak_series": Number(1, ..),
        ..
      },
      "candidate": {
        "longest_growth_steps": Number(2, ..),
        "peak_series": Number(3, ..),
        ..
      },
      ..
    },
  )
}

///|
test "one confirmed selector loss overrides any unobserved window" {
  let policy =
    #|{"version":1,"max_series":3,"required_metrics":[],"max_window_series":10,"required_series":[{"metric":"test_requests","labels":{"instance":"a"}}]}
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    policy,
    inline_baseline(),
    selected_replica("b"),
    job="orders",
  )
  let history = @moonmetricgate.evaluate_windows(config, [
    frame("first", "b"),
    frame("next", "a"),
  ])
  assert_true(history.verdict == Block)
  assert_true(history.windows()[0].1.verdict == Inconclusive)
  assert_true(history.windows()[1].1.verdict == Block)
  assert_true(
    @moonmetricgate.evaluate_windows(config, [frame("a", "b"), frame("b", "b")]).verdict ==
    Inconclusive,
  )
}

///|
test "64 windows are allowed, 65 are not" {
  let data = Array::make(64, "edge").mapi((i, label) => {
    frame(i.to_string(), label)
  })
  assert_true(
    @moonmetricgate.evaluate_windows(timeline("1"), data).verdict == Pass,
  )
  data.push(frame("last", "a"))
  let bad = Ok(@moonmetricgate.evaluate_windows(timeline("1"), data)) catch {
    e => Err(e)
  }
  assert_true(bad is Err(@moonmetricgate.InvalidInput("windows", _)))
}
