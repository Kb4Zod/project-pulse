// views/detail.js — the repo detail panel: decision first, evidence after,
// and the override editor with explicit unsaved-edit protection.
//
// The form tracks its own dirty flag. While dirty, renderDetail() refuses to
// rebuild (a data refresh or list interaction must never wipe in-progress
// edits — that was a real bug in the single-file version). Switching repos
// with unsaved edits asks for confirmation via hasUnsavedEdits().

import { escapeHtml, asArray, arrayToLines, linesToArray, clampPct } from "../format.js";
import { bucketCls } from "../recommend.js";
import { state, selected } from "../state.js";
import { getMetadataPlan, initMetadata, saveOverride } from "../api.js";

const el = document.getElementById("detail");

let renderedRepoId = null;
let formDirty = false;

export const hasUnsavedEdits = () => formDirty;
export const clearUnsavedEdits = () => { formDirty = false; };

const list = (items, emptyText) => {
  const values = asArray(items).filter(Boolean);
  if (!values.length) return `<p class="text">${escapeHtml(emptyText)}</p>`;
  return `<ul>${values.map((item) => `<li>${escapeHtml(typeof item === "string" ? item : item.label || item.text || JSON.stringify(item))}</li>`).join("")}</ul>`;
};

const criteriaList = (criteria) => {
  const values = asArray(criteria);
  if (!values.length) return `<p class="text">No declared done criteria yet.</p>`;
  return `<ul>${values.map((item) => `<li><strong>${escapeHtml(item.status || "todo")}:</strong> ${escapeHtml(item.label || item.text || "")}</li>`).join("")}</ul>`;
};

const codeBlock = (text) => `<pre class="metadata-code"><code>${escapeHtml(text || "")}</code></pre>`;

const metadataItems = (metadata) => {
  const json = metadata?.projectPulseJson || {};
  const status = metadata?.projectStatusMd || {};
  const items = [];
  if (!json.exists) {
    items.push(".project-pulse.json missing");
  } else if (!json.valid) {
    items.push(`.project-pulse.json incomplete${json.parseError ? " or invalid" : ""}`);
  }
  if (json.exists) {
    for (const field of asArray(json.missingRequiredFields)) {
      items.push(`.project-pulse.json missing ${field}`);
    }
  }
  if (json.parseError) {
    items.push(`.project-pulse.json parse error: ${json.parseError}`);
  }
  if (!status.exists) {
    items.push("PROJECT_STATUS.md missing");
  } else if (!status.valid) {
    items.push("PROJECT_STATUS.md incomplete");
  }
  if (status.exists) {
    for (const line of asArray(status.missingRequiredLines)) {
      items.push(`PROJECT_STATUS.md missing ${line}`);
    }
    for (const section of asArray(status.missingRequiredSections)) {
      items.push(`PROJECT_STATUS.md missing ${section}`);
    }
  }
  return items;
};

const metadataSection = (repo) => {
  const metadata = repo.metadata || {};
  const readiness = metadata.readiness || "unknown";
  const action = metadata.recommendedAction || "none";
  const complete = readiness === "complete";
  const invalid = readiness === "invalid";
  const canCreate = !complete && (
    metadata.projectPulseJson?.exists === false ||
    metadata.projectStatusMd?.exists === false
  );
  const issues = metadataItems(metadata);
  // Create-missing only writes absent files; it never repairs an existing,
  // invalid .project-pulse.json. Say so plainly so the action isn't misread as
  // a fix for the parse error.
  const invalidNote = invalid
    ? `<p class="metadata-warning" role="note">This repo's <code>.project-pulse.json</code> is invalid and cannot be parsed. <strong>Create missing metadata</strong> will not repair it — fix the file by hand (use Preview as a drafting aid), then Rescan.</p>`
    : "";
  return `
    <section class="section metadata-section" data-repo-id="${escapeHtml(repo.repoId)}">
      <h3>Metadata</h3>
      <div class="metadata-panel">
        <div class="metadata-summary">
          <span class="pill metadata-${escapeHtml(readiness)}">${escapeHtml(readiness)}</span>
          <span class="metadata-action">${escapeHtml(action)}</span>
        </div>
        ${issues.length ? list(issues, "") : `<p class="text">Project Pulse metadata is complete.</p>`}
        ${invalidNote}
        <div class="save-row metadata-actions">
          <button class="btn-ghost" id="previewMetadata" type="button">Preview metadata</button>
          ${canCreate ? `<button class="btn-primary" id="createMetadata" type="button">Create missing metadata</button>` : ""}
          <button class="btn-ghost" id="rescanMetadata" type="button">Rescan</button>
          <span class="save-state" id="metadataState"></span>
        </div>
        <div class="metadata-output" id="metadataOutput"></div>
      </div>
    </section>`;
};

