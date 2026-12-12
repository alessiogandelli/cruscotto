/* Small DOM/string components shared between views. */

import { escapeHtml as esc } from "./format.js";

const ICONS = {
  overview: '<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
  ai: '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 2v3M15 2v3M9 19v3M15 19v3M2 9h3M2 15h3M19 9h3M19 15h3"/><rect x="10" y="10" width="4" height="4" rx="1"/>',
  resources: '<path d="M3 12h4l2.5-7 4 14 2.5-7h5"/>',
  processes: '<path d="M9 6h12M9 12h12M9 18h12"/><circle cx="4" cy="6" r="1.2"/><circle cx="4" cy="12" r="1.2"/><circle cx="4" cy="18" r="1.2"/>',
  storage: '<rect x="3" y="4" width="18" height="7" rx="1.5"/><rect x="3" y="13" width="18" height="7" rx="1.5"/><path d="M7 7.5h.01M7 16.5h.01"/><path d="M11 7.5h4M11 16.5h4"/>',
  services: '<path d="M12 2.8 20.5 7v10L12 21.2 3.5 17V7L12 2.8Z"/><path d="m3.8 7.2 8.2 4.4 8.2-4.4M12 11.6v9.4"/>',
  history: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3.2 2"/><path d="M3.5 12H5M19 12h1.5"/>',
  copilot: '<path d="M12 3.5 13.6 9l5.5 1.6-5.5 1.6L12 17.7l-1.6-5.5L4.9 10.6 10.4 9 12 3.5Z"/><path d="M19 16.5 19.7 19l2.5.7-2.5.7-.7 2.5-.7-2.5-2.5-.7 2.5-.7.7-2.5Z"/>',
  send: '<path d="M12 19V5M6.5 10.5 12 5l5.5 5.5"/>',
  stop: '<rect x="6.5" y="6.5" width="11" height="11" rx="1.5"/>',
  close: '<path d="m6 6 12 12M18 6 6 18"/>',
  refresh: '<path d="M20 11a8 8 0 0 0-14.9-4M4 13a8 8 0 0 0 14.9 4"/><path d="M20 4v7h-7M4 20v-7h7"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="m16.5 16.5 4 4"/>',
  menu: '<path d="M4 7h16M4 12h16M4 17h16"/>',
  alert: '<path d="M12 3.5 21 19H3L12 3.5Z"/><path d="M12 9v4.5M12 16.5h.01"/>',
  info: '<circle cx="12" cy="12" r="8.5"/><path d="M12 11v5M12 8h.01"/>',
  trash: '<path d="M4 7h16M9 7V4.5h6V7M6.5 7l.8 13h9.4l.8-13M10 11v5M14 11v5"/>',
  chevron: '<path d="m9 6 6 6-6 6"/>',
  copy: '<rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5.5A1.5 1.5 0 0 0 14.5 4h-9A1.5 1.5 0 0 0 4 5.5v9A1.5 1.5 0 0 0 5.5 16H8"/>',
  check: '<path d="m5 12.5 4.5 4.5L19 7"/>',
  server: '<rect x="3" y="4" width="18" height="7" rx="1.5"/><rect x="3" y="13" width="18" height="7" rx="1.5"/><path d="M7 7.5h.01M7 16.5h.01"/>',
  thermometer: '<path d="M10 4.5a2 2 0 1 1 4 0v8.2a4 4 0 1 1-4 0V4.5Z"/><path d="M12 7v7"/>',
  bolt: '<path d="M13 2 4.5 13.5H11l-1 8.5L19 10h-6l1-8Z"/>',
  memory: '<rect x="3" y="7" width="18" height="10" rx="1.5"/><path d="M7 7V4M12 7V4M17 7V4M7 20v-3M12 20v-3M17 20v-3"/>',
  disk: '<circle cx="12" cy="12" r="8.5"/><circle cx="12" cy="12" r="2.5"/><path d="m18 6-4 4"/>',
  network: '<circle cx="12" cy="5" r="2.5"/><circle cx="5" cy="18" r="2.5"/><circle cx="19" cy="18" r="2.5"/><path d="M12 7.5v4M10.5 13 6.5 16M13.5 13l4 3"/>',
  shield: '<path d="M12 2.8 20 6v6c0 4.5-3.2 7.7-8 9-4.8-1.3-8-4.5-8-9V6l8-3.2Z"/>',
  cpu: '<rect x="6" y="6" width="12" height="12" rx="2"/><path d="M9 2v3M15 2v3M9 19v3M15 19v3M2 9h3M2 15h3M19 9h3M19 15h3"/>',
  terminal: '<rect x="3" y="4" width="18" height="16" rx="2"/><path d="m7 9 3 3-3 3M13 15h4"/>',
  external: '<path d="M14 4h6v6M20 4l-8 8"/><path d="M18 14v5.5A1.5 1.5 0 0 1 16.5 21h-11A1.5 1.5 0 0 1 4 19.5v-11A1.5 1.5 0 0 1 5.5 7H11"/>',
  play: '<path d="M8 5v14l11-7L8 5Z"/>',
};

