///|
priv struct MetricLimit {
  name : String
  path : String
  total : Int32
  added : Int32?
}

///|
fn read_metric_limits(
  fields : Map[String, Json],
) -> Array[MetricLimit] raise GateError {
  guard fields.get("metric_limits") is Some(value) else { return [] }
  guard value is Object(entries) && entries.length() <= 256 else {
    raise InvalidInput(
      "$.metric_limits", "expected an object with up to 256 metric budgets",
    )
  }
  let names = entries.keys().collect()
  names.sort()
  let result = []
  for name in names {
    let path = "$.metric_limits[" + Json(name).stringify() + "]"
    guard valid_name(name, metric=true) && entries[name] is Object(settings) else {
      raise InvalidInput(
        path, "expected an ASCII sample name and a budget object",
      )
    }
    only_fields(settings, ["max_series", "max_added_series"], path)
    let total = read_series_limit(
      settings.get("max_series"),
      path + ".max_series",
      FLEET_SERIES_LIMIT,
    )
    let added = match settings.get("max_added_series") {
      None => None
      value =>
        Some(
          read_series_limit(
            value,
            path + ".max_added_series",
            FLEET_SERIES_LIMIT,
          ),
        )
    }
    result.push({ name, path, total, added, })
  }
  result
}

///|
fn Analysis::metric_budgets(
  self : Analysis,
  limits : Array[MetricLimit],
  data : Map[String, Json],
) -> (Bool, Bool) {
  let rows : Array[Json] = []
  let mut blocked = false
  let mut unseen = false
  for limit in limits {
    let old = self.old.budgeted[limit.name]
    let current = self.current.budgeted[limit.name]
    let mut added = 0
    for key in current {
      if !old.contains(key) {
        added += 1
      }
    }
    let over = current.length() > limit.total
    let over_added = check_added_budget(limit.added, added)
    let status = if over || over_added {
      blocked = true
      "exceeded"
    } else if old.is_empty() &&
      current.is_empty() &&
      !self.originals.contains(limit.name) {
      unseen = true
      "unobserved"
    } else {
      "within_limit"
    }
    let row : Map[String, Json] = {
      "metric": Json(limit.name),
      "status": Json(status),
      "baseline_series": Json(old.length()),
      "candidate_series": Json(current.length()),
      "max_series": Json(limit.total),
      "over_budget": Json(over),
      "added_series": Json(added),
      "removed_series": Json(old.length() - current.length() + added),
    }
    add_budget_fields(row, limit.added, added, over_added)
    rows.push(Json::object(row))
  }
  if !rows.is_empty() {
    data["metric_budgets"] = Json(rows)
  }
  (blocked, unseen)
}
