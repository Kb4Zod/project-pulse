# Metadata Scaffolding Sprint Report

Date: 2026-06-16

## Purpose

This report summarizes the recent Project Pulse metadata scaffolding sprint
covering milestones 1 through 8. It is intended as a senior-engineer handoff:
what was built, what decisions were made, how the work is validated, and what
should be reviewed next.

The sprint goal was to let Project Pulse detect repo metadata readiness during
normal read-only scans, then provide an explicit, user-initiated path to preview
and create missing metadata files for selected repos.

## Final State

Project Pulse can now:

- scan every configured repo and report metadata readiness;
- classify repos as `complete`, `machine-only`, `human-only`, `partial`,
  `missing`, `invalid`, or `unknown`;
- expose metadata readiness in scan JSON, the roster, triage cards, and detail
  view;
- filter/search repos by metadata readiness and related metadata signals;
- preview `.project-pulse.json` and `PROJECT_STATUS.md` drafts without writing;
- create only missing metadata files for a selected repo after confirmation;
- reject unsafe metadata write requests through the local server;
- rescan after creation and show updated readiness;
- validate the full scan-to-preview-to-create-to-rescan workflow with a
  repeatable end-to-end harness.

Normal scans remain read-only. The only scanned-repo write path is the explicit
metadata create-missing workflow.

## Milestone Summary

### Milestone 1: Scan Metadata Readiness

Goal: make the scanner report metadata readiness without creating or editing
files inside scanned repos.

Completed:

- Added metadata inspection to `tools/Update-ProjectPulse.ps1`.
- Added `.project-pulse.json` validation for required fields:
  `schema_version`, `type`, `usable_state`, `status`, `priority`,
  `done_criteria`, `next_steps`, and `blockers`.
- Added `PROJECT_STATUS.md` validation for required lines and sections.
- Added readiness classification and recommended actions.
- Added a `metadata` object to each repo record in `data/project-pulse.json`.
- Documented the shape in `docs/DATA_CONTRACTS.md`.

Key files:

- `tools/Update-ProjectPulse.ps1`
- `docs/DATA_CONTRACTS.md`

### Milestone 2: Metadata Readiness Test Fixtures

Goal: prove readiness behavior with repeatable generated test repos.

Completed:

- Added `tools/Test-MetadataReadiness.ps1`.
- Generated temporary Git fixture repos for the readiness buckets.
- Added regression fixtures:
  - `empty-arrays`: verifies empty JSON arrays such as `blockers: []` are valid.
  - `invalid-with-status`: verifies malformed `.project-pulse.json` remains
    `invalid` even when `PROJECT_STATUS.md` is valid.
- Verified fixture scans leave target repos unmodified.

Key files:

- `tools/Test-MetadataReadiness.ps1`
- `README.md`

### Milestone 3: Initializer Preview Mode

Goal: create a standalone applet that can inspect one repo and return metadata
drafts without writing files.

Completed:

- Added `tools/Initialize-ProjectPulseRepoMetadata.ps1`.
- Added `-Preview` mode.
- Preview verifies target path and Git root.
- Preview inspects existing repo facts and conservatively generates drafts for:
  - `.project-pulse.json`
  - `PROJECT_STATUS.md`
- Preview returns structured JSON designed for server consumption.
- Preview does not write files.

Key files:

- `tools/Initialize-ProjectPulseRepoMetadata.ps1`
- `tools/Test-MetadataInitializerPreview.ps1`

### Milestone 4: Initializer Create-Missing Mode

Goal: allow explicit creation of missing metadata files without overwriting
existing files.

Completed:

- Added `-CreateMissing` mode to the initializer.
- Reused preview inspection and draft generation.
- Wrote `.project-pulse.json` only when absent.
- Wrote `PROJECT_STATUS.md` only when absent.
- Preserved existing metadata files byte-for-byte.
- Returned structured `created`, `skipped`, and `metadataAfter` results.
- Kept Git operations read-only: no stage, commit, fetch, pull, checkout, or
  branch mutation.

Key files:

- `tools/Initialize-ProjectPulseRepoMetadata.ps1`
- `tools/Test-MetadataInitializerCreateMissing.ps1`

### Milestone 5: Server Preview And Create Endpoints

Goal: expose narrow local server endpoints for dashboard preview/create by repo
id only.

Completed:

- Added metadata server endpoints to `tools/Start-ProjectPulseServer.ps1`:
  - `GET /api/metadata-plan/{repoId}`
  - `POST /api/metadata-init/{repoId}`
