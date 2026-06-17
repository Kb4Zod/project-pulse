# Project Pulse Decisions

## Accepted Product Decisions

- Project Pulse is a machine-local repo decision dashboard.
- The core question is: is this repo worth putting time into next, and what exactly should I do first?
- Completion uses both declared and estimated data.
- Declared or manually overridden values should be labeled clearly.
- `100%` means the repo has reached its intended usable state.
- Repos may use simple completion or milestone/done-criteria rollups.
- Repo type should be declared going forward.
- Repo type can be inferred as a fallback.
- Preferred repo metadata file is `.project-pulse.json`.
- Human-readable fallback metadata file is `PROJECT_STATUS.md`.
- The scanner must not automatically create or update files inside scanned repos.
- Official next steps come from explicit planning sources first.
- Next steps and blockers are separate first-class concepts.
- Project Pulse tracks priority/focus separately from completion.
- Dashboard-editable state lives inside the Project Pulse repo.
- Editable override fields are priority, status, manual completion override, next steps, blockers, notes, and ignored.
- Dashboard overrides win for workflow decisions.
- Repo-declared and estimated values remain visible for transparency.
- Project Pulse should evolve from static HTML to a local-only dashboard app with a save layer.
- V1 is machine-local only.
- Network/mobile access is future work.
- Detail view supports the decision: work next, clarify, unblock, watch, or archive.
- Recommendation states are `work next`, `clarify`, `blocked`, `watch`, and `archive candidate`.
- Archive candidates are labeled, not hidden.
- Ignored repos are hidden from normal views but recoverable.
- Overrides should use a generated stable Project Pulse repo id with path/remote/name matching hints.
- Detail view should include a dirty working tree summary.
- Project Pulse should keep compact scan history instead of duplicating full Git history.
- History retention target is latest full scan plus 90 days of compact daily snapshots.
- Detail views should show trend indicators since last scan and over the last 30 days.
- Repos should declare intended usable state.
- Repos should declare done criteria separately from intended usable state.
- Done criteria should feed completion automatically when declared.
- V1 should support editing overrides through the UI.

## Open Decisions

- Whether to replace the PowerShell local app server with a different runtime later.
- Exact scoring profiles for each repo type.
- Whether static HTML export remains a first-class output or becomes secondary.
- Exact UI layout for list/detail navigation.
- Whether local state should ever be optionally committed for a private-only setup.

## Implementation Decisions

- V1 uses a PowerShell `HttpListener` server in `tools/Start-ProjectPulseServer.ps1`.
- V1 serves `site/app.html` on `http://localhost:3999`.
- Repo ids are deterministic `repo_` ids generated from remote URL when present, otherwise normalized local path, and persisted in `data/repo-index.json`.
- `site/project-pulse.html` is a generated static note, not the primary dashboard.
- Dashboard override saves are limited to Project Pulse-owned `data/project-overrides.json`.
