// api.js — thin fetch wrappers for the local server.
// Every helper throws an Error with a human-readable message on failure;
// callers decide how to surface it.

async function requestJson(url, options) {
  let response;
  try {
    response = await fetch(url, options);
  } catch {
    throw new Error("Could not reach the local Project Pulse server. Is Start-ProjectPulseServer.ps1 running?");
  }
  let body = null;
  try {
    body = await response.json();
  } catch {
    // Non-JSON body: fall through to the status check below.
  }
  if (!response.ok) {
    const detail = body && body.error ? body.error : `HTTP ${response.status}`;
    throw new Error(detail);
  }
  return body;
}

/** Latest scan output (may be the empty shape before the first scan). */
export const getData = () => requestJson("/api/data");

/** Project Pulse-owned override state. */
export const getOverrides = () => requestJson("/api/overrides");

/** Patch one repo's overrides; resolves to the stored override record. */
export async function saveOverride(repoId, patch) {
  const result = await requestJson(`/api/overrides/${encodeURIComponent(repoId)}`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(patch)
  });
  return result.override;
}

/** Current background-scan state. */
export const getScanStatus = () => requestJson("/api/scan-status");

const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

/**
 * Run the read-only scanner and resolve to fresh scan data.
 * The scan runs in the background server-side so the dashboard (and the
 * server) stay responsive; this polls /api/scan-status until it finishes,
 * then fetches the new data. Slow by design, but non-blocking.
 */
export async function refreshScan() {
  const start = await requestJson("/api/refresh", { method: "POST" });
  if (!start || start.ok !== true) {
    throw new Error((start && start.error) || "Refresh failed.");
  }
  // ~5 minute ceiling at 500ms intervals; a real scan is far quicker.
  for (let attempt = 0; attempt < 600; attempt += 1) {
    const status = await getScanStatus();
    if (status && status.error) {
      throw new Error(status.error);
    }
    if (status && status.running === false) {
      break;
    }
    await delay(500);
  }
  return getData();
}

/** Preview metadata scaffolding for one repo; resolves to the initializer plan. */
export async function getMetadataPlan(repoId) {
  const result = await requestJson(`/api/metadata-plan/${encodeURIComponent(repoId)}`);
  if (!result || result.ok !== true) {
    throw new Error((result && result.error) || "Metadata preview failed.");
  }
  return result.plan;
}

/** Create only missing metadata files for one repo; resolves to the initializer result. */
export async function initMetadata(repoId) {
  const result = await requestJson(`/api/metadata-init/${encodeURIComponent(repoId)}`, {
    method: "POST"
  });
  if (!result || result.ok !== true) {
    throw new Error((result && result.error) || "Metadata create failed.");
  }
  return result.result;
}
