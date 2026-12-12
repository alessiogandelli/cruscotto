/* Formatting helpers shared by every view. */

export const GB = 1024 ** 3;
export const MB = 1024 ** 2;

const BYTE_UNITS = ["B", "KB", "MB", "GB", "TB", "PB"];

export function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, (ch) => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;",
  }[ch]));
}

export function bytes(value, digits = 1) {
  if (value == null || Number.isNaN(value)) return "—";
  let number = value;
  let index = 0;
  while (Math.abs(number) >= 1024 && index < BYTE_UNITS.length - 1) {
    number /= 1024;
    index += 1;
  }
  const fixed = index === 0 ? String(Math.round(number)) : number.toFixed(number >= 100 ? 0 : digits);
  return `${fixed} ${BYTE_UNITS[index]}`;
}

export function bytesParts(value, digits = 1) {
  if (value == null || Number.isNaN(value)) return { value: "—", unit: "" };
  let number = value;
  let index = 0;
  while (Math.abs(number) >= 1024 && index < BYTE_UNITS.length - 1) {
    number /= 1024;
    index += 1;
  }
  const fixed = index === 0 ? String(Math.round(number)) : number.toFixed(number >= 100 ? 0 : digits);
  return { value: fixed, unit: BYTE_UNITS[index] };
}

export function rate(value, digits = 1) {
  if (value == null || Number.isNaN(value)) return "—";
  return `${bytes(value, digits)}/s`;
}

export function rateParts(value, digits = 1) {
  const parts = bytesParts(value, digits);
  return { value: parts.value, unit: `${parts.unit}/s` };
}

export function pct(value, digits = 1) {
  if (value == null || Number.isNaN(value)) return "—";
  return `${Number(value).toFixed(digits)}%`;
}

export function pctNumber(value, digits = 1) {
  if (value == null || Number.isNaN(value)) return null;
  return Number(value).toFixed(digits);
}

export function temp(value) {
  if (value == null || Number.isNaN(value)) return "—";
  return `${Number(value).toFixed(0)} °C`;
}

export function watt(value, digits = 1) {
  if (value == null || Number.isNaN(value)) return "—";
  return `${Number(value).toFixed(digits)} W`;
}

export function number(value, digits = 2) {
  if (value == null || Number.isNaN(value)) return "—";
  return Number(value).toFixed(digits);
}

export function uptime(seconds, compact = false) {
  if (seconds == null || Number.isNaN(seconds)) return "—";
  const total = Math.max(0, Math.floor(seconds));
  const days = Math.floor(total / 86400);
  const hours = Math.floor((total % 86400) / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  if (days) return `${days}d ${hours}h`;
  if (hours) return `${hours}h ${minutes}m${compact ? "" : ""}`;
  return `${minutes}m`;
}

export function duration(seconds) {
  if (seconds == null) return "—";
  const total = Math.max(0, Math.floor(seconds));
  if (total < 60) return `${total}s`;
  if (total < 3600) return `${Math.floor(total / 60)}m ${total % 60}s`;
  if (total < 86400) return `${Math.floor(total / 3600)}h ${Math.floor((total % 3600) / 60)}m`;
  return `${Math.floor(total / 86400)}d ${Math.floor((total % 86400) / 3600)}h`;
}

const timeFormat = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false });
const hmFormat = new Intl.DateTimeFormat("en-GB", { hour: "2-digit", minute: "2-digit", hour12: false });
const dateTimeFormat = new Intl.DateTimeFormat("en-GB", {
  day: "2-digit", month: "short", hour: "2-digit", minute: "2-digit", hour12: false,
});
const dateFormat = new Intl.DateTimeFormat("en-GB", { day: "2-digit", month: "short", year: "numeric" });

export function clock(ms) {
  if (!ms) return "—";
  return timeFormat.format(new Date(ms));
}

export function hhmm(ms) {
  if (!ms) return "—";
  return hmFormat.format(new Date(ms));
}

export function dateTime(ms) {
  if (!ms) return "—";
  return dateTimeFormat.format(new Date(ms));
}

export function date(ms) {
  if (!ms) return "—";
  return dateFormat.format(new Date(ms));
}

export function relative(ms, now = Date.now()) {
  if (!ms) return "—";
  const diff = Math.max(0, now - ms);
  if (diff < 10000) return "just now";
  if (diff < 60000) return `${Math.floor(diff / 1000)}s ago`;
  if (diff < 3600000) return `${Math.floor(diff / 60000)}m ago`;
  if (diff < 86400000) return `${Math.floor(diff / 3600000)}h ago`;
  return `${Math.floor(diff / 86400000)}d ago`;
}

