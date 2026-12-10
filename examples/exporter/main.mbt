///|
fn record_request(
  registry : @om.Registry,
  route : String,
  status : String,
) -> Unit {
  registry
  .increment_counter("demo_http_requests", labels=[
    @om.Label::new("route", route),
    @om.Label::new("status", status),
  ])
  .unwrap()
}

///|
fn main {
  let registry = @om.Registry::new()
  registry
  .register("demo_http_requests", Counter, help="Completed HTTP requests.")
  .unwrap()
  registry
  .register("demo_queue_depth", Gauge, help="Pending background jobs.")
  .unwrap()
  record_request(registry, "/orders", "200")
  record_request(registry, "/orders", "200")
  record_request(registry, "/orders", "503")
  registry.set_gauge("demo_queue_depth", 8.0).unwrap()
  println(@om.encode(registry.snapshot()))
}
