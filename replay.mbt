///|
priv struct Series {
  name : String
  labels : Array[@om.Label]
}

///|
priv struct Replay {
  destinations : Array[String?]
  groups : Map[String, Array[String]]
  emitted : Set[String]
  dropped : Int32
}

///|
#derive(Eq, Debug)
pub(all) enum Verdict {
  Pass
  Block
  Inconclusive
}

///|
pub struct Report {
  verdict : Verdict
  priv data : Map[String, Json]
  priv routes : Array[SeriesRoute]
}

///|
/// A deterministic JSON report with observed counts and collision witnesses.
pub fn Report::to_json(self : Report) -> Json {
  Json::object(self.data.copy())
}

///|
fn series_key(name : String, labels : Array[@om.Label]) -> String {
  name + @om.encode_label_set(labels.filter(label => !label.value.is_empty()))
}

///|
fn read_capture(text : String) -> Array[Series] raise GateError {
  if text.length() > 2097152 {
    reject("capture", "capture exceeds 2097152 UTF-16 code units")
  }
  let document = match @om.parse(text) {
    Ok(value) => value
    Err(error) =>
      raise InvalidInput(
        "capture:\{error.line}:\{error.column}",
        "invalid OpenMetrics 1.0 text",
      )
  }
  let identity : Set[String] = Set([])
  let series = []
  for family in document.families {
    for sample in family.samples {
      if series.length() == CAPTURE_SERIES_LIMIT {
        reject("capture", "capture exceeds 20000 series")
      }
      if !valid_name(sample.name, metric=true) {
        reject(family.name, "unsupported sample name")
      }
      if sample.timestamp is Some(_) || sample.exemplar is Some(_) {
        reject(
          family.name,
          "capture profile excludes explicit timestamps and exemplars",
        )
      }
      let labels = sample.labels.copy()
      let names : Set[String] = Set([])
      for label in labels {
        if !valid_name(label.name, metric=false) ||
          label.name.has_prefix("__") ||
          names.contains(label.name) {
          reject(family.name, "expected unique ordinary ASCII capture labels")
        }
        names.insert(label.name)
      }
      labels.sort_by((a, b) => a.name.compare(b.name))
      let key = series_key(sample.name, labels)
      if identity.contains(key) {
        reject(family.name, "duplicate input series identity")
      }
      identity.insert(key)
      series.push({ name: sample.name, labels, })
    }
  }
  for issue in @om.validate(document).issues {
    if issue.code != "missing_help" {
      reject(issue.family, "invalid OpenMetrics document: \{issue.code}")
    }
  }
  if series.is_empty() {
    reject("capture", "supply a non-empty OpenMetrics 1.0 capture")
  }
  series
}

///|
fn label_value(
  name : String,
  labels : Array[@om.Label],
  key : String,
) -> String {
  if key == "__name__" {
    return name
  }
  for label in labels {
    if label.name == key {
      return label.value
    }
  }
  ""
}

///|
fn source_value(
  name : String,
  labels : Array[@om.Label],
  source : SourceLabels,
) -> String {
  let value = StringBuilder()
  for index, key in source.names {
    if index != 0 {
      value.write_string(source.separator)
    }
    value.write_string(label_value(name, labels, key))
  }
  value.to_string()
}

///|
fn apply_rule(series : Series, rule : Rule) -> Series? raise GateError {
  let mut labels = series.labels
  let mut name = series.name
  match rule {
    Keep(source, matcher) =>
      if matcher.execute(source_value(name, labels, source)) is None {
        return None
      }
    Drop(source, matcher) =>
      if matcher.execute(source_value(name, labels, source)) is Some(_) {
        return None
      }
    LabelDrop(matcher) =>
      labels = labels.filter(label => matcher.execute(label.name) is None)
    LabelKeep(matcher) =>
      labels = labels.filter(label => matcher.execute(label.name) is Some(_))
    Replace(replacement) => {
      let updated = replacement.apply(name, labels)
      name = updated.name
      labels = updated.labels
    }
    HashMod(source, target, modulus) => {
      let shard = hash_shard(source_value(name, labels, source), modulus)
      labels = set_label(labels, target, shard)
    }
    EqualFilter(source, target, keep) => {
      let equal = source_value(name, labels, source) ==
        label_value(name, labels, target)
      if equal != keep {
        return None
      }
    }
  }
  Some({ name, labels, })
}

///|
fn apply(
  series : Series,
  rules : Array[Rule],
  trace : Trace?,
  target : String?,
) -> Series? raise GateError {
  let mut current = series
  for index, rule in rules {
    let next = apply_rule(current, rule)
    if trace is Some(log) {
      log.record(index, target, series, current, next)
    }
    guard next is Some(output) else { return None }
    current = output
  }
  Some(current)
}

