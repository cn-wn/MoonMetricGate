///|
fn yaml_policy() -> String {
  "{\"version\":1,\"required_metrics\":[\"test_http\"],\"max_series\":3}"
}

///|
fn inline_baseline() -> String {
  "scrape_configs: [{job_name: orders}]\n"
}

///|
test "YAML selects the job, preserves scalar spelling and replays ordered rules" {
  let yaml =
    #|global:
    #|  scrape_interval: 15s
    #|scrape_configs:
    #|  - job_name: other
    #|    metric_relabel_configs:
    #|      - action: hashmod
    #|  - job_name: orders
    #|    metric_relabel_configs:
    #|      - source_labels: &labels [status]
    #|        regex: 0503
    #|        target_label: status
    #|        replacement: !!str 0200
    #|      - source_labels: *labels
    #|        regex: 0200
    #|        action: keep
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    yaml_policy(),
    inline_baseline(),
    yaml,
    job="orders",
  )
  let capture = input(
    first="test_http{status=\"0503\"} 8",
    second="test_http{status=\"200\"} 1",
  )
  let report = @moonmetricgate.evaluate(config, capture)
  assert_true(report.verdict == Pass)
  assert_true(
    report.to_json()
    is {
      "added": [String("test_http{status=\"0200\"}")],
      "candidate_dropped": Number(2, ..),
      ..
    },
  )
}

///|
test "missing and duplicate scrape jobs cannot silently select a policy" {
  let missing = Ok(
    @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      inline_baseline(),
      "scrape_configs: [{job_name: other}]",
      job="orders",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    missing is Err(@moonmetricgate.InvalidInput("candidate.scrape_configs", _)),
  )
  let duplicate = Ok(
    @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      inline_baseline(),
      "scrape_configs: [{job_name: orders}, {job_name: orders}]",
      job="orders",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    duplicate
    is Err(
      @moonmetricgate.InvalidInput("candidate.scrape_configs[1].job_name", _),
    ),
  )
}

///|
test "unsupported metric actions are reported at the selected YAML rule" {
  let yaml = "scrape_configs: [{job_name: orders, metric_relabel_configs: [{action: labelmap}]}]"
  let result = Ok(
    @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      inline_baseline(),
      yaml,
      job="orders",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    result
    is Err(
      @moonmetricgate.InvalidInput(
        "candidate.scrape_configs[0].metric_relabel_configs[0].action",
        _,
      ),
    ),
  )
}

///|
test "duplicate YAML keys and extra documents are rejected" {
  let yaml = "scrape_configs: [{job_name: orders, job_name: other}]"
  let duplicate = Ok(
    @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      inline_baseline(),
      yaml,
      job="orders",
    ),
  ) catch {
    e => Err(e)
  }
  guard duplicate is Err(@moonmetricgate.InvalidInput(location, message)) else {
    fail("expected duplicate key failure")
  }
  assert_true(location.has_prefix("candidate:"))
  assert_true(message.contains("duplicate mapping key"))
  let multiple = Ok(
    @moonmetricgate.Plan::from_prometheus_yaml(
      yaml_policy(),
      inline_baseline(),
      inline_baseline() + "---\n" + inline_baseline(),
      job="orders",
    ),
  ) catch {
    e => Err(e)
  }
  assert_true(
    multiple is Err(@moonmetricgate.InvalidInput("candidate.scrape_configs", _)),
  )
}
