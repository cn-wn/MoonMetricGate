///|
// Preserve the original report's two witness formats and stable source order.
fn witnesses(
  output : String,
  indices : Array[Int32],
  routes : Array[SeriesRoute],
) -> Json {
  let inputs : Array[Json] = []
  for i in indices {
    let route = routes[i]
    match route.target {
      None => inputs.push(Json(route.input))
      Some(id) =>
        inputs.push({ "target": Json(id), "series": Json(route.input) })
    }
  }
  { "output": Json(output), "inputs": Json(inputs) }
}

///|
// A route in this group leaves iff it has a different candidate destination.
// Testing the paired row keeps the work linear even for a many-to-one rewrite.
fn Ownership::classify(
  self : Ownership,
  output : String,
  routes : Array[SeriesRoute],
) -> Json {
  let joined = []
  let left = []
  for i in self.before {
    if routes[i].candidate != Some(output) {
      left.push(routes[i].origin())
    }
  }
  for i in self.after {
    if routes[i].baseline != Some(output) {
      joined.push(routes[i].origin())
    }
  }
  let status = if self.before.length() < 2 {
    "new"
  } else if self.after.length() < 2 {
    "resolved"
  } else if joined.is_empty() && left.is_empty() {
    "unchanged"
  } else if left.is_empty() {
    "expanded"
  } else if joined.is_empty() {
    "reduced"
  } else {
    "changed"
  }
  {
    "output": Json(output),
    "status": Json(status),
    "baseline_count": Json(self.before.length()),
    "candidate_count": Json(self.after.length()),
    "joined": Json(joined),
    "left": Json(left),
  }
}
