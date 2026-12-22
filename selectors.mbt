///|
priv enum Predicate {
  Exact(String)
  Pattern(@string.Regex)
}

///|
priv struct Selector {
  index : Int32
  metric : String
  target : String?
  predicates : Map[String, Predicate]
}

///|
fn read_selectors(
  fields : Map[String, Json],
) -> Array[Selector] raise GateError {
  guard fields.get("required_series") is Some(value) else { return [] }
  guard value is Array(items) && items.length() <= 128 else {
    raise InvalidInput(
      "$.required_series", "expected up to 128 series selectors",
    )
  }
  let result = []
  for index, item in items {
    let path = "$.required_series[\{index}]"
    guard item is Object(settings) else {
      raise InvalidInput(path, "expected a selector object")
    }
    only_fields(settings, ["metric", "labels", "regex", "target"], path)
    guard settings.get("metric") is Some(String(metric)) &&
      valid_name(metric, metric=true) else {
      raise InvalidInput(path + ".metric", "expected an ASCII sample name")
    }
    let target = match settings.get("target") {
      None => None
      Some(String(id)) if valid_target_id(id) => Some(id)
      _ => raise InvalidInput(path + ".target", "expected a target ID")
    }
    let predicates : Map[String, Predicate] = Map([])
    for field in ["labels", "regex"] {
      guard settings.get(field) is Some(part) else { continue }
      let section = path + "." + field
      guard part is Object(labels) else {
        raise InvalidInput(section, "expected a label map")
      }
      let keys = labels.keys().collect()
      keys.sort()
      for name in keys {
        let location = section + "[" + Json(name).stringify() + "]"
        guard valid_name(name, metric=false) &&
          !name.has_prefix("__") &&
          !predicates.contains(name) &&
          labels[name] is String(text) &&
          text.length() <= 4096 else {
          raise InvalidInput(
            location, "expected one string condition per ordinary label, up to 4096 code units",
          )
        }
        predicates[name] = if field == "regex" {
          Pattern(compile_matcher(text, location))
        } else {
          Exact(text)
        }
      }
    }
    if predicates.length() > 16 || (predicates.is_empty() && target is None) {
      reject(path, "provide a target or label conditions, up to 16 conditions")
    }
    result.push({ index, metric, target, predicates, })
  }
  result
}

///|
priv struct Evidence {
  selector : Selector
  mut observed : Bool
  mut witness : String?
}

///|
fn selector_index(selectors : Array[Selector]) -> Map[String, Array[Evidence]] {
  let result = Map([])
  for selector in selectors {
    let item : Evidence = { selector, observed: false, witness: None, }
    match result.get(selector.metric) {
      None => result[selector.metric] = [item]
      Some(items) => items.push(item)
    }
  }
  result
}

///|
fn Selector::matches(self : Selector, row : Series, target : String?) -> Bool {
  if self.target is Some(_) && self.target != target {
    return false
  }
  for label, condition in self.predicates {
    let value = label_value(row.name, row.labels, label)
    match condition {
      Exact(text) => if text != value { return false }
      Pattern(regex) => if regex.execute(value) is None { return false }
    }
  }
  true
}

///|
fn Inventory::observe_selector(
  self : Inventory,
  row : Series,
  target : String?,
  destination : String?,
) -> Unit {
  guard self.evidence.get(row.name) is Some(items) else { return }
  for item in items {
    if destination is None && item.observed {
      continue
    }
    if destination is Some(key) && item.witness is Some(prior) && prior <= key {
      continue
    }
    if item.selector.matches(row, target) {
      match destination {
        None => item.observed = true
        Some(_) => item.witness = destination
      }
    }
  }
}

///|
fn Analysis::check_selectors(
  self : Analysis,
  data : Map[String, Json],
) -> (Bool, Bool) {
  let rows : Array[(Int32, Json)] = []
  let mut missing = false
  let mut unseen = false
  for metric, old in self.old.evidence {
    let current = self.current.evidence[metric]
    for i, before in old {
      let after = current[i]
      let observed = before.observed || after.observed
      let status = if after.witness is Some(_) {
        "present"
      } else if observed || before.witness is Some(_) {
        missing = true
        "missing"
      } else {
        unseen = true
        "unobserved"
      }
      let selector = before.selector
      rows.push(
        (
          selector.index,
          {
            "index": Json(selector.index),
            "metric": Json(metric),
            "target": optional_text(selector.target),
            "observed_before_rules": Json(observed),
            "baseline": optional_text(before.witness),
            "candidate": optional_text(after.witness),
            "status": Json(status),
          },
        ),
      )
    }
  }
  if !rows.is_empty() {
    rows.sort_by((a, b) => a.0.compare(b.0))
    data["series_checks"] = Json(rows.map(pair => pair.1))
  }
  (missing, unseen)
}
