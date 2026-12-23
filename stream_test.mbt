///|
test "incremental snapshots agree with batch and failed windows can be retried" {
  let cfg = timeline("1")
  let stream = @moonmetricgate.WindowStream::new(cfg)
  let a = frame("a", "one")
  let b = frame("b", "one")
  let c = frame("c", "two")
  stream.push(a.0, a.1) |> ignore
  let early = Ok(stream.snapshot()) catch { e => Err(e) }
  assert_true(early is Err(_))
  for
    item in [
      ("b", [("edge", "invalid")]),
      ("b", [("other", target_capture("two"))]),
      a,
    ] {
    let bad = Ok(stream.push(item.0, item.1)) catch { e => Err(e) }
    assert_true(bad is Err(_))
  }
  stream.push(b.0, b.1) |> ignore
  let first = stream.snapshot()
  assert_true(stream.push(c.0, c.1).verdict == Pass)
  assert_true(first.verdict == Pass && stream.snapshot().verdict == Block)
  assert_eq(
    first.to_json(),
    @moonmetricgate.evaluate_windows(cfg, [a, b]).to_json(),
  )
  assert_eq(
    stream.snapshot().to_json(lineage=true),
    @moonmetricgate.evaluate_windows(cfg, [a, b, c]).to_json(lineage=true),
  )
}

///|
test "a rejected window cannot alter dynamic ownership or the 64 window limit" {
  let stream = @moonmetricgate.WindowStream::new(rolling(""))
  for i in 0..<64 {
    let id = i.to_string()
    stream.push(id, [(id, target_capture(id))]) |> ignore
  }
  let before = stream.snapshot().to_json()
  let excess = Ok(stream.push("extra", frame("x", "x").1)) catch { e => Err(e) }
  assert_true(excess is Err(_))
  assert_eq(stream.snapshot().to_json(), before)
  assert_true(before is { "unique_targets": Number(64, ..), .. })
}
