name = "cn-wn/moonmetricgate"

version = "0.1.0"

readme = "README.md"

repository = "https://github.com/cn-wn/MoonMetricGate"

license = "Apache-2.0"

description = "Replay metric relabeling changes against real OpenMetrics captures before deployment."

supported_targets = "+wasm+wasm-gc+js+native"

preferred_target = "wasm"

import {
  "JYPeng487/moonopenmetrics@0.1.1",
  "moonbitlang/async@0.22.5",
  "moonbit-community/yaml@0.0.10",
  "moonbitlang/x@0.5.6",
}
