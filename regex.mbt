///|
fn counted_factor(
  bounds : StringView,
  location : String,
) -> Int32 raise GateError {
  let mut lower = 0
  let mut upper = 0
  let mut lower_digits = 0
  let mut upper_digits = 0
  let mut comma = false
  for char in bounds {
    match char {
      '}' => {
        if lower_digits == 0 || (comma && upper_digits > 0 && upper < lower) {
          reject(location, "invalid counted repetition bounds")
        }
        return if !comma {
          lower
        } else if upper_digits == 0 {
          lower + 1
        } else {
          upper
        }
      }
      ',' if !comma => comma = true
      '0'..<='9' => {
        let value = char.to_int() - '0'.to_int()
        if comma {
          upper = upper * 10 + value
          upper_digits += 1
        } else {
          lower = lower * 10 + value
          lower_digits += 1
        }
        if lower > 256 || upper > 256 {
          reject(location, "counted repetition bounds must be at most 256")
        }
      }
      _ => reject(location, "expected {n}, {n,} or {n,m}")
    }
  }
  raise InvalidInput(location, "unterminated counted repetition")
}

///|
/// Compile the common Prometheus and MoonBit regex subset as a full match.
fn compile_matcher(
  pattern : String,
  location : String,
) -> @string.Regex raise GateError {
  if pattern.length() > 1024 {
    reject(location, "regex exceeds 1024 UTF-16 code units")
  }
  let lowered = StringBuilder()
  let mut escape = false
  let mut in_class = false
  let mut in_count = false
  let parents : Array[(Int32, Int32)] = []
  let mut cost = 0
  let mut atom = 0
  for offset, char in pattern {
    if in_count {
      lowered.write_char(char)
      in_count = char != '}'
      continue
    }
    if escape {
      match char {
        'd' | 'D' | 'w' | 'W' | 's' | 'S' => {
          if in_class {
            reject(
              location, "use explicit ranges for shorthand classes inside brackets",
            )
          }
          lowered.write_string(
            match char {
              'd' => "[0-9]"
              'D' => "[^0-9]"
              'w' => "[A-Za-z0-9_]"
              'W' => "[^A-Za-z0-9_]"
              's' => "[ \\t\\n\\r\\f]"
              _ => "[^ \\t\\n\\r\\f]"
            },
          )
        }
        '.'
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
        | '\\'
        | '-'
        | 't'
        | 'n'
        | 'r'
        | 'f'
        | 'v' => {
          lowered.write_char('\\')
          lowered.write_char(char)
        }
        _ => reject(location, "unsupported regex escape at offset \{offset}")
      }
      escape = false
      if !in_class {
        cost += atom
        atom = 1
      }
    } else {
      match char {
        '\\' => escape = true
        '[' => {
          in_class = true
          lowered.write_char(char)
        }
        ']' => {
          if in_class {
            cost += atom
            atom = 1
          }
          in_class = false
          lowered.write_char(char)
        }
        '{' if !in_class => {
          atom *= counted_factor(pattern[offset + 1:], location)
          in_count = true
          lowered.write_char(char)
        }
        '(' if !in_class => {
          let rest = pattern[offset + 1:]
          if rest.has_prefix("?") && !rest.has_prefix("?:") {
            reject(location, "unsupported group modifier, use (...) or (?:...)")
          }
          parents.push((cost, atom))
          cost = 0
          atom = 0
          lowered.write_char(char)
        }
        ')' if !in_class => {
          if parents.pop() is Some((outer, previous)) {
            atom = cost + atom + 2
            cost = outer + previous
          }
          lowered.write_char(char)
        }
        '*' | '+' | '?' if !in_class => {
          atom += 2
          lowered.write_char(char)
        }
        _ => {
          if !in_class {
            cost += atom
            atom = 1
          }
          lowered.write_char(char)
        }
      }
    }
    if cost + atom > 8192 {
      reject(location, "expanded regex exceeds the replay complexity limit")
    }
  }
  if escape {
    reject(location, "regex ends with an incomplete escape")
  }
  let regex = lowered.to_string()
  try {
    // Validate the standalone pattern before enclosing its alternation.
    @string.Regex(regex) |> ignore
    @string.Regex("^(?:" + regex + ")$")
  } catch {
    _ => raise InvalidInput(location, "invalid regular expression")
  }
}
