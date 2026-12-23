///|
// A row index identifies the same (target, input) on both sides.
priv struct Ownership {
  before : Array[Int32]
  after : Array[Int32]
}

///|
fn index_routes(routes : Array[SeriesRoute]) -> Map[String, Ownership] {
  let owners : Map[String, Ownership] = Map([])
  fn bucket(key : String) -> Ownership {
    if owners.get(key) is Some(value) {
      return value
    }
    let value : Ownership = { before: [], after: [], }
    owners[key] = value
    value
  }
  for index, route in routes {
    if route.baseline is Some(output) {
      bucket(output).before.push(index)
    }
    if route.candidate is Some(output) {
      bucket(output).after.push(index)
    }
  }
  owners
}

///|
fn SeriesRoute::origin(self : SeriesRoute) -> Json {
  { "target": optional_text(self.target), "input": Json(self.input) }
}

///|
fn detailed_counts(
  plan : Plan,
  data : Map[String, Json],
  routes : Array[SeriesRoute],
) -> Counts {
  let owners = index_routes(routes)
  let outputs = owners.keys().collect()
  outputs.sort()
  let transfers : Array[Json] = []
  let old_collisions = []
  let new_collisions = []
  let collisions = []
  let added = []
  let removed = []
  for output in outputs {
    let group = owners[output]
    if group.before.is_empty() {
      added.push(output)
    }
    if group.after.is_empty() {
      removed.push(output)
    }
    if group.before.length() > 1 {
      old_collisions.push(witnesses(output, group.before, routes))
    }
    if group.after.length() > 1 {
      new_collisions.push(witnesses(output, group.after, routes))
    }
    if group.before.length() > 1 || group.after.length() > 1 {
      collisions.push(group.classify(output, routes))
    }
    if group.before is [old] && group.after is [current] && old != current {
      transfers.push({
        "output": Json(output),
        "baseline_source": routes[old].origin(),
        "candidate_source": routes[current].origin(),
      })
    }
  }
  let counts : Counts = {
    baseline: outputs.length() - added.length(),
    candidate: outputs.length() - removed.length(),
    added: added.length(),
    transferred: transfers.length(),
    collisions: new_collisions.length(),
  }
  data["baseline_series"] = Json(counts.baseline)
  data["candidate_series"] = Json(counts.candidate)
  data["added"] = Json(added)
  data["removed"] = Json(removed)
  data["baseline_collisions"] = Json(old_collisions)
  data["candidate_collisions"] = Json(new_collisions)
  data["collision_changes"] = Json(collisions)
  counts.write_budgets(plan, data)
  let changes = routes.filter(r => r.baseline != r.candidate)
  data["mapping_changes"] = Json(changes)
  data["reassignments"] = Json(transfers)
  counts
}

///|
fn Counts::write_budgets(
  self : Counts,
  plan : Plan,
  data : Map[String, Json],
) -> Unit {
  data["max_series"] = Json(plan.max_series)
  data["over_budget"] = Json(self.candidate > plan.max_series)
  add_budget_fields(
    data,
    plan.max_added_series,
    self.added,
    check_added_budget(plan.max_added_series, self.added),
  )
}

///|
fn finish_report(
  plan : Plan,
  analysis : Analysis,
  data : Map[String, Json],
  routes : Array[SeriesRoute],
  issues : Array[Finding],
) -> Report {
  if plan.cardinality {
    data["cardinality"] = analysis.cardinality()
  }
  let counts = if plan.summary_only {
    let values = summary_counts(data, routes)
    data["baseline_series"] = Json(values.baseline)
    data["candidate_series"] = Json(values.candidate)
    values.write_budgets(plan, data)
    values
  } else {
    detailed_counts(plan, data, routes)
  }
  let over_budget = counts.candidate > plan.max_series
  let over_added = check_added_budget(plan.max_added_series, counts.added)
  let over = counts.transferred > plan.max_reassigned_series
  data["reassigned_series"] = Json(counts.transferred)
  data["max_reassigned_series"] = Json(plan.max_reassigned_series)
  data["over_reassignment_budget"] = Json(over)
  let (metric_block, metric_unseen) = analysis.metric_budgets(
    plan.metric_limits,
    data,
  )
  let (lost, unseen) = analysis.check_selectors(data)
  if lost {
    issues.push(MissingSelector)
  }
  if unseen {
    issues.push(UnobservedSelector)
  }
  if metric_block {
    issues.push(MetricBudget)
  }
  if metric_unseen {
    issues.push(UnobservedMetricBudget)
  }
  if over {
    issues.push(ReassignmentBudget)
  }
  if over_budget {
    issues.push(SeriesBudget)
  }
  if over_added {
    issues.push(AdditionBudget)
  }
  if counts.collisions > 0 {
    issues.push(Collision)
  }
  let verdict = if issues.any(f => f.blocks()) {
    Block
  } else if issues.is_empty() {
    Pass
  } else {
    Inconclusive
  }
  data["verdict"] = Json(verdict.status())
  { verdict, data, routes, counts, issues, }
}
