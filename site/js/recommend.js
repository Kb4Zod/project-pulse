// recommend.js — the client-side decision engine.
//
// recommend() mirrors Get-Recommendation in tools/Update-ProjectPulse.ps1 so
// the dashboard can re-evaluate instantly when overrides change, without a
// rescan. If you change the rules in either place, change both (see
// docs/ARCHITECTURE.md "Recommendation engine").
//
// attention() is dashboard-only: it converts the recommendation plus live
// signals into a single sortable "where should time go" score, with the
// contributing parts kept for display so the ranking is never a black box.

import { asArray, clampPct, dateMs } from "./format.js";

/** Bucket display metadata, in triage-priority order. */
export const BUCKETS = [
  { key: "work next", label: "Work next", cls: "work" },
  { key: "blocked", label: "Blocked", cls: "blocked" },
  { key: "clarify", label: "Clarify", cls: "clarify" },
  { key: "watch", label: "Watch", cls: "watch" },
  { key: "archive candidate", label: "Archive", cls: "archive" }
];

export const bucketCls = (state) => {
  const bucket = BUCKETS.find((b) => b.key === state);
  return bucket ? `b-${bucket.cls}` : "";
};

export const bucketRank = (state) => {
  const index = BUCKETS.findIndex((b) => b.key === state);
  return index === -1 ? BUCKETS.length : index;
};

const DAY_MS = 86400000;

/**
 * Compute the triage recommendation for an effective repo.
 * Precedence: ignored > blocked > clarify > archive (declared) >
 * work next > archive (near done) > watch.
 */
export function recommend(repo) {
  const reasons = [];
  let state = "watch";
  if (repo.ignored) {
    state = "archive candidate";
    reasons.push("Repo is ignored in Project Pulse overrides.");
  } else if (asArray(repo.blockers).length || repo.status === "blocked") {
    state = "blocked";
    reasons.push("Blockers are listed or status is blocked.");
  } else if (!repo.usableState || !asArray(repo.nextSteps).length) {
    state = "clarify";
    reasons.push("Usable state or next steps need clarification.");
  } else if (repo.priority === "archive" || repo.status === "archive") {
    state = "archive candidate";
    reasons.push("Priority or status is archive.");
  } else if ((repo.priority === "next" || repo.priority === "active") && clampPct(repo.completion) < 100) {
    state = "work next";
    reasons.push("Priority is active/next and the repo is not complete.");
  } else if (clampPct(repo.completion) >= 95) {
    state = "archive candidate";
    reasons.push("Completion is near the intended usable state.");
  } else {
    reasons.push("No urgent work or blocker signal was detected.");
  }

  if (repo.workingTree === "dirty") reasons.push("Working tree has uncommitted changes.");
  const lastMs = dateMs(repo.lastCommit);
  if (lastMs !== -Infinity && Date.now() - lastMs > 90 * DAY_MS) {
    reasons.push("No commits in the last 90 days.");
  }
  return { state, reasons };
}

const BASE_SCORE = {
  "work next": 100,
  "blocked": 70,
  "clarify": 55,
  "watch": 30,
  "archive candidate": 10
};

/**
 * Attention score: how strongly this repo deserves time right now.
 * Returns { score, parts } where parts explain every contribution.
 */
export function attention(repo) {
  const state = repo.effectiveRecommendation?.state || "watch";
  let score = BASE_SCORE[state] ?? 30;
  const parts = [`${state} +${score}`];

  if (repo.workingTree === "dirty") {
    score += 15;
    parts.push("uncommitted work +15");
  }

  const commits7 = Number(repo.recentActivity?.commits7 || 0);
  if (commits7 > 0) {
    score += 10;
    parts.push("active this week +10");
  }

  const completion = clampPct(repo.completion);
  if (state === "work next" && completion >= 70 && completion < 100) {
    score += 8;
    parts.push("close to done +8");
  }

  if (state === "work next" && repo.priority === "next") {
    score += 5;
    parts.push("queued as next +5");
  }

  return { score, parts };
}

/** One-line human answer to "why this repo first?". */
export function whyLine(repo) {
  const primary = asArray(repo.effectiveRecommendation?.reasons)[0] || "";
  const extras = [];
  const plural = (n, word) => `${n} ${word}${n === 1 ? "" : "s"}`;
  if (repo.workingTree === "dirty") {
    extras.push(`${plural(Number(repo.dirty?.total || 0), "uncommitted file")}`);
  }
  const commits7 = Number(repo.recentActivity?.commits7 || 0);
  if (commits7 > 0) extras.push(`${plural(commits7, "commit")} this week`);
  return extras.length ? `${primary} ${extras.join(", ")}.` : primary;
}
