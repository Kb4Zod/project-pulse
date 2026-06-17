import { readFileSync } from "node:fs";

const assert = (condition, message) => {
  if (!condition) {
    throw new Error(message);
  }
};

class FakeElement {
  constructor(id) {
    this.id = id;
    this.disabled = false;
    this.textContent = "";
    this.className = "";
    this.value = "";
    this.checked = false;
    this.listeners = new Map();
    this._innerHTML = "";
  }

  set innerHTML(value) {
    this._innerHTML = String(value ?? "");
    globalThis.document.indexHtml(this._innerHTML);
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

  async dispatch(type) {
    const event = { target: this, preventDefault() {} };
    for (const handler of this.listeners.get(type) || []) {
      await handler(event);
    }
  }

  async click() {
    await this.dispatch("click");
  }
}

class FakeDocument {
  constructor() {
    this.elements = new Map([["detail", new FakeElement("detail")]]);
  }

  getElementById(id) {
    return this.elements.get(id) || null;
  }

  indexHtml(html) {
    const idPattern = /\sid="([^"]+)"/g;
    let match = idPattern.exec(html);
    while (match) {
      if (!this.elements.has(match[1])) {
        this.elements.set(match[1], new FakeElement(match[1]));
      }
      match = idPattern.exec(html);
    }
  }
}

globalThis.document = new FakeDocument();

const confirmMessages = [];
let confirmResponses = [];
globalThis.confirm = (message) => {
  confirmMessages.push(message);
  return confirmResponses.length ? confirmResponses.shift() : true;
};

const fetchCalls = [];
globalThis.fetch = async (url, options = {}) => {
  const method = options.method || "GET";
  fetchCalls.push({ url: String(url), method });

  if (url === "/api/metadata-plan/repo_missing" && method === "GET") {
    return {
      ok: true,
      status: 200,
      json: async () => ({
        ok: true,
        plan: {
          mode: "preview",
          drafts: {
            projectPulseJson: { content: "{\n  \"schema_version\": 1\n}" },
            projectStatusMd: { content: "# Project Status\n\n## Next Steps\n\n- Review scaffold." }
          }
        }
      })
    };
  }

  if (url === "/api/metadata-plan/repo_invalid" && method === "GET") {
    return {
      ok: true,
      status: 200,
      json: async () => ({
        ok: true,
        plan: {
          mode: "preview",
          metadata: { readiness: "invalid" },
          drafts: {
            projectPulseJson: { exists: true, wouldWrite: false, content: "{ broken json" },
            projectStatusMd: { exists: false, wouldWrite: false, content: "# Project Status\n\n## Next Steps\n\n- Fix it." }
          }
        }
      })
    };
  }

  if (url === "/api/metadata-init/repo_missing" && method === "POST") {
    return {
      ok: true,
      status: 200,
      json: async () => ({
        ok: true,
        result: {
          mode: "create-missing",
          created: [{ path: "S:\\Dev\\Example\\.project-pulse.json" }],
          skipped: [{ path: "S:\\Dev\\Example\\PROJECT_STATUS.md", reason: "exists" }],
          metadataAfter: { readiness: "complete" }
        }
      })
    };
  }

  throw new Error(`Unexpected fetch: ${method} ${url}`);
};

const { state } = await import("../site/js/state.js");
const detail = await import("../site/js/views/detail.js");

state.data = {
  generatedAt: "2026-06-16T00:00:00-07:00",
  repos: [{
    repoId: "repo_missing",
    name: "missing",
    path: "S:\\Dev\\Example",
    priority: "next",
    status: "active",
    completion: 25,
    completionSource: "metadata",
    usableState: "Ready when metadata scaffolding can be created from the detail panel.",
    nextSteps: ["Create Project Pulse metadata."],
    blockers: [],
    workingTree: "clean",
    type: "cli/tool",
    typeSource: "metadata",
    branch: "main",
    recentActivity: { commits7: 0, commits30: 0, commits90: 0 },
    dirty: { total: 0, modified: 0, added: 0, deleted: 0, untracked: 0, sample: [] },
    signals: [],
    todoSignals: [],
    doneCriteria: [],
    metadata: {
      readiness: "missing",
      recommendedAction: "create missing metadata",
      projectPulseJson: { exists: false, valid: false, missingRequiredFields: ["schema_version"] },
      projectStatusMd: { exists: false, valid: false, missingRequiredSections: ["Next Steps"] }
    }
  }]
};
state.overrides = { schema_version: 1, repos: {} };
state.selectedId = "repo_missing";

let rescans = 0;
detail.initDetail({
  onSaved: () => {},
  onRescan: () => { rescans += 1; }
});
detail.renderDetail({ force: true });

const preview = document.getElementById("previewMetadata");
const create = document.getElementById("createMetadata");
const rescan = document.getElementById("rescanMetadata");
assert(preview, "Preview metadata button should render.");
assert(create, "Create missing metadata button should render for missing metadata.");
assert(rescan, "Rescan button should render.");
assert(document.getElementById("detail").innerHTML.includes("PROJECT_STATUS.md missing"), "Missing metadata summary should render.");

