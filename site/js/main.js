// main.js — boot, event wiring, keyboard navigation, refresh flow.
//
// Render discipline (the core friction fix over the single-file version):
//   - filter/search changes  -> list + chips only
//   - selection changes      -> list highlight + detail
//   - data/override changes  -> everything
// The detail panel is additionally protected by its own unsaved-edits guard.

import { escapeHtml, relativeAge } from "./format.js";
import { state, visible, ensureSelection } from "./state.js";
import { getData, getOverrides, refreshScan } from "./api.js";
import { renderTriage, initTriage } from "./views/triage.js";
import { setupControls, refreshDynamicFilters, renderChips, renderList, renderListSelection, initRoster, searchInput } from "./views/roster.js";
import { renderDetail, initDetail, hasUnsavedEdits, clearUnsavedEdits } from "./views/detail.js";

const els = {
  refresh: document.getElementById("refresh"),
  scanMeta: document.getElementById("scanMeta"),
  detail: document.getElementById("detail")
};

function renderScanMeta() {
  const generated = state.data?.generatedAt;
  const count = Number(state.data?.repoCount || 0);
  els.scanMeta.innerHTML = generated
    ? `<strong>${count}</strong> repos · scanned ${escapeHtml(relativeAge(generated))}`
    : "no scan data yet";
}

function renderFilterDependent() {
  renderChips();
  renderList();
}

function renderAll() {
  refreshDynamicFilters();
  renderScanMeta();
  renderTriage();
  renderFilterDependent();
  renderDetail();
}

/** Change selection with the unsaved-edits guard. */
function select(repoId) {
  if (repoId === state.selectedId) return;
  if (hasUnsavedEdits() && !confirm("Discard unsaved override edits?")) {
    return;
  }
  clearUnsavedEdits();
  state.selectedId = repoId;
  renderListSelection();
  renderTriage();
  renderDetail({ force: true });
}

/** Move selection within the visible list by offset (keyboard nav). */
function moveSelection(offset) {
  const repos = visible();
  if (!repos.length) return;
  const index = repos.findIndex((repo) => repo.repoId === state.selectedId);
  const next = repos[Math.max(0, Math.min(repos.length - 1, index === -1 ? 0 : index + offset))];
  if (next) {
    select(next.repoId);
    const row = document.querySelector(`.row[data-repo-id="${CSS.escape(next.repoId)}"]`);
    if (row) row.scrollIntoView({ block: "nearest" });
  }
}

function initKeyboard() {
  document.addEventListener("keydown", (event) => {
    const tag = document.activeElement?.tagName;
    const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";

    if (event.key === "Escape" && typing) {
      document.activeElement.blur();
      return;
    }
    if (typing) return;

    if (event.key === "/") {
      event.preventDefault();
      searchInput.focus();
      searchInput.select();
    } else if (event.key === "j" || event.key === "ArrowDown") {
      event.preventDefault();
      moveSelection(1);
    } else if (event.key === "k" || event.key === "ArrowUp") {
      event.preventDefault();
      moveSelection(-1);
    }
  });
}

async function doRefresh() {
  if (hasUnsavedEdits() && !confirm("A rescan will reload data. Discard unsaved override edits?")) {
    return;
  }
  clearUnsavedEdits();
  const original = els.refresh.textContent;
  els.refresh.disabled = true;
  els.refresh.textContent = "Scanning…";
  try {
    state.data = await refreshScan();
    state.overrides = await getOverrides();
    ensureSelection();
    renderAll();
    els.refresh.textContent = "Done";
  } catch (error) {
    els.refresh.textContent = "Failed";
    els.detail.innerHTML = `<div class="detail-body"><div class="empty">Could not refresh: ${escapeHtml(error.message)}</div></div>`;
  } finally {
    setTimeout(() => {
      els.refresh.disabled = false;
      els.refresh.textContent = original;
    }, 1600);
  }
}

async function boot() {
  setupControls();
  initTriage(select);
  initRoster({ onFilter: renderFilterDependent, onSelect: select });
  initDetail({
    onSaved: () => { renderTriage(); renderChips(); renderList(); },
    onRescan: doRefresh
  });
  initKeyboard();
  els.refresh.addEventListener("click", doRefresh);

  try {
    const [data, overrides] = await Promise.all([getData(), getOverrides()]);
    state.data = data;
    state.overrides = overrides;
    ensureSelection();
    renderAll();
  } catch (error) {
    els.detail.innerHTML = `<div class="detail-body"><div class="empty">Could not load Project Pulse data: ${escapeHtml(error.message)}</div></div>`;
  }
}

boot();
