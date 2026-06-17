// views/triage.js — the "On Deck" decision strip: top picks by attention.

import { escapeHtml, clampPct } from "../format.js";
import { whyLine } from "../recommend.js";
import { state, topPicks, metadataReadiness } from "../state.js";

const el = document.getElementById("triage");

export function renderTriage() {
  const picks = topPicks(3);
  const label = `
    <div class="triage-label">On deck
      <small>ranked by attention score</small>
    </div>`;

  if (!picks.length) {
    el.innerHTML = `${label}<div class="triage-empty">No scanned repos yet — run a scan to get a ranking.</div>`;
    return;
  }

  el.innerHTML = label + picks.map((repo, index) => `
    <button class="pick ${repo.repoId === state.selectedId ? "active" : ""}" type="button" data-repo-id="${escapeHtml(repo.repoId)}">
      <span class="rank">${String(index + 1).padStart(2, "0")}</span>
      <h3>${escapeHtml(repo.name)}</h3>
      <p class="why">${escapeHtml(whyLine(repo))}</p>
      <div class="pick-meta">
        <span class="hot">${repo.attention.score} pts</span>
        <span>${clampPct(repo.completion)}% done</span>
        <span class="metadata-tag metadata-${escapeHtml(metadataReadiness(repo))}">metadata ${escapeHtml(metadataReadiness(repo))}</span>
        <span>${escapeHtml(repo.lastCommitAge || "no commits")}</span>
      </div>
    </button>
  `).join("");
}

/** Wire selection clicks once; onSelect receives the repoId. */
export function initTriage(onSelect) {
  el.addEventListener("click", (event) => {
    const pick = event.target.closest("[data-repo-id]");
    if (pick) onSelect(pick.dataset.repoId);
  });
}
