# Project Pulse

Project Pulse is a machine-local repo decision dashboard. It scans local Git repos in a read-only way and helps answer:

> Is this repo worth putting time into next, and what exactly should I do first?

The default public config uses a placeholder root:

- `C:\Path\To\Repos`

For your own machine, copy `project-pulse.config.json` to
`project-pulse.config.local.json` and set the `roots` array there. The local
config file is ignored by Git.

It writes scan data to `data\project-pulse.json`, maintains Project Pulse-owned state under `data\`, and serves the dashboard from `site\` (a small set of ES modules behind `site\index.html`).

The dashboard is decision-oriented:

- **On deck strip** — the top three repos ranked by an explainable attention score, so the page answers "where should time go?" before you scroll.
- **Bucket-grouped roster** — repos grouped by recommendation (work next / blocked / clarify / watch / archive) with filter chips, search, and keyboard navigation (`j`/`k`, `/`).
- **Decision-first detail view** — recommendation, reasons, and score breakdown at the top; evidence (signals, dirty files, trends) collapsible below; editable Project Pulse overrides with unsaved-edit protection.

## Specs

- [Product spec](docs/PROJECT_SPEC.md)
- [Architecture](docs/ARCHITECTURE.md)
- [Data contracts](docs/DATA_CONTRACTS.md)
- [Implementation backlog](docs/IMPLEMENTATION_BACKLOG.md)
- [Metadata scaffolding milestones](docs/METADATA_SCAFFOLDING_MILESTONES.md)
- [Decision log](docs/DECISIONS.md)

## Safety model

The scanner is intentionally read-only:

- It never runs `git pull`, `git fetch`, `git checkout`, `git add`, `git commit`, or any command that changes branches or remotes.
- It sets `GIT_OPTIONAL_LOCKS=0` before Git calls so Git avoids optional index locks.
- It writes only inside this Project Pulse workspace.
- It reads files such as README, TODO, ROADMAP, package metadata, and Git history from the target repos.

## Requirements

- **Windows** — the scanner and dashboard server are PowerShell scripts, and the
  server uses `System.Net.HttpListener`.
- **PowerShell 5.1+** (Windows PowerShell) or **PowerShell 7+** (`pwsh`).
- **Git** available on `PATH` (the scanner shells out to read-only Git commands).
- **Node.js** — only needed to run the two browser-stub UI tests
  (`Test-MetadataDashboardActions.mjs`, `Test-MetadataRosterFilters.mjs`); it is
  not required to run the dashboard itself.

## Run

Refresh the scan:

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\Update-ProjectPulse.ps1
```

Start the local dashboard:

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\Start-ProjectPulseServer.ps1
```

Then open:

```text
http://localhost:3999
```

The generated `site\project-pulse.html` is now only a static note that points to the local app.

## Validate

Run the whole suite in one pass (syntax checks plus every harness below, with a
pass/fail summary):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-All.ps1
```

Or run an individual harness. Run the metadata readiness fixture test:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataReadiness.ps1
```

The test generates temporary Git repos for `complete`, `machine-only`,
`human-only`, `missing`, `invalid`, and `partial` readiness. It also includes
two regression fixtures for later debugging: `empty-arrays` verifies that
present empty JSON arrays such as `blockers: []` are valid, and
`invalid-with-status` verifies that malformed `.project-pulse.json` remains
`invalid` even when `PROJECT_STATUS.md` is valid.

Run the metadata initializer preview fixture test:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataInitializerPreview.ps1
```

Preview metadata scaffolding for one repo:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Initialize-ProjectPulseRepoMetadata.ps1 -RepoPath "C:\Path\To\Repo" -Preview
```

Preview mode emits JSON drafts for `.project-pulse.json` and
`PROJECT_STATUS.md` and reports `writes: []`. It is intentionally read-only;
creation is handled by create-missing mode below.

Run the metadata initializer create-missing fixture test:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataInitializerCreateMissing.ps1
```