const deltaSpan = (value, suffix = "") => {
  if (value === null || value === undefined) return "–";
  const cls = value > 0 ? "delta-up" : value < 0 ? "delta-down" : "";
  return `<span class="${cls}">${value >= 0 ? "+" : ""}${value}${suffix}</span>`;
};

const trendHtml = (repo) => {
  const t = repo.trend?.sinceLastScan;
  if (!t || t.completionDelta === null) return `<p class="text">No prior scan to compare against yet.</p>`;
  const parts = [
    `completion ${deltaSpan(t.completionDelta, "%")}`,
    `blockers ${deltaSpan(t.blockerDelta)}`,
    `next steps ${deltaSpan(t.nextStepDelta)}`,
    `dirty files ${deltaSpan(t.dirtyDelta)}`
  ];
  if (t.recommendationFrom && t.recommendationFrom !== t.recommendationTo) {
    parts.push(`recommendation ${escapeHtml(t.recommendationFrom)} → ${escapeHtml(t.recommendationTo)}`);
  }
  return `<p class="text">${parts.join(" · ")}</p>`;
};

const commitBars = (activity) => {
  const counts = [
    ["7d", Number(activity?.commits7 || 0)],
    ["30d", Number(activity?.commits30 || 0)],
    ["90d", Number(activity?.commits90 || 0)]
  ];
  const max = Math.max(1, ...counts.map(([, n]) => n));
  return `<div class="commit-bars">${counts.map(([label, n]) => `
    <div class="cb"><div class="bar" style="height:${Math.round((n / max) * 38) + 2}px"></div>${n}<br>${label}</div>
  `).join("")}</div>`;
};

