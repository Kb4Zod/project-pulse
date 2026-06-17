# Project Pulse Implementation Backlog

## Phase 0: Spec Foundation

- [x] Capture product spec.
- [x] Capture architecture direction.
- [x] Capture data contracts.
- [x] Capture implementation backlog.
- [x] Add Git ignore rules for generated/local state.

## Phase 1: Source Hygiene

- [ ] Decide first commit contents.
- [ ] Make first commit.
- [x] Keep generated scan data and HTML out of Git by default.
- [ ] Add a short contributor/development note if the tool grows beyond scripts.

## Phase 2: Scan Model

- [x] Add repo ids and matching hints.
- [x] Split scanned facts from computed fields.
- [x] Add repo type field with declared/inferred source.
- [x] Add intended usable state.
- [x] Add done criteria parsing from `.project-pulse.json`.
- [x] Add `PROJECT_STATUS.md` fallback parsing for type, usable state, done criteria, next steps, and blockers.
- [x] Improve next-step extraction to prefer explicit planning sources.
- [x] Separate official next steps from low-confidence TODO/code signals.
- [x] Add dirty working tree summary counts and sample paths.
- [x] Add recent activity counts for 7/30/90 days.

## Phase 3: Completion And Recommendation Engine

- [x] Compute completion from done criteria where declared.
- [x] Preserve explicit completion support.
- [x] Preserve estimated completion fallback.
- [x] Label completion source: override, done criteria, declared, estimated.
- [x] Implement recommendation states: `work next`, `clarify`, `blocked`, `watch`, `archive candidate`.
- [x] Add recommendation reasons.
- [x] Add repo-type-aware scoring profiles.

## Phase 4: Project Pulse State

- [x] Add `data/project-overrides.json` support.
- [x] Add `data/repo-index.json` support.
- [x] Merge overrides into dashboard view model.
- [x] Add ignored repo support.
- [x] Add compact history snapshot writing.
- [x] Retain compact history for 90 days.
- [x] Add trend calculations: since last scan and last 30 days.

## Phase 5: Local App

- [x] Choose local app runtime.
- [x] Serve dashboard on localhost.
- [x] Load latest scan, overrides, repo index, and history.
- [x] Save overrides through a local API.
- [x] Prevent scanned-repo write endpoints.
- [x] Add basic error handling for malformed override/state files.

## Phase 6: Dashboard UI

- [x] Keep repo card grid/list.
- [x] Add click-through detail view.
- [x] Add filters for recommendation, repo type, priority, status, dirty state, and ignored state.
- [x] Add editable priority/status/notes/ignored controls.
- [x] Add editable next steps and blockers.
- [x] Add manual completion override with clear label.
- [x] Show source/confidence for completion and type.
- [x] Show trend indicators.
- [x] Show recommendation reasons.

## Phase 7: Validation

- [x] Run scanner against configured roots.
- [x] Validate generated JSON shape.
- [x] Validate overrides merge behavior.
- [x] Validate history retention behavior.
- [x] Validate local app can save overrides.
- [x] Verify dashboard list and detail views through served app checks.
- [x] Confirm scanned repos remain unmodified after a full scan and UI edit pass.
- [x] Validate metadata scaffolding end to end from scan to preview to create to rescan.

## Metadata Scaffolding Release Notes

- [x] Scanner reports metadata readiness without writing into watched repos.
- [x] Initializer preview mode emits draft `.project-pulse.json` and `PROJECT_STATUS.md` without writes.
- [x] Initializer create-missing mode writes only absent metadata files.
- [x] Server metadata endpoints resolve repo ids through Project Pulse state and reject unsafe origins.
- [x] Dashboard detail view can preview/create/rescan metadata for the selected repo.
- [x] Roster and triage views expose metadata readiness badges and filters.
- [x] End-to-end validation is covered by `tools\Test-MetadataEndToEnd.ps1`.

Post-sprint hardening (review defects D1-D7):

- [x] D1 Scanner and initializer share one readiness validator in `tools\ProjectPulse.Common.psm1`; parity is guarded by `tools\Test-MetadataReadinessParity.ps1`.
- [x] D2 Dashboard preview labels which drafts create-missing will write vs skip.
- [x] D3 Invalid metadata shows a clear "create-missing will not repair this" warning.
- [x] D4 Generated `.project-pulse.json` and `PROJECT_STATUS.md` agree on completion.
- [x] D5 One shared read-only git wrapper (with `safe.directory`) across scanner, server, and initializer.
- [x] D6 Refresh runs as a non-blocking background scan with `GET /api/scan-status`.
- [x] D7 Project Pulse dogfoods its own metadata, guarded by `tools\Test-SelfMetadata.ps1`.
- [x] `tools\Test-All.ps1` runs the whole growing suite in one pass.

Remaining limitations:

- Repair/update of existing partial or invalid metadata is manual; create-missing intentionally skips existing files.
- Batch scaffolding is intentionally not implemented. The current workflow is one selected repo at a time.
- Metadata counts exclude ignored repos by default, matching recommendation bucket counts.
- Network/mobile access remains out of scope for this local-only release.

## Later

- [ ] Add mobile/local-network access.
- [ ] Add authentication or explicit local-network trust model.
- [ ] Add Markdown report output.
- [x] Add repo metadata initialization command that writes only when explicitly invoked. See [metadata scaffolding milestones](METADATA_SCAFFOLDING_MILESTONES.md).
- [ ] Add richer milestone support.
- [ ] Add ambiguity resolution for moved repos.
