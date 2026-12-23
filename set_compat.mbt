///|
// 0.10.22 deprecates insert in favor of add. 1.0 RC reverses the
// alias. Keep this exception local until the older core is retired.
#warnings("-deprecated")
fn[K : Eq + Hash] set_insert(keys : Set[K], key : K) -> Unit {
  keys.insert(key)
}
