# MoonMetricGate

MoonMetricGate replays baseline and candidate Prometheus metric relabeling rules on the same OpenMetrics capture. CI can block when a rule merges distinct series, removes an observed required metric, or exceeds a series budget.

## Run the native CLI

Open a successful push run under [GitHub Actions](https://github.com/cn-wn/MoonMetricGate/actions/workflows/verify.yml) and download the archive for your OS and architecture. Each archive contains the executable, the license and a complete demo. Extract it, then run these commands from the extracted directory:

```sh
./moonmetricgate --help
./moonmetricgate demo.json demo.om
```

Archives built from this revision include two more policies. Run `./moonmetricgate --summary collision.json demo.om` for a collision (exit 1), `./moonmetricgate demo.json demo.json` for invalid capture text (exit 2), and `./moonmetricgate unseen.json demo.om` for a metric missing from the evidence (exit 3). Only the invalid capture writes its diagnostic to stderr.

From the extracted directory, verify the executable, documents and examples with `sha256sum -c SHA256SUMS` on Linux or `shasum -a 256 -c SHA256SUMS` on macOS. On Windows compare `Get-FileHash .\moonmetricgate.exe -Algorithm SHA256` with its entry. The bundled checksums detect accidental changes. Verify the archive's provenance separately before executing it.

On Windows use `./moonmetricgate.exe`. The demo drops the queue gauge and passes with two request series. For source builds and other demonstrations, use the commands below. The [changelog](CHANGELOG.md) distinguishes features on the current branch from the initial workflow.

## Run the demo

Install MoonBit and run these commands from the repository root. The exporter records requests with two status values and reports a background queue gauge. Its OpenMetrics output comes from a running registry, and both rules consume the same capture.

```sh
moon run examples/exporter > capture.om
moon run cmd/check -- examples/budget.json capture.om
moon run cmd/check -- examples/collision.json capture.om
moon run cmd/check -- examples/required.json capture.om
```

On PowerShell 7 these commands also produce a UTF-8 capture. The CLI writes a JSON report and returns **0** for pass, **1** for policy block, **2** for invalid input, and **3** for insufficient evidence.

| Use case | Input and result |
| --- | --- |
| Reduce ingestion volume | Drop `demo_queue_depth` and verify that the exporter retains two series, within the configured budget. |
| Evaluate a label removal | Remove `status` from request metrics. The report identifies the two original series that would share the same identity, even though the unique output count decreased. |
| Protect a dashboard input | Mark `demo_queue_depth` as required and replay the same drop rule. Its loss blocks release. A required sample missing from the capture returns insufficient evidence if there is no confirmed violation. |

## API

Import `cn-wn/moonmetricgate` in a MoonBit module. `Plan::parse(text)` validates the versioned JSON plan. `evaluate(plan, capture)` returns a `Report` with a typed `verdict` and `to_json()`. Invalid input raises `GateError` with a location and message. The root library supports Wasm, Wasm-GC, JavaScript and native. The file CLI targets Wasm and native.

## Inspect decisions without parsing JSON

Read `report.counts.candidate`, `report.counts.collisions` and `report.findings()` in either report mode. A collision counts one output group regardless of its number of inputs. Each finding category appears once. `report.findings().filter(f => f.blocks())` isolates confirmed failures while the remaining categories identify evidence gaps. The JSON report supplies individual witnesses.

For histories, inspect `history.unique_series`, `history.peak_series` and `history.first_over_budget` for the candidate. A cumulative breach can block while every batch has empty findings. Always use the outer verdict for a release decision.

## Gate a pull request in GitHub Actions

The composite action in `action.yml` takes one JSON plan and one capture, both relative to the checked-out workspace. On a Linux runner with MoonBit on PATH, run `moon update` before the step below. This local example assumes this repository has been checked out and the demo capture generated. In another repository, replace `./` with `cn-wn/MoonMetricGate@<commit-sha>` at a revision containing the action and use your own files.

```yaml
- name: Compare ingestion
  id: gate
  uses: ./
  with:
    plan: examples/budget.json
    capture: capture.om
```

The action appends a redacted Markdown table to the job summary and exposes `steps.gate.outputs.verdict`. Only `pass` succeeds. `block`, `invalid` and `inconclusive` fail the step. No PR comment or repository write permission is required. Use fixed trusted paths and pin the action in downstream workflows. Workflow inputs and shell logs are outside report redaction.

For YAML jobs, fleets or windows, use the CLI prefix `--github` with the normal arguments in an Actions step. The CLI requires writable `GITHUB_OUTPUT` and `GITHUB_STEP_SUMMARY` files and returns exit 2 if publishing fails. Run `moon run tools/e2e.mbtx -- wasm` to exercise local runner files without GitHub credentials.

## Share an aggregate report

Run `moon run cmd/check -- --redact examples/required-series.json capture.om` after the demo. The missing 5xx series still blocks. Only fixed status values and aggregate counts are emitted. For windows the array follows input order and the first cumulative breach is a zero-based index or null. The library equivalents are `report.redacted()` and `history.redacted()`.

Use `--redact` as the sole output flag. Invalid inputs return a generic stderr diagnostic with exit 2. Detailed reports, traces and ordinary summaries may contain label values. Redaction does not hide counts, shell arguments or surrounding build logs.

## Get counts for large captures

Run `moon run cmd/check -- --summary examples/collision.json capture.om` to count one colliding output and two changed inputs. The command exits 1. Use this prefix with JSON or YAML, including batches and ordered windows. Choose one of `--summary`, `--trace` or `--lineage`.

`evaluate(plan.with_summary(), capture)` uses a unique-owner index with a collision marker per output. It skips sorting output keys and building per-output evidence lists. The `summary` object counts added and removed identities, baseline and candidate collision groups, and changed routes. The top-level reassignment count, all policy checks and verdicts are retained. Window transitions use `first_seen_count`, `departed_count` and `returned_count`. The default mode still reports the identities and collision membership.

This controls report detail. It retains input routes for `report.lineage()` and explicitly enabled analyses. Selector and scrape witnesses can still contain label values. It does not anonymize the report.

To exercise the input boundary run `moon run tools/scale.mbtx -- native` or replace `native` with `wasm`. Five synthetic replicas each export 20,000 gauge series. Dropping the instance label creates 20,000 collision groups. A sixth capture with one extra series must fail validation. Gauges are validated in chunks of 64 after checking uniqueness across the full capture. Family metadata and EOF are checked together. Other metric types retain whole-family validation.

## Test which rule changes a verdict

Run `moon run cmd/check -- examples/explain.json capture.om` after the demo. Omitting candidate rule 0 restores the queue but leaves the collision. Omitting rule 1 preserves status and passes. The actual verdict remains blocked.

Enable `explain_rules: true` in either JSON policy or call `plan.with_explanations()`. Each `without_candidate_rule` row removes one zero-based rule, replays the remaining chain and checks the same budgets. Compare changed routes, restored or lost inputs and collision counts. An invalid trial reports its diagnostic separately. A passing trial shows one possible change, without proving a unique cause or recommending removal.

Trials run independently per window and do not recompute cumulative budgets. Per batch, candidate rule count times input count must fit 20,000 and rule count times capture UTF-16 length must fit 4,194,304. Turn explanations off for larger captures.

## Inspect individual sources and rules

Use `moon run cmd/check -- --lineage examples/budget.json capture.om` to list every input, including the dropped queue gauge. Put `--lineage` before the JSON plan or `--prometheus`. Each row identifies the target (null for a single capture), input and both final series. A null output means dropped. Label values appear in full. Library callers can use `report.lineage()` or `report.with_lineage()` for the extended JSON.

Run `moon run cmd/check -- --trace examples/collision.json capture.om` for lineage plus the rule history. The first candidate rule merges two status series. In the library, evaluate `plan.with_trace()` and inspect `report.to_json()`. Each side lists zero-based rule indexes, counts of reached, changed and dropped inputs, and each before/after identity. Dropped inputs never reach later rules. `merged_outputs` lists intermediate identities reached from distinct preceding identities at that step, even if later dropped. Only final outputs affect collision policy.

Tracing is optional and includes intermediate label values. It rejects more than 20,000 events or 4,194,304 UTF-16 code units of target, input, before and after text per side across all targets. Retry with a smaller capture or omit tracing to run the normal gate.

## Compare multiple scrape targets

```sh
moon run examples/exporter -- edge-a > edge-a.om
moon run examples/exporter -- edge-b > edge-b.om
moon run cmd/check -- examples/targets.json --targets edge-a edge-a.om edge-b edge-b.om
```

This change removes the `instance` label. Each capture is safe when replayed alone. Together the two replicas produce three cross-target collisions. The report lists each affected output and both source target IDs, alongside per-target counts.

Call `evaluate_targets(plan, captures)` with pairs of target ID and capture text. In batch mode the budget counts unique output identities across all supplied targets and required sample names must survive somewhere in the batch. By default supply captures with identity labels already attached. Target IDs identify the evidence and do not add labels to the samples. Batch limits are 32 targets, 8,388,608 combined UTF-16 code units and 100,000 input series. IDs must be distinct.

### Merge target labels into raw captures

Run `moon run cmd/check -- examples/attach.json --targets east capture.om west capture.om`. The policy supplies distinct instance labels to two copies of the same raw export. Removing that label creates three collisions. Set `target_labels` in either JSON policy to specify the exact attached labels per named ID. Include every ID once and use an empty object for no labels. Each target allows 128 ordinary labels with nonempty values up to 4,096 UTF-16 code units. Batch expansion is capped at 8,388,608 code units of attached names and values across input samples.

Before metric rules run, a conflicting exporter label moves to the first free `exported_` name, processing shorter names first. An expanded name over 256 characters fails. With `honor_labels: true`, exporter labels win. YAML reads this flag separately for each selected job. JSON plans accept `baseline_honor_labels` and `candidate_honor_labels` (default false). Changing the flag requires explicit target maps. Lineage keeps the raw source identity. Supply actual labels after target discovery and target relabeling, including job and instance when applicable.

## Compare collision membership

Inspect `collision_changes` alongside `baseline_collisions` and `candidate_collisions`. The two-target example above reports three `new` collisions. Each output with at least two sources on either side has one record with both counts and the sources that joined or left. Source identity includes the target ID.

| Status | Meaning for that output |
| --- | --- |
| `new` / `resolved` | Crossed the two-source threshold in either direction |
| `unchanged` | The same inputs still collide |
| `expanded` / `reduced` | Only additions or only departures, with a collision on both sides |
| `changed` | Both arrivals and departures, even at equal counts |

Any final candidate collision still blocks, including a reduced or unchanged one. A renamed collision appears as resolved at the old identity and new at the new identity.

## Replay an ordered history

```sh
moon run examples/exporter -- edge-a > edge-a.om
moon run examples/exporter -- edge-b > edge-b.om
moon run cmd/check -- examples/windows.json --windows am orders edge-a.om pm orders edge-b.om night orders edge-a.om
```

Here `orders` is a stable logical target whose instance label changes. All three windows pass their individual budget of three. Keeping the instance label raises the cumulative candidate count to six, compared with three for the baseline. The command exits 1, identifies `pm` as the first breach of the four-series budget and reports three returning identities at night.

Supply consecutive `WINDOW_ID TARGET_ID FILE` triples after `--windows` in either CLI mode. Each contiguous group is one window. Window IDs are opaque, unique and evaluated in input order. By default the same target IDs must appear in every group. Library callers can use `evaluate_windows(plan, [("am", [("orders", first)]), ("pm", [("orders", second)])])`. Inspect `history.windows()` or `history.to_json(lineage=true)`.

- Set `max_window_series` in either policy to limit the union of candidate outputs across all windows (0 to 100,000). This setting requires window mode. All regular checks run independently in each window. Any block wins, followed by insufficient evidence, then pass.
- Each side reports its peak, cumulative unique identities, and longest run of strictly increasing counts measured in transitions. The first window starts with all identities newly seen. Later windows distinguish first appearances, returns after absence and departures since the preceding window. These are snapshot comparisons, not estimates of TSDB retention or elapsed time.
- Use 2 to 64 windows with 1 to 32 targets each. The whole history accepts at most 8,388,608 capture UTF-16 code units and 100,000 input series. Individual capture and batch restrictions still apply. Invalid evidence aborts the history with a diagnostic.

## Input and interpretation

- Supply a complete pre-relabel scrape per target. The default is OpenMetrics 1.0 with `# EOF`. Classic text requires the explicit format option below. Include job and instance labels or attach them through the policy when relevant. Explicit sample timestamps and exemplars are rejected.
- Plan version 1 accepts ordered `keep`, `drop`, `labeldrop` and `labelkeep`. Series filters concatenate up to 16 `source_labels` in order with `separator` (default `;`). Missing labels contribute empty values. Label filters match each name separately and must preserve `__name__`. The default regex is `(.*)`.
- Series identity uses the sample name and all nonempty labels, regardless of label order. Reports contain label values as collision and change evidence. Use synthetic or approved captures when sharing reports.
- The budget counts unique series in this capture. A collision remains a blocking finding even if it reduces that count. Reports retain the added and removed identities and both versions' collision evidence. Scrape scheduling, target discovery, Prometheus-generated series and live TSDB behavior are outside this model.
- Limits are 2,097,152 UTF-16 code units and 20,000 series per capture, 131,072 code units per plan, 64 rules per version and 256 required names.

## Process a window at a time

The CLI reads one complete window before opening the next. In the library:

```moonbit
let stream = @moonmetricgate.WindowStream::new(plan)
stream.push("am", [("orders", first)]) |> ignore
stream.push("pm", [("orders", second)]) |> ignore
let decision = stream.snapshot().verdict
```

Each push returns a batch report. Use the snapshot verdict for cumulative policy. A failed push consumes neither the ID nor the budget, so retry the corrected batch. Later pushes do not extend prior snapshots. The same history limits apply. This releases raw capture buffers between windows while retaining routes, reports and identity sets. Each individual file is still read in full.

## Compare changing target sets

With the two exporter captures above, run `moon run cmd/check -- examples/rollout.json --windows before blue edge-a.om after green edge-b.om`. Both windows pass. Removing instance preserves three output identities across the rollout, but all three change owner from blue to green. The baseline has no such handoff.

Set `"dynamic_targets":true` in either policy with window mode. Each nonempty window reports `target_membership` (first appearance, departure and return) and `baseline_handoffs` and `candidate_handoffs` for identities with one source in each adjacent window. Handoffs are informational. Concurrent collisions still block. Summary mode reports counts. A missing capture and an intentional departure look identical, so use complete snapshots. Target-specific budgets and selectors still require evidence in each window. If supplied, `target_labels` must cover exactly the union of IDs across the history (at most 32 configured IDs).

## Classic Prometheus text

Spaces and tabs may separate a metric name from its label set. A single trailing comma after the last label is allowed. For example, `queue_depth {rack="r1",} 2` and `queue_depth{rack="r1"} 2` identify the same series. Including both in one scrape is a duplicate.

Run `moon run cmd/check -- examples/classic.json examples/classic.prom` to see a collision on the counter after removing status (exit 1). Set `"capture_format":"prometheus-0.0.4"` in either policy for all inputs. The default stays `openmetrics-1.0`. There is no fallback for truncated OpenMetrics.

This [classic text](https://prometheus.io/docs/instrumenting/exposition_formats/) profile replays wire identities, including untyped samples. It accepts LF or CRLF, ASCII names, comments, HELP and TYPE. Metadata does not affect identity. It checks directive structure but does not validate histogram completeness, HELP escaping or metric values against declared types. Supply a final newline. Timestamps, exemplars, reserved labels, duplicate identities and OpenMetrics EOF/UNIT directives are rejected.

## Compare with promtool

On Linux, extract `promtool` from the official [Prometheus 3.17.0 release](https://github.com/prometheus/prometheus/releases/tag/v3.17.0) (Apache-2.0) under `_build/`, then run `moon run --deny-warn tools/differential.mbtx -- ./_build/promtool`. The Linux amd64 archive used here has SHA-256 `9a73a05033c76ccec9dba2285eabdd897d347186908fa79417356f915fdb9427`. No server is needed.

The script generates five static targets and five matching samples. It compares ordinary labels and drop decisions across nine actions using [promtool check service-discovery](https://prometheus.io/docs/prometheus/latest/command-line/promtool/#promtool-check-service-discovery) and the Wasm CLI. These cases avoid discovery defaults, internal labels and metric names. This checks shared relabel behavior only, excluding actual scraping, storage and metadata handling. A mismatch fails the run and identifies the input.

## Scope and next steps

ExporterContract checks declared exporter contracts and observed descriptors, including required labels and classic buckets. MoonMetricGate takes a common capture and applies two ordered relabeling pipelines to track the ingestion-side effects of configuration changes.

## Regex filters

Run `moon run cmd/check -- examples/regex-filter.json capture.om` after generating the demo capture. The rule keeps requests with a 2xx status, reducing the three input series to one.

Patterns match the entire input, including alternations. Wildcards match newlines. The supported subset includes groups, non-capturing groups, classes, anchors, alternation and the repetition operators `*`, `+`, `?`, `{n}`, `{n,}` and `{n,m}`. Explicit bounds may range from 0 to 256. Nested counts are checked against an expanded-pattern complexity limit. `\d`, `\w`, `\s` and their complements expand to Prometheus-compatible ASCII ranges outside bracket expressions. Unsupported syntax and invalid patterns produce a diagnostic at the rule's `regex` field.

## Rewrite label values

Use `{"action":"lowercase","source_labels":["region"],"target_label":"region"}` or `uppercase` to normalize joined values. These actions use Unicode 16.0 simple character mappings without locale-specific or multi-character expansions. An empty result deletes an ordinary label. Converted values are limited to 4,096 UTF-16 code units. Normalization can merge previously distinct series.

Use `{"action":"labelmap","regex":"(?P<key>route|status)","replacement":"copy_$key"}` to copy matching label values. This action snapshots names (including `__name__`) before writing. Copies can overwrite existing labels and become inputs to later rules. Different values mapped to one destination within one rule are rejected as ambiguous. Generated names must be ordinary ASCII labels, temporary labels or `__name__`. Each mapped sample is limited to 4,096 ordinary labels and 2,097,152 UTF-16 code units across their names and values.

### Temporary labels in a rule chain

Run `moon run cmd/check -- --trace --prometheus examples/prometheus/policy.json examples/prometheus/baseline.yml examples/prometheus/temporary.yml orders capture.om`. The rules extract the first digit of each HTTP status into `__tmp_class`, uppercase the result into `status_class`, then remove the scratch label. The final outputs contain `2XX` and `5XX`. Intermediate values are visible in the trace.

Rules can read and write ASCII labels beginning with `__tmp`. This prefix is reserved for intermediate values in this tool. Raw captures and attached target labels still reject reserved names. Explicitly clean up with `labeldrop` matching `__tmp.*`. A surviving scratch label causes an invalid-input diagnostic on either side. This stricter replay policy avoids silently discarding data. YAML action names are case insensitive. JSON action names remain lowercase.

To compare labels literally, run `moon run cmd/check -- examples/equality-filter.json capture.om`. The example sets a temporary label to `200`, keeps series whose `status` equals that value, and removes the temporary label. `keepequal` and `dropequal` compare the ordered `source_labels` joined by `;` to the current value of `target_label`. Missing labels contribute an empty value.

Run `moon run cmd/check -- examples/regex-replace.json capture.om` against the same exporter capture. The `replace` rule rewrites both request status labels to their route, so the original request series collide. The report includes both original identities and the shared output identity.

`replace` accepts the same ordered `source_labels`, `separator` and `regex` as a series filter. Supply a fixed or templated `target_label` and optionally a `replacement` (default `$1`). Numeric references support `$1`, `${1}` and `$0` for the whole match. Define named groups with `(?P<name>...)` or `(?<name>...)` and reference them with `$name` or `${name}`. Each name must be unique and use ASCII letters, digits or underscores, starting with a letter or underscore. Use `$$` for a literal dollar and braces before adjacent text. A nonmatch keeps the current label value. An empty expansion deletes the label. An unmatched or absent capture contributes an empty value. An expanded value over 4,096 UTF-16 code units fails with a rule-local diagnostic.

Run `moon run cmd/check -- --trace examples/dynamic.json capture.om`. The same regex captures supply both the destination and the value. The example creates `http_200` and `http_503`, removes the original status label, and preserves the two distinct request series. A nonmatching sample is unchanged. Empty, reserved (except `__name__` and `__tmp` prefixes), non-ASCII or otherwise invalid expanded destinations fail explicitly at `target_label`. This is stricter than skipping an invalid expansion.

### Rename a metric

Run `moon run cmd/check -- examples/metric-rename.json capture.om` to rename the queue gauge and make it a required output. Set `target_label` to `__name__` in a `replace` rule to rename a sample. Later rules see the new name, collision evidence lists the original identities, and required metrics are checked against the final names. A required name emitted only by the baseline still counts as observed. Each rewritten name must be a valid nonempty ASCII sample name.

## Replay hash-based sharding

Run `moon run cmd/check -- examples/hashmod.json capture.om`. The `hashmod` rule joins source labels in order, hashes the UTF-8 bytes and takes the Prometheus MD5 remainder for a positive decimal `modulus`. It writes the shard to an ordinary `target_label`, where later rules can read it. The example keeps the single series in shard 6. The remainder uses [moonbitlang/x/crypto](https://github.com/moonbitlang/x) (Apache-2.0) for MD5 and can be replayed from JSON or Prometheus YAML.

## Protect existing output identities

Run `moon run cmd/check -- examples/swap.json capture.om`. Three replacements exchange HTTP 200 and 503. Both output sets still contain the same three identities. Two outputs now receive a different source, so the command blocks (exit 1).

Reports include `mapping_changes` for every changed destination, drop or restoration. A reassignment occurs when an output with exactly one source on each side switches to another input or target. Both sources appear in `reassignments`. Starting with this change, even plans without an explicit limit block reassignments by default. Set `max_reassigned_series` in either policy format to allow an intentional transfer. New names and removed outputs alone consume none of this budget. Candidate collisions always block independently.

## Explain label cardinality

Run `moon run cmd/check -- examples/cardinality.json capture.om`. Keeping both HTTP statuses adds a request series. Dropping `status` alone would merge the two request series. Dropping `route` would save none.

Enable `analyze_cardinality` in either policy format or call `plan.with_cardinality()`. For each sample name and each label, the report counts distinct nonempty values, series carrying the label, and distinct identities left if only that label were removed. `would_merge` is the loss in unique series, and `merge_delta` compares this loss with the baseline. Counts use the fleet union. Missing labels participate in projection. These estimates overlap, cannot be summed and do not authorize removal. Analysis rejects over 250,000 nonempty labels across distinct outputs per side. It does not alter the gate decision.

## Set budgets for individual metrics

Run `moon run cmd/check -- examples/metric-budget.json capture.om`. Both versions keep two series overall. The candidate removes the queue and brings back HTTP 503. Requests exceed their own limit and block release (exit 1).

In either policy format, `metric_limits` maps up to 256 exact final sample names to a required `max_series` and optional `max_added_series`. The same bounds as global budgets apply. Each budget counts unique outputs across the supplied targets. Added identities are checked independently of removals. A name absent from input and both outputs yields insufficient evidence unless another check blocks. A metric observed and then fully filtered counts as zero. Use required metrics for presence checks.

## Protect dashboard and alert inputs

Run `moon run cmd/check -- examples/required-series.json capture.om`. HTTP 200 survives, so the metric still exists. Removing the only 5xx series for `/orders` blocks the change.

Use `required_series` in a JSON plan or YAML policy. Each of up to 128 selectors requires an exact `metric` and at least one condition or named `target`. Combine up to 16 exact `labels` and anchored `regex` conditions on different labels. All must match one series. Missing labels read as empty strings. A target restriction requires named captures. This is a presence check without PromQL evaluation.

`series_checks` follows policy order and shows one matching identity per version when available. If the candidate has no match, evidence before metric rules (after target label merging) or in the baseline output makes the loss a block. Otherwise the selector is unobserved, producing exit 3 unless another check blocks.

## Set an added-series budget

The optional JSON policy field `max_added_series` limits unique candidate output identities absent from the baseline output. Removed identities do not offset additions. This works for a single capture or across the batch union and can be set with either input format. Run `moon run cmd/check -- examples/added-budget.json capture.om` to see a rename exceed a zero-addition budget while both versions emit three series.

## Set target-specific series budgets

All series budgets must be exact nonnegative integers. For example, `30e-1` means three, while `2.999999999999999999` is invalid. Plans allow global budgets through 100,000 for named batches. Single-capture evaluation and each target limit allow up to 20,000. Larger global budgets require `--targets` or `--windows`.

Set `target_series_limits` in the JSON policy to map capture IDs to limits. This works with named captures from either input format. The fleet budget still applies to the union of output identities. Each target budget checks the distinct candidate output identities within that target. A configured target missing from the capture batch makes the result inconclusive unless a confirmed violation already blocks it. The report records the limit, count and status for each configured target.

```sh
moon run cmd/check -- examples/target-budgets.json --targets edge-a edge-a.om edge-b edge-b.om
```

Using the two captures from the earlier demo, the fleet emits six series and stays within its total limit. The command exits with code 1 because `edge-a` emits three series against a limit of two.

## Read Prometheus YAML directly

```sh
moon run examples/exporter > capture.om
moon run cmd/check -- --prometheus examples/prometheus/policy.json examples/prometheus/baseline.yml examples/prometheus/candidate.yml orders capture.om
```

The command selects the `orders` job in both files and replays its ordered `metric_relabel_configs`. The candidate YAML uses a named capture to rewrite a label. It produces the same collision report as the JSON replacement demo. For a batch, replace `capture.om` with `--targets ID FILE [ID FILE ...]`. The policy JSON contains `version`, `required_metrics` and `max_series`.

Library callers can use `Plan::from_prometheus_yaml(policy, baseline, candidate, job~)` with `evaluate`, `evaluate_targets` or `evaluate_windows`. A cumulative budget requires `evaluate_windows`. The importer reads one YAML document per file and selects one matching job under inline `scrape_configs`. A missing or null `metric_relabel_configs` is an empty rule sequence. An omitted rule action defaults to `replace`. Scalar text keeps its spelling, including unquoted numbers used as regexes. Supported rule fields and limits match JSON replay. The importer rejects duplicate mappings or jobs, recursive aliases and merge keys. Target relabeling and scrape jobs sourced through `scrape_config_files` are outside the import scope.

## Predict failed scrapes

After generating `capture.om`, run the following command. The three samples fit the series budget but exceed the candidate's inherited two-sample limit. Expect exit 1 and a failed candidate entry under `scrape_checks`.

```sh
moon run cmd/check -- --prometheus examples/prometheus/policy.json examples/prometheus/baseline.yml examples/prometheus/limited.yml orders capture.om
```

| Prometheus setting | Measured separately for each target after all metric rules |
| --- | --- |
| `sample_limit` | Retained samples before deduplication |
| `label_limit` | Largest number of nonempty labels on a sample, including `__name__` |
| `label_name_length_limit` | Longest label name in UTF-8 bytes, including `__name__` |
| `label_value_length_limit` | Longest label value in UTF-8 bytes, including the metric name |

The selected YAML job inherits missing or zero settings from `global`. A positive job value overrides that default. JSON plans can set `"baseline_scrape_limits": {"sample_limit": 3}` and `"candidate_scrape_limits": {"sample_limit": 2}` directly. Use unsigned decimal integers through 2,147,483,647 without leading zeros. An effective zero disables the limit. Equality passes.

Each enabled side reports observed maxima, with an example output for each exceeded label limit. A candidate breach predicts failure of the entire target scrape and blocks release. A baseline breach alone does not block a repair. Counts, lineage and collisions describe proposed outputs before scrape rejection. Provide complete target labels for accurate results. Other Prometheus settings such as body size and native histogram limits are outside this simulation.

Behavior references include the upstream [scrape implementation](https://github.com/prometheus/prometheus/blob/main/scrape/scrape.go), [configuration defaults](https://github.com/prometheus/prometheus/blob/main/config/config.go) and [relabel actions](https://github.com/prometheus/prometheus/blob/main/model/relabel/relabel.go) (Apache-2.0).

## Sources and license

The archive builder computes SHA-256 with [moonbitlang/x/crypto 0.5.6](https://mooncakes.io/docs/moonbitlang/x/crypto) (Apache-2.0).

The generated case tables use fields 12 and 13 of [UnicodeData 16.0.0](https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt) under the [Unicode License v3](UNICODE-LICENSE.txt). Save that file as `_build/UnicodeData.txt` (SHA-256 `ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f`) and run `moon run tools/generate_case.mbtx` followed by `moon fmt` to regenerate `case_data.mbt`. Results can differ from Go versions using another Unicode release.

Released under Apache-2.0. OpenMetrics parsing, validation and exposition use [moonopenmetrics 0.1.1](https://mooncakes.io/docs/JYPeng487/moonopenmetrics) (Apache-2.0). File I/O uses [moonbitlang/async 0.22.5](https://github.com/moonbitlang/async) (Apache-2.0). Regex matching uses [MoonBit core string](https://mooncakes.io/docs/moonbitlang/core/string) (Apache-2.0). YAML events come from [moonbit-community/yaml 0.0.10](https://github.com/moonbit-community/yaml.mbt) (MIT). Two hashmod expectations in `temporary_test.mbt` were adapted from the [Prometheus 3.17.0 relabel tests](https://github.com/prometheus/prometheus/blob/v3.17.0/model/relabel/relabel_test.go#L236-L275) (Apache-2.0). The demo workload is local. Rule semantics follow the [Prometheus reference](https://prometheus.io/docs/prometheus/latest/configuration/configuration/#relabel_config). The scope comparison uses [ExporterContract](https://github.com/cn-nnzy/ExporterContract).
