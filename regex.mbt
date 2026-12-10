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
  for offset, char in pattern {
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
    } else {
      match char {
        '\\' => escape = true
        '[' => {
          in_class = true
          lowered.write_char(char)
        }
        ']' => {
          in_class = false
          lowered.write_char(char)
        }
        '{' | '}' if !in_class =>
          reject(
            location, "counted repetition is outside the supported regex subset",
          )
        '(' if !in_class => {
          let rest = pattern[offset + 1:]
          if rest.has_prefix("?") && !rest.has_prefix("?:") {
            reject(location, "unsupported group modifier, use (...) or (?:...)")
          }
          lowered.write_char(char)
        }
        _ => lowered.write_char(char)
      }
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
