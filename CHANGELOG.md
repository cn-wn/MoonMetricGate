# Changelog

## 0.1.0

- Replay baseline and candidate metric relabeling against the same OpenMetrics 1.0 capture. Compare a single capture or up to 32 named scrape targets.
- Load rules from a versioned JSON plan or from the selected inline scrape job in two Prometheus YAML files.
- Replay `keep`, `drop`, `keepequal`, `dropequal`, `labelkeep`, `labeldrop`, `replace` and `hashmod`. Supported regex constructs include bounded repetition and named captures.
- Check total, newly added and per-target series budgets. Report missing required metrics, insufficient evidence and collisions with their original identities.
- Download native CLI archives from successful GitHub Actions push runs. Each archive includes a demo and is tested after extraction.

The current replay scope is a bounded pre-relabel capture with the target labels already present. See the [README](README.md) for rule syntax, input limits and CLI exit codes.