- Resolved repo ids through `data/repo-index.json`.
- Rejected unknown repo ids.
- Rejected paths outside configured scan roots.
- Rejected non-Git paths and paths that are not the Git repo root.
- Added same-origin validation for preview/create paths.
- Delegated preview/create to the initializer script rather than duplicating
  write logic in the server.
- Preserved existing `/api/health`, `/api/data`, `/api/overrides`, and
  `/api/refresh` behavior.

Key files:

- `tools/Start-ProjectPulseServer.ps1`
- `tools/Test-MetadataServerEndpoints.ps1`
- `docs/ARCHITECTURE.md`

### Milestone 6: Dashboard Detail Actions

Goal: let the user preview and create metadata from the selected repo detail
view.

Completed:

- Added API wrappers in `site/js/api.js`:
  - `getMetadataPlan(repoId)`
  - `initMetadata(repoId)`
- Added a detail Metadata section in `site/js/views/detail.js`.
- Rendered readiness, recommended action, missing fields, missing sections,
  parse errors, and file readiness.
- Added `Preview metadata`.
- Added `Create missing metadata` behind confirmation.
- Added dirty-override warning before create when override edits are unsaved.
- Added create result rendering for created/skipped files and readiness after
  create.
- Wired detail `Rescan` through the existing guarded `doRefresh()` path in
  `site/js/main.js`.
- Preserved unsaved override edit protection.
- Added focused frontend test harness.

Key files:

- `site/js/api.js`
- `site/js/main.js`
- `site/js/views/detail.js`
- `site/css/app.css`
- `tools/Test-MetadataDashboardActions.mjs`

### Milestone 7: Metadata Filters And Visual Readiness

Goal: make metadata readiness visible enough in the roster and triage views to
support intentional cleanup.

Completed:

- Added `metadata` filter state in `site/js/state.js`.
- Added metadata readiness helpers:
  - `metadataReadiness(repo)`
  - `needsMetadata(repo)`
  - `metadataCounts()`
- Added roster metadata filter options:
  - `All metadata`
  - `Needs metadata`
  - `Missing`
  - `Partial`
  - `Invalid`
  - `Machine only`
  - `Human only`
  - `Complete`
  - `Unknown`
- Added metadata readiness to search haystack, including:
  - readiness phrase such as `metadata complete`;
  - recommended action;
  - `.project-pulse.json`;
  - `PROJECT_STATUS.md`;
  - missing required fields;
  - missing required lines/sections;
  - parse error text.
- Added readiness badges to roster rows and on-deck triage cards.
- Preserved ignored repo behavior.
- Added row badge escaping tests for malicious readiness text.
- Verified desktop and mobile layouts have no horizontal overflow.

Key files:

- `site/js/state.js`
- `site/js/views/roster.js`
- `site/js/views/triage.js`
- `site/index.html`
- `site/css/app.css`
- `tools/Test-MetadataRosterFilters.mjs`

### Milestone 8: End-To-End Safety And Release Validation

Goal: make the complete feature safe, documented, and ready for regular local
use.

Completed:

- Added `tools/Test-MetadataEndToEnd.ps1`.
- End-to-end harness builds temporary repos and a temporary Project Pulse
  workspace.
- Harness runs the real scanner.
- Harness starts the real local server.
- Harness exercises server metadata preview by repo id.
- Harness confirms preview does not write files.
- Harness confirms unsafe wrong-origin create is rejected.
- Harness creates missing metadata through the server.
- Harness confirms existing metadata files are preserved byte-for-byte.
- Harness refreshes the scan and verifies readiness updates to `complete`.
- Updated release docs and workflow guidance.
- Updated backlog with release state and known limitations.

Key files:

- `tools/Test-MetadataEndToEnd.ps1`
- `README.md`
- `docs/ARCHITECTURE.md`
- `docs/DATA_CONTRACTS.md`
- `docs/REPO_METADATA_GUIDE.md`
- `docs/IMPLEMENTATION_BACKLOG.md`
- `docs/METADATA_SCAFFOLDING_MILESTONES.md`

## Major Decisions

### Normal Scans Stay Read-Only

Decision: normal Project Pulse scans must never create or edit metadata files
inside watched repos.

Reasoning:

- Maintains the existing scanner safety model.
- Avoids surprising writes across many local repos.
- Keeps metadata creation user-initiated and auditable.

