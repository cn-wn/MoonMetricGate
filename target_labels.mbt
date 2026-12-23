///|
priv struct Pipeline {
  path : String
  rules : Array[Rule]
  honor : Bool
  limits : Map[String, Int32]
}

///|
fn read_pipeline(
  fields : Map[String, Json],
  side : String,
) -> Pipeline raise GateError {
  let key = side + "_honor_labels"
  let honor = match fields.get(key) {
    None | Some(False) => false
    Some(True) => true
    _ => raise InvalidInput("$." + key, "expected a boolean")
  }
  {
    path: "$." + side,
    rules: read_rules(fields.get(side), "$." + side),
    honor,
    limits: json_scrape_limits(fields, side),
  }
}

///|
fn read_target_labels(
  fields : Map[String, Json],
) -> Map[String, Array[@om.Label]] raise GateError {
  let result = Map([])
  guard fields.get("target_labels") is Some(value) else { return result }
  guard value is Object(targets) &&
    targets.length() > 0 &&
    targets.length() <= 32 else {
    raise InvalidInput(
      "$.target_labels", "supply labels for 1 to 32 named captures",
    )
  }
  let ids = targets.keys().collect()
  ids.sort()
  for id in ids {
    let path = "$.target_labels[" + Json(id).stringify() + "]"
    guard valid_target_id(id) &&
      targets[id] is Object(fields) &&
      fields.length() <= 128 else {
      raise InvalidInput(
        path, "expected a valid target ID with up to 128 labels",
      )
    }
    let names = fields.keys().collect()
    // Shorter conflicts are relocated first, including exported_ chains.
    names.sort_by((a, b) => {
      if a.length() == b.length() {
        a.compare(b)
      } else {
        a.length().compare(b.length())
      }
    })
    let labels = []
    for name in names {
      guard valid_name(name, metric=false) &&
        !name.has_prefix("__") &&
        fields[name] is String(text) &&
        !text.is_empty() &&
        text.length() <= 4096 else {
        raise InvalidInput(
          path + "[" + Json(name).stringify() + "]",
          "expected an ordinary label with 1 to 4096 UTF-16 code units",
        )
      }
      labels.push(@om.Label::new(name, text))
    }
    result[id] = labels
  }
  result
}

///|
fn Plan::check_label_context(
  self : Plan,
  targets : Array[String],
) -> Unit raise GateError {
  if self.target_labels.is_empty() {
    if self.baseline.honor != self.candidate.honor {
      reject(
        "$.target_labels", "honor_labels changed, provide target_labels and raw named captures",
      )
    }
    return
  }
  if targets.length() != self.target_labels.length() ||
    targets.any(id => !self.target_labels.contains(id)) {
    reject(
      "$.target_labels", "provide exactly one label map per --targets ID, using {} for no attached labels",
    )
  }
}

///|
fn merge_target_labels(
  series : Series,
  attached : Array[@om.Label],
  honor : Bool,
) -> Series raise GateError {
  if attached.is_empty() {
    return series
  }
  let values : Map[String, String] = Map([])
  for label in series.labels {
    values[label.name] = label.value
  }
  let conflicts = []
  for label in attached {
    if values.get(label.name) is Some(original) {
      if honor {
        continue
      }
      if !original.is_empty() {
        conflicts.push((label.name, original))
      }
    }
    values[label.name] = label.value
  }
  for (name, value) in conflicts {
    let mut key = name
    while !values.get(key).unwrap_or("").is_empty() {
      key = "exported_" + key
      if key.length() > 256 {
        reject(
          "target_labels", "exported_ conflict chain exceeds the 256-character label name limit",
        )
      }
    }
    values[key] = value
  }
  let labels = []
  for key, value in values {
    labels.push(@om.Label::new(key, value))
  }
  labels.sort_by((a, b) => a.name.compare(b.name))
  { name: series.name, labels, }
}
