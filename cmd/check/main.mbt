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
async fn run_captures(
  config : @gate.Plan,
  args : ArrayView[String],
  trace : Bool,
) -> @gate.Report {
  let plan = if trace { config.with_trace() } else { config }
  match args {
    ["--targets", .. files] => {
      if files.length() == 0 || files.length() > 64 || files.length() % 2 != 0 {
        raise FileError(
          "--targets", "supply 1 to 32 TARGET_ID CAPTURE.om pairs",
        )
      }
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
    [capture_path] => @gate.evaluate(plan, read_text(capture_path, 6291456))
    _ =>
      raise FileError(
        "arguments", "expected CAPTURE.om or --targets ID CAPTURE.om [ID CAPTURE.om ...]",
      )
  }
}

///|
async fn run(args : Array[String], trace : Bool) -> @gate.Report {
  match args {
    [
      _,
      "--prometheus",
      policy_path,
      baseline_path,
      candidate_path,
      job,
      .. captures,
    ] => {
      let policy = read_text(policy_path, 393216)
      let baseline = read_text(baseline_path, 3145728)
      let candidate = read_text(candidate_path, 3145728)
      run_captures(
        @gate.Plan::from_prometheus_yaml(policy, baseline, candidate, job~),
        captures,
        trace,
      )
    }
    [_, plan_path, .. captures] if plan_path != "--prometheus" =>
      run_captures(
        @gate.Plan::parse(read_text(plan_path, 393216)),
        captures,
        trace,
      )
    _ =>
      raise FileError(
        "arguments", "usage: moonmetricgate PLAN.json CAPTURES or --prometheus POLICY.json BASELINE.yml CANDIDATE.yml JOB CAPTURES",
      )
  }
}

///|
async fn main {
  let args = @env.args()
  if args is [_, "--help" | "-h"] {
    @stdio.stdout.write(
      (
        #|MoonMetricGate validates metric relabeling changes.
        #|
        #|  moonmetricgate PLAN.json CAPTURE.om
        #|  moonmetricgate PLAN.json --targets ID CAPTURE.om [ID CAPTURE.om ...]
        #|  moonmetricgate --prometheus POLICY.json BASELINE.yml CANDIDATE.yml JOB CAPTURES
        #|
        #|Prefix either mode with --lineage to include every source and both outputs.
        #|Use --trace instead to add every executed rule and intermediate identity.
        #|Exit codes: 0 pass, 1 blocked, 2 invalid input, 3 insufficient evidence.
        #|
      ),
    )
    return
  }
  let trace = args is [_, "--trace", ..]
  let detailed = trace || args is [_, "--lineage", ..]
  let result = run(if detailed { args[1:].to_owned() } else { args }, trace) catch {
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
  let json = if detailed { result.with_lineage() } else { result.to_json() }
  @stdio.stdout.write(json.stringify(indent=2) + "\n")
  @env.exit(
    match result.verdict {
      Pass => 0
      Block => 1
      Inconclusive => 3
    },
  )
}