export function rangeLabel(seconds) {
  return { 300: "5 min", 1800: "30 min", 3600: "1 hour", 21600: "6 hours", 86400: "24 hours" }[seconds] || `${seconds}s`;
}

/* ------------------------------------------------------------ series helpers */

export function numeric(value) {
  return typeof value === "number" && Number.isFinite(value);
}

export function sliceSeries(series, seconds) {
  if (!series || !Array.isArray(series.ts) || !series.ts.length) return series;
  const cutoff = series.ts[series.ts.length - 1] - seconds * 1000;
  let start = 0;
  while (start < series.ts.length && series.ts[start] < cutoff) start += 1;
  const result = { ts: series.ts.slice(start) };
  for (const [key, values] of Object.entries(series)) {
    if (key !== "ts" && Array.isArray(values)) result[key] = values.slice(start);
  }
  result._sliceStart = start;
  return result;
}

export function pairs(series, key) {
  if (!series || !Array.isArray(series.ts)) return [];
  const values = series[key];
  if (!Array.isArray(values)) return [];
  return series.ts.map((ts, index) => [ts, numeric(values[index]) ? values[index] : null]);
}

export function combinePairs(series, keys, reducer) {
  if (!series || !Array.isArray(series.ts)) return [];
  return series.ts.map((ts, index) => {
    const values = keys.map((key) => series[key]?.[index]).filter(numeric);
    return [ts, values.length ? reducer(values) : null];
  });
}

export function sumPairs(series, keys) {
  return combinePairs(series, keys, (values) => values.reduce((a, b) => a + b, 0));
}

export function stats(values) {
  const clean = values.filter(numeric);
  if (!clean.length) return null;
  const sum = clean.reduce((a, b) => a + b, 0);
  return {
    min: Math.min(...clean),
    max: Math.max(...clean),
    avg: sum / clean.length,
    last: clean[clean.length - 1],
    count: clean.length,
  };
}

export function seriesStats(series, key) {
  if (!series || !Array.isArray(series[key])) return null;
  return stats(series[key]);
}

export function trend(current, previous, { inverse = false } = {}) {
  if (!numeric(current) || !numeric(previous) || previous === 0) return null;
  const change = ((current - previous) / Math.abs(previous)) * 100;
  if (!Number.isFinite(change)) return null;
  const direction = Math.abs(change) < 0.5 ? "flat" : change > 0 ? "up" : "down";
  const good = direction === "flat" ? "flat" : inverse ? (direction === "down" ? "up" : "down") : direction;
  return { change, direction, tone: good };
}

export function trendHtml(value) {
  if (!value) return "";
  const arrow = value.direction === "up" ? "▲" : value.direction === "down" ? "▼" : "•";
  return `<span class="kpi-trend ${value.tone}">${arrow} ${Math.abs(value.change).toFixed(1)}%</span>`;
}

/** Compare the latest value with the value ~`seconds` earlier.

 * Returns null unless the series actually covers that window and both points
 * are numeric, so a trend is never shown for data that does not exist yet. */
export function delta(series, key, seconds = 300, options = {}) {
  if (!series || !Array.isArray(series.ts) || series.ts.length < 2) return null;
  const values = series[key];
  if (!Array.isArray(values)) return null;
  const end = series.ts[series.ts.length - 1];
  const start = series.ts[0];
  if (end - start < seconds * 1000) return null;
  const cutoff = end - seconds * 1000;
  let previous = null;
  for (let index = 0; index < series.ts.length; index += 1) {
    if (series.ts[index] >= cutoff && numeric(values[index])) {
      previous = values[index];
      break;
    }
  }
  let current = null;
  for (let index = values.length - 1; index >= 0; index -= 1) {
    if (numeric(values[index])) {
      current = values[index];
      break;
    }
  }
  if (!numeric(previous) || !numeric(current)) return null;
  return trend(current, previous, options);
}

export function titleCase(text) {
  return String(text || "").replace(/\b\w/g, (ch) => ch.toUpperCase());
}

export function debounce(fn, wait = 250) {
  let timer = null;
  return (...args) => {
    clearTimeout(timer);
    timer = setTimeout(() => fn(...args), wait);
  };
}

export function safeNumber(value) {
  const parsed = typeof value === "number" ? value : parseFloat(value);
  return Number.isFinite(parsed) ? parsed : null;
}
