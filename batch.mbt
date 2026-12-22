///|
priv struct FleetReplay {
  groups : Map[String, Array[Json]]
  emitted : Set[String]
  mut dropped : Int32
}

///|
fn FleetReplay::new() -> FleetReplay {
  { groups: Map([]), emitted: Set([]), dropped: 0, }
}

///|
fn FleetReplay::add_target(
  self : FleetReplay,
  target : String,
  replay : Replay,
) -> Unit {
  self.dropped += replay.dropped
  for name in replay.emitted {
    self.emitted.insert(name)
  }
  for output, sources in replay.groups {
    sources.sort()
    let witnesses = match self.groups.get(output) {
      Some(witnesses) => witnesses
      None => {
        let witnesses = []
        self.groups[output] = witnesses
        witnesses
      }
    }
    for input in sources {
      witnesses.push({ "target": Json(target), "series": Json(input) })
    }
  }
}

///|
fn FleetReplay::collisions(
  self : FleetReplay,
  keys : Array[String],
) -> Array[Json] {
  let collisions : Array[Json] = []
  for key in keys {
    let witnesses = self.groups[key]
    if witnesses.length() > 1 {
      collisions.push({ "output": Json(key), "inputs": Json(witnesses) })
    }
  }
  collisions
}

///|
/// Replay one batch of pre-relabel scrapes, keyed by distinct target IDs.
/// Target IDs identify witnesses. The labels in the capture determine series identity.
pub fn evaluate_targets(
  plan : Plan,
  captures : Array[(String, String)],
) -> Report raise GateError {
  if captures.is_empty() || captures.length() > 32 {
    reject("targets", "supply 1 to 32 target captures")
  }
  let ordered = captures.copy()
  ordered.sort_by((a, b) => a.0.compare(b.0))
  let baseline = FleetReplay::new()
  let old_trace = Trace::start(plan.tracing, plan.baseline)
  let new_trace = Trace::start(plan.tracing, plan.candidate)
  let candidate = FleetReplay::new()
  let originals : Set[String] = Set([])
  let targets : Array[Json] = []
  let routes = []
  let target_counts : Map[String, Int32] = Map([])
  let mut previous = ""
  let mut total_units = 0
  let mut total_series = 0
  for capture in ordered {
    let (target, text) = capture
    let path = "targets[" + Json(target).stringify() + "]"
    if !valid_target_id(target) {
      reject(
        "targets", "target IDs must contain 1 to 128 code units without surrounding whitespace",
      )
    }
    if target == previous {
      reject(path, "duplicate target ID")
    }
    previous = target
    if text.length() > 8388608 - total_units {
      reject("targets", "combined captures exceed 8388608 UTF-16 code units")
    }
    total_units += text.length()
    let input = read_capture(text) catch {
      InvalidInput(location, message) =>
        raise InvalidInput(path + "." + location, message)
    }
    total_series += input.length()
    if total_series > FLEET_SERIES_LIMIT {
      reject("targets", "combined captures exceed 100000 series")
    }
    for series in input {
      originals.insert(series.name)
    }
    let (before, after) = (
      replay(input, plan.baseline, old_trace, Some(target)),
      replay(input, plan.candidate, new_trace, Some(target)),
    ) catch {
      InvalidInput(location, message) =>
        raise InvalidInput(path + "." + location, message)
    }
    baseline.add_target(target, before)
    candidate.add_target(target, after)
    routes.append(pair_routes(Some(target), input, before, after))
    if plan.target_series_limits.contains(target) {
      target_counts[target] = after.groups.length()
    }
    targets.push({
      "target": Json(target),
      "input_series": Json(input.length()),
      "baseline_series": Json(before.groups.length()),
      "candidate_series": Json(after.groups.length()),
      "baseline_dropped": Json(before.dropped),
      "candidate_dropped": Json(after.dropped),
    })
  }
  let old_keys = baseline.groups.keys().collect()
  let new_keys = candidate.groups.keys().collect()
  old_keys.sort()
  new_keys.sort()
  let new_collisions = candidate.collisions(new_keys)
  let (missing, unobserved) = required_evidence(
    plan.required,
    originals,
    baseline.emitted,
    candidate.emitted,
  )
  let over_budget = new_keys.length() > plan.max_series
  let added = new_keys.filter(key => !baseline.groups.contains(key))
  let over_added = check_added_budget(plan.max_added_series, added.length())
  let checked_targets = plan.target_series_limits.keys().collect()
  checked_targets.sort()
  let budgets : Array[Json] = []
  let mut over_target_budget = false
  let mut missing_target = false
  for target in checked_targets {
    let limit = plan.target_series_limits[target]
    let count = target_counts.get(target)
    let status = match count {
      Some(observed) if observed > limit => {
        over_target_budget = true
        "exceeded"
      }
      Some(_) => "within_limit"
      None => {
        missing_target = true
        "unobserved"
      }
    }
    budgets.push({
      "target": Json(target),
      "max_series": Json(limit),
      "candidate_series": match count {
        Some(value) => Json(value)
        None => Json::null()
      },
      "status": Json(status),
    })
  }
  let blocked = !new_collisions.is_empty() ||
    !missing.is_empty() ||
    over_budget ||
    over_added ||
    over_target_budget
  let data : Map[String, Json] = {
    "version": Json(1),
    "scope": Json("targets"),
    "targets": Json(targets),
    "input_series": Json(total_series),
    "baseline_series": Json(old_keys.length()),
    "candidate_series": Json(new_keys.length()),
    "baseline_dropped": Json(baseline.dropped),
    "candidate_dropped": Json(candidate.dropped),
    "added": Json(added),
    "removed": Json(old_keys.filter(key => !candidate.groups.contains(key))),
    "baseline_collisions": Json(baseline.collisions(old_keys)),
    "candidate_collisions": Json(new_collisions),
    "missing_required": Json(missing),
    "unobserved_required": Json(unobserved),
    "max_series": Json(plan.max_series),
    "over_budget": Json(over_budget),
  }
  add_budget_fields(data, plan.max_added_series, added.length(), over_added)
  if !budgets.is_empty() {
    data["target_budgets"] = Json(budgets)
  }
  add_trace(data, old_trace, new_trace)
  finish_report(
    plan,
    data,
    routes,
    blocked,
    !unobserved.is_empty() || missing_target,
  )
}
