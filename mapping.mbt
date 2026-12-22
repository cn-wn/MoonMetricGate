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
fn finish_report(
  plan : Plan,
  analysis : Analysis,
  data : Map[String, Json],
  routes : Array[SeriesRoute],
  blocked : Bool,
  insufficient : Bool,
) -> Report {
  if plan.cardinality {
    data["cardinality"] = analysis.cardinality()
  }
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
  let count = outputs.length() - removed.length()
  let over_budget = count > plan.max_series
  let over_added = check_added_budget(plan.max_added_series, added.length())
  data["baseline_series"] = Json(outputs.length() - added.length())
  data["candidate_series"] = Json(count)
  data["added"] = Json(added)
  data["removed"] = Json(removed)
  data["baseline_collisions"] = Json(old_collisions)
  data["candidate_collisions"] = Json(new_collisions)
  data["collision_changes"] = Json(collisions)
  data["max_series"] = Json(plan.max_series)
  data["over_budget"] = Json(over_budget)
  add_budget_fields(data, plan.max_added_series, added.length(), over_added)
  let changes = routes.filter(r => r.baseline != r.candidate)
  let over = transfers.length() > plan.max_reassigned_series
  data["mapping_changes"] = Json(changes)
  data["reassignments"] = Json(transfers)
  data["reassigned_series"] = Json(transfers.length())
  data["max_reassigned_series"] = Json(plan.max_reassigned_series)
  data["over_reassignment_budget"] = Json(over)
  let (metric_block, metric_unseen) = analysis.metric_budgets(
    plan.metric_limits,
    data,
  )
  let (lost, unseen) = analysis.check_selectors(data)
  let (verdict, status) = if blocked ||
    lost ||
    metric_block ||
    over ||
    over_budget ||
    over_added ||
    !new_collisions.is_empty() {
    (Block, "block")
  } else if insufficient || metric_unseen || unseen {
    (Inconclusive, "inconclusive")
  } else {
    (Pass, "pass")
  }
  data["verdict"] = Json(status)
  { verdict, data, routes, }
}
