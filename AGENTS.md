## Tooling

Primitive (the `prim` decision-graph CLI) is **disabled** in this repo
(`git config prim.active=false`). Do not invoke the prim skill or record
decisions here; lasting decisions live in GitHub issues and ADRs instead.

## Agent skills

### Issue tracker

Issues are tracked in GitHub Issues using the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Triage uses the default five-label vocabulary. See `docs/agents/triage-labels.md`.

### Domain docs

Domain documentation uses a single-context layout. See `docs/agents/domain.md`.
