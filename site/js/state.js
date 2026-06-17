// state.js — central store and derived data.
//
// Views never reach into raw scan JSON; they call effective()/visible()/
// topPicks() so the override-merge and scoring logic lives in exactly one
// place. The merge order matches docs/ARCHITECTURE.md: scanned facts ->
// declared metadata -> estimates -> dashboard overrides (overrides win).

import { asArray, meaningfulItems, clampPct, dateMs } from "./format.js";
import { recommend, attention, bucketRank } from "./recommend.js";

export const state = {
  data: null,
  overrides: { schema_version: 1, repos: {} },
  selectedId: null,
  filters: {
    query: "",
    bucket: "all",
    type: "all",
    priority: "all",
    dirty: "all",
    metadata: "all",
    ignored: "normal"
  },
  sort: "attention"
};

const overrideFor = (repo) => state.overrides.repos?.[repo.repoId] || {};

export const METADATA_READINESS = ["complete", "machine-only", "human-only", "partial", "missing", "invalid", "unknown"];

export const metadataReadiness = (repo) => repo.metadata?.readiness || "unknown";

export const needsMetadata = (repo) => ["machine-only", "human-only", "partial", "missing", "invalid"].includes(metadataReadiness(repo));

/**
 * Merge one raw scanned repo with its dashboard override and re-run the
 * recommendation + attention scoring on the merged values.
 */
export function effective(raw) {
  const override = overrideFor(raw);
  const overrideNextSteps = meaningfulItems(override.next_steps);
  const overrideBlockers = meaningfulItems(override.blockers);
  const nextSteps = overrideNextSteps.length ? overrideNextSteps : asArray(raw.nextSteps);
  const blockers = overrideBlockers.length ? overrideBlockers : meaningfulItems(raw.blockers);
  const priority = override.priority || raw.priority || "watch";
  const status = override.status || raw.status || "unknown";

  let completion = clampPct(raw.completion);
  let completionSource = raw.completionSource || raw.completionConfidence || "estimated";
  if (override.completion_override !== undefined && override.completion_override !== null && override.completion_override !== "") {
    completion = clampPct(override.completion_override);
    completionSource = "override";
  }

  const ignored = Boolean(override.ignored);
  const merged = { ...raw, override, priority, status, nextSteps, blockers, completion, completionSource, ignored };
  merged.effectiveRecommendation = recommend(merged);
  merged.attention = attention(merged);
  return merged;
}

/** All repos in effective (override-merged, scored) form. */
export const allEffective = () => asArray(state.data?.repos).map(effective);

/** Build the searchable haystack for one effective repo. */
const haystack = (repo) => [
  repo.name, repo.path, repo.remote, repo.about, repo.usableState, repo.priority, repo.status,
  repo.type, repo.effectiveRecommendation.state,
  `metadata ${metadataReadiness(repo)}`, repo.metadata?.recommendedAction,
  ".project-pulse.json", repo.metadata?.projectPulseJson?.path, repo.metadata?.projectPulseJson?.parseError,
  "PROJECT_STATUS.md", repo.metadata?.projectStatusMd?.path, repo.metadata?.projectStatusMd?.parseError,
  ...asArray(repo.metadata?.projectPulseJson?.missingRequiredFields),
  ...asArray(repo.metadata?.projectStatusMd?.missingRequiredLines),
  ...asArray(repo.metadata?.projectStatusMd?.missingRequiredSections),
  ...asArray(repo.nextSteps), ...asArray(repo.blockers), repo.override.notes || ""
].join(" ").toLowerCase();

const SORTS = {
  "attention": (a, b) => b.attention.score - a.attention.score
    || bucketRank(a.effectiveRecommendation.state) - bucketRank(b.effectiveRecommendation.state)
    || String(a.name).localeCompare(String(b.name)),
  "updated": (a, b) => dateMs(b.lastCommit) - dateMs(a.lastCommit),
  "completion-asc": (a, b) => a.completion - b.completion,
  "completion-desc": (a, b) => b.completion - a.completion,
  "name": (a, b) => String(a.name).localeCompare(String(b.name))
};

/** Repos passing the current filters, in the current sort order. */
export function visible() {
  const { query, bucket, type, priority, dirty, metadata, ignored } = state.filters;
  const q = query.trim().toLowerCase();
  const repos = allEffective().filter((repo) => {
    if (q && !haystack(repo).includes(q)) return false;
    if (bucket !== "all" && repo.effectiveRecommendation.state !== bucket) return false;
    if (type !== "all" && repo.type !== type) return false;
    if (priority !== "all" && repo.priority !== priority) return false;
    if (dirty !== "all" && repo.workingTree !== dirty) return false;
    if (metadata === "needs-metadata" && !needsMetadata(repo)) return false;
    if (metadata !== "all" && metadata !== "needs-metadata" && metadataReadiness(repo) !== metadata) return false;
    if (ignored === "normal" && repo.ignored) return false;
    if (ignored === "ignored" && !repo.ignored) return false;
    return true;
  });
  return repos.sort(SORTS[state.sort] || SORTS["attention"]);
}

/** Top N non-ignored repos by attention score — the triage strip. */
export function topPicks(n = 3) {
  return allEffective()
    .filter((repo) => !repo.ignored)
    .sort(SORTS["attention"])
    .slice(0, n);
}

/** Per-bucket counts over non-ignored repos, for the filter chips. */
export function bucketCounts() {
  const counts = {};
  for (const repo of allEffective()) {
    if (repo.ignored) continue;
    const key = repo.effectiveRecommendation.state;
    counts[key] = (counts[key] || 0) + 1;
  }
  return counts;
}

/** Per-metadata readiness counts over non-ignored repos. */
export function metadataCounts() {
  const counts = {};
  for (const repo of allEffective()) {
    if (repo.ignored) continue;
    const key = metadataReadiness(repo);
    counts[key] = (counts[key] || 0) + 1;
    if (needsMetadata(repo)) {
      counts["needs-metadata"] = (counts["needs-metadata"] || 0) + 1;
    }
  }
  return counts;
}

/** The currently selected repo (effective form), or null. */
export function selected() {
  const raw = asArray(state.data?.repos).find((repo) => repo.repoId === state.selectedId);
  return raw ? effective(raw) : null;
}

/** Ensure selectedId points at a real repo; prefer the top pick. */
export function ensureSelection() {
  const repos = asArray(state.data?.repos);
  if (!repos.length) {
    state.selectedId = null;
    return;
  }
  if (!repos.some((repo) => repo.repoId === state.selectedId)) {
    const picks = topPicks(1);
    state.selectedId = picks.length ? picks[0].repoId : repos[0].repoId;
  }
}
