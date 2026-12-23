///|
/// Enable per-metric label analysis, e.g. `evaluate(plan.with_cardinality(), capture)`.
pub fn Plan::with_cardinality(self : Plan) -> Plan {
  { ..self, cardinality: true, }
}

///|
fn read_cardinality(fields : Map[String, Json]) -> Bool raise GateError {
  match fields.get("analyze_cardinality") {
    None | Some(False) => false
    Some(True) => true
    _ => raise InvalidInput("$.analyze_cardinality", "expected a boolean")
  }
}

///|
priv struct Inventory {
  evidence : Map[String, Array[Evidence]]
  budgeted : Map[String, Set[String]]
  enabled : Bool
  seen : Set[String]
  metrics : Map[String, Array[Series]]
  mut remaining : Int32
}

///|
priv struct Analysis {
  originals : Set[String]
  old : Inventory
  current : Inventory
}

///|
fn Analysis::new(plan : Plan) -> Analysis {
  fn inventory() -> Inventory {
    let budgeted = Map([])
    for limit in plan.metric_limits {
      budgeted[limit.name] = Set([])
    }
    {
      budgeted,
      evidence: selector_index(plan.selectors),
      enabled: plan.cardinality,
      seen: Set([]),
      metrics: Map([]),
      remaining: 250000,
    }
  }
  { old: inventory(), current: inventory(), originals: Set([]), }
}

///|
fn Inventory::record(
  self : Inventory,
  key : String,
  output : Series,
) -> Unit raise GateError {
  if self.budgeted.get(output.name) is Some(keys) {
    set_insert(keys, key)
  }
  if !self.enabled || self.seen.contains(key) {
    return
  }
  set_insert(self.seen, key)
  let labels = output.labels.filter(l => !l.value.is_empty())
  if labels.length() > self.remaining {
    reject(
      "$.analyze_cardinality", "more than 250000 nonempty output labels per side, use a smaller capture or disable analysis",
    )
  }
  self.remaining -= labels.length()
  let row : Series = { ..output, labels, }
  match self.metrics.get(output.name) {
    None => self.metrics[output.name] = [row]
    Some(rows) => rows.push(row)
  }
}

///|
priv struct Dimension {
  values : Set[String]
  projections : Set[(Int32, Int32)]
  mut present : Int32
}

///|
priv struct Impact {
  values : Int32
  present : Int32
  loss : Int32
}

///|
// Canonical labels are sorted. Intern the sequence on each side of a
// removed label. The resulting pair identifies the exact projection.
// Full-series splits also find matches against rows missing that label.
fn measure_dimensions(rows : Array[Series]) -> Map[String, Impact] {
  let nodes : Map[(Int32, String, String), Int32] = Map([])
  fn intern(parent : Int32, label : @om.Label) -> Int32 {
    let key = (parent, label.name, label.value)
    if nodes.get(key) is Some(id) {
      return id
    }
    let id = nodes.length() + 1
    nodes[key] = id
    id
  }
  let splits : Set[(Int32, Int32)] = Set([])
  let dimensions : Map[String, Dimension] = Map([])
  for row in rows {
    let labels = row.labels
    let tails = Array::make(labels.length() + 1, 0)
    for i = labels.length() - 1; i >= 0; i = i - 1 {
      tails[i] = intern(tails[i + 1], labels[i])
    }
    let mut prefix = 0
    for i, label in labels {
      set_insert(splits, (prefix, tails[i]))
      let dim = match dimensions.get(label.name) {
        Some(dim) => dim
        None => {
          let dim : Dimension = {
            values: Set([]),
            projections: Set([]),
            present: 0,
          }
          dimensions[label.name] = dim
          dim
        }
      }
      dim.present += 1
      set_insert(dim.values, label.value)
      set_insert(dim.projections, (prefix, tails[i + 1]))
      prefix = intern(prefix, label)
    }
    set_insert(splits, (prefix, 0))
  }
  let result = Map([])
  for name, dim in dimensions {
    let mut loss = dim.present
    for pair in dim.projections {
      if !splits.contains(pair) {
        loss -= 1
      }
    }
    result[name] = { values: dim.values.length(), present: dim.present, loss, }
  }
  result
}

///|
fn[T] sorted_union(a : Map[String, T], b : Map[String, T]) -> Array[String] {
  let keys = a.keys().collect()
  for key in b.keys() {
    if !a.contains(key) {
      keys.push(key)
    }
  }
  keys.sort()
  keys
}

///|
fn Impact::summary(self : Impact, count : Int32) -> Json {
  {
    "distinct_values": Json(self.values),
    "present": Json(self.present),
    "without_label": Json(count - self.loss),
    "would_merge": Json(self.loss),
  }
}

///|
fn Analysis::cardinality(self : Analysis) -> Json {
  let result : Array[Json] = []
  let empty : Impact = { values: 0, present: 0, loss: 0, }
  for metric in sorted_union(self.old.metrics, self.current.metrics) {
    let a = self.old.metrics.get(metric).unwrap_or([])
    let b = self.current.metrics.get(metric).unwrap_or([])
    let old = measure_dimensions(a)
    let current = measure_dimensions(b)
    let labels : Array[Json] = []
    for key in sorted_union(old, current) {
      let x = old.get(key).unwrap_or(empty)
      let y = current.get(key).unwrap_or(empty)
      labels.push({
        "label": Json(key),
        "baseline": x.summary(a.length()),
        "candidate": y.summary(b.length()),
        "merge_delta": Json(y.loss - x.loss),
      })
    }
    result.push({
      "metric": Json(metric),
      "baseline_series": Json(a.length()),
      "candidate_series": Json(b.length()),
      "labels": Json(labels),
    })
  }
  Json(result)
}
