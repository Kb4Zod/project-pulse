// views/roster.js — filter chips, toolbar controls, and the repo list.
//
// The list is rebuilt with innerHTML (cheap at this scale) but scroll
// position is preserved and clicks are delegated to the container, so a
// rebuild never drops listeners or jumps the viewport.

import { escapeHtml, asArray, clampPct } from "../format.js";
import { BUCKETS, bucketRank } from "../recommend.js";
import { state, allEffective, visible, bucketCounts, metadataCounts, metadataReadiness } from "../state.js";

const els = {
  chips: document.getElementById("chips"),
  list: document.getElementById("repoList"),
  search: document.getElementById("search"),
  sort: document.getElementById("sort"),
  type: document.getElementById("typeFilter"),
  priority: document.getElementById("priorityFilter"),
  dirty: document.getElementById("dirtyFilter"),
  metadata: document.getElementById("metadataFilter"),
  ignored: document.getElementById("ignoredFilter")
};

const options = (pairs) => pairs.map(([value, label]) => `<option value="${escapeHtml(value)}">${escapeHtml(label)}</option>`).join("");

/** One-time population of the static selects. */
export function setupControls() {
  els.sort.innerHTML = options([
    ["attention", "Attention (default)"],
    ["updated", "Last updated"],
    ["completion-asc", "Completion low → high"],
    ["completion-desc", "Completion high → low"],
    ["name", "Name"]
  ]);
  els.dirty.innerHTML = options([
    ["all", "All trees"],
    ["dirty", "Dirty"],
    ["clean", "Clean"],
    ["unknown", "Unknown"]
  ]);
  els.metadata.innerHTML = options([["all", "All metadata"]]);
  els.ignored.innerHTML = options([
    ["normal", "Hide ignored"],
    ["all", "Include ignored"],
    ["ignored", "Ignored only"]
  ]);
  els.type.innerHTML = options([["all", "All types"]]);
  els.priority.innerHTML = options([["all", "All priorities"]]);
}

/** Rebuild the type/priority selects from current data, keeping selection. */
export function refreshDynamicFilters() {
  const repos = allEffective();
  const keep = (select, fallback) => {
    const current = select.value || fallback;
    return () => {
      select.value = [...select.options].some((o) => o.value === current) ? current : fallback;
    };
  };
  const restoreType = keep(els.type, "all");
  const restorePriority = keep(els.priority, "all");
  const restoreMetadata = keep(els.metadata, "all");

  const types = [...new Set(repos.map((repo) => repo.type || "unknown"))].sort();
  const priorities = [...new Set(repos.map((repo) => repo.priority || "watch"))].sort();
  const metadata = metadataCounts();
  const metadataOption = (value, label) => [value, `${label} (${metadata[value] || 0})`];
  els.type.innerHTML = options([["all", "All types"], ...types.map((t) => [t, t])]);
  els.priority.innerHTML = options([["all", "All priorities"], ...priorities.map((p) => [p, p])]);
  els.metadata.innerHTML = options([
    ["all", "All metadata"],
    metadataOption("needs-metadata", "Needs metadata"),
    metadataOption("missing", "Missing"),
    metadataOption("partial", "Partial"),
    metadataOption("invalid", "Invalid"),
    metadataOption("machine-only", "Machine only"),
    metadataOption("human-only", "Human only"),
    metadataOption("complete", "Complete"),
    metadataOption("unknown", "Unknown")
  ]);
  restoreType();
  restorePriority();
  restoreMetadata();
}

export function renderChips() {
  const counts = bucketCounts();
  const total = Object.values(counts).reduce((sum, n) => sum + n, 0);
  const chip = (key, label, cls, count) => `
    <button class="chip c-${cls} ${state.filters.bucket === key ? "on" : ""}" type="button" data-bucket="${escapeHtml(key)}">
      ${escapeHtml(label)} <span class="n">${count}</span>
    </button>`;
  els.chips.innerHTML =
    chip("all", "All", "all", total) +
    BUCKETS.map((b) => chip(b.key, b.label, b.cls, counts[b.key] || 0)).join("");
}

