///|
pub suberror GateError {
  InvalidInput(String, String)
}

///|
priv enum Rule {
  Keep(SourceLabels, @string.Regex)
  Drop(SourceLabels, @string.Regex)
  LabelDrop(@string.Regex)
  LabelKeep(@string.Regex)
  LabelMap(LabelMapping)
  ChangeCase(SourceLabels, String, Bool, String)
  Replace(Replacement)
  EqualFilter(SourceLabels, String, Bool)
  HashMod(SourceLabels, String, UInt64)
}

///|
priv struct SourceLabels {
  names : Array[String]
  separator : String
}

///|
/// Baseline and candidate rules applied independently to the same capture.
pub struct Plan {
  priv dynamic_targets : Bool
  priv explain_rules : Bool
  priv capture_format : String
  priv summary_only : Bool
  priv cardinality : Bool
  priv max_window_series : Int32?
  priv metric_limits : Array[MetricLimit]
  priv selectors : Array[Selector]
  priv tracing : Bool
  priv baseline : Pipeline
  priv candidate : Pipeline
  priv target_labels : Map[String, Array[@om.Label]]
  priv required : Array[String]
  priv max_series : Int32
  priv max_added_series : Int32?
  priv max_reassigned_series : Int32
  priv target_series_limits : Map[String, Int32]
}

///|
fn reject(path : String, message : String) -> Unit raise GateError {
  raise InvalidInput(path, message)
}

///|
fn only_fields(
  fields : Map[String, Json],
  allowed : Array[String],
  path : String,
) -> Unit raise GateError {
  let keys = fields.keys().collect()
  keys.sort()
  for key in keys {
    if !allowed.contains(key) {
      reject(path + "." + key, "unsupported field")
    }
  }
}

///|
fn ascii_letter(char : Char) -> Bool {
  (char >= 'a' && char <= 'z') || (char >= 'A' && char <= 'Z')
}

///|
fn valid_name(name : String, metric~ : Bool) -> Bool {
  if name.is_empty() || name.length() > 256 {
    return false
  }
  for index, char in name {
    if !(ascii_letter(char) ||
      char == '_' ||
      (metric && char == ':') ||
      (index > 0 && char >= '0' && char <= '9')) {
      return false
    }
  }
  true
}

///|
fn rule_label(name : String) -> Bool {
  valid_name(name, metric=false) &&
  (!name.has_prefix("__") || name.has_prefix("__tmp") || name == "__name__")
}

///|
fn read_sources(
  fields : Map[String, Json],
  path : String,
) -> SourceLabels raise GateError {
  let names = []
  match fields.get("source_labels") {
    None => ()
    Some(Array(values)) if values.length() <= 16 =>
      for index, item in values {
        guard item is String(name) && rule_label(name) else {
          raise InvalidInput(
            path + ".source_labels[\{index}]",
            "expected an ordinary label, __tmp scratch label or __name__",
          )
        }
        names.push(name)
      }
    _ =>
      reject(
        path + ".source_labels",
        "expected an array of at most 16 source labels",
      )
  }
  let separator = match fields.get("separator") {
    None => ";"
    Some(String(value)) if value.length() <= 64 => value
    _ =>
      raise InvalidInput(
        path + ".separator",
        "expected a string of at most 64 UTF-16 code units",
      )
  }
  { names, separator, }
}

///|
fn read_matcher(
  fields : Map[String, Json],
  path : String,
) -> @string.Regex raise GateError {
  let location = path + ".regex"
  match fields.get("regex") {
    None => compile_matcher("(.*)", location)
    Some(String(regex)) => compile_matcher(regex, location)
    _ => raise InvalidInput(location, "expected a regex string")
  }
}

///|
fn require_metric_name(
  matcher : @string.Regex,
  keep : Bool,
  path : String,
) -> Unit raise GateError {
  if (matcher.execute("__name__") is Some(_)) != keep {
    reject(
      path + ".regex",
      "label filtering must preserve the metric name (__name__)",
    )
  }
}

