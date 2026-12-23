///|
priv struct YamlFields {
  values : Map[String, Json]
  mut key : String?
}

///|
priv enum YamlFrame {
  Sequence(Array[Json], Int32)
  Mapping(YamlFields, Int32)
}

///|
priv struct PrometheusYaml {
  documents : Array[Json]
  frames : Array[YamlFrame]
  anchors : Map[Int32, Json]
  mut events : Int32
}

///|
fn PrometheusYaml::append(
  self : PrometheusYaml,
  node : Json,
  anchor : Int32,
  mark : @yaml.Marker,
) -> Unit raise @yaml.YamlError {
  if anchor != 0 {
    self.anchors[anchor] = node
  }
  match self.frames.last() {
    None => self.documents.push(node)
    Some(Sequence(items, _)) => items.push(node)
    Some(Mapping(fields, _)) =>
      match fields.key {
        None => {
          guard node is String(key) else {
            raise @yaml.YamlError(mark~, info="expected a scalar mapping key")
          }
          if key == "<<" {
            raise @yaml.YamlError(
              mark~,
              info="YAML merge keys require an expanded configuration",
            )
          }
          if fields.values.contains(key) {
            raise @yaml.YamlError(mark~, info="duplicate mapping key: \{key}")
          }
          fields.key = Some(key)
        }
        Some(key) => {
          fields.values[key] = node
          fields.key = None
        }
      }
  }
}

///|
impl @yaml.MarkedEventReceiver for PrometheusYaml with fn on_event(
  self,
  event,
  mark,
) {
  self.events += 1
  if self.events > 65536 || self.frames.length() > 64 {
    raise @yaml.YamlError(mark~, info="YAML exceeds event or nesting limit")
  }
  match event {
    DocumentStart => self.anchors.clear()
    Scalar(value~, style~, id~, tag~) => {
      if tag is Some(tag) &&
        !(tag.handle == "tag:yaml.org,2002:" && tag.suffix == "str") {
        raise @yaml.YamlError(mark~, info="unsupported explicit YAML tag")
      }
      let scalar : Json = if tag is None &&
        style is Plain &&
        (
          value == "" ||
          value == "~" ||
          value == "null" ||
          value == "Null" ||
          value == "NULL"
        ) {
        Json::null()
      } else {
        Json(value)
      }
      self.append(scalar, id, mark)
    }
    Alias(id~) => {
      guard self.anchors.get(id) is Some(value) else {
        raise @yaml.YamlError(mark~, info="unresolved or recursive YAML alias")
      }
      self.append(value, 0, mark)
    }
    SequenceStart(id~, tag~) => {
      if tag is Some(_) {
        raise @yaml.YamlError(
          mark~,
          info="unsupported explicit YAML collection tag",
        )
      }
      self.frames.push(Sequence([], id))
    }
    MappingStart(id~, tag~) => {
      if tag is Some(_) {
        raise @yaml.YamlError(
          mark~,
          info="unsupported explicit YAML collection tag",
        )
      }
      self.frames.push(Mapping({ values: Map([]), key: None, }, id))
    }
    SequenceEnd | MappingEnd =>
      match self.frames.pop() {
        Some(Sequence(items, anchor)) =>
          self.append(Json::array(items), anchor, mark)
        Some(Mapping(fields, anchor)) =>
          self.append(Json::object(fields.values), anchor, mark)
        None =>
          raise @yaml.YamlError(mark~, info="unexpected end of YAML collection")
      }
    _ => ()
  }
}