Implementation:

- Metadata readiness is diagnostic during scans.
- Writes happen only through `Initialize-ProjectPulseRepoMetadata.ps1
  -CreateMissing` or the server endpoint that delegates to it.

### Create-Missing Does Not Repair Existing Files

Decision: create-missing writes only absent files and skips existing metadata
files byte-for-byte.

Reasoning:

- Avoids damaging hand-authored repo metadata.
- Keeps first release scope clear and safe.
- Makes partial/invalid repair a separate future workflow.

Implication:

- `partial` and `invalid` repos may still require manual edits after preview.
- Preview can be used as a drafting aid, but create-missing will not overwrite.

### Browser Sends Repo Ids, Not Paths

Decision: metadata server endpoints accept repo ids only.

Reasoning:

- Prevents arbitrary path writes from browser input.
- Keeps path resolution inside Project Pulse-owned state.
- Allows root containment and Git root validation before any write.

Implementation:

- Server resolves through `data/repo-index.json`.
- Paths outside configured roots are rejected.
- Non-Git and non-root paths are rejected.

### Same-Origin Protection Applies To Metadata Endpoints

Decision: metadata preview/create requests with wrong `Origin` or `Referer` are
rejected.

Reasoning:

- The dashboard is local, but browser-triggered writes still need a basic
  local-web safety boundary.
- CLI/local clients may omit those headers, so absent headers are allowed.

### One Repo At A Time

Decision: no batch scaffolding in this release.

Reasoning:

- Creating files in many repos at once has a higher safety and review burden.
- A per-repo detail flow gives the user draft visibility before each write.
- Roster metadata filters now make cleanup discovery easy without batch writes.

### Metadata Counts Exclude Ignored Repos By Default

Decision: metadata counts match recommendation bucket count semantics and
exclude ignored repos by default.

Reasoning:

- Keeps normal dashboard views focused on active/non-ignored repos.
- Users can still include or isolate ignored repos with the ignored filter.

### Unknown Is A Legacy/Defensive Readiness State

Decision: frontend treats repos with no `metadata` object as `unknown`.

Reasoning:

- Protects the dashboard from older generated scan JSON.
- Avoids classifying absent scan metadata as repo metadata missing.

## Validation Commands

The sprint was validated with:

```powershell
node --check site\js\api.js
node --check site\js\main.js
node --check site\js\state.js
node --check site\js\views\detail.js
node --check site\js\views\roster.js
node --check site\js\views\triage.js
node --check tools\Test-MetadataDashboardActions.mjs
node --check tools\Test-MetadataRosterFilters.mjs
powershell -NoProfile -Command '$script = Get-Content -LiteralPath ''.\tools\Test-MetadataEndToEnd.ps1'' -Raw; [void][scriptblock]::Create($script); Write-Host ''PowerShell parser check passed.'' '
node tools\Test-MetadataDashboardActions.mjs
node tools\Test-MetadataRosterFilters.mjs
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataReadiness.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataInitializerPreview.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataInitializerCreateMissing.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataServerEndpoints.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataEndToEnd.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataReadinessParity.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Update-ProjectPulse.ps1
git diff --check
```

Latest observed configured-root scan result:

- Repos scanned: 21
- Generated data: `data\project-pulse.json`
- Repo index: `data\repo-index.json`
- History snapshot: `data\history\2026-06-16.json`

Live dashboard smoke check:

- URL: `http://localhost:44006/`
- Metadata filter present.
- 21 rows loaded.
- Metadata readiness badges rendered.
- No horizontal overflow observed in the in-app browser check.

## Test Coverage Map

| Test | Primary Coverage |
| --- | --- |
| `tools\Test-MetadataReadiness.ps1` | scanner readiness buckets, malformed JSON, scan read-only behavior |
| `tools\Test-MetadataInitializerPreview.ps1` | read-only preview drafts, sparse repos, existing metadata preservation in drafts |
| `tools\Test-MetadataInitializerCreateMissing.ps1` | create only absent files, preserve existing files, generated file validity |
| `tools\Test-MetadataServerEndpoints.ps1` | repo-id endpoint resolution, containment, CSRF/same-origin rejection, legacy endpoint health |
| `tools\Test-MetadataDashboardActions.mjs` | detail preview/create/rescan actions, dirty override preservation |
| `tools\Test-MetadataRosterFilters.mjs` | metadata filtering, counts, search, ignored behavior, row badges, escaping |
| `tools\Test-MetadataEndToEnd.ps1` | full scan-to-preview-to-create-to-rescan release workflow |
| `tools\Test-MetadataReadinessParity.ps1` | scanner and initializer classify readiness identically (single-source-of-truth guard) |

