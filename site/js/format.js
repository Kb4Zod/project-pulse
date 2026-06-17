// format.js — pure formatting/coercion helpers. No DOM, no state.

/** Escape a value for safe interpolation into HTML. */
export const escapeHtml = (value) => String(value ?? "").replace(/[&<>"']/g, (char) => ({
  "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
}[char]));

/** Coerce null/undefined/scalar/array into an array. */
export const asArray = (value) => {
  if (Array.isArray(value)) return value;
  if (value === undefined || value === null || value === "") return [];
  return [value];
};

/** "none", "n/a" etc. are placeholders, not real list content.
    Mirrors Remove-EmptyPlaceholderItems in the scanner. */
const EMPTY_PLACEHOLDER = /^(none|none currently|no blockers|no blocker|nothing currently|n\/a|na|not applicable)\.?$/i;

export const isEmptyPlaceholder = (value) => EMPTY_PLACEHOLDER.test(String(value || "").trim());

/** Trim items, drop empties and placeholder entries. */
export const meaningfulItems = (items) =>
  asArray(items).map((item) => String(item || "").trim()).filter((item) => item && !isEmptyPlaceholder(item));

/** Textarea text -> array of non-empty lines. */
export const linesToArray = (value) =>
  String(value || "").split(/\r?\n/).map((line) => line.trim()).filter(Boolean);

/** Array -> textarea text. */
export const arrayToLines = (items) => asArray(items).join("\n");

/** Clamp a possibly-bad number into 0..100 for meters. */
export const clampPct = (value) => {
  const n = Number(value);
  return Number.isFinite(n) ? Math.max(0, Math.min(100, n)) : 0;
};

/** Parse an ISO date to epoch ms; -Infinity when missing/invalid so
    "no commits" repos sort to the bottom of recency sorts. */
export const dateMs = (iso) => {
  if (!iso) return -Infinity;
  const ms = Date.parse(iso);
  return Number.isNaN(ms) ? -Infinity : ms;
};

/** Compact relative age ("3d ago") for client-side timestamps. */
export const relativeAge = (iso) => {
  const ms = dateMs(iso);
  if (ms === -Infinity) return "never";
  const minutes = Math.round((Date.now() - ms) / 60000);
  if (minutes < 1) return "just now";
  if (minutes < 60) return `${minutes}m ago`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return `${hours}h ago`;
  const days = Math.floor(hours / 24);
  if (days < 45) return `${days}d ago`;
  if (days < 730) return `${Math.floor(days / 30)}mo ago`;
  return `${Math.floor(days / 365)}y ago`;
};
