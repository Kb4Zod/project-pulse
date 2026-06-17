# Project Pulse Product Spec

## Purpose

Project Pulse is a machine-local repo decision dashboard. It helps answer one practical question:

> Is this repo worth putting time into next, and what exactly should I do first?

The dashboard scans configured local Git repo roots in a read-only way, summarizes each repo's state, and provides a click-through detail view for deciding whether to work, clarify, unblock, watch, or archive a repo.

## Success Definition

This project reaches its intended usable state when Project Pulse provides a local dashboard where the user can:

- See every scanned repo with completion percentage, priority, status, recommendation, latest activity, and next steps.
- Click into a repo detail view that explains the repo's high-level state.
- See whether completion is declared, computed from done criteria, manually overridden, or estimated.
- See next steps and blockers separately.
- Edit Project Pulse-owned workflow fields without modifying scanned repos.
- Review recent change/trend signals from Project Pulse scan history.

## Core Principles

- Scanned repos are read-only unless the user explicitly uses a separate write command.
- Dashboard-editable state lives inside the Project Pulse repo, not inside scanned repos.
- Declared repo metadata is preferred over inferred metadata.
- Inference is allowed, but it must be labeled and explainable.
- The dashboard is for deciding focus, not for replacing Git, issue trackers, or project management systems.
- Machine-local comes first; network/mobile access is a later phase.

## V1 Scope

V1 is a machine-local dashboard app that:

- Scans configured roots for Git repos.
- Reads Git metadata, README/status files, package metadata, and planning files.
- Supports declared metadata from `.project-pulse.json`.
- Supports a human-readable fallback from `PROJECT_STATUS.md`.
- Computes or displays completion percentage.
- Separates next steps from blockers.
- Saves user overrides inside the Project Pulse repo.
- Tracks compact daily history for 90 days.
- Provides repo cards and click-through detail views.
- Produces explainable attention recommendations.

## Out Of Scope For V1

- Writing files into scanned repos automatically.
- Pulling, fetching, checking out, staging, committing, or otherwise mutating scanned repos.
- Network/mobile dashboard access.
- Authentication and multi-user editing.
- Full issue-tracker replacement.
- Full Git history replication.
- Cloud sync.

## Repo Completion Model

Completion can come from four sources, in this priority order:

1. Project Pulse manual override.
2. Repo-declared done criteria rollup.
3. Repo-declared explicit completion.
4. Project Pulse estimated completion.

The dashboard must show the source and confidence of the displayed completion.

`100%` means the repo has reached its intended usable state. Future enhancements may still exist, but they should be tracked as new milestones or follow-up work rather than keeping the original repo goal below 100%.

## Repo Types

Repos should declare their Project Pulse type going forward. Type declaration improves completion scoring and next-step extraction.

Supported initial types:

- `app/site`
- `cli/tool`
- `library/package`
- `docs/knowledge-base`
- `learning/curriculum`
- `experiment/prototype`

If no type is declared, Project Pulse may infer a type from repo files and package signals. Inferred type must be labeled as inferred.

## Declared Repo Metadata

Preferred machine-readable metadata lives in `.project-pulse.json` inside a repo.

Human-readable fallback metadata lives in `PROJECT_STATUS.md`.

Important declared fields:

- repo type
- intended usable state
- done criteria
- completion percentage
- status
- priority
- next steps
- blockers

Project Pulse reads these files when present but does not create or update them during normal scans.

## Project Pulse Overrides

The dashboard can save user-managed workflow state inside the Project Pulse repo.

Editable override fields:

- priority
- status
- manual completion override
- next steps
- blockers
- notes
- ignored

Overrides win for dashboard workflow decisions. Repo-declared and estimated values remain visible in the detail view for transparency.

## Recommendations

Each repo receives one explainable recommendation:

- `work next`
- `clarify`
- `blocked`
- `watch`
- `archive candidate`

Archive candidates are labeled, not hidden. Ignored repos are hidden from normal views but available through an ignored-repos view or filter.

## Detail View

The click-through detail view should show:

- repo name, path, remote, branch
- repo type and whether it was declared or inferred
- intended usable state
- completion percentage and source
- done criteria or milestone rollup
- recommendation and reasons
- priority and status
- next steps
- blockers
- notes
- latest commit
- recent commits summary
- dirty working tree summary
- source/confidence for scanned conclusions
- trend indicators since last scan and over the last 30 days

## History

Project Pulse keeps:

- the latest full scan
- compact daily snapshots for 90 days

Compact snapshots should support trend detection without duplicating full Git history.

Useful snapshot fields:

- repo id
- path and remote hints
- completion
- priority
- status
- recommendation
- blocker count
- next-step count
- dirty summary
- latest commit hash/date/subject
- recent activity counts

## Done Criteria For Project Pulse V1

- Repo discovery remains read-only.
- Generated data includes repo ids and matching hints.
- Overrides can be saved and reloaded.
- History snapshots are retained for 90 days.
- Dashboard has list and detail views.
- Dashboard clearly distinguishes next steps from blockers.
- Dashboard can edit Project Pulse-owned priority/status/notes/ignored fields.
- Completion source is labeled.
- Recommendations are visible and explainable.
- Existing generated artifacts are treated as local/generated output.
