/* Services: launchd agents, brew services and tracked processes. */

import {
  bytes, pct, number, uptime, clock, escapeHtml as esc,
} from "../format.js";
import { icon, panelHead, stat, emptyState, errorState, statusTone } from "../components.js";
import { openDrawer, closeDrawer } from "../drawer.js";

const meta = {
  title: "Services",
  subtitle: "Detected daemons, agents and tracked processes",
};

const FILTERS = [
  { id: "all", label: "All" },
  { id: "running", label: "Running" },
  { id: "stopped", label: "Stopped" },
  { id: "problems", label: "Problems" },
];

function mount(el, ctx) {
  let filter = "all";
  let last = null;

  el.innerHTML = `
    <div class="stat-strip" id="svc-stats"></div>
    <section class="panel">
      ${panelHead("Detected services", "launchd user agents, Homebrew services and known processes", `<span class="chip mono" id="svc-time">—</span>`)}
      <div class="toolbar" style="margin-top:10px">
        <div class="segmented" id="svc-filters" role="group" aria-label="Filter services"></div>
        <span class="spacer"></span>
        <span class="muted" id="svc-note" style="font-size:10.5px">Discovery refreshes every 8 seconds</span>
      </div>
      <div class="table-wrap">
        <table class="data">
          <thead>
            <tr><th>Service</th><th>Status</th><th>Source</th><th>Detail</th><th class="num">PID</th><th class="num">CPU</th><th class="num">Memory</th><th class="num">Uptime</th></tr>
          </thead>
          <tbody id="svc-body"><tr><td colspan="8" class="loading-row">Loading services…</td></tr></tbody>
        </table>
      </div>
    </section>`;

  const filters = el.querySelector("#svc-filters");
  filters.innerHTML = FILTERS.map((item) => `<button type="button" data-filter="${item.id}">${esc(item.label)}</button>`).join("");
  filters.addEventListener("click", (event) => {
    const button = event.target.closest("button[data-filter]");
    if (!button) return;
    filter = button.dataset.filter;
    updateFilterButtons(filters, filter);
    if (last) renderBody(el, last, filter, ctx);
  });
  updateFilterButtons(filters, filter);

  el.addEventListener("click", (event) => {
    const row = event.target.closest("tr[data-service]");
    if (!row || !last) return;
    const service = (last.services || []).find((item) => item.id === row.dataset.service);
    if (service) openService(service, ctx);
  });

  function openService(service, appCtx) {
    const handle = openDrawer({
      title: service.name,
      subtitle: `${service.id} · ${service.source || "process"}`,
      body: serviceDetailHtml(service),
    });
    handle.body.querySelector("[data-ask]")?.addEventListener("click", () => {
      appCtx.explain({
        prompt: `Explain the service ${service.name} and its current state.`,
        focus: { type: "service", id: service.id, label: service.name },
      });
    });
  }

  return {
    update(state) {
      if (state.servicesError) {
        el.querySelector("#svc-stats").innerHTML = "";
        el.querySelector("#svc-body").innerHTML = `<tr><td colspan="8">${errorState("Service discovery unavailable", state.servicesError)}</td></tr>`;
        return;
      }
      if (!state.services) return;
      last = state.services;
      renderStats(el, state.services);
      renderBody(el, state.services, filter, ctx);
      const time = el.querySelector("#svc-time");
      if (time) time.textContent = state.services.generated_at ? `discovered ${clock(state.services.generated_at)}` : "—";
    },
    destroy() {
      closeDrawer();
    },
  };
}

function updateFilterButtons(host, filter) {
  for (const button of host.querySelectorAll("button")) {
    const active = button.dataset.filter === filter;
    button.classList.toggle("active", active);
    button.setAttribute("aria-pressed", active ? "true" : "false");
  }
}

