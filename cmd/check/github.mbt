///|
fn category(finding : @gate.Finding) -> String {
  match finding {
    ScrapeFailure => "Scrape limit exceeded"
    MissingMetric => "Required metric lost"
    MissingSelector => "Required series lost"
    UnobservedMetric => "Required metric not observed"
    UnobservedSelector => "Required series not observed"
    UnobservedTarget => "Budgeted target not observed"
    UnobservedMetricBudget => "Budgeted metric not observed"
    TargetBudget => "Target budget exceeded"
    MetricBudget => "Metric budget exceeded"
    ReassignmentBudget => "Reassignment budget exceeded"
    SeriesBudget => "Series budget exceeded"
    AdditionBudget => "Addition budget exceeded"
    Collision => "Output collision"
  }
}

///|
fn reasons(reports : Array[@gate.Report]) -> String {
  let items = []
  for report in reports {
    for finding in report.findings() {
      let line = "- " + category(finding)
      if !items.contains(line) {
        items.push(line)
      }
    }
  }
  if items.is_empty() {
    ""
  } else {
    "\n\n" + items.join("\n")
  }
}

///|
// Export only fixed tokens and numbers. Never interpolate filenames,
// sample text, target IDs or arbitrary diagnostic strings into runner files.
async fn publish(result : Outcome?) -> Unit {
  guard @env.get_env_var("GITHUB_OUTPUT") is Some(output) &&
    @env.get_env_var("GITHUB_STEP_SUMMARY") is Some(summary) else {
    raise FileError("github", "missing workflow files")
  }
  let (decision, details) = match result {
    None =>
      (
        "invalid", "Invalid input or I/O failure. Inspect the capture privately.",
      )
    Some(value) => {
      let (verdict, description) = match value {
        Single(report) => {
          let counts = report.counts
          (
            report.verdict,
            "Baseline series | Candidate series | Added | Collision groups | Reassigned\n" +
            "---:|---:|---:|---:|---:\n" +
            "\{counts.baseline} | \{counts.candidate} | \{counts.added} | \{counts.collisions} | \{counts.transferred}" +
            reasons([report]),
          )
        }
        History(history) => {
          let breached = history.first_over_budget is Some(_)
          (
            history.verdict,
            "Windows | Unique candidate series | Peak | Cumulative breach\n" +
            "---:|---:|---:|---\n" +
            "\{history.windows().length()} | \{history.unique_series} | \{history.peak_series} | \{breached}" +
            reasons(history.windows().map(w => w.1)),
          )
        }
      }
      let status = match verdict {
        Pass => "pass"
        Block => "block"
        Inconclusive => "inconclusive"
      }
      (status, description)
    }
  }
  @fs.write_file(
    summary,
    "### MoonMetricGate · \{decision}\n\n\{details}\n\n",
    append=true,
    create_mode=OpenOrCreate,
  )
  @fs.write_file(
    output,
    "verdict=\{decision}\n",
    append=true,
    create_mode=OpenOrCreate,
  )
}

///|
async fn github_result(result : Outcome?) -> Unit {
  publish(result) catch {
    _ => {
      @stdio.stderr.write(
        "Cannot write GitHub Actions output and summary files.\n",
      )
      @env.exit(2)
    }
  }
}