///|
fn read_rule(value : Json, path : String) -> Rule raise GateError {
  guard value is Object(fields) else {
    raise InvalidInput(path, "expected a rule object")
  }
  match fields.get("action") {
    Some(String("labelmap")) => LabelMap(read_labelmap(fields, path))
    Some(String("uppercase")) | Some(String("lowercase")) => {
      only_fields(
        fields,
        ["action", "source_labels", "separator", "target_label"],
        path,
      )
      let location = path + ".target_label"
      guard fields.get("target_label") is Some(String(target)) else {
        raise InvalidInput(location, "expected a destination label")
      }
      check_destination(target, location)
      ChangeCase(
        read_sources(fields, path),
        target,
        fields.get("action") is Some(String("uppercase")),
        location,
      )
    }
    Some(String("replace")) => Replace(read_replacement(fields, path))
    Some(String("hashmod")) => {
      only_fields(
        fields,
        ["action", "source_labels", "separator", "target_label", "modulus"],
        path,
      )
      guard fields.get("target_label") is Some(String(target)) &&
        rule_label(target) &&
        target != "__name__" else {
        raise InvalidInput(
          path + ".target_label",
          "expected an ordinary or __tmp label for the shard number",
        )
      }
      let location = path + ".modulus"
      guard fields.get("modulus") is Some(Number(_, repr=Some(number))) else {
        raise InvalidInput(location, "expected a positive decimal UInt64")
      }
      HashMod(
        read_sources(fields, path),
        target,
        parse_modulus(number, location),
      )
    }
    Some(String("keepequal")) | Some(String("dropequal")) => {
      only_fields(fields, ["action", "source_labels", "target_label"], path)
      guard fields.get("target_label") is Some(String(target)) &&
        rule_label(target) else {
        raise InvalidInput(
          path + ".target_label",
          "expected an ordinary label, __tmp scratch label or __name__",
        )
      }
      EqualFilter(
        read_sources(fields, path),
        target,
        fields.get("action") is Some(String("keepequal")),
      )
    }
    Some(String("labeldrop")) | Some(String("labelkeep")) => {
      only_fields(fields, ["action", "regex"], path)
      let keep = fields.get("action") is Some(String("labelkeep"))
      let matcher = read_matcher(fields, path)
      require_metric_name(matcher, keep, path)
      if keep {
        LabelKeep(matcher)
      } else {
        LabelDrop(matcher)
      }
    }
    Some(String("keep")) | Some(String("drop")) => {
      only_fields(
        fields,
        ["action", "regex", "source_labels", "separator"],
        path,
      )
      let source = read_sources(fields, path)
      let matcher = read_matcher(fields, path)
      if fields.get("action") is Some(String("keep")) {
        Keep(source, matcher)
      } else {
        Drop(source, matcher)
      }
    }
    _ =>
      raise InvalidInput(
        path + ".action",
        "supported actions are keep, drop, keepequal, dropequal, labelmap, labeldrop, labelkeep, replace, lowercase, uppercase and hashmod",
      )
  }
}

///|
fn read_rules(value : Json?, path : String) -> Array[Rule] raise GateError {
  guard value is Some(Array(values)) && values.length() <= 64 else {
    raise InvalidInput(path, "expected an array of at most 64 ordered rules")
  }
  let rules = []
  for index, value in values {
    rules.push(read_rule(value, path + "[\{index}]"))
  }
  rules
}

///|
fn read_plan_fields(text : String) -> Map[String, Json] raise GateError {
  if text.length() > 131072 {
    reject("$", "plan exceeds 131072 UTF-16 code units")
  }
  let json = @json.parse(
    text,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  ) catch {
    error => raise InvalidInput("$", "invalid JSON: \{error}")
  }
  guard json is Object(fields) else {
    raise InvalidInput("$", "expected a plan object")
  }
  fields
}

