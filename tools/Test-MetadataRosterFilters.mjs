const assert = (condition, message) => {
  if (!condition) {
    throw new Error(message);
  }
};

const decodeAttr = (value) => String(value || "")
  .replace(/&quot;/g, "\"")
  .replace(/&#39;/g, "'")
  .replace(/&amp;/g, "&")
  .replace(/&lt;/g, "<")
  .replace(/&gt;/g, ">");

class FakeElement {
  constructor(id) {
    this.id = id;
    this.value = "";
    this.scrollTop = 0;
    this.listeners = new Map();
    this.options = [];
    this._innerHTML = "";
  }

  set innerHTML(value) {
    this._innerHTML = String(value ?? "");
    this.options = [];
    const optionPattern = /<option\s+value="([^"]*)">([\s\S]*?)<\/option>/g;
    let match = optionPattern.exec(this._innerHTML);
    while (match) {
      this.options.push({ value: decodeAttr(match[1]), textContent: decodeAttr(match[2]) });
      match = optionPattern.exec(this._innerHTML);
    }
    if (this.options.length && !this.options.some((option) => option.value === this.value)) {
      this.value = this.options[0].value;
    }
  }

  get innerHTML() {
    return this._innerHTML;
  }

  addEventListener(type, handler) {
    if (!this.listeners.has(type)) {
      this.listeners.set(type, []);
    }
    this.listeners.get(type).push(handler);
  }

  dispatch(type) {
    for (const handler of this.listeners.get(type) || []) {
      handler({ target: this });
    }
  }

  querySelectorAll() {
    return [];
  }
}

class FakeDocument {
  constructor(ids) {
    this.elements = new Map(ids.map((id) => [id, new FakeElement(id)]));
  }

  getElementById(id) {
    return this.elements.get(id) || null;
  }
}

globalThis.document = new FakeDocument([
  "chips",
  "repoList",
  "search",
  "sort",
  "typeFilter",
  "priorityFilter",
  "dirtyFilter",
  "metadataFilter",
  "ignoredFilter"
]);

const { state, visible, metadataCounts } = await import("../site/js/state.js");
const roster = await import("../site/js/views/roster.js");

const repo = (id, readiness, extra = {}) => ({
  repoId: id,
  name: id,
  path: `S:\\Dev\\${id}`,
  remote: "",
  about: `${id} fixture`,
  usableState: "Ready when metadata filters work.",
  priority: "watch",
  status: "active",
  type: "cli/tool",
  completion: 50,
  completionSource: "metadata",
  workingTree: "clean",
  lastCommit: "2026-06-01T00:00:00-07:00",
  lastCommitAge: "15d ago",
  nextSteps: ["Keep testing metadata filters."],
  blockers: [],
  recentActivity: { commits7: 0, commits30: 0, commits90: 0 },
  dirty: { total: 0, modified: 0, added: 0, deleted: 0, untracked: 0, sample: [] },
  signals: [],
  todoSignals: [],
  doneCriteria: [],
  metadata: {
    readiness,
    recommendedAction: readiness === "invalid" ? "repair-project-pulse-json" : "create-project-status",
    projectPulseJson: {
      exists: readiness !== "missing",
      valid: !["missing", "invalid", "partial"].includes(readiness),
      path: `S:\\Dev\\${id}\\.project-pulse.json`,
      missingRequiredFields: readiness === "partial" ? ["usable_state"] : [],
      parseError: readiness === "invalid" ? "Unexpected token near usable_state" : null
    },
    projectStatusMd: {
      exists: readiness !== "missing",
      valid: !["missing", "partial"].includes(readiness),
      path: `S:\\Dev\\${id}\\PROJECT_STATUS.md`,
      missingRequiredLines: readiness === "partial" ? ["Priority:"] : [],
      missingRequiredSections: readiness === "partial" ? ["## Next Steps"] : [],
      parseError: null
    }
  },
  ...extra
});

state.data = {
  generatedAt: "2026-06-16T00:00:00-07:00",
  repos: [
    repo("missing-next", "missing", { priority: "next" }),
    repo("partial-next", "partial", { priority: "next" }),
    repo("partial-watch", "partial"),
    repo("invalid-dirty", "invalid", { workingTree: "dirty", dirty: { total: 1, modified: 1, added: 0, deleted: 0, untracked: 0, sample: ["bad.json"] } }),
    repo("complete-done", "complete", { completion: 100 }),
    repo("machine-only", "machine-only"),
    repo("human-only", "human-only"),
    repo("ignored-missing", "missing", { ignoredOverride: true }),
    { ...repo("legacy", "unknown"), metadata: undefined },
    repo("bad-html", "<img src=x onerror=alert(1)>")
  ]
};
state.overrides = {
  schema_version: 1,
  repos: {
    "ignored-missing": { ignored: true }
  }
};
state.selectedId = "missing-next";

const resetFilters = () => {
  state.filters.query = "";
  state.filters.bucket = "all";
  state.filters.type = "all";
  state.filters.priority = "all";
  state.filters.dirty = "all";
  state.filters.metadata = "all";
  state.filters.ignored = "normal";
  state.sort = "attention";
};

const names = () => visible().map((item) => item.name);

roster.setupControls();
roster.refreshDynamicFilters();

