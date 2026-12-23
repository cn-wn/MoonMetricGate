///|
priv struct Series {
  name : String
  labels : Array[@om.Label]
}

///|
priv struct Replay {
  stats : ScrapeStats
  destinations : Array[String?]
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
  counts : Counts
  priv issues : Array[Finding]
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
fn read_capture(
  text : String,
  format : String,
) -> Array[Series] raise GateError {
  if text.length() > 2097152 {
    reject("capture", "capture exceeds 2097152 UTF-16 code units")
  }
  if format == "prometheus-0.0.4" {
    return classic_capture(text)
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
        set_insert(names, label.name)
      }
      labels.sort_by((a, b) => a.name.compare(b.name))
      let key = series_key(sample.name, labels)
      if identity.contains(key) {
        reject(family.name, "duplicate input series identity")
      }
      set_insert(identity, key)
      series.push({ name: sample.name, labels, })
    }
  }
  validate_checked_series(document)
  if series.is_empty() {
    reject("capture", "supply a non-empty OpenMetrics 1.0 capture")
  }
  series
}

///|
fn validate_part(document : @om.Document) -> Unit raise GateError {
  for issue in @om.validate(document).issues {
    if issue.code != "missing_help" {
      reject(issue.family, "invalid OpenMetrics document: \{issue.code}")
    }
  }
}

///|
// Call only after checking timestamps and canonical uniqueness across the
// entire capture. An untimestamped gauge has exactly one sample per identity.
// Retain all family headers together for suffix conflicts and EOF validation.
fn validate_checked_series(document : @om.Document) -> Unit raise GateError {
  let size = 64
  let heads = document.families.map(family => {
    if family.metric_type is Gauge && family.samples.length() > size {
      { ..family, samples: family.samples[:size].to_owned(), }
    } else {
      family
    }
  })
  validate_part({ ..document, families: heads, })
  for family in document.families {
    if family.metric_type is Gauge {
      for start = size; start < family.samples.length(); start = start + size {
        let end = (start + size).min(family.samples.length())
        let samples = family.samples[start:end].to_owned()
        validate_part({ ..document, families: [{ ..family, samples, }], })
      }
    }
  }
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
    LabelMap(mapping) => return Some(mapping.apply(series))
    ChangeCase(source, target, upper, location) => {
      let value = convert_case(
        source_value(name, labels, source),
        upper,
        location,
      )
      return Some(write_label(series, target, value, location))
    }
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
  pipeline : Pipeline,
  inventory : Inventory,
  attached : Array[@om.Label],
  trace : Trace?,
  target : String?,
) -> Series? raise GateError {
  let mut current = merge_target_labels(series, attached, pipeline.honor)
  inventory.observe_selector(current, target, None)
  for index, rule in pipeline.rules {
    let next = apply_rule(current, rule)
    if trace is Some(log) {
      log.record(index, target, series, current, next)
    }
    guard next is Some(output) else { return None }
    current = output
  }
  for label in current.labels {
    if label.name.has_prefix("__tmp") {
      reject(
        pipeline.path,
        "temporary label " +
        label.name +
        " remains on " +
        current.name +
        ", finish with labeldrop matching __tmp.* or copy the value to an ordinary label and remove the temporary label",
      )
    }
  }
  Some(current)
}

///|
fn replay(
  series : Array[Series],
  pipeline : Pipeline,
  inventory : Inventory,
  trace : Trace?,
  target : String?,
  attached : Array[@om.Label],
) -> Replay raise GateError {
  let emitted : Set[String] = Set([])
  let mut dropped = 0
  let destinations = []
  let stats = ScrapeStats::new(pipeline.limits)
  for entry in series {
    match apply(entry, pipeline, inventory, attached, trace, target) {
      None => {
        dropped += 1
        destinations.push(None)
      }
      Some(output) => {
        let destination = series_key(output.name, output.labels)
        inventory.record(destination, output)
        inventory.observe_selector(output, target, Some(destination))
        if !pipeline.limits.is_empty() {
          stats.observe(output, destination)
        }
        destinations.push(Some(destination))
        set_insert(emitted, output.name)
      }
    }
  }
  { emitted, dropped, destinations, stats, }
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
  plan.require_single_window()
  plan.check_label_context([])
  if plan.selectors.any(s => s.target is Some(_)) {
    reject(
      "$.required_series", "use named captures to check target-specific selectors",
    )
  }
  for limit in plan.metric_limits {
    check_single_limit(limit.total, limit.path + ".max_series")
    if limit.added is Some(n) {
      check_single_limit(n, limit.path + ".max_added_series")
    }
  }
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
  let series = read_capture(capture, plan.capture_format)
  let analysis = Analysis::new(plan)
  for entry in series {
    set_insert(analysis.originals, entry.name)
  }
  let before = Trace::start(plan.tracing, plan.baseline.rules)
  let after = Trace::start(plan.tracing, plan.candidate.rules)
  let baseline = replay(series, plan.baseline, analysis.old, before, None, [])
  let candidate = replay(
    series,
    plan.candidate,
    analysis.current,
    after,
    None,
    [],
  )
  let (missing, unobserved) = required_evidence(
    plan.required,
    analysis.originals,
    baseline.emitted,
    candidate.emitted,
  )
  let data : Map[String, Json] = {
    "version": Json(1),
    "input_series": Json(series.length()),
    "baseline_dropped": Json(baseline.dropped),
    "candidate_dropped": Json(candidate.dropped),
    "missing_required": Json(missing),
    "unobserved_required": Json(unobserved),
  }
  let routes = pair_routes(None, series, baseline, candidate)
  add_trace(data, before, after)
  let checks : Array[Json] = []
  let failed = check_scrape(checks, None, baseline, candidate)
  if !checks.is_empty() {
    data["scrape_checks"] = Json(checks)
  }
  let report = finish_report(
    plan,
    analysis,
    data,
    routes,
    initial_findings(failed, missing, unobserved),
  )
  explain(plan, report, capture.length(), trial => evaluate(trial, capture))
}
