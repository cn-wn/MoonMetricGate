///|
fn Verdict::status(self : Verdict) -> String {
  match self {
    Pass => "pass"
    Block => "block"
    Inconclusive => "inconclusive"
  }
}

///|
/// Export only fixed status strings and aggregate numbers, e.g. report.redacted().
/// No text is copied from inputs, error details or rule evidence.
pub fn Report::redacted(self : Report) -> Json {
  let n = self.counts
  {
    "version": Json(1),
    "redacted": Json(true),
    "verdict": Json(self.verdict.status()),
    "input_series": Json(self.routes.length()),
    "baseline_series": Json(n.baseline),
    "candidate_series": Json(n.candidate),
    "added_series": Json(n.added),
    "removed_series": Json(n.baseline + n.added - n.candidate),
    "reassigned_series": Json(n.transferred),
    "candidate_collisions": Json(n.collisions),
  }
}

///|
/// Export window positions instead of IDs, e.g. history.redacted().
pub fn WindowReport::redacted(self : WindowReport) -> Json {
  let rows : Array[Json] = []
  let mut first : Json = Json::null()
  for i, frame in self.frames {
    rows.push(frame.report.redacted())
    if self.summary.get("first_over_budget") == Some(Json(frame.id)) {
      first = Json(i)
    }
  }
  {
    "version": Json(1),
    "redacted": Json(true),
    "verdict": Json(self.verdict.status()),
    "first_over_budget_index": first,
    "windows": Json(rows),
  }
}
