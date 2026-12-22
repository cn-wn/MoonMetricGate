///|
/// A source and its final identity on each side. None means the rules dropped it.
#derive(Eq, Debug)
pub struct SeriesRoute {
  target : String?
  input : String
  baseline : String?
  candidate : String?
}

///|
pub impl ToJson for SeriesRoute with fn to_json(self) {
  {
    "target": Json(self.target),
    "input": Json(self.input),
    "baseline": Json(self.baseline),
    "candidate": Json(self.candidate),
  }
}

///|
// Both replays walk the exact same capture in input order, including drops.
// Pair first, then sort so equal inputs from distinct targets stay separate.
fn pair_routes(
  target : String?,
  series : Array[Series],
  before : Replay,
  after : Replay,
) -> Array[SeriesRoute] {
  let routes : Array[SeriesRoute] = []
  for index, entry in series {
    routes.push({
      target,
      input: series_key(entry.name, entry.labels),
      baseline: before.destinations[index],
      candidate: after.destinations[index],
    })
  }
  routes.sort_by((a, b) => a.input.compare(b.input))
  routes
}

///|
/// All inputs sorted by target then canonical series identity.
/// Use `report.lineage().filter(r => r.candidate is None)` to inspect drops.
pub fn Report::lineage(self : Report) -> Array[SeriesRoute] {
  self.routes.copy()
}

///|
/// Include the full source inventory, for example `report.with_lineage().stringify()`.
pub fn Report::with_lineage(self : Report) -> Json {
  let extended = self.data.copy()
  extended["lineage"] = Json(self.routes)
  Json::object(extended)
}
