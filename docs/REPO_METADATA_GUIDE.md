# Project Pulse Repo Metadata Guide

Project Pulse works best when each watched repo declares its current state in
one or both of these files at the repo root:

- `.project-pulse.json` - preferred machine-readable metadata.
- `PROJECT_STATUS.md` - human-readable fallback and planning note.

Normal Project Pulse scans only read these files. They do not create or edit
files inside watched repos.

When a watched repo is missing one or both files, use the dashboard or the
initializer command to scaffold them explicitly. Scaffolding is separate from
normal scanning and creates only files that do not already exist.

## Which File To Use

Use `.project-pulse.json` when you want the dashboard to get the most reliable
type, usable state, completion, next steps, and blockers. If this file exists,
Project Pulse reads it before `PROJECT_STATUS.md`.

Use `PROJECT_STATUS.md` when humans need an easy status note in the repo, or
when a repo is not ready for JSON metadata yet. It is also useful as the
source-of-truth explanation behind the shorter JSON fields.

Best practice for repos you actively watch:

- Keep both files.
- Treat `PROJECT_STATUS.md` as the readable explanation.
- Treat `.project-pulse.json` as the dashboard contract.
- Keep the two files in sync when status, next steps, blockers, or done
  criteria change.

## What Project Pulse Needs To Know

Each watched repo should answer these questions:

- What kind of repo is this?
- What does "usable" or "done" mean for this repo?
- Is it active, paused, blocked, complete, archived, or unknown?
- Should it be active focus, next up, watched, paused, or archived?
- What criteria decide completion?
- What are the next concrete actions?
- What blockers prevent progress?

Avoid vague next steps such as "clean up" or "improve docs." Prefer steps that
someone can act on without rediscovering the project.

Good next steps:

- Add validation for malformed `.project-pulse.json` files.
- Write the first install example in `README.md`.
- Decide whether the local dashboard should support saved filters.

Weak next steps:

- Fix stuff.
- Work on UI.
- Make it better.

## `.project-pulse.json`

Create this file at the root of a watched repo.

Required fields:

- `schema_version`: use `1`.
- `type`: repo category.
- `usable_state`: one sentence describing what done or usable means.
- `status`: current project state.
- `priority`: how Project Pulse should treat the repo in planning.
- `done_criteria`: checkable completion criteria.
- `next_steps`: concrete actions to take next.
- `blockers`: current blockers, or an empty array when there are none.

Optional field:

- `completion`: number from `0` to `100`. Prefer using `done_criteria` instead
  unless a credible source already declares completion.

Template:

```json
{
  "schema_version": 1,
  "type": "cli/tool",
  "usable_state": "This repo is done when the CLI can scan configured repos and generate a useful local dashboard for choosing what to work on next.",
  "status": "active",
  "priority": "watch",
  "done_criteria": [
    {
      "id": "readonly-scan",
      "label": "Scanner reads repos without modifying them",
      "status": "done"
    },
    {
      "id": "clear-next-steps",
      "label": "Dashboard shows clear next steps and blockers",
      "status": "todo"
    }
  ],
  "next_steps": [
    "Add validation for malformed repo metadata.",
    "Document the recommended watched-repo metadata files."
  ],
  "blockers": []
}
```

Allowed `type` values:

- `app/site`
- `cli/tool`
- `library/package`
- `docs/knowledge-base`
- `learning/curriculum`
- `experiment/prototype`

Recommended `status` values:

- `active` - currently being built or maintained.
- `paused` - intentionally not in current focus.
- `blocked` - cannot progress until a named blocker is resolved.
- `complete` - intended usable state is achieved.
- `archive` - retained for history, unlikely to resume.
- `unknown` - not enough evidence to state current status.

Recommended `priority` values:

- `active` - current focus.
- `next` - should be worked soon.
- `watch` - track but do not prioritize.
- `paused` - intentionally deprioritized.
- `archive` - keep out of active planning.

Done criteria `status` values:

- `done`
- `in_progress`
- `todo`
- `blocked`
- `skipped`

Completion is calculated from `done_criteria` when present. Items marked
`done` count as complete. Items marked `skipped` are excluded from the
denominator. Items marked `todo`, `in_progress`, or `blocked` count as
incomplete.

## `PROJECT_STATUS.md`

Create this file at the root of a watched repo when you want a readable status
note. Project Pulse can parse it when `.project-pulse.json` is absent.

Required shape:

```markdown
# Project Status

Type: cli/tool
Status: active
Priority: watch
Completion: 50%

## Intended Usable State

This repo is done when the CLI can scan configured repos and generate a useful
local dashboard for choosing what to work on next.

## Done Criteria

- [x] Scanner reads repos without modifying them.
- [ ] Dashboard shows clear next steps and blockers.
- [ ] Metadata validation is documented.

## Current Status

The scanner and dashboard are usable locally. Metadata guidance still needs to
be documented and validated across watched repos.

## Next Steps

- Add validation for malformed repo metadata.
- Document the recommended watched-repo metadata files.

## Blockers

- None currently.
```

Parser notes:

- `Type:`, `Status:`, `Priority:`, and `Completion:` are read from simple
  top-level lines.
- `## Intended Usable State`, `## Done Criteria`, `## Next Steps`, and
  `## Blockers` are the important sections.
- Checkbox items in `## Done Criteria` become done criteria.
- Bullets in `## Next Steps` become dashboard next steps.
- Bullets in `## Blockers` become dashboard blockers.
- `None currently.`, `No blockers.`, `N/A`, and similar blocker placeholders
  are treated as no blockers.

## How This Affects Recommendations

Project Pulse combines repo metadata with Git facts and dashboard overrides.

Metadata helps the dashboard:

- show an accurate repo type;
- calculate completion from done criteria;
- separate next steps from blockers;
- classify blocked, archived, active, and watch-only repos;
- explain why a repo is recommended as `work next`, `clarify`, `blocked`,
  `watch`, or `archive`.

Dashboard overrides can still win for workflow fields such as priority, status,
manual completion, next steps, blockers, notes, and ignored state. Those
overrides live in Project Pulse local state, not in watched repos.

## Scaffolding Missing Metadata

Dashboard workflow:

1. Run a normal Project Pulse scan.
2. Open the dashboard and set the metadata filter to `Needs metadata`,
   `Missing`, `Machine only`, or `Human only`.
3. Select a repo and use `Preview metadata` in the detail Metadata section.
4. Review the generated `.project-pulse.json` and `PROJECT_STATUS.md` drafts.
5. Use `Create missing metadata` only when you want Project Pulse to write the
   absent files into that selected repo.
6. Click `Rescan` after creation and review the new files in that repo's Git
   working tree.

Command-line equivalent:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Initialize-ProjectPulseRepoMetadata.ps1 -RepoPath "S:\Dev\Example" -Preview
powershell -NoProfile -ExecutionPolicy Bypass -File .\tools\Initialize-ProjectPulseRepoMetadata.ps1 -RepoPath "S:\Dev\Example" -CreateMissing
```

Create-missing mode does not overwrite or repair existing metadata. If a repo is
`partial` or `invalid`, use preview as a drafting aid, then edit the existing
file manually until the next scan reports the desired readiness.

## Recommended Maintenance Rhythm

For watched repos, update the metadata when:

- a repo moves from idea to active work;
- a repo becomes blocked or unblocked;
- the next meaningful action changes;
- a done criterion is completed;
- the intended usable state changes;
- the repo should move to `archive` or `complete`.

If you only know one thing, write the next action. A clear `next_steps` array or
`## Next Steps` section is often enough to make a repo useful in Project Pulse.