export function icon(name, size = 16) {
  const path = ICONS[name] || ICONS.info;
  return `<svg viewBox="0 0 24 24" width="${size}" height="${size}" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${path}</svg>`;
}

export { esc };

export function toneClass(tone) {
  return tone === "critical" ? "crit" : tone === "warning" ? "warn" : tone === "ok" ? "ok" : "";
}

export function statusTone(status) {
  return status === "running" ? "ok" : status === "warning" ? "warn" : status === "error" ? "crit" : "muted";
}

export function severityTone(severity) {
  return severity >= 2 ? "crit" : severity === 1 ? "warn" : "ok";
}

export function badge(text, tone = "", extra = "") {
  return `<span class="chip ${tone} ${extra}">${esc(text)}</span>`;
}

export function kpiCard({ id = "", label, value = "—", unit = "", sub = "", tone = "", sparkId = "", trendHtml = "", explain = "", focus = null }) {
  const focusAttr = focus ? ` data-focus="${esc(JSON.stringify(focus))}"` : "";
  return `
    <article class="kpi ${tone ? `tone-${tone}` : ""}"${id ? ` id="${esc(id)}"` : ""}>
      <div class="kpi-head">
        <span class="kpi-label">${esc(label)}</span>
        ${explain ? `<button class="icon-btn" data-explain-btn="${esc(explain)}"${focusAttr} title="Explain with Copilot" aria-label="Explain ${esc(label)} with Copilot">${icon("copilot", 13)}</button>` : ""}
      </div>
      <div class="kpi-value">${value}${unit ? `<span class="unit">${esc(unit)}</span>` : ""}</div>
      <div class="kpi-sub">${sub}</div>
      <div class="kpi-foot">
        <div class="kpi-spark" id="${esc(sparkId)}"></div>
        ${trendHtml || ""}
      </div>
    </article>`;
}

export function panelHead(title, subtitle = "", actions = "") {
  return `<div class="panel-head">
    <div class="panel-title"><h3>${esc(title)}</h3>${subtitle ? `<p>${esc(subtitle)}</p>` : ""}</div>
    <div class="panel-actions">${actions}</div>
  </div>`;
}

export function explainButton(label, payload, title = "Explain with Copilot", focus = null) {
  const focusAttr = focus ? ` data-focus="${esc(JSON.stringify(focus))}"` : "";
  return `<button class="icon-btn" data-explain-btn="${esc(payload)}"${focusAttr} title="${esc(title)}" aria-label="${esc(title)}">${icon("copilot", 13)}</button>`;
}

export function stat(label, value, sub = "") {
  return `<div class="stat"><div class="stat-label">${esc(label)}</div><div class="stat-value">${value}</div>${sub ? `<div class="stat-sub">${sub}</div>` : ""}</div>`;
}

export function emptyState(message, iconName = "info") {
  return `<div class="empty" style="display:flex;align-items:center;gap:8px">${icon(iconName, 15)}<span>${esc(message)}</span></div>`;
}

export function errorState(title, message, action = "") {
  return `<div class="ai-error">${icon("alert", 16)}<strong>${esc(title)}</strong><div>${esc(message)}</div>${action ? `<div style="margin-top:8px">${action}</div>` : ""}</div>`;
}

export function sortHeader(label, key, current, order, extra = "") {
  const active = current === key;
  return `<th class="sortable ${extra}" data-sort="${esc(key)}">${esc(label)}${active ? `<span class="sort-arrow">${order === "asc" ? "▲" : "▼"}</span>` : ""}</th>`;
}

export function categoryBadge(category, label) {
  const colors = { modello: "#f472b6", agenti: "#64a6ff", sistema: "#f5b84b", app: "#39c99a" };
  return `<span class="cat"><span class="cat-dot" style="background:${colors[category] || "#64748b"}"></span>${esc(label || category || "—")}</span>`;
}

export function sparkId(name, index) {
  return `spark-${name}-${index}`;
}