const bucketClsOf = (repo) => {
  const bucket = BUCKETS[bucketRank(repo.effectiveRecommendation.state)];
  return bucket ? bucket.cls : "watch";
};

const rowHtml = (repo) => {
  const readiness = metadataReadiness(repo);
  return `
  <button class="row ${repo.repoId === state.selectedId ? "active" : ""}" type="button" data-repo-id="${escapeHtml(repo.repoId)}" data-metadata="${escapeHtml(readiness)}">
    <span class="rail b-${bucketClsOf(repo)}"></span>
    <span class="row-main">
      <span class="row-name">
        <span class="row-title">${escapeHtml(repo.name)}</span>
        ${repo.workingTree === "dirty" ? `<span class="dirty-dot" title="Uncommitted changes"></span>` : ""}
        ${repo.ignored ? `<span class="ignored-tag">ignored</span>` : ""}
        <span class="metadata-tag metadata-${escapeHtml(readiness)}" title="Project Pulse metadata: ${escapeHtml(readiness)}">metadata ${escapeHtml(readiness)}</span>
      </span>
      <span class="row-sub">${escapeHtml(repo.path)}</span>
    </span>
    <span class="row-side">
      <span class="age">${escapeHtml(repo.lastCommitAge || "never")}</span><br>
      ${clampPct(repo.completion)}%<span class="micro-meter"><i style="width:${clampPct(repo.completion)}%"></i></span>
    </span>
  </button>`;
};

export function renderList() {
  const repos = visible();
  const scrollTop = els.list.scrollTop;

  if (!repos.length) {
    els.list.innerHTML = `<div class="empty">No repos match the current filters.</div>`;
    return;
  }

  // Group under bucket headers only for the attention sort, where the
  // grouping matches the ordering; other sorts are flat lists.
  let html = "";
  if (state.sort === "attention") {
    let currentBucket = null;
    for (const repo of repos) {
      const bucketKey = repo.effectiveRecommendation.state;
      if (bucketKey !== currentBucket) {
        currentBucket = bucketKey;
        const meta = BUCKETS[bucketRank(bucketKey)] || { label: bucketKey, cls: "watch" };
        html += `<div class="group-head"><span class="dot rail b-${meta.cls}"></span>${escapeHtml(meta.label)}</div>`;
      }
      html += rowHtml(repo);
    }
  } else {
    html = repos.map(rowHtml).join("");
  }

  els.list.innerHTML = html;
  els.list.scrollTop = scrollTop;
}

/** Update only the active highlight (selection change, no data change). */
export function renderListSelection() {
  for (const row of els.list.querySelectorAll(".row")) {
    row.classList.toggle("active", row.dataset.repoId === state.selectedId);
  }
}

/** Wire all roster events once. Callbacks: onFilter() and onSelect(id). */
export function initRoster({ onFilter, onSelect }) {
  els.chips.addEventListener("click", (event) => {
    const chip = event.target.closest("[data-bucket]");
    if (!chip) return;
    state.filters.bucket = chip.dataset.bucket;
    onFilter();
  });

  els.list.addEventListener("click", (event) => {
    const row = event.target.closest("[data-repo-id]");
    if (row) onSelect(row.dataset.repoId);
  });

  els.search.addEventListener("input", () => {
    state.filters.query = els.search.value;
    onFilter();
  });
  els.sort.addEventListener("change", () => {
    state.sort = els.sort.value;
    onFilter();
  });
  els.type.addEventListener("change", () => {
    state.filters.type = els.type.value;
    onFilter();
  });
  els.priority.addEventListener("change", () => {
    state.filters.priority = els.priority.value;
    onFilter();
  });
  els.dirty.addEventListener("change", () => {
    state.filters.dirty = els.dirty.value;
    onFilter();
  });
  els.metadata.addEventListener("change", () => {
    state.filters.metadata = els.metadata.value;
    onFilter();
  });
  els.ignored.addEventListener("change", () => {
    state.filters.ignored = els.ignored.value;
    onFilter();
  });
}

export const searchInput = els.search;
