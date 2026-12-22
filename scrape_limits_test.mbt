///|
fn limited_plan(
  settings : String,
  rules~ : String = "[]",
) -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    "{\"version\":1,\"required_metrics\":[],\"baseline\":[],\"max_series\":10,\"candidate\":" +
    rules +
    ",\"candidate_scrape_limits\":" +
    settings +
    "}",
  )
}

///|
test "job limits inherit zero and missing global defaults, positive overrides and baseline recovery" {
  let global = "global: {sample_limit: 2}\nscrape_configs:\n  - job_name: orders\n"
  let limited = global + "    sample_limit: 0\n"
  let exact = global + "    sample_limit: 3\n"
  for candidate in [global, limited] {
    let config = @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      exact,
      candidate,
      job="orders",
    )
    let report = @moonmetricgate.evaluate(config, input())
    assert_true(report.verdict == Block)
    assert_true(
      report.to_json()
      is {
        "over_budget": False,
        "scrape_checks": [
          { "failed": False, .. },
          {
            "failed": True,
            "checks": [
              {
                "field": String("sample_limit"),
                "limit": Number(2, ..),
                "actual": Number(3, ..),
                ..
              },
            ],
            ..
          },
        ],
        ..
      },
    )
    let repaired = @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      candidate,
      exact,
      job="orders",
    )
    assert_true(@moonmetricgate.evaluate(repaired, input()).verdict == Pass)
  }
}

///|
test "count samples after filtering but before deduplication" {
  let settings = "{\"sample_limit\":2}"
  let drop = limited_plan(
    settings,
    rules="[{\"action\":\"drop\",\"source_labels\":[\"status\"],\"regex\":\"503\"}]",
  )
  assert_true(@moonmetricgate.evaluate(drop, input()).verdict == Pass)
  let collide = limited_plan(
    settings,
    rules="[{\"action\":\"labeldrop\",\"regex\":\"status\"}]",
  )
  assert_true(
    @moonmetricgate.evaluate(collide, input()).to_json()
    is {
      "candidate_series": Number(2, ..),
      "scrape_checks": [{ "samples": Number(3, ..), "failed": True, .. }],
      ..
    },
  )
}

///|
test "count metric name and final nonempty labels, measuring UTF-8 bytes" {
  let capture = "# TYPE probe gauge\nprobe{long_name=\"台😀\",x=\"\"} 1\n# EOF\n"
  let exact = limited_plan(
    "{\"label_limit\":2,\"label_name_length_limit\":9,\"label_value_length_limit\":7}",
  )
  assert_true(@moonmetricgate.evaluate(exact, capture).verdict == Pass)
  let lower = limited_plan(
    "{\"label_limit\":1,\"label_name_length_limit\":8,\"label_value_length_limit\":6}",
  )
  let report = @moonmetricgate.evaluate(lower, capture)
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json()
    is {
      "scrape_checks": [
        {
          "checks": [
            { "actual": Number(2, ..), "exceeded": True, .. },
            { "actual": Number(9, ..), "label": String("long_name"), .. },
            { "actual": Number(7, ..), "label": String("long_name"), .. },
          ],
          ..
        },
      ],
      ..
    },
  )
  let rename = limited_plan(
    "{\"label_value_length_limit\":7}",
    rules="[{\"action\":\"replace\",\"target_label\":\"__name__\",\"replacement\":\"long_probe\"}]",
  )
  assert_true(
    @moonmetricgate.evaluate(rename, capture).to_json()
    is {
      "scrape_checks": [
        {
          "checks": [
            { "actual": Number(10, ..), "label": String("__name__"), .. },
          ],
          ..
        },
      ],
      ..
    },
  )
}

///|
test "each target gets a separate scrape and merged labels participate" {
  let config = @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[],"candidate":[],"required_metrics":[],"max_series":5,
      #|"target_labels":{"a":{},"b":{"job":"new"}},"candidate_scrape_limits":{"sample_limit":1,"label_limit":2}}
    ),
  )
  let a = ("a", target_capture("a"))
  let b = ("b", target_capture("b"))
  let report = @moonmetricgate.evaluate_targets(config, [b, a])
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json()
    is {
      "scrape_checks": [
        { "target": String("a"), "failed": False, .. },
        {
          "target": String("b"),
          "checks": [
            { "exceeded": False, .. },
            { "actual": Number(3, ..), "exceeded": True, .. },
          ],
          ..
        },
      ],
      ..
    },
  )
  assert_eq(
    report.to_json().stringify(),
    @moonmetricgate.evaluate_targets(config, [a, b]).to_json().stringify(),
  )
}

///|
test "scrape settings reject ambiguous values and ignore disabled limits" {
  for n in ["-1", "2.5", "2147483648", "1e-400", "\"3\"", "null"] {
    let bad = Ok(limited_plan("{\"sample_limit\":" + n + "}")) catch {
      e => Err(e)
    }
    assert_true(
      bad
      is Err(
        @moonmetricgate.InvalidInput(
          "$.candidate_scrape_limits.sample_limit",
          _,
        ),
      ),
    )
  }
  let policy = limited_plan("{\"sample_limit\":0}")
  assert_true(@moonmetricgate.evaluate(policy, input()).verdict == Pass)
  let invalid = Ok(
    @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      inline_baseline(),
      "global: {label_limit: 010}\n" + inline_baseline(),
      job="orders",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    invalid
    is Err(@moonmetricgate.InvalidInput("candidate.global.label_limit", _)),
  )
}

///|
test "witness is stable under input reordering and empty replay has no violations" {
  let config = limited_plan("{\"label_limit\":1}")
  let reversed = input(
    first="test_http{status=\"503\",route=\"orders\"} 1",
    second="test_http{route=\"orders\",status=\"200\"} 8",
  )
  assert_eq(
    @moonmetricgate.evaluate(config, input()).to_json().stringify(),
    @moonmetricgate.evaluate(config, reversed).to_json().stringify(),
  )
  let empty = limited_plan(
    "{\"label_limit\":1}",
    rules="[{\"action\":\"drop\"}]",
  )
  assert_true(
    @moonmetricgate.evaluate(empty, input()).to_json()
    is {
      "scrape_checks": [{ "samples": Number(0, ..), "failed": False, .. }],
      ..
    },
  )
}
