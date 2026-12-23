///|
/// Each category occurs at most once per batch. A confirmed block takes
/// priority over evidence gaps, but both remain visible to callers.
#derive(Eq, Debug)
pub(all) enum Finding {
  ScrapeFailure
  MissingMetric
  UnobservedMetric
  TargetBudget
  UnobservedTarget
  MissingSelector
  UnobservedSelector
  MetricBudget
  UnobservedMetricBudget
  ReassignmentBudget
  SeriesBudget
  AdditionBudget
  Collision
}

///|
/// True for a confirmed violation. Example: report.findings().any(f => f.blocks()).
pub fn Finding::blocks(self : Finding) -> Bool {
  match self {
    UnobservedMetric
    | UnobservedTarget
    | UnobservedSelector
    | UnobservedMetricBudget => false
    ScrapeFailure
    | MissingMetric
    | TargetBudget
    | MissingSelector
    | MetricBudget
    | ReassignmentBudget
    | SeriesBudget
    | AdditionBudget
    | Collision => true
  }
}

///|
/// Get a fresh copy of all categories, e.g. report.findings().contains(Collision).
pub fn Report::findings(self : Report) -> Array[Finding] {
  self.issues.copy()
}

///|
fn initial_findings(
  failed : Bool,
  missing : Array[String],
  unobserved : Array[String],
) -> Array[Finding] {
  let found : Array[Finding] = []
  if failed {
    found.push(ScrapeFailure)
  }
  if !missing.is_empty() {
    found.push(MissingMetric)
  }
  if !unobserved.is_empty() {
    found.push(UnobservedMetric)
  }
  found
}
