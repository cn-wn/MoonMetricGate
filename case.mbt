///|
// Simple case mapping is scalar by scalar, with no locale or context rules.
fn mapped_char(c : Char, ranges : Array[(Int32, Int32, Int32, Int32)]) -> Char {
  let n = c.to_int()
  let mut lo = 0
  let mut hi = ranges.length()
  while lo < hi {
    let mid = (lo + hi) / 2
    let (start, end, step, delta) = ranges[mid]
    if n < start {
      hi = mid
    } else if n > end {
      lo = mid + 1
    } else {
      if (n - start) % step == 0 {
        return (n + delta).to_char().unwrap()
      }
      return c
    }
  }
  c
}

///|
fn convert_case(
  value : String,
  upper : Bool,
  location : String,
) -> String raise GateError {
  let out = StringBuilder()
  let ranges = if upper { upper_ranges } else { lower_ranges }
  let mut written = 0
  for c in value {
    let mapped = mapped_char(c, ranges)
    written += if mapped.to_int() > 65535 { 2 } else { 1 }
    if written > 4096 {
      reject(location, "case conversion exceeds 4096 UTF-16 code units")
    }
    out.write_char(mapped)
  }
  out.to_string()
}
