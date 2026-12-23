///|
fn policy_flag(
  fields : Map[String, Json],
  key : String,
) -> Bool raise GateError {
  match fields.get(key) {
    None | Some(False) => false
    Some(True) => true
    _ => raise InvalidInput("$." + key, "expected a boolean")
  }
}

///|
/// Try each single-rule omission with the original evidence and budgets.
/// Example: `evaluate(plan.with_explanations(), capture).to_json()`.
pub fn Plan::with_explanations(self : Plan) -> Plan {
  { ..self, explain_rules: true, }
}

///|
fn explain(
  plan : Plan,
  report : Report,
  units : Int32,
  rerun : (Plan) -> Report raise GateError,
) -> Report raise GateError {
  if !plan.explain_rules {
    return report
  }
  let rules = plan.candidate.rules
  if rules.length() * units > 4194304 ||
    rules.length() * report.routes.length() > 20000 {
    reject(
      "$.explain_rules", "reduce rules or capture size to 20000 sample replays and 4194304 UTF-16 units per batch",
    )
  }
  let rows : Array[Json] = []
  for index, rule in rules {
    let shortened = rules.copy()
    shortened.remove(index) |> ignore
    let candidate = { ..plan.candidate, rules: shortened, }
    let trial = {
      ..plan,
      candidate,
      explain_rules: false,
      tracing: false,
      summary_only: true,
    }
    let result = rerun(trial) catch {
      InvalidInput(path, msg) => {
        rows.push({
          "index": Json(index),
          "action": Json(rule.action()),
          "verdict": "invalid",
          "location": Json(path),
          "error": Json(msg),
        })
        continue
      }
    }
    let mut changed = 0
    let mut restored = 0
    let mut lost = 0
    // Both reports have the same sorted (target, input) inventory.
    for i, row in report.routes {
      let other = result.routes[i].candidate
      if row.candidate != other {
        changed += 1
        if row.candidate is None {
          restored += 1
        }
        if other is None {
          lost += 1
        }
      }
    }
    rows.push({
      "index": Json(index),
      "action": Json(rule.action()),
      "verdict": result.data["verdict"],
      "changed_routes": Json(changed),
      "restored_inputs": Json(restored),
      "lost_inputs": Json(lost),
      "candidate_series": result.data["candidate_series"],
      "missing_required": result.data["missing_required"],
      "reassigned_series": result.data["reassigned_series"],
      "summary": result.data["summary"],
    })
  }
  report.data["without_candidate_rule"] = Json(rows)
  report
}