///|
fn read_added_limit(fields : Map[String, Json]) -> Int32? raise GateError {
  match fields.get("max_added_series") {
    None => None
    value =>
      Some(read_series_limit(value, "$.max_added_series", FLEET_SERIES_LIMIT))
  }
}

///|
fn read_reassignment_limit(fields : Map[String, Json]) -> Int32 raise GateError {
  match fields.get("max_reassigned_series") {
    None => 0
    value =>
      read_series_limit(value, "$.max_reassigned_series", FLEET_SERIES_LIMIT)
  }
}

///|
fn valid_target_id(target : String) -> Bool {
  !target.is_empty() &&
  target.length() <= 128 &&
  target.trim().to_owned() == target
}

///|
fn read_target_limits(
  fields : Map[String, Json],
) -> Map[String, Int32] raise GateError {
  let limits = Map([])
  match fields.get("target_series_limits") {
    None => ()
    Some(Object(entries)) if entries.length() <= 32 => {
      let targets = entries.keys().collect()
      targets.sort()
      for target in targets {
        let path = "$.target_series_limits[" + Json(target).stringify() + "]"
        if !valid_target_id(target) {
          reject(
            path, "expected a target ID of 1 to 128 code units without surrounding whitespace",
          )
        }
        limits[target] = read_series_limit(
          entries.get(target),
          path,
          CAPTURE_SERIES_LIMIT,
        )
      }
    }
    _ =>
      reject(
        "$.target_series_limits", "expected an object with at most 32 target IDs",
      )
  }
  limits
}

///|
fn read_policy(
  fields : Map[String, Json],
) -> (Array[String], Int32) raise GateError {
  guard exact_count(fields.get("version"), 1) == Some(1) else {
    raise InvalidInput("$.version", "expected version 1")
  }
  let limit = read_series_limit(
    fields.get("max_series"),
    "$.max_series",
    FLEET_SERIES_LIMIT,
  )
  guard fields.get("required_metrics") is Some(Array(names)) &&
    names.length() <= 256 else {
    raise InvalidInput(
      "$.required_metrics", "expected an array of at most 256 metric names",
    )
  }
  let required = []
  for index, value in names {
    guard value is String(name) &&
      valid_name(name, metric=true) &&
      !required.contains(name) else {
      raise InvalidInput(
        "$.required_metrics[\{index}]",
        "expected a unique ASCII sample name",
      )
    }
    required.push(name)
  }
  required.sort()
  (required, limit)
}

///|
/// Read the version-1 JSON replay plan. Unsupported rules fail explicitly.
pub fn Plan::parse(text : String) -> Plan raise GateError {
  let fields = read_plan_fields(text)
  only_fields(
    fields,
    [
      "version", "baseline", "candidate", "required_metrics", "max_series", "max_added_series",
      "target_series_limits", "max_reassigned_series", "target_labels", "baseline_honor_labels",
      "candidate_honor_labels", "baseline_scrape_limits", "candidate_scrape_limits",
      "analyze_cardinality", "metric_limits", "required_series", "max_window_series",
      "capture_format", "explain_rules", "dynamic_targets",
    ],
    "$",
  )
  let (required, max_series) = read_policy(fields)
  {
    baseline: read_pipeline(fields, "baseline"),
    cardinality: read_cardinality(fields),
    capture_format: read_format(fields),
    dynamic_targets: policy_flag(fields, "dynamic_targets"),
    explain_rules: policy_flag(fields, "explain_rules"),
    max_window_series: read_window_limit(fields),
    metric_limits: read_metric_limits(fields),
    selectors: read_selectors(fields),
    target_labels: read_target_labels(fields),
    tracing: false,
    summary_only: false,
    candidate: read_pipeline(fields, "candidate"),
    required,
    max_series,
    max_added_series: read_added_limit(fields),
    max_reassigned_series: read_reassignment_limit(fields),
    target_series_limits: read_target_limits(fields),
  }
}
