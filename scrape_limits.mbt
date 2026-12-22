///|
let scrape_fields : Array[String] = [
  "sample_limit", "label_limit", "label_name_length_limit", "label_value_length_limit",
]

///|
fn load_scrape_limits(
  limits : Map[String, Int32],
  fields : Map[String, Json],
  path : String,
  yaml : Bool,
) -> Unit raise GateError {
  for key in scrape_fields {
    guard fields.get(key) is Some(value) else { continue }
    let location = path + "." + key
    let text = match value {
      Null if yaml => continue
      String(s) if yaml => s
      Number(_, repr=Some(s)) if !yaml => s
      _ => raise InvalidInput(location, "expected an unsigned decimal integer")
    }
    if text.is_empty() || (text.length() > 1 && text.has_prefix("0")) {
      reject(location, "expected a decimal integer without leading zeros")
    }
    let mut n = 0
    for c in text {
      let d = c.to_int() - '0'.to_int()
      if !digit(c) || n > (2147483647 - d) / 10 {
        reject(location, "expected a decimal integer between 0 and 2147483647")
      }
      n = n * 10 + d
    }
    // Prometheus fills zero-valued job settings from global defaults.
    if n > 0 {
      limits[key] = n
    }
  }
}

///|
fn json_scrape_limits(
  fields : Map[String, Json],
  side : String,
) -> Map[String, Int32] raise GateError {
  let key = side + "_scrape_limits"
  let limits = Map([])
  if fields.get(key) is Some(value) {
    let path = "$." + key
    guard value is Object(settings) else {
      raise InvalidInput(path, "expected scrape limits object")
    }
    only_fields(settings, scrape_fields, path)
    load_scrape_limits(limits, settings, path, false)
  }
  limits
}

///|
priv struct Peak {
  actual : Int32
  output : String
  label : String
}

///|
priv struct ScrapeStats {
  limits : Map[String, Int32]
  peaks : Map[String, Peak]
  mut samples : Int32
}

///|
fn ScrapeStats::new(limits : Map[String, Int32]) -> ScrapeStats {
  { limits, peaks: Map([]), samples: 0, }
}

///|
fn ScrapeStats::observe(
  self : ScrapeStats,
  series : Series,
  output : String,
) -> Unit {
  self.samples += 1
  if self.limits.length() == 1 && self.limits.contains("sample_limit") {
    return
  }
  fn record(key : String, n : Int32, label : String) -> Unit {
    if !self.limits.contains(key) {
      return
    }
    if self.peaks.get(key) is Some(old) &&
      (
        old.actual > n ||
        (
          old.actual == n &&
          (old.output < output || (old.output == output && old.label <= label))
        )
      ) {
      return
    }
    self.peaks[key] = { actual: n, output, label, }
  }
  fn measure(key : String, value : String) -> Unit {
    // Names in this capture profile are ASCII.
    record("label_name_length_limit", key.length(), key)
    if self.limits.contains("label_value_length_limit") {
      record("label_value_length_limit", @utf8.encode(value).length(), key)
    }
  }
  let mut count = 1
  measure("__name__", series.name)
  for label in series.labels {
    if !label.value.is_empty() {
      count += 1
      measure(label.name, label.value)
    }
  }
  record("label_limit", count, "")
}

///|
fn ScrapeStats::report(
  self : ScrapeStats,
  reports : Array[Json],
  target : String?,
  side : String,
) -> Bool {
  if self.limits.is_empty() {
    return false
  }
  let checks : Array[Json] = []
  let mut failed = false
  for field in scrape_fields {
    guard self.limits.get(field) is Some(limit) else { continue }
    let peak = self.peaks.get(field)
    let actual = if field == "sample_limit" {
      self.samples
    } else {
      peak.map(p => p.actual).unwrap_or(0)
    }
    let item : Map[String, Json] = {
      "field": Json(field),
      "limit": Json(limit),
      "actual": Json(actual),
      "exceeded": Json(actual > limit),
    }
    if actual > limit {
      failed = true
      if peak is Some(witness) {
        item["output"] = Json(witness.output)
        if !witness.label.is_empty() {
          item["label"] = Json(witness.label)
        }
      }
    }
    checks.push(Json::object(item))
  }
  reports.push({
    "target": optional_text(target),
    "side": Json(side),
    "samples": Json(self.samples),
    "failed": Json(failed),
    "checks": Json(checks),
  })
  failed
}

///|
fn check_scrape(
  reports : Array[Json],
  target : String?,
  before : Replay,
  after : Replay,
) -> Bool {
  before.stats.report(reports, target, "baseline") |> ignore
  after.stats.report(reports, target, "candidate")
}
