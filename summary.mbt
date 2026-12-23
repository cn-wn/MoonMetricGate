///|
/// Replace per-output evidence arrays with counts. For example,
/// `evaluate(plan.with_summary(), capture).to_json()`. Verdict rules,
/// explicit analyses and access to `report.lineage()` remain unchanged.
pub fn Plan::with_summary(self : Plan) -> Plan {
  { ..self, summary_only: true, }
}

///|
/// Unique output counts, including the number of colliding candidate groups.
#derive(Eq, Debug)
pub struct Counts {
  baseline : Int32
  candidate : Int32
  added : Int32
  transferred : Int32
  collisions : Int32
}

///|
// Store only a unique owner or a collision marker. Source indices are
// nonnegative and shared by the two replays, including across targets.
fn summary_counts(
  data : Map[String, Json],
  routes : Array[SeriesRoute],
) -> Counts {
  let before : Map[String, Int32] = Map([])
  let after : Map[String, Int32] = Map([])
  let mut changed = 0
  for index, row in routes {
    if row.baseline is Some(key) {
      before[key] = if before.contains(key) { -1 } else { index }
    }
    if row.candidate is Some(key) {
      after[key] = if after.contains(key) { -1 } else { index }
    }
    if row.baseline != row.candidate {
      changed += 1
    }
  }
  let mut added = 0
  let mut collisions = 0
  let mut transferred = 0
  for key, owner in after {
    if owner < 0 {
      collisions += 1
    }
    match before.get(key) {
      None => added += 1
      Some(old) =>
        if old >= 0 && owner >= 0 && old != owner {
          transferred += 1
        }
    }
  }
  let mut prior = 0
  for _, owner in before {
    if owner < 0 {
      prior += 1
    }
  }
  data["summary"] = {
    "added": Json(added),
    "removed": Json(before.length() + added - after.length()),
    "baseline_collisions": Json(prior),
    "candidate_collisions": Json(collisions),
    "mapping_changes": Json(changed),
  }
  {
    baseline: before.length(),
    candidate: after.length(),
    added,
    transferred,
    collisions,
  }
}
