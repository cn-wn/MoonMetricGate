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
async fn run(args : Array[String]) -> @gate.Report {
  match args {
    [_, plan_path, "--targets", .. files] => {
      if files.length() == 0 || files.length() > 64 || files.length() % 2 != 0 {
        raise FileError(
          "--targets", "supply 1 to 32 TARGET_ID CAPTURE.om pairs",
        )
      }
      let plan = @gate.Plan::parse(read_text(plan_path, 393216))
      let captures = []
      let mut total_units = 0
      for index = 0; index < files.length(); index = index + 2 {
        let target = files[index]
        let capture = read_text(files[index + 1], 6291456)
        total_units += capture.length()
        if total_units > 8388608 {
          raise FileError(
            "--targets", "combined captures exceed 8388608 UTF-16 code units",
          )
        }
        captures.push((target, capture))
      }
      @gate.evaluate_targets(plan, captures)
    }
    [_, plan_path, capture_path] => {
      let plan = @gate.Plan::parse(read_text(plan_path, 393216))
      @gate.evaluate(plan, read_text(capture_path, 6291456))
    }
    _ =>
      raise FileError(
        "arguments", "usage: moonmetricgate PLAN.json CAPTURE.om or PLAN.json --targets ID CAPTURE.om [ID CAPTURE.om ...]",
      )
  }
}

///|
async fn main {
  let result = run(@env.args()) catch {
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
