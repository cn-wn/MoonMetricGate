///|
fn Plan::for_targets(
  self : Plan,
  names : Array[String],
  path : String,
) -> Plan raise GateError {
  if !self.dynamic_targets || self.target_labels.is_empty() {
    return self
  }
  let labels = Map([])
  for name in names {
    guard self.target_labels.get(name) is Some(values) else {
      raise InvalidInput(path + ".target_labels", "missing labels for " + name)
    }
    labels[name] = values
  }
  { ..self, target_labels: labels, }
}

///|
// Empty string marks ambiguous ownership. Valid target IDs cannot be empty.
fn owner_index(
  rows : Array[SeriesRoute],
  candidate : Bool,
) -> Map[String, String] {
  let owners = Map([])
  for row in rows {
    let key = if candidate { row.candidate } else { row.baseline }
    if key is Some(output) && row.target is Some(id) {
      owners[output] = if owners.contains(output) { "" } else { id }
    }
  }
  owners
}

///|
fn handoffs(
  before : Map[String, String],
  after : Map[String, String],
  compact : Bool,
) -> Json {
  let keys = []
  let mut count = 0
  for key, id in after {
    if !id.is_empty() &&
      before.get(key) is Some(old) &&
      !old.is_empty() &&
      old != id {
      count += 1
      if !compact {
        keys.push(key)
      }
    }
  }
  if compact {
    return { "count": Json(count) }
  }
  keys.sort()
  let events : Array[Json] = []
  for key in keys {
    events.push({
      "output": Json(key),
      "from": Json(before[key]),
      "to": Json(after[key]),
    })
  }
  { "count": Json(count), "events": Json(events) }
}
