///|
priv struct LabelMapping {
  matcher : @string.Regex
  parts : Array[ReplacementPart]
  location : String
}

///|
fn read_labelmap(
  fields : Map[String, Json],
  path : String,
) -> LabelMapping raise GateError {
  only_fields(fields, ["action", "regex", "replacement"], path)
  let location = path + ".replacement"
  {
    matcher: read_matcher(fields, path),
    parts: replacement_parts(fields, location),
    location,
  }
}

///|
fn check_destination(name : String, location : String) -> Unit raise GateError {
  if !valid_name(name, metric=false) ||
    (name.has_prefix("__") && name != "__name__") {
    reject(
      location, "expected an ordinary ASCII label name or __name__ after expansion",
    )
  }
}

///|
// Match the labels visible at rule entry. Newly copied names become sources
// only in later rules. Reject ambiguous writes instead of relying on map order.
fn LabelMapping::apply(
  self : LabelMapping,
  series : Series,
) -> Series raise GateError {
  let writes : Map[String, String] = Map([])
  let values : Map[String, String] = Map([])
  fn copy_label(source : String, value : String) -> Unit raise GateError {
    if self.matcher.execute(source) is Some(matched) {
      let target = expand_parts(self.parts, matched, self.location)
      check_destination(target, self.location)
      if writes.get(target) is Some(previous) && previous != value {
        reject(
          self.location,
          "multiple sources write different values to " +
          target +
          ", narrow the labelmap regex",
        )
      }
      writes[target] = value
    }
  }
  copy_label("__name__", series.name)
  for label in series.labels {
    values[label.name] = label.value
    if !label.value.is_empty() {
      copy_label(label.name, label.value)
    }
  }
  let mut name = series.name
  for target, value in writes {
    if target == "__name__" {
      if !valid_name(value, metric=true) {
        reject(
          self.location,
          "mapped metric name must be a valid ASCII sample name",
        )
      }
      name = value
    } else {
      values[target] = value
    }
  }
  if values.length() > 4096 {
    reject(self.location, "labelmap output exceeds 4096 labels")
  }
  let labels = []
  let mut size = 0
  for key, value in values {
    size += key.length() + value.length()
    if size > 2097152 {
      reject(self.location, "labelmap output exceeds 2097152 UTF-16 code units")
    }
    labels.push(@om.Label::new(key, value))
  }
  labels.sort_by((a, b) => a.name.compare(b.name))
  { name, labels, }
}
