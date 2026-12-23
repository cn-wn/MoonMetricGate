///|
fn read_format(fields : Map[String, Json]) -> String raise GateError {
  match fields.get("capture_format") {
    None | Some(String("openmetrics-1.0")) => "openmetrics-1.0"
    Some(String("prometheus-0.0.4")) => "prometheus-0.0.4"
    _ =>
      raise InvalidInput(
        "$.capture_format", "choose openmetrics-1.0 or prometheus-0.0.4",
      )
  }
}

///|
// Retry only classic samples. The outermost braces delimit the label set
// on supported rows, so quoted commas and braces need no rewriting.
fn classic_retry(row : StringView) -> String? {
  guard row.find("{") is Some(left) else { return None }
  guard row.rev_find("}") is Some(right) && right > left else { return None }
  let name = row[:left].trim_end(chars=" \t")
  let body = row[left + 1:right].trim_end(chars=" \t")
  if body.has_suffix(",") {
    let labels = body[:body.length() - 1]
    guard labels.trim_end(chars=" \t").has_suffix("\"") else { return None }
    return Some("\{name}{\{labels}\{row[right:]}")
  }
  guard name.length() < left else { return None }
  Some("\{name}\{row[left:]}")
}

///|
// Preserve wire sample names (especially counters). HELP and TYPE are
// metadata, never instructions to rename a sample or infer its labels.
fn classic_capture(text : String) -> Array[Series] raise GateError {
  if !text.has_suffix("\n") {
    reject("capture", "classic text must end with a newline")
  }
  let seen : Set[String] = Set([])
  let typed : Set[String] = Set([])
  let help : Set[String] = Set([])
  let names : Set[String] = Set([])
  let rows = []
  let mut line = 0
  for raw in text.split("\n") {
    line += 1
    let path = "capture:\{line}"
    let row = raw.trim()
    if row.is_empty() {
      continue
    }
    if row.has_prefix("#") {
      let words = row[1:]
        .trim()
        .to_owned()
        .replace_all(old="\t", new=" ")
        .split(" ")
        .filter(s => !s.is_empty())
        .collect()
      match words {
        ["HELP", name, ..] if valid_name(name.to_owned(), metric=true) &&
          !help.contains(name.to_owned()) => set_insert(help, name.to_owned())
        [
          "TYPE",
          name,
          "counter"
          | "gauge"
          | "untyped"
          | "summary"
          | "histogram",
        ] => {
          let key = name.to_owned()
          if !valid_name(key, metric=true) ||
            typed.contains(key) ||
            names.contains(key) {
            reject(path, "expected one TYPE before samples for " + key)
          }
          set_insert(typed, key)
        }
        ["TYPE" | "HELP", ..] =>
          reject(path, "invalid or duplicate classic metadata")
        ["EOF" | "UNIT", ..] =>
          reject(
            path, "OpenMetrics directive in classic text, check capture_format",
          )
        _ => ()
      }
      continue
    }
    if rows.length() == CAPTURE_SERIES_LIMIT {
      reject(path, "capture exceeds 20000 series")
    }
    let sample = match @om.parse_sample_line(row, line~) {
      Ok(s) => s
      Err(e) => {
        let failure = InvalidInput(
          path + ":\{e.column}",
          "invalid classic sample",
        )
        guard classic_retry(row) is Some(retry) else { raise failure }
        guard @om.parse_sample_line(retry[:], line~) is Ok(parsed) else {
          raise failure
        }
        parsed
      }
    }
    if !valid_name(sample.name, metric=true) ||
      sample.timestamp is Some(_) ||
      sample.exemplar is Some(_) {
      reject(path, "expected an ASCII sample without timestamp or exemplar")
    }
    set_insert(names, sample.name)
    let labels = sample.labels.copy()
    labels.sort_by((a, b) => a.name.compare(b.name))
    for i, label in labels {
      if !valid_name(label.name, metric=false) ||
        label.name.has_prefix("__") ||
        (i > 0 && labels[i - 1].name == label.name) {
        reject(path, "expected unique ordinary ASCII labels")
      }
    }
    let key = series_key(sample.name, labels)
    if seen.contains(key) {
      reject(path, "duplicate input series identity")
    }
    set_insert(seen, key)
    rows.push({ name: sample.name, labels, })
  }
  if rows.is_empty() {
    reject("capture", "expected at least one classic sample")
  }
  rows
}
