///|
const CAPTURE_SERIES_LIMIT = 20000

///|
const FLEET_SERIES_LIMIT = 100000

///|
// JSON has already validated the syntax. Keep the significant digits and
// decimal scale separate so a rounded Double cannot turn a fraction into an int.
fn exact_count(value : Json?, maximum : Int32) -> Int32? {
  guard value is Some(Number(_, repr=Some(text))) else { return None }
  let mut coefficient = 0
  let mut zeros = 0
  let mut decimal = false
  let mut scale = 0
  let mut exponent = 0
  let mut in_exponent = false
  let mut negative_exponent = false
  for c in text {
    match c {
      'e' | 'E' => in_exponent = true
      '.' => decimal = true
      '-' => negative_exponent = in_exponent
      '+' => ()
      _ => {
        let d = c.to_int() - '0'.to_int()
        if in_exponent {
          // Larger exponents cannot be offset by the mantissa.
          if exponent <= text.length() + 6 {
            exponent = exponent * 10 + d
          }
        } else {
          if decimal {
            scale -= 1
          }
          if d == 0 {
            if coefficient != 0 {
              zeros += 1
            }
          } else {
            while zeros > 0 {
              coefficient *= 10
              if coefficient > maximum {
                return None
              }
              zeros -= 1
            }
            coefficient = coefficient * 10 + d
            if coefficient > maximum {
              return None
            }
          }
        }
      }
    }
  }
  if coefficient == 0 {
    return Some(0)
  }
  let power = scale +
    zeros +
    (if negative_exponent { -exponent } else { exponent })
  if text.has_prefix("-") || power < 0 {
    return None
  }
  for _ in 0..<power {
    coefficient *= 10
    if coefficient > maximum {
      return None
    }
  }
  Some(coefficient)
}

///|
fn read_series_limit(
  value : Json?,
  path : String,
  maximum : Int32,
) -> Int32 raise GateError {
  guard exact_count(value, maximum) is Some(n) else {
    raise InvalidInput(path, "expected an integer from 0 to \{maximum}")
  }
  n
}

///|
fn check_single_limit(n : Int32, path : String) -> Unit raise GateError {
  if n > CAPTURE_SERIES_LIMIT {
    reject(
      path, "single capture budgets cannot exceed 20000, use named targets for fleet budgets",
    )
  }
}
