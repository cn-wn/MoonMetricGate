///|
priv enum ReplacementPart {
  Text(String)
  Group(Int32)
}

///|
priv struct Replacement {
  source : SourceLabels
  matcher : @string.Regex
  target : String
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
    let mut group = 0
    while index < chars.length() && digit(chars[index]) {
      group = group * 10 + chars[index].to_int() - '0'.to_int()
      index += 1
      if index - start > 3 {
        reject(
          location, "numeric capture references can use at most three digits",
        )
      }
    }
    if index == start || (index - start > 1 && chars[start] == '0') {
      reject(
        location, "use $1 or ${1} for numeric captures and $$ for a literal dollar",
      )
    }
    if bracketed {
      if !(chars.get(index) is Some('}')) {
        reject(location, "missing closing brace after numeric capture")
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
    parts.push(Group(group))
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
  guard fields.get("target_label") is Some(String(target)) &&
    valid_name(target, metric=false) &&
    !target.has_prefix("__") else {
    raise InvalidInput(
      path + ".target_label",
      "expected a fixed ordinary label name",
    )
  }
  let template = match fields.get("replacement") {
    None => "$1"
    Some(String(text)) if text.length() <= 1024 => text
    _ =>
      raise InvalidInput(
        location, "replacement must be a string of at most 1024 UTF-16 code units",
      )
  }
  {
    source: read_sources(fields, path),
    matcher: read_matcher(fields, path),
    target,
    parts: read_parts(template, location),
    location,
  }
}

///|
fn Replacement::apply(
  self : Replacement,
  name : String,
  labels : Array[@om.Label],
) -> Array[@om.Label] raise GateError {
  let input = source_value(name, labels, self.source)
  guard self.matcher.execute(input) is Some(matched) else { return labels }
  let builder = StringBuilder()
  let mut written = 0
  for part in self.parts {
    let fragment : StringView = match part {
      Text(text) => text[:]
      Group(index) => matched.group(index).unwrap_or(""[:])
    }
    if fragment.length() > 4096 - written {
      reject(self.location, "expanded label exceeds 4096 UTF-16 code units")
    }
    written += fragment.length()
    builder.write_string(fragment.to_owned())
  }
  let updated = labels.filter(label => label.name != self.target)
  if written != 0 {
    updated.push(@om.Label::new(self.target, builder.to_string()))
    updated.sort_by((a, b) => a.name.compare(b.name))
  }
  updated
}