## Review Checklist For Incoming Engineer

Recommended review path:

1. Read `docs/METADATA_SCAFFOLDING_MILESTONES.md` for the original milestone
   contract.
2. Review scanner metadata logic in `tools/Update-ProjectPulse.ps1`.
3. Review initializer modes in `tools/Initialize-ProjectPulseRepoMetadata.ps1`.
4. Review server path resolution and endpoint safety in
   `tools/Start-ProjectPulseServer.ps1`.
5. Review frontend state/filter changes in `site/js/state.js` and
   `site/js/views/roster.js`.
6. Review detail action flow in `site/js/views/detail.js`.
7. Run `tools\Test-MetadataEndToEnd.ps1` first, then the lower-level fixture
   tests if the end-to-end harness fails.
8. Confirm generated/local `data/` output and scanned repo metadata writes are
   expected for the test being run.

Specific areas worth scrutinizing:

- `Resolve-MetadataRepo` path containment and Git root checks.
- Same-origin handling in the local server.
- Initializer draft quality for sparse repos.
- Whether `repair-metadata` should become an explicit future feature.
- Whether metadata counts should ever become context-sensitive to ignored
  filter state.
- Whether the generated `PROJECT_STATUS.md` prose is good enough for long-term
  human maintenance.

## Known Limitations

- Repair/update of existing partial or invalid metadata is manual.
- Batch scaffolding is intentionally not implemented.
- The dashboard can create missing metadata but does not stage or commit those
  files.
- Same-origin checks are local-web safety, not full authentication.
- Network/mobile access remains out of scope.
- Metadata readiness counts exclude ignored repos by default.
- The initializer uses conservative inference; generated drafts should be
  reviewed by a human.

## Recommended Next Work

1. Add a manual repair workflow for `partial` and `invalid` metadata.
2. Add an optional post-create affordance to open or reveal created files.
3. Consider a batch preview-only mode before any batch create workflow.
4. Add docs examples showing before/after readiness transitions.
5. ~~Add a developer note for maintaining parity between scanner readiness
   logic and initializer validation logic.~~ **Done (post-sprint):** the
   readiness validators were unified into `tools/ProjectPulse.Common.psm1` and
   are guarded by `tools/Test-MetadataReadinessParity.ps1`.
6. Consider richer audit logging for metadata create actions in Project
   Pulse-owned state.

## Files Added Or Heavily Updated

Added:

- `.project-pulse.json`
- `PROJECT_STATUS.md`
- `docs/METADATA_SCAFFOLDING_MILESTONES.md`
- `docs/REPO_METADATA_GUIDE.md`
- `docs/METADATA_SCAFFOLDING_SPRINT_REPORT.md`
- `tools/Initialize-ProjectPulseRepoMetadata.ps1`
- `tools/Test-MetadataDashboardActions.mjs`
- `tools/Test-MetadataEndToEnd.ps1`
- `tools/Test-MetadataInitializerCreateMissing.ps1`
- `tools/Test-MetadataInitializerPreview.ps1`
- `tools/Test-MetadataReadiness.ps1`
- `tools/Test-MetadataReadinessParity.ps1` (post-sprint hardening)
- `tools/Test-MetadataRosterFilters.mjs`
- `tools/Test-MetadataServerEndpoints.ps1`

Updated:

- `README.md`
- `tools/ProjectPulse.Common.psm1` (post-sprint: now owns the shared metadata readiness validators)
- `docs/ARCHITECTURE.md`
- `docs/DATA_CONTRACTS.md`
- `docs/IMPLEMENTATION_BACKLOG.md`
- `site/css/app.css`
- `site/index.html`
- `site/js/api.js`
- `site/js/main.js`
- `site/js/state.js`
- `site/js/views/detail.js`
- `site/js/views/roster.js`
- `site/js/views/triage.js`
- `tools/Start-ProjectPulseServer.ps1`
- `tools/Update-ProjectPulse.ps1`

Generated/local outputs may also have changed after validation scans:

- `data/project-pulse.json`
- `data/repo-index.json`
- `data/history/2026-06-16.json`
- `site/project-pulse.html`

These are local/generated state and should be reviewed according to the repo's
normal ignore and release policy.