export function renderDetail({ force = false } = {}) {
  const repo = selected();

  if (!repo) {
    renderedRepoId = null;
    formDirty = false;
    el.innerHTML = `
      <div class="detail-body">
        <div class="empty">
          <strong>No scan data yet.</strong>
          <p>Run the scanner to populate the dashboard, or click Rescan above.</p>
        </div>
      </div>`;
    return;
  }

  // Never destroy in-progress override edits unless explicitly forced.
  if (formDirty && repo.repoId === renderedRepoId && !force) {
    setSaveState("Data refreshed — your unsaved edits are kept.", "warn");
    return;
  }

  renderedRepoId = repo.repoId;
  formDirty = false;
  const rec = repo.effectiveRecommendation;
  const cls = bucketCls(rec.state);

  el.innerHTML = `
    <div class="detail-head">
      <h2>${escapeHtml(repo.name)}</h2>
      <div class="path">${escapeHtml(repo.path)}</div>
      <div class="pillrow">
        <span class="pill ${cls}">${escapeHtml(rec.state)}</span>
        <span class="pill ${escapeHtml(repo.workingTree)}">${escapeHtml(repo.workingTree)}</span>
        <span class="pill">${escapeHtml(repo.type || "unknown type")} · ${escapeHtml(repo.typeSource || "")}</span>
        <span class="pill">${clampPct(repo.completion)}% · ${escapeHtml(repo.completionSource)}</span>
        ${repo.metadata?.readiness ? `<span class="pill metadata-${escapeHtml(repo.metadata.readiness)}">metadata ${escapeHtml(repo.metadata.readiness)}</span>` : ""}
        ${repo.branch ? `<span class="pill">${escapeHtml(repo.branch)}</span>` : ""}
        ${repo.ignored ? `<span class="pill ignored">ignored</span>` : ""}
      </div>
    </div>
    <div class="detail-body">
      <section class="section">
        <div class="decision-banner">
          <span class="verdict ${cls}">${escapeHtml(rec.state.toUpperCase())}</span>
          <div>
            ${list(rec.reasons, "No recommendation reasons available.")}
            <div class="score-parts">${repo.attention.parts.map((part) => `<span class="part">${escapeHtml(part)}</span>`).join("")}
              <span class="part">= ${repo.attention.score} pts</span>
            </div>
          </div>
        </div>
      </section>
      <section class="section">
        <h3>Purpose</h3>
        <p class="text">${escapeHtml(repo.usableState || repo.about || "No intended usable state declared yet.")}</p>
      </section>
      <section class="section">
        <h3>Next steps</h3>
        ${list(repo.nextSteps, "No next steps declared or detected — that is usually the work: clarify them.")}
      </section>
      <section class="section">
        <h3>Blockers</h3>
        ${list(repo.blockers, "No blockers listed.")}
      </section>
      ${metadataSection(repo)}
      <section class="section">
        <h3>Overrides <span style="text-transform:none;letter-spacing:0">— saved to Project Pulse local state only</span></h3>
        <div class="grid-two">
          <div class="field">
            <label for="editPriority">Priority</label>
            <select id="editPriority">
              ${["active", "next", "watch", "paused", "archive"].map((v) => `<option value="${v}" ${repo.priority === v ? "selected" : ""}>${v}</option>`).join("")}
            </select>
          </div>
          <div class="field">
            <label for="editStatus">Status</label>
            <select id="editStatus">
              ${["active", "paused", "blocked", "complete", "archive", "unknown"].map((v) => `<option value="${v}" ${repo.status === v ? "selected" : ""}>${v}</option>`).join("")}
          </select>
          </div>
          <div class="field">
            <label for="editCompletion">Completion override</label>
            <input id="editCompletion" type="number" min="0" max="100" value="${repo.override.completion_override ?? ""}" placeholder="blank = scanned value">
          </div>
          <div class="field">
            <label>Ignored</label>
            <label class="checkline"><input id="editIgnored" type="checkbox" ${repo.ignored ? "checked" : ""}> Hide from normal views</label>
          </div>
        </div>
        <div class="field">
          <label for="editNext">Next steps override <span style="color:var(--faint)">(one per line)</span></label>
          <textarea id="editNext">${escapeHtml(arrayToLines(repo.override.next_steps || []))}</textarea>
        </div>
        <div class="field">
          <label for="editBlockers">Blockers override <span style="color:var(--faint)">(one per line)</span></label>
          <textarea id="editBlockers">${escapeHtml(arrayToLines(repo.override.blockers || []))}</textarea>
        </div>
        <div class="field">
          <label for="editNotes">Notes</label>
          <textarea id="editNotes" placeholder="Private Project Pulse notes">${escapeHtml(repo.override.notes || "")}</textarea>
        </div>
        <div class="save-row">
          <button class="btn-primary" id="saveOverride" type="button">Save</button>
          <button class="btn-ghost" id="resetOverride" type="button">Reset</button>
          <span class="save-state" id="saveState"></span>
        </div>
      </section>
      <section class="section">
        <h3>Done criteria</h3>
        ${criteriaList(repo.doneCriteria)}
      </section>
      <section class="section">
        <h3>Activity</h3>
        ${commitBars(repo.recentActivity)}
        <p class="text" style="margin-top:10px">Latest: ${escapeHtml(repo.lastCommitSubject || "No commits detected.")} <span style="color:var(--faint)">(${escapeHtml(repo.lastCommitAge || "never")})</span></p>
        <p class="text">Working tree: ${Number(repo.dirty?.total || 0)} changed files
          (${Number(repo.dirty?.modified || 0)} modified, ${Number(repo.dirty?.added || 0)} added,
          ${Number(repo.dirty?.deleted || 0)} deleted, ${Number(repo.dirty?.untracked || 0)} untracked).</p>
        ${asArray(repo.dirty?.sample).length ? `<details class="evidence"><summary>Dirty file sample</summary>${list(repo.dirty.sample, "")}</details>` : ""}
      </section>
      <section class="section">
        <h3>Trend</h3>
        ${trendHtml(repo)}
      </section>
      <section class="section">
        <h3>Evidence</h3>
        <details class="evidence">
          <summary>Signals (${asArray(repo.signals).length + asArray(repo.todoSignals).length})</summary>
          ${list([
            ...asArray(repo.signals),
            ...asArray(repo.todoSignals).slice(0, 8).map((item) => `${item.file}:${item.line} ${item.text}`)
          ], "No supporting signals found.")}
        </details>
        ${repo.completionBasis ? `<p class="text" style="margin-top:8px;color:var(--faint)">Completion basis: ${escapeHtml(repo.completionBasis)}</p>` : ""}
      </section>
    </div>`;

  wireMetadata(repo.repoId);
  wireForm(repo.repoId);
}

function setSaveState(message, cls = "") {
  const node = document.getElementById("saveState");
  if (node) {
    node.textContent = message;
    node.className = `save-state ${cls}`;
  }
}

let onSavedCallback = null;
let onRescanCallback = null;

/** Register the post-save callback (main.js re-renders dependent views). */
export function initDetail({ onSaved, onRescan }) {
  onSavedCallback = onSaved;
  onRescanCallback = onRescan;
}

function setMetadataState(message, cls = "") {
  const node = document.getElementById("metadataState");
  if (node) {
    node.textContent = message;
    node.className = `save-state ${cls}`;
  }
}

function setMetadataOutput(html) {
  const node = document.getElementById("metadataOutput");
  if (node) {
    node.innerHTML = html;
  }
}

// A draft either gets written by "Create missing" or is skipped because the
// file already exists. Tell the user which, so a preview can't imply that an
// existing (e.g. invalid) file will be replaced — it won't.
const planDraftNote = (draft, label) => {
  const exists = draft?.exists === true;
  return exists
    ? `<p class="metadata-draft-note warn">${escapeHtml(label)} already exists — <strong>Create missing metadata</strong> will skip it. Edit the file manually to change it.</p>`
    : `<p class="metadata-draft-note ok">${escapeHtml(label)} is missing — <strong>Create missing metadata</strong> will create it.</p>`;
};