await document.getElementById("editNotes").dispatch("input");
assert(detail.hasUnsavedEdits(), "Fixture should have dirty override edits before action checks.");

await preview.click();
assert(fetchCalls.some((call) => call.method === "GET" && call.url === "/api/metadata-plan/repo_missing"), "Preview should call the metadata plan endpoint.");
assert(document.getElementById("metadataOutput").innerHTML.includes(".project-pulse.json draft"), "Preview should render the JSON draft.");
assert(document.getElementById("metadataOutput").innerHTML.includes("PROJECT_STATUS.md draft"), "Preview should render the status draft.");
assert(detail.hasUnsavedEdits(), "Preview should preserve dirty override edits.");

const postCountBeforeCancel = fetchCalls.filter((call) => call.method === "POST").length;
confirmResponses = [false];
await create.click();
assert(fetchCalls.filter((call) => call.method === "POST").length === postCountBeforeCancel, "Create should not post when the dirty-edit confirmation is declined.");
assert(confirmMessages.some((message) => message.includes("unsaved override edits")), "Create should warn about unsaved override edits.");

confirmResponses = [true, true];
await create.click();
assert(fetchCalls.some((call) => call.method === "POST" && call.url === "/api/metadata-init/repo_missing"), "Create should call the metadata init endpoint after confirmations.");
assert(document.getElementById("metadataOutput").innerHTML.includes("Metadata after create: complete"), "Create result should render readiness after create.");
assert(detail.hasUnsavedEdits(), "Create should not silently clear dirty override edits.");

await rescan.click();
assert(rescans === 1, "Rescan button should use the registered detail rescan callback.");

// --- D3: an invalid repo states plainly that create-missing won't repair it,
//     and still offers create for the genuinely-missing companion file. -------
state.data.repos.push({
  repoId: "repo_invalid",
  name: "invalid",
  path: "S:\\Dev\\Invalid",
  priority: "watch",
  status: "active",
  completion: 40,
  completionSource: "estimated",
  usableState: "Ready when the broken metadata is fixed.",
  nextSteps: ["Fix the metadata."],
  blockers: [],
  workingTree: "clean",
  type: "cli/tool",
  typeSource: "inferred",
  branch: "main",
  recentActivity: { commits7: 0, commits30: 0, commits90: 0 },
  dirty: { total: 0, modified: 0, added: 0, deleted: 0, untracked: 0, sample: [] },
  signals: [],
  todoSignals: [],
  doneCriteria: [],
  metadata: {
    readiness: "invalid",
    recommendedAction: "repair-project-pulse-json",
    projectPulseJson: { exists: true, valid: false, missingRequiredFields: ["type"], parseError: "Unexpected token" },
    projectStatusMd: { exists: false, valid: false, missingRequiredLines: ["Type:"], missingRequiredSections: ["## Next Steps"] }
  }
});

// Reused action buttons accumulate listeners across renders in this fake DOM;
// clear them so the invalid-repo preview click only fires the invalid handler.
for (const id of ["previewMetadata", "createMetadata", "rescanMetadata"]) {
  const node = document.getElementById(id);
  if (node) node.listeners.clear();
}
state.selectedId = "repo_invalid";
detail.renderDetail({ force: true });

const invalidHtml = document.getElementById("detail").innerHTML;
assert(invalidHtml.includes("will not repair it"), "Invalid metadata should warn that create-missing will not repair the broken file.");
assert(invalidHtml.includes(".project-pulse.json"), "Invalid warning should name the offending file.");
assert(document.getElementById("createMetadata"), "Invalid repo with a missing companion file should still offer create for that file.");

// --- D2: preview labels which drafts create-missing will write vs skip -------
await document.getElementById("previewMetadata").click();
const invalidOut = document.getElementById("metadataOutput").innerHTML;
assert(fetchCalls.some((call) => call.method === "GET" && call.url === "/api/metadata-plan/repo_invalid"), "Invalid preview should call the plan endpoint for the invalid repo.");
assert(invalidOut.includes(".project-pulse.json already exists") && invalidOut.includes("will skip it"), "Preview should mark an existing draft as one create-missing will skip.");
assert(invalidOut.includes("PROJECT_STATUS.md is missing") && invalidOut.includes("will create it"), "Preview should mark a missing draft as one create-missing will create.");

const mainJs = readFileSync(new URL("../site/js/main.js", import.meta.url), "utf8");
assert(mainJs.includes("onRescan: doRefresh"), "main.js should wire detail rescan to doRefresh.");
assert(mainJs.includes("A rescan will reload data. Discard unsaved override edits?"), "Rescan should reuse the existing unsaved-edit guard.");

console.log("Metadata dashboard actions test passed.");
console.log("  Cases: render actions, preview, dirty preservation, guarded create, create result, rescan callback wiring");
console.log("  + D2 preview write/skip labels, D3 invalid-repo no-repair warning");