///|
fn read_prometheus_pipeline(
  text : String,
  side : String,
  job : String,
) -> Pipeline raise GateError {
  if text.length() > 1048576 {
    reject(side, "Prometheus YAML exceeds 1048576 UTF-16 code units")
  }
  let reader : PrometheusYaml = {
    documents: [],
    frames: [],
    anchors: Map([]),
    events: 0,
  }
  let parser = @yaml.Parser(text)
  parser.keep_tags(true)
  parser.load(reader, true) catch {
    @yaml.YamlError(mark~, info~) =>
      raise InvalidInput(side + ":\{mark.line}:\{mark.col + 1}", info)
  }
  guard reader.documents is [{ "scrape_configs": Array(configs), .. }] else {
    raise InvalidInput(
      side + ".scrape_configs",
      "expected one Prometheus YAML document with inline scrape_configs",
    )
  }
  let mut selected = None
  let limits = Map([])
  if reader.documents[0] is { "global": global, .. } {
    match global {
      Object(fields) =>
        load_scrape_limits(limits, fields, side + ".global", true)
      Null => ()
      _ => reject(side + ".global", "expected global settings")
    }
  }
  let mut honor = false
  let mut rule_path = ""
  for index, config in configs {
    let path = side + ".scrape_configs[\{index}]"
    guard config is { "job_name": String(name), .. } else {
      raise InvalidInput(path + ".job_name", "expected a scrape job name")
    }
    if name == job {
      if selected is Some(_) {
        reject(path + ".job_name", "duplicate selected scrape job")
      }
      if config is Object(fields) {
        load_scrape_limits(limits, fields, path, true)
        honor = match fields.get("honor_labels") {
          None | Some(Null) => false
          Some(String(text)) =>
            match text.to_lower() {
              "true" | "on" | "yes" | "y" => true
              "false" | "off" | "no" | "n" => false
              _ =>
                raise InvalidInput(
                  path + ".honor_labels",
                  "expected a YAML boolean",
                )
            }
          _ =>
            raise InvalidInput(
              path + ".honor_labels",
              "expected a YAML boolean",
            )
        }
        selected = Some(
          fields.get("metric_relabel_configs").unwrap_or(Json::null()),
        )
        rule_path = path + ".metric_relabel_configs"
      }
    }
  }
  let rules = match selected {
    None =>
      raise InvalidInput(
        side + ".scrape_configs",
        "inline job \{job} was not found",
      )
    Some(Null) => []
    Some(Array(items)) if items.length() <= 64 => {
      let rules = []
      for index, item in items {
        let path = rule_path + "[\{index}]"
        guard item is Object(fields) else {
          raise InvalidInput(path, "expected a metric relabeling rule mapping")
        }
        let parameters = fields.copy()
        if !parameters.contains("action") {
          parameters["action"] = Json("replace")
        } else if parameters["action"] is String(action) {
          parameters["action"] = Json(action.to_lower())
        }
        if parameters.get("action") is Some(String("hashmod")) &&
          parameters.get("modulus") is Some(String(number)) {
          parameters["modulus"] = @json.parse(number, preserve_number_repr=true) catch {
            _ =>
              raise InvalidInput(
                path + ".modulus",
                "expected a positive decimal UInt64",
              )
          }
        }
        rules.push(read_rule(Json::object(parameters), path))
      }
      rules
    }
    _ =>
      raise InvalidInput(
        rule_path, "expected a sequence of at most 64 metric relabeling rules",
      )
  }
  { rules, honor, limits, path: rule_path, }
}

///|
/// Use the metric relabeling rules for an inline scrape job in two Prometheus YAML files.
/// The policy JSON supplies version, required_metrics, and max_series.
pub fn Plan::from_prometheus_yaml(
  policy : String,
  baseline : String,
  candidate : String,
  job~ : String,
) -> Plan raise GateError {
  if job.is_empty() {
    reject("job", "supply an inline scrape job name")
  }
  let fields = read_plan_fields(policy)
  only_fields(
    fields,
    [
      "version", "required_metrics", "max_series", "max_added_series", "target_series_limits",
      "max_reassigned_series", "target_labels", "analyze_cardinality", "metric_limits",
      "required_series", "max_window_series", "capture_format", "explain_rules",
      "dynamic_targets",
    ],
    "$",
  )
  let (required, max_series) = read_policy(fields)
  {
    baseline: read_prometheus_pipeline(baseline, "baseline", job),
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
    candidate: read_prometheus_pipeline(candidate, "candidate", job),
    required,
    max_series,
    max_added_series: read_added_limit(fields),
    max_reassigned_series: read_reassignment_limit(fields),
    target_series_limits: read_target_limits(fields),
  }
}
