///|
priv enum ReplacementPart {
  Text(String)
  Group(Int32)
  NamedGroup(String)
}

///|
priv struct Replacement {
  source : SourceLabels
  matcher : @string.Regex
  target : Array[ReplacementPart]
  target_path : String
  parts : Array[ReplacementPart]
  location : String
}

///|
fn digit(char : Char) -> Bool {
  char >= '0' && char <= '9'
}

///|
fn read_parts(
  template : String,
  location : String,
) -> Array[ReplacementPart] raise GateError {
  let chars = template.iter().collect()
  let parts = []
  let mut literal = StringBuilder()
  let mut index = 0
  while index < chars.length() {
    if chars[index] != '$' {
      literal.write_char(chars[index])
      index += 1
      continue
    }
    index += 1
    if chars.get(index) is Some('$') {
      literal.write_char('$')
      index += 1
      continue
    }
    let bracketed = chars.get(index) is Some('{')
    if bracketed {
      index += 1
    }
    let start = index
    let reference = StringBuilder()
    while index < chars.length() &&
          (
            ascii_letter(chars[index]) ||
            digit(chars[index]) ||
            chars[index] == '_'
          ) {
      reference.write_char(chars[index])
      index += 1
    }
    if index == start {
      reject(
        location, "expected a named or numeric capture reference, or $$ for a literal dollar",
      )
    }
    if bracketed {
      if !(chars.get(index) is Some('}')) {
        reject(location, "missing closing brace after capture reference")
      }
      index += 1
    } else if chars.get(index) is Some(next) &&
      (ascii_letter(next) || next == '_' || next > '\u007f') {
      reject(location, "delimit a capture followed by text with braces")
    }
    let prefix = literal.to_string()
    if !prefix.is_empty() {
      parts.push(Text(prefix))
      literal = StringBuilder()
    }
    let name = reference.to_string()
    if digit(chars[start]) {
      let mut group = 0
      if name.length() > 3 || (name.length() > 1 && chars[start] == '0') {
        reject(
          location, "use braces to separate numeric captures from adjacent text",
        )
      }
      for char in name {
        if !digit(char) {
          reject(
            location, "use braces to separate numeric captures from adjacent text",
          )
        }
        group = group * 10 + char.to_int() - '0'.to_int()
      }
      parts.push(Group(group))
    } else {
      parts.push(NamedGroup(name))
    }
  }
  let suffix = literal.to_string()
  if !suffix.is_empty() {
    parts.push(Text(suffix))
  }
  parts
}

///|
fn read_replacement(
  fields : Map[String, Json],
  path : String,
) -> Replacement raise GateError {
  let location = path + ".replacement"
  only_fields(
    fields,
    [
      "action", "regex", "source_labels", "separator", "target_label", "replacement",
    ],
    path,
  )
  let target_path = path + ".target_label"
  guard fields.get("target_label") is Some(String(template)) &&
    template.length() <= 1024 else {
    raise InvalidInput(
      target_path, "expected a label template up to 1024 UTF-16 code units",
    )
  }
  let target = read_parts(template, target_path)
  if !template.contains("$") {
    check_destination(template, target_path)
  }
  for index, part in target {
    if part is Text(text) {
      for offset, c in text {
        if !(ascii_letter(c) ||
          c == '_' ||
          (digit(c) && (index > 0 || offset > 0))) {
          reject(target_path, "invalid literal in target label template")
        }
      }
    }
  }
  {
    source: read_sources(fields, path),
    matcher: read_matcher(fields, path),
    target,
    target_path,
    parts: replacement_parts(fields, location),
    location,
  }
}

///|
fn replacement_parts(
  fields : Map[String, Json],
  location : String,
) -> Array[ReplacementPart] raise GateError {
  let template = match fields.get("replacement") {
    None => "$1"
    Some(String(text)) if text.length() <= 1024 => text
    _ =>
      raise InvalidInput(
        location, "replacement must be a string of at most 1024 UTF-16 code units",
      )
  }
  read_parts(template, location)
}

///|
fn Replacement::apply(
  self : Replacement,
  name : String,
  labels : Array[@om.Label],
) -> Series raise GateError {
  let input = source_value(name, labels, self.source)
  guard self.matcher.execute(input) is Some(matched) else {
    return { name, labels, }
  }
  let target = expand_parts(self.target, matched, self.target_path)
  check_destination(target, self.target_path)
  let value = expand_parts(self.parts, matched, self.location)
  write_label({ name, labels, }, target, value, self.location)
}

///|
fn expand_parts(
  parts : Array[ReplacementPart],
  matched : @string.MatchResult,
  location : String,
) -> String raise GateError {
  let builder = StringBuilder()
  let mut written = 0
  for part in parts {
    let fragment : StringView = match part {
      Text(text) => text[:]
      Group(index) => matched.group(index).unwrap_or(""[:])
      NamedGroup(name) => matched.named_group(name).unwrap_or(""[:])
    }
    if fragment.length() > 4096 - written {
      reject(location, "expanded label exceeds 4096 UTF-16 code units")
    }
    written += fragment.length()
    builder.write_string(fragment.to_owned())
  }
  builder.to_string()
}

///|
fn write_label(
  series : Series,
  target : String,
  value : String,
  location : String,
) -> Series raise GateError {
  if target == "__name__" {
    if !valid_name(value, metric=true) {
      reject(
        location, "rewritten metric name must be a nonempty valid ASCII sample name",
      )
    }
    return { name: value, labels: series.labels, }
  }
  { name: series.name, labels: set_label(series.labels, target, value), }
}

///|
fn set_label(
  labels : Array[@om.Label],
  target : String,
  value : String,
) -> Array[@om.Label] {
  let updated = labels.filter(label => label.name != target)
  if !value.is_empty() {
    updated.push(@om.Label::new(target, value))
    updated.sort_by((a, b) => a.name.compare(b.name))
  }
  updated
}
