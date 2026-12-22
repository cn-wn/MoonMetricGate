///|
fn swap_plan(limit : String) -> @moonmetricgate.Plan raise {
  let text =
    #|{"version":1,"baseline":[],"candidate":[
    #|{"action":"replace","source_labels":["status"],"regex":"200","target_label":"status","replacement":"tmp"},
    #|{"action":"replace","source_labels":["status"],"regex":"503","target_label":"status","replacement":"200"},
    #|{"action":"replace","source_labels":["status"],"regex":"tmp","target_label":"status","replacement":"503"}
    #|],"required_metrics":[],"max_series":3,"max_reassigned_series":
  @moonmetricgate.Plan::parse(text + limit + "}")
}

///|
test "swaps transfer two unique outputs despite equal output sets" {
  let report = @moonmetricgate.evaluate(swap_plan("1"), input())
  assert_true(report.verdict == Block)
  assert_true(
    report.to_json()
    is {
      "added": [],
      "removed": [],
      "mapping_changes": [_, _],
      "reassignments": [_, _],
      "over_reassignment_budget": True,
      ..
    },
  )
  assert_true(@moonmetricgate.evaluate(swap_plan("2"), input()).verdict == Pass)
  let invalid = Ok(swap_plan("1.999999999999999999")) catch { e => Err(e) }
  assert_true(
    invalid is Err(@moonmetricgate.InvalidInput("$.max_reassigned_series", _)),
  )
  let noop = @moonmetricgate.evaluate(plan("[]", "[]", 3), input())
  assert_true(
    noop.to_json() is { "mapping_changes": [], "reassignments": [], .. },
  )
}

///|
fn selected_replica(id : String) -> String {
  "scrape_configs:\n- job_name: orders\n  metric_relabel_configs:\n  - {action: keep, source_labels: [instance], regex: " +
  id +
  "}\n  - {action: labeldrop, regex: instance}\n"
}

///|
test "ownership moves across targets when filters change the surviving replica" {
  let config = @moonmetricgate.Plan::from_prometheus_yaml(
    "{\"version\":1,\"required_metrics\":[\"unseen\"],\"max_series\":2}",
    selected_replica("a"),
    selected_replica("b"),
    job="orders",
  )
  let a = ("old", target_capture("a"))
  let b = ("new", target_capture("b"))
  let result = @moonmetricgate.evaluate_targets(config, [b, a])
  assert_true(result.verdict == Block)
  assert_true(
    result.to_json()
    is {
      "reassignments": [
        {
          "output": String("test_requests"),
          "baseline_source": { "target": String("old"), .. },
          "candidate_source": { "target": String("new"), .. },
          ..
        },
      ],
      "mapping_changes": [
        { "baseline": Null, "candidate": String("test_requests"), .. },
        { "baseline": String("test_requests"), "candidate": Null, .. },
      ],
      ..
    },
  )
  assert_eq(
    result.to_json().stringify(),
    @moonmetricgate.evaluate_targets(config, [a, b]).to_json().stringify(),
  )
}
