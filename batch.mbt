///|
fn Replay::count(self : Replay) -> Int32 {
  let unique : Set[String] = Set([])
  for destination in self.destinations {
    if destination is Some(output) {
      set_insert(unique, output)
    }
  }
  unique.length()
}

///|
priv struct FleetReplay {
  emitted : Set[String]
  mut dropped : Int32
}

///|
fn FleetReplay::new() -> FleetReplay {
  { emitted: Set([]), dropped: 0, }
}

///|
fn FleetReplay::add_target(self : FleetReplay, replay : Replay) -> Unit {
  self.dropped += replay.dropped
  for name in replay.emitted {
    set_insert(self.emitted, name)
  }
}

///|
/// Replay one batch of pre-relabel scrapes, keyed by distinct target IDs.
/// Target IDs identify witnesses. The labels in the capture determine series identity.
pub fn evaluate_targets(
  plan : Plan,
  captures : Array[(String, String)],
) -> Report raise GateError {
  plan.require_single_window()
  evaluate_batch(plan, captures)
}

///|
fn evaluate_batch(
  plan : Plan,
  captures : Array[(String, String)],
) -> Report raise GateError {
  if captures.is_empty() || captures.length() > 32 {
    reject("targets", "supply 1 to 32 target captures")
  }
  let ordered = captures.copy()
  plan.check_label_context(captures.map(pair => pair.0))
  ordered.sort_by((a, b) => a.0.compare(b.0))
  let baseline = FleetReplay::new()
  let analysis = Analysis::new(plan)
  let old_trace = Trace::start(plan.tracing, plan.baseline.rules)
  let new_trace = Trace::start(plan.tracing, plan.candidate.rules)
  let candidate = FleetReplay::new()
  let targets : Array[Json] = []
  let checks : Array[Json] = []
  let mut failed = false
  let routes = []
  let target_counts : Map[String, Int32] = Map([])
  let mut previous = ""
  let mut total_units = 0
  let mut attached_units = 0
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
    let input = read_capture(text, plan.capture_format) catch {
      InvalidInput(location, message) =>
        raise InvalidInput(path + "." + location, message)
    }
    total_series += input.length()
    if total_series > FLEET_SERIES_LIMIT {
      reject("targets", "combined captures exceed 100000 series")
    }
    for series in input {
      set_insert(analysis.originals, series.name)
    }
    let attached = plan.target_labels.get(target).unwrap_or([])
    for label in attached {
      attached_units += input.length() *
        (label.name.length() + label.value.length())
      if attached_units > 8388608 {
        reject(
          path + ".target_labels",
          "expanded target labels exceed 8388608 UTF-16 code units per batch",
        )
      }
    }
    let (before, after) = (
      replay(
        input,
        plan.baseline,
        analysis.old,
        old_trace,
        Some(target),
        attached,
      ),
      replay(
        input,
        plan.candidate,
        analysis.current,
        new_trace,
        Some(target),
        attached,
      ),
    ) catch {
      InvalidInput(location, message) =>
        raise InvalidInput(path + "." + location, message)
    }
    baseline.add_target(before)
    if check_scrape(checks, Some(target), before, after) {
      failed = true
    }
    candidate.add_target(after)
    routes.append(pair_routes(Some(target), input, before, after))
    let count = after.count()
    if plan.target_series_limits.contains(target) {
      target_counts[target] = count
    }
    targets.push({
      "target": Json(target),
      "input_series": Json(input.length()),
      "baseline_series": Json(before.count()),
      "candidate_series": Json(count),
      "baseline_dropped": Json(before.dropped),
      "candidate_dropped": Json(after.dropped),
    })
  }
  let (missing, unobserved) = required_evidence(
    plan.required,
    analysis.originals,
    baseline.emitted,
    candidate.emitted,
  )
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
  let issues = initial_findings(failed, missing, unobserved)
  if over_target_budget {
    issues.push(TargetBudget)
  }
  if missing_target {
    issues.push(UnobservedTarget)
  }
  let data : Map[String, Json] = {
    "version": Json(1),
    "scope": Json("targets"),
    "targets": Json(targets),
    "input_series": Json(total_series),
    "baseline_dropped": Json(baseline.dropped),
    "candidate_dropped": Json(candidate.dropped),
    "missing_required": Json(missing),
    "unobserved_required": Json(unobserved),
  }
  if !budgets.is_empty() {
    data["target_budgets"] = Json(budgets)
  }
  add_trace(data, old_trace, new_trace)
  if !checks.is_empty() {
    data["scrape_checks"] = Json(checks)
  }
  if !plan.target_labels.is_empty() {
    data["target_label_merge"] = {
      "baseline_honor_labels": Json(plan.baseline.honor),
      "candidate_honor_labels": Json(plan.candidate.honor),
    }
  }
  let report = finish_report(plan, analysis, data, routes, issues)
  explain(plan, report, total_units, trial => evaluate_batch(trial, captures))
}