resetFilters();
state.filters.metadata = "missing";
assert(JSON.stringify(names()) === JSON.stringify(["missing-next"]), "metadata=missing should exclude ignored missing repos by default.");

state.filters.ignored = "all";
assert(names().includes("missing-next") && names().includes("ignored-missing"), "metadata=missing should include ignored repos when ignored=all.");

state.filters.ignored = "ignored";
assert(JSON.stringify(names()) === JSON.stringify(["ignored-missing"]), "ignored=ignored should still be constrained by metadata readiness.");

resetFilters();
state.filters.metadata = "partial";
state.filters.priority = "next";
assert(JSON.stringify(names()) === JSON.stringify(["partial-next"]), "metadata filter should compose with priority.");

resetFilters();
state.filters.metadata = "invalid";
state.filters.dirty = "dirty";
assert(JSON.stringify(names()) === JSON.stringify(["invalid-dirty"]), "metadata filter should compose with dirty state.");

resetFilters();
state.filters.metadata = "complete";
state.filters.bucket = "archive candidate";
assert(JSON.stringify(names()) === JSON.stringify(["complete-done"]), "metadata filter should compose with recommendation bucket.");

resetFilters();
state.filters.metadata = "machine-only";
assert(JSON.stringify(names()) === JSON.stringify(["machine-only"]), "machine-only readiness should be filterable.");
state.filters.metadata = "human-only";
assert(JSON.stringify(names()) === JSON.stringify(["human-only"]), "human-only readiness should be filterable.");
state.filters.metadata = "unknown";
assert(JSON.stringify(names()) === JSON.stringify(["legacy"]), "legacy repos without metadata should be treated as unknown.");

resetFilters();
state.filters.metadata = "needs-metadata";
assert(names().includes("missing-next"), "needs-metadata should include missing repos.");
assert(names().includes("partial-next"), "needs-metadata should include partial repos.");
assert(names().includes("invalid-dirty"), "needs-metadata should include invalid repos.");
assert(names().includes("machine-only"), "needs-metadata should include machine-only repos.");
assert(names().includes("human-only"), "needs-metadata should include human-only repos.");
assert(!names().includes("complete-done"), "needs-metadata should exclude complete repos.");
assert(!names().includes("legacy"), "needs-metadata should exclude unknown legacy repos.");

resetFilters();
state.filters.query = "metadata complete";
assert(JSON.stringify(names()) === JSON.stringify(["complete-done"]), "search should find metadata readiness phrases.");
state.filters.query = "repair-project-pulse-json";
assert(JSON.stringify(names()) === JSON.stringify(["invalid-dirty"]), "search should find metadata recommended actions.");
state.filters.query = "PROJECT_STATUS.md";
assert(names().includes("partial-next"), "search should find metadata file names.");
state.filters.query = "usable_state";
assert(names().includes("partial-next"), "search should find missing JSON fields and parse error text.");
state.filters.query = "## Next Steps";
assert(names().includes("partial-next"), "search should find missing PROJECT_STATUS.md sections.");

resetFilters();
const counts = metadataCounts();
assert(counts.missing === 1, "metadata counts should exclude ignored repos by default.");
assert(counts.partial === 2, "metadata counts should include partial repos.");
assert(counts.invalid === 1, "metadata counts should include invalid repos.");
assert(counts["machine-only"] === 1, "metadata counts should include machine-only repos.");
assert(counts["human-only"] === 1, "metadata counts should include human-only repos.");
assert(counts.complete === 1, "metadata counts should include complete repos.");
assert(counts["needs-metadata"] === 6, "needs-metadata count should include every non-ignored cleanup candidate.");

roster.refreshDynamicFilters();
const metadataFilter = document.getElementById("metadataFilter");
assert(metadataFilter.innerHTML.includes("Needs metadata (6)"), "metadata filter should show the needs-metadata count.");
assert(metadataFilter.innerHTML.includes("Machine only (1)"), "metadata filter should show machine-only count.");
assert(metadataFilter.innerHTML.includes("Human only (1)"), "metadata filter should show human-only count.");

let filterEvents = 0;
roster.initRoster({ onFilter: () => { filterEvents += 1; }, onSelect: () => {} });
metadataFilter.value = "missing";
metadataFilter.dispatch("change");
assert(state.filters.metadata === "missing", "metadata select should update filter state.");
assert(filterEvents === 1, "metadata select should trigger roster filtering.");

resetFilters();
state.filters.ignored = "all";
roster.renderList();
const html = document.getElementById("repoList").innerHTML;
assert(html.includes("metadata missing"), "roster rows should show metadata readiness text.");
assert(html.includes("metadata-missing"), "roster rows should include readiness CSS classes.");
assert(html.includes("ignored-tag"), "ignored tag should still render beside metadata readiness.");
assert(html.includes("dirty-dot"), "dirty dot should still render beside metadata readiness.");
assert(!html.includes("<img src=x"), "malicious readiness text should not be interpreted as HTML.");
assert(html.includes("&lt;img src=x onerror=alert(1)&gt;"), "malicious readiness text should be escaped.");

console.log("Metadata roster filter test passed.");
console.log("  Cases: metadata filter composition, ignored behavior, counts, search, row badges, escaped readiness text");