function renderPlan(plan) {
  const jsonDraft = plan?.drafts?.projectPulseJson || {};
  const statusDraft = plan?.drafts?.projectStatusMd || {};
  const jsonContent = jsonDraft.content || JSON.stringify(jsonDraft.parsed || {}, null, 2);
  const statusContent = statusDraft.content || "";
  return `
    <details class="metadata-preview" open>
      <summary>.project-pulse.json draft</summary>
      ${planDraftNote(jsonDraft, ".project-pulse.json")}
      ${codeBlock(jsonContent)}
    </details>
    <details class="metadata-preview" open>
      <summary>PROJECT_STATUS.md draft</summary>
      ${planDraftNote(statusDraft, "PROJECT_STATUS.md")}
      ${codeBlock(statusContent)}
    </details>`;
}

function renderCreateResult(result) {
  const created = asArray(result?.created).map((item) => item.path || item);
  const skipped = asArray(result?.skipped).map((item) => `${item.path || item}${item.reason ? ` (${item.reason})` : ""}`);
  return `
    <div class="metadata-result">
      <h4>Created</h4>
      ${list(created, "No files created.")}
      <h4>Skipped</h4>
      ${list(skipped, "No files skipped.")}
      ${result?.metadataAfter?.readiness ? `<p class="text">Metadata after create: ${escapeHtml(result.metadataAfter.readiness)}</p>` : ""}
    </div>`;
}

function wireMetadata(repoId) {
  const preview = document.getElementById("previewMetadata");
  const create = document.getElementById("createMetadata");
  const rescan = document.getElementById("rescanMetadata");

  if (preview) {
    preview.addEventListener("click", async () => {
      preview.disabled = true;
      setMetadataState("Previewing…");
      try {
        const plan = await getMetadataPlan(repoId);
        setMetadataOutput(renderPlan(plan));
        setMetadataState("Preview ready.", "ok");
      } catch (error) {
        setMetadataState(`Preview failed: ${error.message}`, "err");
      } finally {
        preview.disabled = false;
      }
    });
  }

  if (create) {
    create.addEventListener("click", async () => {
      if (formDirty && !confirm("You have unsaved override edits. Create repo metadata without saving those edits first?")) {
        return;
      }
      if (!confirm("Create missing Project Pulse metadata files in this repo? Existing files will be skipped.")) {
        return;
      }
      create.disabled = true;
      if (preview) preview.disabled = true;
      setMetadataState("Creating…");
      try {
        const result = await initMetadata(repoId);
        setMetadataOutput(renderCreateResult(result));
        setMetadataState("Create complete. Rescan to refresh metadata readiness.", "ok");
      } catch (error) {
        setMetadataState(`Create failed: ${error.message}`, "err");
      } finally {
        create.disabled = false;
        if (preview) preview.disabled = false;
      }
    });
  }

  if (rescan) {
    rescan.addEventListener("click", () => {
      if (onRescanCallback) {
        onRescanCallback();
      }
    });
  }
}

function wireForm(repoId) {
  const form = ["editPriority", "editStatus", "editCompletion", "editIgnored", "editNext", "editBlockers", "editNotes"]
    .map((id) => document.getElementById(id));
  for (const input of form) {
    input.addEventListener("input", () => {
      formDirty = true;
      setSaveState("Unsaved edits.", "warn");
    });
  }
  document.getElementById("saveOverride").addEventListener("click", () => submit(repoId));
  document.getElementById("resetOverride").addEventListener("click", () => {
    formDirty = false;
    renderDetail({ force: true });
  });
}

async function submit(repoId) {
  const button = document.getElementById("saveOverride");
  const completionRaw = document.getElementById("editCompletion").value.trim();
  const payload = {
    priority: document.getElementById("editPriority").value,
    status: document.getElementById("editStatus").value,
    completion_override: completionRaw === "" ? null : Math.max(0, Math.min(100, Number(completionRaw) || 0)),
    ignored: document.getElementById("editIgnored").checked,
    next_steps: linesToArray(document.getElementById("editNext").value),
    blockers: linesToArray(document.getElementById("editBlockers").value),
    notes: document.getElementById("editNotes").value
  };

  button.disabled = true;
  setSaveState("Saving…");
  try {
    const override = await saveOverride(repoId, payload);
    state.overrides.repos[repoId] = override;
    formDirty = false;
    renderDetail({ force: true });
    setSaveState("Saved.", "ok");
    if (onSavedCallback) onSavedCallback();
  } catch (error) {
    setSaveState(`Save failed: ${error.message}`, "err");
    button.disabled = false;
  }
}
