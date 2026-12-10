///|
suberror FileError {
  FileError(String, String)
}

///|
async fn read_text(path : String, max_bytes : Int32) -> String {
  let file = @fs.open(path, mode=ReadOnly) catch {
    _ => raise FileError(path, "could not open input file")
  }
  defer file.close()
  let output = @buffer.Buffer()
  while file.read_some(max_len=65536) is Some(bytes) {
    if output.length() + bytes.length() > max_bytes {
      raise FileError(path, "input exceeds \{max_bytes} bytes")
    }
    output.write_bytesview(bytes[:])
  }
  @utf8.decode(output.to_bytes(), ignore_bom=true) catch {
    _ => raise FileError(path, "expected UTF-8")
  }
}

///|
async fn main {
  guard @env.args() is [_, plan_path, capture_path] else {
    @stdio.stderr.write("Usage: moonmetricgate PLAN.json CAPTURE.om\n")
    @env.exit(2)
  }
  let result = try {
    let plan = @gate.Plan::parse(read_text(plan_path, 393216))
    @gate.evaluate(plan, read_text(capture_path, 6291456))
  } catch {
    @gate.InvalidInput(location, message) | FileError(location, message) => {
      let data : Json = { "location": Json(location), "error": Json(message) }
      @stdio.stderr.write(data.stringify() + "\n")
      @env.exit(2)
    }
    error => {
      @stdio.stderr.write("Input or output error: \{error}\n")
      @env.exit(2)
    }
  }
  @stdio.stdout.write(result.to_json().stringify(indent=2) + "\n")
  @env.exit(
    match result.verdict {
      Pass => 0
      Block => 1
      Inconclusive => 3
    },
  )
}
