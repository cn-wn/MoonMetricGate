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
priv enum Outcome {
  Single(@gate.Report)
  History(@gate.WindowReport)
}

///|
async fn read_windows(plan : @gate.Plan, files : ArrayView[String]) -> Outcome {
  if files.length() < 6 ||
    files.length() > 64 * 32 * 3 ||
    files.length() % 3 != 0 {
    raise FileError(
      "--windows", "supply WINDOW_ID TARGET_ID CAPTURE.om triples for 2 to 64 windows",
    )
  }
  let stream = @gate.WindowStream::new(plan)
  let mut group = []
  let mut total = 0
  for i = 0; i < files.length(); i = i + 3 {
    let id = files[i]
    let target = files[i + 1]
    if group.length() == 32 {
      raise FileError(id, "at most 32 targets per window")
    }
    let text = read_text(files[i + 2], 6291456)
    total += text.length()
    if total > 8388608 {
      raise FileError(
        "--windows", "combined captures exceed 8388608 UTF-16 code units",
      )
    }
    group.push((target, text))
    if i + 3 == files.length() || files[i + 3] != id {
      stream.push(id, group) |> ignore
      group = []
    }
  }
  History(stream.snapshot())
}

///|
async fn run_captures(
  config : @gate.Plan,
  args : ArrayView[String],
  trace : Bool,
  compact : Bool,
) -> Outcome {
  let plan = if trace {
    config.with_trace()
  } else if compact {
    config.with_summary()
  } else {
    config
  }
  match args {
    ["--windows", .. files] => read_windows(plan, files)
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
      Single(@gate.evaluate_targets(plan, captures))
    }
    [capture_path] =>
      Single(@gate.evaluate(plan, read_text(capture_path, 6291456)))
    _ =>
      raise FileError(
        "arguments", "expected CAPTURE.om, --targets ID FILE pairs or --windows WINDOW ID FILE triples",
      )
  }
}

///|
async fn run(args : Array[String], trace : Bool, compact : Bool) -> Outcome {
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
        compact,
      )
    }
    [_, plan_path, .. captures] if plan_path != "--prometheus" =>
      run_captures(
        @gate.Plan::parse(read_text(plan_path, 393216)),
        captures,
        trace,
        compact,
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
        #|  moonmetricgate PLAN.json --windows WINDOW ID FILE WINDOW ID FILE [...]
        #|  moonmetricgate --prometheus POLICY.json BASELINE.yml CANDIDATE.yml JOB CAPTURES
        #|
        #|Prefix either mode with --lineage to include every source and both outputs.
        #|Use --trace instead to add every executed rule and intermediate identity.
        #|Use --summary instead for counts without per-output change lists.
        #|Use --redact alone to emit aggregate counts and generic input errors.
        #|Use --github for redacted output plus GitHub Actions step files.
        #|Exit codes: 0 pass, 1 blocked, 2 invalid input, 3 insufficient evidence.
        #|
      ),
    )
    return
  }
  let trace = args is [_, "--trace", ..]
  let detailed = trace || args is [_, "--lineage", ..]
  let github = args is [_, "--github", ..]
  let redact = github || args is [_, "--redact", ..]
  let compact = redact || args is [_, "--summary", ..]
  let result = run(
    if detailed || compact {
      args[1:].to_owned()
    } else {
      args
    },
    trace,
    compact,
  ) catch {
    _ if redact => {
      if github {
        github_result(None)
      }
      @stdio.stderr.write(
        "{\"redacted\":true,\"error\":\"invalid input or I/O failure; inspect privately\"}\n",
      )
      @env.exit(2)
    }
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
  if github {
    github_result(Some(result))
  }
  let (json, verdict) = match result {
    Single(report) if redact => (report.redacted(), report.verdict)
    History(history) if redact => (history.redacted(), history.verdict)
    Single(report) =>
      (
        if detailed {
          report.with_lineage()
        } else {
          report.to_json()
        },
        report.verdict,
      )
    History(history) => (history.to_json(lineage=detailed), history.verdict)
  }
  @stdio.stdout.write(json.stringify(indent=2) + "\n")
  @env.exit(
    match verdict {
      Pass => 0
      Block => 1
      Inconclusive => 3
    },
  )
}