///|
fn replay(
  series : Array[Series],
  rules : Array[Rule],
  trace : Trace?,
  target : String?,
) -> Replay raise GateError {
  let groups : Map[String, Array[String]] = Map([])
  let emitted : Set[String] = Set([])
  let mut dropped = 0
  let destinations = []
  for entry in series {
    match apply(entry, rules, trace, target) {
      None => {
        dropped += 1
        destinations.push(None)
      }
      Some(output) => {
        let destination = series_key(output.name, output.labels)
        destinations.push(Some(destination))
        emitted.insert(output.name)
        let original = series_key(entry.name, entry.labels)
        match groups.get(destination) {
          Some(sources) => sources.push(original)
          None => groups[destination] = [original]
        }
      }
    }
  }
  { groups, emitted, dropped, destinations, }
}

///|
fn collisions(replay : Replay, keys : Array[String]) -> Array[Json] {
  let result : Array[Json] = []
  for key in keys {
    let sources = replay.groups[key]
    if sources.length() > 1 {
      sources.sort()
      result.push({ "output": Json(key), "inputs": Json(sources) })
    }
  }
  result
}

///|
fn required_evidence(
  required : Array[String],
  originals : Set[String],
  baseline : Set[String],
  candidate : Set[String],
) -> (Array[String], Array[String]) {
  let missing = []
  let unobserved = []
  for name in required {
    if !candidate.contains(name) {
      if originals.contains(name) || baseline.contains(name) {
        missing.push(name)
      } else {
        unobserved.push(name)
      }
    }
  }
  (missing, unobserved)
}

///|
fn check_added_budget(limit : Int32?, added : Int32) -> Bool {
  match limit {
    Some(maximum) => added > maximum
    None => false
  }
}

///|
fn add_budget_fields(
  data : Map[String, Json],
  limit : Int32?,
  count : Int32,
  over : Bool,
) -> Unit {
  if limit is Some(maximum) {
    data["max_added_series"] = Json(maximum)
    data["added_series"] = Json(count)
    data["over_added_budget"] = Json(over)
  }
}

///|
/// Replay both policies across one pre-relabel scrape and evaluate the candidate.
pub fn evaluate(plan : Plan, capture : String) -> Report raise GateError {
  check_single_limit(plan.max_series, "$.max_series")
  check_single_limit(plan.max_reassigned_series, "$.max_reassigned_series")
  if plan.max_added_series is Some(limit) {
    check_single_limit(limit, "$.max_added_series")
  }
  if plan.target_series_limits.length() != 0 {
    reject(
      "$.target_series_limits", "use named captures to evaluate target-specific budgets",
    )
  }
  let series = read_capture(capture)
  let originals : Set[String] = Set([])
  for entry in series {
    originals.insert(entry.name)
  }
  let before = Trace::start(plan.tracing, plan.baseline)
  let after = Trace::start(plan.tracing, plan.candidate)
  let baseline = replay(series, plan.baseline, before, None)
  let candidate = replay(series, plan.candidate, after, None)
  let old_keys = baseline.groups.keys().collect()
  old_keys.sort()
  let new_keys = candidate.groups.keys().collect()
  new_keys.sort()
  let old_collisions = collisions(baseline, old_keys)
  let new_collisions = collisions(candidate, new_keys)
  let (missing, unobserved) = required_evidence(
    plan.required,
    originals,
    baseline.emitted,
    candidate.emitted,
  )
  let over_budget = new_keys.length() > plan.max_series
  let added = new_keys.filter(key => !baseline.groups.contains(key))
  let over_added = check_added_budget(plan.max_added_series, added.length())
  let blocked = !new_collisions.is_empty() ||
    !missing.is_empty() ||
    over_budget ||
    over_added
  let data : Map[String, Json] = {
    "version": Json(1),
    "input_series": Json(series.length()),
    "baseline_series": Json(old_keys.length()),
    "candidate_series": Json(new_keys.length()),
    "baseline_dropped": Json(baseline.dropped),
    "candidate_dropped": Json(candidate.dropped),
    "added": Json(added),
    "removed": Json(old_keys.filter(key => !candidate.groups.contains(key))),
    "baseline_collisions": Json(old_collisions),
    "candidate_collisions": Json(new_collisions),
    "missing_required": Json(missing),
    "unobserved_required": Json(unobserved),
    "max_series": Json(plan.max_series),
    "over_budget": Json(over_budget),
  }
  add_budget_fields(data, plan.max_added_series, added.length(), over_added)
  let routes = pair_routes(None, series, baseline, candidate)
  add_trace(data, before, after)
  finish_report(plan, data, routes, blocked, !unobserved.is_empty())
}
