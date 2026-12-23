# Changelog

## Unreleased

- Accept spaces and tabs before classic label sets and a single trailing label comma. OpenMetrics parsing stays unchanged.
- Keep strict builds working across the Set insertion API rename in MoonBit 0.10.22 and 1.0 release candidates.

- Add redacted CLI and library reports, incremental window snapshots, typed policy findings and a GitHub Actions gate with job summaries.
- Replay classic Prometheus text, compare shared actions against promtool, test individual rule omissions and report target handoffs during rollouts.
- Ship SHA-256 file checksums and runnable examples for all four exit codes in the CLI archive.
- Replay explicit `__tmp` scratch-label workflows and accept mixed-case Prometheus YAML actions.
- Add summary reports for large captures and validate large gauge families in bounded chunks.
- Replay ordered capture windows, identify new, departed and returning series, and report the first breach of a cumulative series budget.
- Measure each label's contribution to series counts, enforce per-metric budgets and protect specific metric and label combinations.
- Trace individual relabeling steps and compare collision membership between configurations.
- Support `labelmap`, Unicode case conversion, dynamic replacement destinations, explicit target labels, `honor_labels` and per-target scrape limits.

## 0.1.0

- Replay baseline and candidate metric relabeling against the same OpenMetrics 1.0 capture. Compare a single capture or up to 32 named scrape targets.
- Load rules from a versioned JSON plan or from the selected inline scrape job in two Prometheus YAML files.
- Replay `keep`, `drop`, `keepequal`, `dropequal`, `labelkeep`, `labeldrop`, `replace` and `hashmod`. Supported regex constructs include bounded repetition and named captures.
- Check total, newly added and per-target series budgets. Report missing required metrics, insufficient evidence and collisions with their original identities.
- Download native CLI archives from successful GitHub Actions push runs. Each archive includes a demo and is tested after extraction.

The initial workflow assumes a bounded pre-relabel capture with the target labels already present. See the [README](README.md) for current rule syntax, input limits and CLI exit codes.
