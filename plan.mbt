///|
pub suberror GateError {
  InvalidInput(String, String)
}

///|
priv enum Rule {
  Keep(String, String)
  Drop(String, String)
  LabelDrop(String)
}

///|
/// Baseline and candidate rules applied independently to the same capture.
pub struct Plan {
  priv baseline : Array[Rule]
  priv candidate : Array[Rule]
  priv required : Array[String]
  priv max_series : Int32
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
fn literal(regex : String) -> Bool {
  if regex.length() > 1024 {
    return false
  }
  for char in regex {
    if char < ' ' ||
      char
      is ('.'
      | '^'
      | '$'
      | '*'
      | '+'
      | '?'
      | '('
      | ')'
      | '['
      | ']'
      | '{'
      | '}'
      | '|'
      | '\\') {
      return false
    }
  }
  true
}

///|
fn read_rule(value : Json, path : String) -> Rule raise GateError {
  guard value is Object(fields) else {
    raise InvalidInput(path, "expected a rule object")
  }
  guard fields.get("regex") is Some(String(regex)) && literal(regex) else {
    raise InvalidInput(
      path + ".regex",
      "supply an exact literal without regex metacharacters",
    )
  }
  match fields.get("action") {
    Some(String("labeldrop")) => {
      only_fields(fields, ["action", "regex"], path)
      if !valid_name(regex, metric=false) || regex.has_prefix("__") {
        raise InvalidInput(path + ".regex", "supply one ordinary label name")
      }
      LabelDrop(regex)
    }
    Some(String("keep")) | Some(String("drop")) => {
      only_fields(fields, ["action", "regex", "source_labels"], path)
      guard fields.get("source_labels") is Some(Array([String(label)])) &&
        valid_name(label, metric=false) &&
        (label == "__name__" || !label.has_prefix("__")) else {
        raise InvalidInput(
          path + ".source_labels",
          "supply exactly one ordinary label or __name__",
        )
      }
      if fields.get("action") is Some(String("keep")) {
        Keep(label, regex)
      } else {
        Drop(label, regex)
      }
    }
    _ =>
      raise InvalidInput(
        path + ".action",
        "supported actions are keep, drop and labeldrop",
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
/// Read the version-1 JSON replay plan. Unsupported rules fail explicitly.
pub fn Plan::parse(text : String) -> Plan raise GateError {
  if text.length() > 131072 {
    reject("$", "plan exceeds 131072 UTF-16 code units")
  }
  let json = @json.parse(text, reject_duplicate_keys=true) catch {
    error => raise InvalidInput("$", "invalid JSON: \{error}")
  }
  guard json is Object(fields) else {
    raise InvalidInput("$", "expected a plan object")
  }
  only_fields(
    fields,
    ["version", "baseline", "candidate", "required_metrics", "max_series"],
    "$",
  )
  guard fields.get("version") == Some(Json(1)) else {
    raise InvalidInput("$.version", "expected version 1")
  }
  guard fields.get("max_series") is Some(Number(limit, ..)) &&
    limit >= 0 &&
    limit <= 20000 &&
    limit == limit.to_int().to_double() else {
    raise InvalidInput("$.max_series", "expected an integer from 0 to 20000")
  }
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
  {
    baseline: read_rules(fields.get("baseline"), "$.baseline"),
    candidate: read_rules(fields.get("candidate"), "$.candidate"),
    required,
    max_series: limit.to_int(),
  }
}
