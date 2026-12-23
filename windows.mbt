///|
fn read_window_limit(fields : Map[String, Json]) -> Int32? raise GateError {
  match fields.get("max_window_series") {
    None => None
    value =>
      Some(read_series_limit(value, "$.max_window_series", FLEET_SERIES_LIMIT))
  }
}

///|
fn Plan::require_single_window(self : Plan) -> Unit raise GateError {
  if self.dynamic_targets {
    reject(
      "$.dynamic_targets", "use evaluate_windows or --windows to compare target membership",
    )
  }
  if self.max_window_series is Some(_) {
    reject(
      "$.max_window_series", "use evaluate_windows or --windows for a cumulative series budget",
    )
  }
}

///|
priv struct History {
  seen : Set[String]
  mut previous : Set[String]?
  mut peak : Int32
  mut growth : Int32
  mut longest : Int32
}

///|
fn History::new() -> History {
  { seen: Set([]), previous: None, peak: 0, growth: 0, longest: 0, }
}

///|
fn History::step(self : History, current : Set[String], compact : Bool) -> Json {
  let new_keys = []
  let returned = []
  let gone = []
  let mut first_count = 0
  let mut returned_count = 0
  for key in current {
    if !self.seen.contains(key) {
      first_count += 1
      if !compact {
        new_keys.push(key)
      }
      set_insert(self.seen, key)
    } else if self.previous is Some(prior) && !prior.contains(key) {
      returned_count += 1
      if !compact {
        returned.push(key)
      }
    }
  }
  if self.previous is Some(prior) {
    if !compact {
      for key in prior {
        if !current.contains(key) {
          gone.push(key)
        }
      }
    }
    self.growth = if current.length() > prior.length() {
      self.growth + 1
    } else {
      0
    }
  }
  self.longest = self.longest.max(self.growth)
  self.peak = self.peak.max(current.length())
  // Intersection = current minus first sightings and returns.
  let departed = self.previous.map(s => s.length()).unwrap_or(0) -
    current.length() +
    first_count +
    returned_count
  self.previous = Some(current)
  if compact {
    return {
      "first_seen_count": Json(first_count),
      "returned_count": Json(returned_count),
      "departed_count": Json(departed),
      "unique_to_date": Json(self.seen.length()),
      "growth_steps": Json(self.growth),
    }
  }
  new_keys.sort()
  returned.sort()
  gone.sort()
  {
    "first_seen": Json(new_keys),
    "returned": Json(returned),
    "departed": Json(gone),
    "unique_to_date": Json(self.seen.length()),
    "growth_steps": Json(self.growth),
  }
}

///|
fn History::summary(self : History) -> Json {
  {
    "unique_series": Json(self.seen.length()),
    "peak_series": Json(self.peak),
    "longest_growth_steps": Json(self.longest),
  }
}

///|
priv struct Frame {
  id : String
  report : Report
  baseline : Json
  candidate : Json
}

///|
/// Independent per-window reports and an aggregate verdict.
pub struct WindowReport {
  verdict : Verdict
  first_over_budget : String?
  unique_series : Int32
  peak_series : Int32
  priv frames : Array[Frame]
  priv summary : Map[String, Json]
}

///|
/// Inspect individual outcomes in time order, e.g. `history.windows()[0].1.verdict`.
pub fn WindowReport::windows(self : WindowReport) -> Array[(String, Report)] {
  self.frames.map(frame => (frame.id, frame.report))
}

///|
/// Include source identities with `history.to_json(lineage=true)`.
pub fn WindowReport::to_json(
  self : WindowReport,
  lineage~ : Bool = false,
) -> Json {
  let rows : Array[Json] = []
  for frame in self.frames {
    rows.push({
      "id": Json(frame.id),
      "baseline": frame.baseline,
      "candidate": frame.candidate,
      "report": if lineage {
        frame.report.with_lineage()
      } else {
        frame.report.to_json()
      },
    })
  }
  let data = self.summary.copy()
  data["windows"] = Json(rows)
  Json::object(data)
}

///|
/// Replay ordered named batches. Example:
/// `evaluate_windows(plan, [("am", [("api", first)]), ("pm", [("api", last)])])`.
pub fn evaluate_windows(
  plan : Plan,
  windows : Array[(String, Array[(String, String)])],
) -> WindowReport raise GateError {
  if windows.length() < 2 || windows.length() > 64 {
    reject("windows", "supply 2 to 64 ordered windows")
  }
  let stream = WindowStream::new(plan)
  for item in windows {
    stream.push(item.0, item.1) |> ignore
  }
  stream.snapshot()
}

///|
/// An ordered accumulator. Retains reports and identities but not raw files.
pub struct WindowStream {
  priv plan : Plan
  priv ids : Set[String]
  priv baseline : History
  priv candidate : History
  priv membership : History
  priv frames : Array[Frame]
  priv mut targets : Array[String]
  priv mut old_owners : Map[String, String]
  priv mut new_owners : Map[String, String]
  priv mut units : Int32
  priv mut count : Int32
  priv mut first_over : String?
}

