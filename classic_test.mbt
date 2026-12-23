///|
fn classic_plan() -> @moonmetricgate.Plan raise {
  @moonmetricgate.Plan::parse(
    (
      #|{"version":1,"baseline":[],"candidate":[],"max_series":4,"required_metrics":[],"capture_format":"prometheus-0.0.4"}
    ),
  )
}

///|
test "classic preserves wire names, escaped labels and canonical order" {
  let raw = "# TYPE hits_total counter\r\nhits_total{b=\"x\\ny\",a=\"1\"} 4\r\nfree 5\n"
  let config = classic_plan()
  let report = @moonmetricgate.evaluate(config, raw)
  assert_eq(report.lineage()[1].input, "hits_total{a=\"1\",b=\"x\\ny\"}")
  let rows = report.lineage().map(row => row.input + " 1\n").join("")
  assert_eq(@moonmetricgate.evaluate(config, rows).to_json(), report.to_json())
  assert_true(
    @moonmetricgate.evaluate_targets(config, [("node", raw)]).verdict == Pass,
  )
  let strict = Ok(@moonmetricgate.evaluate(plan("[]", "[]", 4), raw)) catch {
    e => Err(e)
  }
  assert_true(strict is Err(_))
}

///|
test "classic horizontal gaps and terminal commas preserve label identity" {
  let config = classic_plan()
  let labels = "rack=\"东🚀,}\\\"{\\\\\",pod=\"api.1\""
  let canonical = "queue_depth{\{labels}} 2\n"
  let expected = @moonmetricgate.evaluate(config, canonical).to_json()
  for
    raw in [
      "queue_depth {\{labels}} 2\n",
      "queue_depth{\{labels},} 2\n",
      "queue_depth \t { \{labels} \t, \t} 2\r\n",
    ] {
    assert_eq(@moonmetricgate.evaluate(config, raw).to_json(), expected)
    let duplicate = Ok(@moonmetricgate.evaluate(config, canonical + raw)) catch {
      e => Err(e)
    }
    assert_true(duplicate is Err(_))
  }
  let strict = Ok(
    @moonmetricgate.evaluate(plan("[]", "[]", 4), "p{x=\"v\",} 1\n# EOF\n"),
  ) catch {
    e => Err(e)
  }
  assert_true(strict is Err(_))
}

///|
test "classic rejects mixed formats, duplicates and unsupported sample data" {
  let config = classic_plan()
  for
    raw in [
      "p {,} 1\n", "p {x=\"a\",,} 1\n", "p {x=\"a,} 1\n", "p {x=\"a\",x=\"b\",} 1\n",
      "p {x=\"a\",} 1 42\n", "p {x=\"a\",} 1 # {a=\"x\"} 2\n", "p q {x=\"a\",} 1\n",
      "p 1", "p 1\n# EOF\n", "p 1 42\n", "p 1\n# TYPE p gauge\n", "# TYPE p typo\np 1\n",
      "p{x=\"\"} 1\np 2\n", "p 1 # {a=\"x\"} 2\n", "p{x=\"a\",x=\"b\"} 1\n", "p 1\njunk\n",
    ] {
    let result = Ok(@moonmetricgate.evaluate(config, raw)) catch { e => Err(e) }
    assert_true(result is Err(_), msg=raw)
  }
  assert_true(@moonmetricgate.evaluate(config, "p 1\n").verdict == Pass)
}