Run the metadata server endpoint fixture test:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataServerEndpoints.ps1
```

Run the metadata dashboard action fixture test:

```powershell
node .\tools\Test-MetadataDashboardActions.mjs
```

This focused UI harness imports the real dashboard modules with a small browser
stub and verifies the detail-panel metadata actions: preview renders drafts,
dirty override edits survive preview/create, create is confirmation-gated, the
create result shows readiness after scaffolding, and the detail Rescan button is
wired back to the existing guarded refresh flow.

Run the metadata roster filter fixture test:

```powershell
node .\tools\Test-MetadataRosterFilters.mjs
```

This harness verifies the Milestone 7 roster workflow: readiness filters compose
with the existing recommendation/type/priority/dirty/ignored filters, metadata
readiness is searchable, readiness counts exclude ignored repos by default, and
row badges render alongside dirty/ignored indicators with escaped text.

Run the full metadata scaffolding release validation:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Test-MetadataEndToEnd.ps1
```

This end-to-end harness builds temporary repos and a temporary Project Pulse
workspace, then proves the full workflow: normal scan stays read-only, server
data exposes metadata readiness, preview does not write, unsafe create requests
are rejected, create-missing writes only absent metadata files, existing
metadata files are preserved byte-for-byte, and rescan reflects the new
readiness.

Create missing metadata files for one repo:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Initialize-ProjectPulseRepoMetadata.ps1 -RepoPath "C:\Path\To\Repo" -CreateMissing
```

Create-missing mode writes only absent `.project-pulse.json` and
`PROJECT_STATUS.md` files. Existing metadata files are skipped and must remain
byte-for-byte unchanged; repair/update behavior is intentionally left for a
later milestone.

The local server exposes metadata scaffolding through repo-id-only endpoints:

- `GET /api/metadata-plan/{repoId}` previews metadata scaffolding.
- `POST /api/metadata-init/{repoId}` creates only missing metadata files.

Those endpoints resolve paths through `data\repo-index.json`, reject paths
outside configured scan roots, and do not accept browser-provided filesystem
paths.

## Metadata scaffolding workflow

After a scan, use the dashboard metadata filter to find repos that need
metadata:

- `Needs metadata` shows missing, partial, invalid, machine-only, and
  human-only repos.
- `Missing`, `Partial`, `Invalid`, `Machine only`, `Human only`, `Complete`,
  and `Unknown` narrow the roster to one readiness bucket.
- Selecting a repo shows the detail Metadata section, where `Preview metadata`
  renders the exact drafts and `Create missing metadata` writes only absent
  metadata files after confirmation.

After creating metadata, click `Rescan` so the roster and detail readiness
refresh from the newly created files. Review the created files in that repo's
normal Git workflow.

## Optional daily refresh

When you are ready, register a Windows Scheduled Task:

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\Register-DailyProjectPulseTask.ps1
```

To choose a different time:

```powershell
powershell -ExecutionPolicy Bypass -File .\tools\Register-DailyProjectPulseTask.ps1 -At "8:30AM"
```

This only refreshes the local dashboard. It does not pull, fetch, or edit any repo.

## Dashboard edits

The dashboard can edit Project Pulse-owned fields:

- priority
- status
- manual completion override
- next steps
- blockers
- notes
- ignored

Those edits are saved to `data\project-overrides.json`. They never write into scanned repos.

Overrides change the recommendation instantly: the dashboard re-runs the same rule set the scanner uses (see [Architecture — recommendation engine](docs/ARCHITECTURE.md#recommendation-engine)) without waiting for a rescan.

## Optional repo status file

For better completion and next-step quality, repos should declare their Project Pulse metadata when possible.

Preferred machine-readable file:

```text
.project-pulse.json
```

Human-readable fallback:

```text
PROJECT_STATUS.md
```

Project Pulse reads those files when present, but normal scans do not create or edit them.

To scaffold metadata for a repo that needs it, use the built-in initializer
(`tools/Initialize-ProjectPulseRepoMetadata.ps1`) or the dashboard's
**Preview metadata** / **Create missing metadata** actions described in the
metadata scaffolding workflow above.

See:

- [Repo metadata guide](docs/REPO_METADATA_GUIDE.md)
- [`.project-pulse.json` example](docs/examples/project-pulse.example.json)
- [`PROJECT_STATUS.md` example](docs/examples/PROJECT_STATUS.example.md)

## Local state

Generated scan output and dashboard-edited state live under `data/` and `site/`. These files may contain local paths, repo metadata, and personal project notes, so they are ignored by Git by default.

## License

[MIT](LICENSE).
