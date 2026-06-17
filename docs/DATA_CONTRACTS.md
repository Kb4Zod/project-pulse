# Project Pulse Data Contracts

## `.project-pulse.json`

Preferred repo-declared metadata file. It lives inside an individual scanned repo and is read-only from Project Pulse's normal scanner.

Example:

```json
{
  "schema_version": 1,
  "type": "cli/tool",
  "usable_state": "The CLI scans configured repos and generates a useful local dashboard for choosing what to work on next.",
  "status": "active",
  "priority": "next",
  "completion": 60,
  "done_criteria": [
    {
      "id": "scan-readonly",
      "label": "Scanner reads repos without modifying them",
      "status": "done"
    },
    {
      "id": "detail-view",
      "label": "Dashboard has click-through repo detail views",
      "status": "todo"
    }
  ],
  "next_steps": [
    "Add Project Pulse-owned overrides file.",
    "Add repo detail view."
  ],
  "blockers": [
    "Need final decision on local app runtime."
  ]
}
```

## Repo Type Values

Allowed initial values:

- `app/site`
- `cli/tool`
- `library/package`
- `docs/knowledge-base`
- `learning/curriculum`
- `experiment/prototype`

## Status Values

Recommended initial values:

- `active`
- `paused`
- `blocked`
- `complete`
- `archive`
- `unknown`

## Priority Values

Recommended initial values:

- `active`
- `next`
- `watch`
- `paused`
- `archive`

Priority is user-editable from the dashboard and may be overridden in Project Pulse-owned state.

## Done Criteria Status Values

Recommended initial values:

- `done`
- `in_progress`
- `todo`
- `blocked`
- `skipped`

Completion from done criteria should count `done` items as complete. `skipped` items should be excluded from the denominator. `blocked`, `todo`, and `in_progress` should count as incomplete.

## `PROJECT_STATUS.md`

Human-readable fallback status file. This format is intentionally simple.

Recommended sections:

```markdown
# Project Status

Type: cli/tool
Status: active
Priority: next
Completion: 60%

## Intended Usable State

The CLI scans configured repos and generates a useful local dashboard for choosing what to work on next.

## Done Criteria

- [x] Scanner reads repos without modifying them.
- [ ] Dashboard has click-through repo detail views.
- [ ] Dashboard can save Project Pulse-owned overrides.

## Next Steps

- Add Project Pulse-owned overrides file.
- Add repo detail view.

## Blockers

- Need final decision on local app runtime.
```

## Repo Metadata Readiness

Every scanned repo record includes a `metadata` object that reports whether the
repo has the recommended Project Pulse metadata files. This is diagnostic only:
normal scans remain read-only and never create or edit these files.

Example:

```json
{
  "metadata": {
    "projectPulseJson": {
      "exists": true,
      "valid": true,
      "path": "C:\\Path\\To\\Repos\\example\\.project-pulse.json",
      "missingRequiredFields": [],
      "parseError": null
    },
    "projectStatusMd": {
      "exists": false,
      "valid": false,
      "path": "C:\\Path\\To\\Repos\\example\\PROJECT_STATUS.md",
      "missingRequiredLines": [
        "Type:",
        "Status:",
        "Priority:",
        "Completion:"
      ],
      "missingRequiredSections": [
        "## Intended Usable State",
        "## Done Criteria",
        "## Current Status",
        "## Next Steps",
        "## Blockers"
      ]
    },
    "readiness": "machine-only",
    "recommendedAction": "create-project-status"
  }
}
```

Readiness values:

- `complete`: both `.project-pulse.json` and `PROJECT_STATUS.md` exist and have
  the expected shape.
- `machine-only`: `.project-pulse.json` is usable, but `PROJECT_STATUS.md` is
  missing or incomplete.
- `human-only`: `PROJECT_STATUS.md` is usable, but `.project-pulse.json` is
  missing or incomplete.
- `partial`: at least one metadata file exists, but neither file is complete
  enough to be the clear source of truth.
- `missing`: neither metadata file exists.
- `invalid`: metadata exists but cannot be parsed safely, such as malformed
  `.project-pulse.json`.

Recommended actions are stable strings intended for the dashboard:

- `none`
- `create-metadata`
- `create-project-status`
- `create-project-pulse-json`
- `repair-metadata`
- `repair-project-pulse-json`

## Metadata Scaffolding API Responses

The local server exposes metadata scaffolding by Project Pulse repo id only.
Browser requests never send filesystem paths for this workflow.

Preview response:

```json
{
  "ok": true,
  "repoId": "repo_01HXYZ",
  "plan": {
    "mode": "preview",
    "repoPath": "C:\\Path\\To\\Repos\\example",
    "drafts": {
      "projectPulseJson": {
        "path": "C:\\Path\\To\\Repos\\example\\.project-pulse.json",
        "content": "{ ... }"
      },
      "projectStatusMd": {
        "path": "C:\\Path\\To\\Repos\\example\\PROJECT_STATUS.md",
        "content": "# Project Status\n..."
      }
    },
    "writes": []
  }
}
```

Create-missing response:

```json
{
  "ok": true,
  "repoId": "repo_01HXYZ",
  "result": {
    "mode": "create-missing",
    "created": [
      {
        "path": "C:\\Path\\To\\Repos\\example\\.project-pulse.json"
      }
    ],
    "skipped": [
      {
        "path": "C:\\Path\\To\\Repos\\example\\PROJECT_STATUS.md",
        "reason": "exists"
      }
    ],
    "metadataAfter": {
      "readiness": "machine-only"
    }
  }
}
```

Create-missing writes only absent `.project-pulse.json` and
`PROJECT_STATUS.md` files. Existing files are reported in `skipped` and must be
preserved byte-for-byte.

## Project Pulse Override File

Project Pulse-owned overrides should live in `data/project-overrides.json`.

This file is local state and should be ignored by Git by default.

Example:

```json
{
  "schema_version": 1,
  "repos": {
    "repo_01HXYZ": {
      "priority": "next",
      "status": "active",
      "completion_override": 70,
      "next_steps": [
        "Review generated detail view and tune fields."
      ],
      "blockers": [],
      "notes": "Good candidate for next implementation pass.",
      "ignored": false,
      "updated_at": "2026-05-31T00:00:00-07:00"
    }
  }
}
```

## Repo Index File

Project Pulse-owned repo identity should live in `data/repo-index.json`.

Example:

```json
{
  "schema_version": 1,
  "repos": {
    "repo_01HXYZ": {
      "name": "project-pulse",
      "path": "C:\\Path\\To\\Repos\\project-pulse",
      "remote": null,
      "first_seen": "2026-05-31T00:00:00-07:00",
      "last_seen": "2026-05-31T00:00:00-07:00"
    }
  }
}
```

## Compact History Snapshot

Compact daily snapshots should live in `data/history/YYYY-MM-DD.json`.

Example repo entry:

```json
{
  "repo_id": "repo_01HXYZ",
  "name": "project-pulse",
  "completion": 60,
  "priority": "next",
  "status": "active",
  "recommendation": "work next",
  "blocker_count": 0,
  "next_step_count": 2,
  "dirty": {
    "modified": 1,
    "added": 0,
    "deleted": 0,
    "untracked": 3
  },
  "latest_commit": {
    "hash": "abc1234",
    "date": "2026-05-31T00:00:00-07:00",
    "subject": "Add dashboard detail view"
  }
}
```