function renderStats(el, data) {
  const host = el.querySelector("#svc-stats");
  if (!host) return;
  const counts = data.counts || {};
  const services = data.services || [];
  const total = services.length;
  const running = counts.running ?? services.filter((item) => item.status === "running").length;
  const stopped = counts.stopped ?? services.filter((item) => item.status === "stopped").length;
  const problems = (counts.warning || 0) + (counts.error || 0);
  const launchd = services.filter((item) => item.source === "launchd").length;
  const brew = services.filter((item) => item.source === "brew").length;
  host.innerHTML = [
    stat("Detected", String(total), `${launchd} launchd · ${brew} brew`),
    stat("Running", String(running), "with a live PID or launchd state"),
    stat("Stopped", String(stopped), "installed but not running"),
    stat("Problems", String(problems), "warning or error states"),
    stat("Tracked processes", String(services.filter((item) => item.source === "process").length), "known local services"),
  ].join("");
}

function renderBody(el, data, filter, ctx) {
  const body = el.querySelector("#svc-body");
  if (!body) return;
  let services = [...(data.services || [])];
  if (filter === "running") services = services.filter((item) => item.status === "running");
  else if (filter === "stopped") services = services.filter((item) => item.status === "stopped");
  else if (filter === "problems") services = services.filter((item) => item.status === "warning" || item.status === "error");

  services.sort((a, b) => {
    const order = { warning: 0, error: 1, running: 2, stopped: 3 };
    return (order[a.status] ?? 9) - (order[b.status] ?? 9) || (a.name || "").localeCompare(b.name || "");
  });

  if (!services.length) {
    body.innerHTML = `<tr><td colspan="8" class="empty">No services match this filter.</td></tr>`;
    return;
  }
  body.innerHTML = services.map((service) => {
    const tone = statusTone(service.status);
    return `<tr data-service="${esc(service.id)}">
      <td><span class="mono">${esc(service.name)}</span><div class="muted-2" style="font-size:10px">${esc(service.id)}</div></td>
      <td><span class="service-status ${esc(service.status)}"><span class="dot ${tone === "ok" ? "ok" : tone === "warn" ? "warn" : tone === "crit" ? "crit" : ""}"></span>${esc(service.status)}</span></td>
      <td><span class="chip">${esc(service.source || "—")}</span></td>
      <td class="name" title="${esc(service.detail || "")}">${esc(service.detail || "—")}</td>
      <td class="num">${service.pid ?? "—"}</td>
      <td class="num">${service.cpu_pct != null ? pct(service.cpu_pct) : "—"}</td>
      <td class="num">${service.mem_bytes != null ? bytes(service.mem_bytes) : "—"}</td>
      <td class="num">${service.uptime_s != null ? uptime(service.uptime_s) : "—"}</td>
    </tr>`;
  }).join("");
}

function serviceDetailHtml(service) {
  return `
    <div class="drawer-section">
      <h4>State</h4>
      <dl class="kv">
        <dt>ID</dt><dd>${esc(service.id)}</dd>
        <dt>Status</dt><dd>${esc(service.status)}</dd>
        <dt>Source</dt><dd>${esc(service.source || "—")}</dd>
        <dt>PID</dt><dd>${service.pid ?? "—"}</dd>
        <dt>Detail</dt><dd>${esc(service.detail || "—")}</dd>
      </dl>
    </div>
    <div class="drawer-section">
      <h4>Resources</h4>
      <dl class="kv">
        <dt>CPU</dt><dd>${service.cpu_pct != null ? pct(service.cpu_pct) : "—"}</dd>
        <dt>Memory</dt><dd>${service.mem_bytes != null ? bytes(service.mem_bytes) : "—"}</dd>
        <dt>Uptime</dt><dd>${service.uptime_s != null ? uptime(service.uptime_s) : "—"}</dd>
        <dt>Last change</dt><dd>${service.last_change_ts ? clock(service.last_change_ts) : "—"}</dd>
      </dl>
    </div>
    <div class="drawer-section">
      <button class="btn" data-ask>${icon("copilot", 14)} Ask Copilot about this service</button>
    </div>`;
}

export default { meta, mount };
