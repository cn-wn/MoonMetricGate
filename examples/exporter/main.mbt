///|
fn record_request(
  registry : @om.Registry,
  route : String,
  status : String,
  instance : Array[@om.Label],
) -> Unit {
  registry
  .increment_counter(
    "demo_http_requests",
    labels=instance +
      [@om.Label::new("route", route), @om.Label::new("status", status)],
  )
  .unwrap()
}

///|
fn main {
  let instance = match @env.args() {
    [_, name] => [@om.Label::new("instance", name)]
    _ => []
  }
  let registry = @om.Registry::new()
  registry
  .register("demo_http_requests", Counter, help="Completed HTTP requests.")
  .unwrap()
  registry
  .register("demo_queue_depth", Gauge, help="Pending background jobs.")
  .unwrap()
  record_request(registry, "/orders", "200", instance)
  record_request(registry, "/orders", "200", instance)
  record_request(registry, "/orders", "503", instance)
  registry.set_gauge("demo_queue_depth", 8.0, labels=instance).unwrap()
  println(@om.encode(registry.snapshot()))
}
