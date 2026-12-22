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
  data : Map[String, Json],
  routes : Array[SeriesRoute],
  blocked : Bool,
  insufficient : Bool,
) -> Report {
  let owners = index_routes(routes)
  let outputs = owners.keys().collect()
  outputs.sort()
  let transfers : Array[Json] = []
  for output in outputs {
    let group = owners[output]
    if group.before is [old] && group.after is [current] && old != current {
      transfers.push({
        "output": Json(output),
        "baseline_source": routes[old].origin(),
        "candidate_source": routes[current].origin(),
      })
    }
  }
  let changes = routes.filter(r => r.baseline != r.candidate)
  let over = transfers.length() > plan.max_reassigned_series
  data["mapping_changes"] = Json(changes)
  data["reassignments"] = Json(transfers)
  data["reassigned_series"] = Json(transfers.length())
  data["max_reassigned_series"] = Json(plan.max_reassigned_series)
  data["over_reassignment_budget"] = Json(over)
  let (verdict, status) = if blocked || over {
    (Block, "block")
  } else if insufficient {
    (Inconclusive, "inconclusive")
  } else {
    (Pass, "pass")
  }
  data["verdict"] = Json(status)
  { verdict, data, routes, }
}
