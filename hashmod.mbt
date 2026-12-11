///|
fn parse_modulus(text : String, path : String) -> UInt64 raise GateError {
  let mut value = 0UL
  for char in text {
    if !digit(char) {
      reject(path, "expected a positive decimal UInt64")
    }
    let next = (char.to_int() - '0'.to_int()).to_uint64()
    if value > (18446744073709551615UL - next) / 10UL {
      reject(path, "modulus exceeds UInt64")
    }
    value = value * 10UL + next
  }
  if value == 0UL {
    reject(path, "modulus must be greater than zero")
  }
  value
}

///|
fn hash_shard(value : String, modulus : UInt64) -> String {
  let digest = @crypto.md5(@utf8.encode(value))
  let mut number = 0UL
  for index in 8..<16 {
    number = (number << 8) | digest[index].to_uint64()
  }
  (number % modulus).to_string()
}