///|
/// Start with WindowStream::new(plan), then push one complete window at a time.
pub fn WindowStream::new(plan : Plan) -> WindowStream {
  {
    plan,
    ids: Set([]),
    baseline: History::new(),
    candidate: History::new(),
    membership: History::new(),
    frames: [],
    targets: [],
    old_owners: Map([]),
    new_owners: Map([]),
    units: 0,
    count: 0,
    first_over: None,
  }
}

///|
/// Append atomically and return the batch verdict evidence, e.g. stream.push("am", captures).
/// Call snapshot() for the cumulative verdict.
pub fn WindowStream::push(
  self : WindowStream,
  id : String,
  captures : Array[(String, String)],
) -> Report raise GateError {
  let plan = self.plan
  let index = self.frames.length()
  if index >= 64 {
    reject("windows", "supply at most 64 ordered windows")
  }
  if !valid_target_id(id) || self.ids.contains(id) {
    reject(
      "windows[\{index}]",
      "expected a unique window ID of 1 to 128 code units without surrounding whitespace",
    )
  }
  let path = "windows[" + Json(id).stringify() + "]"
  if captures.is_empty() || captures.length() > 32 {
    reject(path, "supply 1 to 32 named captures")
  }
  let names = captures.map(pair => pair.0)
  names.sort()
  if index > 0 && !plan.dynamic_targets && names != self.targets {
    reject(path, "supply the same target IDs in every window")
  }
  let mut units = self.units
  for capture in captures {
    if capture.1.length() > 8388608 - units {
      reject(path, "windows exceed 8388608 combined UTF-16 code units")
    }
    units += capture.1.length()
  }
  let active = plan.for_targets(names, path)
  let report = evaluate_batch(active, captures) catch {
    InvalidInput(location, message) =>
      raise InvalidInput(path + "." + location, message)
  }
  let count = self.count + report.routes.length()
  if count > FLEET_SERIES_LIMIT {
    reject(path, "windows exceed 100000 combined input series")
  }
  // All fallible checks precede the first change to shared state.
  set_insert(self.ids, id)
  self.units = units
  self.count = count
  if index == 0 {
    self.targets = names
  }
  let old : Set[String] = Set([])
  let current : Set[String] = Set([])
  if plan.dynamic_targets {
    let previous = owner_index(report.routes, false)
    let next = owner_index(report.routes, true)
    report.data["target_membership"] = self.membership.step(
      Set(names),
      plan.summary_only,
    )
    report.data["baseline_handoffs"] = handoffs(
      self.old_owners,
      previous,
      plan.summary_only,
    )
    report.data["candidate_handoffs"] = handoffs(
      self.new_owners,
      next,
      plan.summary_only,
    )
    self.old_owners = previous
    self.new_owners = next
  }
  for route in report.routes {
    if route.baseline is Some(key) {
      set_insert(old, key)
    }
    if route.candidate is Some(key) {
      set_insert(current, key)
    }
  }
  self.frames.push({
    id,
    report,
    baseline: self.baseline.step(old, plan.summary_only),
    candidate: self.candidate.step(current, plan.summary_only),
  })
  if self.first_over is None &&
    plan.max_window_series is Some(limit) &&
    self.candidate.seen.length() > limit {
    self.first_over = Some(id)
  }
  report
}

///|
/// Read the current history with stream.snapshot() without sealing the stream.
pub fn WindowStream::snapshot(
  self : WindowStream,
) -> WindowReport raise GateError {
  if self.frames.length() < 2 {
    reject("windows", "supply at least two ordered windows")
  }
  let frames = self.frames.copy()
  let plan = self.plan
  let membership = self.membership
  let first_over = self.first_over
  let blocked = frames.any(f => f.report.verdict == Block)
  let incomplete = frames.any(f => f.report.verdict == Inconclusive)
  let (verdict, status) = if blocked || first_over is Some(_) {
    (Block, "block")
  } else if incomplete {
    (Inconclusive, "inconclusive")
  } else {
    (Pass, "pass")
  }
  let summary : Map[String, Json] = {
    "version": Json(1),
    "scope": Json("windows"),
    "verdict": Json(status),
    "baseline": self.baseline.summary(),
    "candidate": self.candidate.summary(),
  }
  if plan.max_window_series is Some(limit) {
    summary["max_window_series"] = Json(limit)
    summary["first_over_budget"] = optional_text(first_over)
  }
  if plan.dynamic_targets {
    if !plan.target_labels.is_empty() &&
      membership.seen.length() != plan.target_labels.length() {
      reject(
        "$.target_labels", "remove target labels for IDs absent from the entire history",
      )
    }
    summary["unique_targets"] = Json(membership.seen.length())
    summary["peak_targets"] = Json(membership.peak)
  }
  {
    verdict,
    frames,
    summary,
    first_over_budget: first_over,
    unique_series: self.candidate.seen.length(),
    peak_series: self.candidate.peak,
  }
}
