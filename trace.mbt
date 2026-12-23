///|
/// Enable per-rule evidence for a replay, e.g. `evaluate(plan.with_trace(), capture)`.
/// Each evaluation creates a new log. The original plan remains unchanged.
pub fn Plan::with_trace(self : Plan) -> Plan {
  { ..self, tracing: true, }
}

///|
priv struct Trace {
  rules : Array[Rule]
  steps : Array[Array[Transition]]
  mut remaining : Int32
  mut units : Int32
}

///|
priv struct Transition {
  target : String
  input : String
  before : String
  after : String?
}

///|
fn Trace::start(enabled : Bool, rules : Array[Rule]) -> Trace? {
  if !enabled {
    return None
  }
  Some({ rules, steps: rules.map(_ => []), remaining: 20000, units: 4194304, })
}

///|
fn Trace::record(
  self : Trace,
  index : Int32,
  target : String?,
  entry : Series,
  current : Series,
  next : Series?,
) -> Unit raise GateError {
  let input = series_key(entry.name, entry.labels)
  let before = series_key(current.name, current.labels)
  let after = next.map(s => series_key(s.name, s.labels))
  let size = input.length() +
    before.length() +
    after.unwrap_or("").length() +
    target.unwrap_or("").length()
  if self.remaining == 0 || size > self.units {
    reject(
      "trace", "trace exceeds 20000 events or 4194304 identity code units per side, use --lineage or a smaller capture",
    )
  }
  self.remaining -= 1
  self.units -= size
  self.steps[index].push({ target: target.unwrap_or(""), input, before, after, })
}

///|
fn Rule::action(self : Rule) -> String {
  match self {
    Keep(_, _) => "keep"
    Drop(_, _) => "drop"
    LabelKeep(_) => "labelkeep"
    LabelMap(_) => "labelmap"
    ChangeCase(_, _, upper, _) => if upper { "uppercase" } else { "lowercase" }
    LabelDrop(_) => "labeldrop"
    Replace(_) => "replace"
    HashMod(_, _, _) => "hashmod"
    EqualFilter(_, _, true) => "keepequal"
    EqualFilter(_, _, false) => "dropequal"
  }
}

///|
// A rule causes a merge only if distinct incoming identities converge.
// Later rules that carry an existing collision forward do not cause it again.
fn trace_step(index : Int32, rule : Rule, rows : Array[Transition]) -> Json {
  rows.sort_by((a, b) => {
    if a.target == b.target {
      a.input.compare(b.input)
    } else {
      a.target.compare(b.target)
    }
  })
  let first : Map[String, String] = Map([])
  let merges : Set[String] = Set([])
  let events : Array[Json] = []
  let mut dropped = 0
  let mut changed = 0
  for row in rows {
    match row.after {
      None => dropped += 1
      Some(key) => {
        if key != row.before {
          changed += 1
        }
        match first.get(key) {
          None => first[key] = row.before
          Some(prior) => if prior != row.before { set_insert(merges, key) }
        }
      }
    }
    events.push({
      "target": if row.target.is_empty() {
        Json::null()
      } else {
        Json(row.target)
      },
      "input": Json(row.input),
      "before": Json(row.before),
      "after": optional_text(row.after),
    })
  }
  let outputs = merges.iter().collect()
  outputs.sort()
  {
    "index": Json(index),
    "action": Json(rule.action()),
    "reached": Json(rows.length()),
    "changed": Json(changed),
    "dropped": Json(dropped),
    "merged_outputs": Json(outputs),
    "events": Json(events),
  }
}

///|
fn Trace::render(self : Trace) -> Json {
  let result = []
  for i, rule in self.rules {
    result.push(trace_step(i, rule, self.steps[i]))
  }
  Json(result)
}

///|
fn add_trace(data : Map[String, Json], before : Trace?, after : Trace?) -> Unit {
  if before is Some(old) && after is Some(current) {
    data["trace"] = { "baseline": old.render(), "candidate": current.render() }
  }
}
