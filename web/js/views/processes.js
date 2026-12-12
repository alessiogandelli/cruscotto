/* Processes: searchable, sortable list of every process on the machine. */

import {
  bytes, pct, number, uptime, dateTime, debounce, escapeHtml as esc,
} from "../format.js";
import { getJSON } from "../api.js";
import { icon, panelHead, stat, sortHeader, categoryBadge, emptyState, errorState } from "../components.js";
import { openDrawer, closeDrawer } from "../drawer.js";

const meta = {
  title: "Processes",
  subtitle: "Every process, with real CPU, footprint and ownership",
};

const DEFAULT = { q: "", category: "", sort: "cpu", order: "desc" };

const CATEGORY_LABELS = {
  modello: "AI model",
  agenti: "Coding agents",
  sistema: "System",
  app: "Apps and others",
};

function mount(el, ctx) {
  const local = {
    ...DEFAULT,
    rows: [],
    total: 0,
    categories: [],
    loading: true,
    error: null,
  };
  let disposed = false;
  let timer = null;

  el.innerHTML = `
    <div class="stat-strip" id="proc-stats"></div>
    <section class="panel">
      ${panelHead("Process explorer", "Sorted on the server; footprint measured for the largest processes", `<span class="chip mono" id="proc-count">—</span>`)}
      <div class="toolbar" style="margin-top:10px">
        <div class="search">${icon("search", 13)}<input id="proc-search" type="search" placeholder="Filter by name, user or path…" aria-label="Filter processes"></div>
        <select class="input" id="proc-category" aria-label="Category">
          <option value="">All categories</option>
        </select>
        <select class="input" id="proc-sort" aria-label="Sort by">
          <option value="cpu">CPU</option>
          <option value="memory">Memory</option>
          <option value="name">Name</option>
          <option value="pid">PID</option>
          <option value="user">User</option>
          <option value="elapsed">Uptime</option>
        </select>
        <button class="btn btn-sm" id="proc-refresh">${icon("refresh", 13)} Refresh</button>
        <span class="spacer"></span>
        <span class="muted" id="proc-note" style="font-size:10.5px"></span>
      </div>
      <div class="table-wrap">
        <table class="data">
          <thead>
            <tr>
              ${sortHeader("Name", "name", local.sort, local.order)}
              ${sortHeader("PID", "pid", local.sort, local.order, "num")}
              ${sortHeader("User", "user", local.sort, local.order)}
              ${sortHeader("Category", "category", local.sort, local.order)}
              ${sortHeader("CPU", "cpu", local.sort, local.order, "num")}
              ${sortHeader("Memory", "memory", local.sort, local.order, "num")}
              ${sortHeader("State", "state", local.sort, local.order)}
              ${sortHeader("Uptime", "elapsed", local.sort, local.order, "num")}
            </tr>
          </thead>
          <tbody id="proc-body"><tr><td colspan="8" class="loading-row">Loading processes…</td></tr></tbody>
        </table>
      </div>
    </section>`;

  const search = el.querySelector("#proc-search");
  const category = el.querySelector("#proc-category");
  const sort = el.querySelector("#proc-sort");
  const count = el.querySelector("#proc-count");
  const note = el.querySelector("#proc-note");

  async function load() {
    if (disposed) return;
    const params = new URLSearchParams({
      limit: "1000",
      sort: local.sort,
      order: local.order,
    });
    if (local.q) params.set("q", local.q);
    if (local.category) params.set("category", local.category);
    try {
      const data = await getJSON(`api/processes?${params.toString()}`, { timeout: 15000 });
      if (disposed) return;
      local.rows = data.processes || [];
      local.total = data.total ?? local.rows.length;
      local.categories = data.categories || local.categories;
      local.error = null;
      local.loading = false;
      renderCategoryOptions(category, local.categories);
      renderTable(el, local, ctx);
      count.textContent = `${local.total} processes`;
      count.title = `${local.rows.length} shown`;
      note.textContent = `Updated ${new Date().toLocaleTimeString("en-GB", { hour12: false })} · list refreshes every 5 s`;
    } catch (error) {
      if (disposed) return;
      local.error = error.message;
      local.loading = false;
      renderTable(el, local, ctx);
      note.textContent = "";
    }
    renderStats(el, local);
  }

  const onSearch = debounce(() => {
    local.q = search.value.trim();
    load();
  }, 280);

  search.addEventListener("input", onSearch);
  sort.value = local.sort;
  sort.addEventListener("change", () => {
    local.sort = sort.value;
    local.order = ["name", "user", "category"].includes(local.sort) ? "asc" : "desc";
    renderHeader(el, local);
    load();
  });
  category.addEventListener("change", () => {
    local.category = category.value;
    load();
  });
  el.querySelector("#proc-refresh").addEventListener("click", load);

  el.addEventListener("click", (event) => {
    const header = event.target.closest("th[data-sort]");
    if (header) {
      const key = header.dataset.sort;
      if (local.sort === key) local.order = local.order === "asc" ? "desc" : "asc";
      else {
        local.sort = key;
        local.order = ["name", "user", "category", "state"].includes(key) ? "asc" : "desc";
      }
      sort.value = ["cpu", "memory", "name", "pid", "user", "elapsed"].includes(local.sort) ? local.sort : "cpu";
      renderHeader(el, local);
      load();
      return;
    }
    const row = event.target.closest("tr[data-pid]");
    if (row) openProcess(Number(row.dataset.pid), local, ctx);
  });

  function openProcess(pid, state, appCtx) {
    const row = state.rows.find((item) => item.pid === pid);
    const handle = openDrawer({
      title: row?.name || `PID ${pid}`,
      subtitle: `PID ${pid}${row?.user ? ` · ${row.user}` : ""}`,
      body: `<div class="loading-row">Loading process detail…</div>`,
    });
    getJSON(`api/process/${pid}`, { timeout: 12000 }).then((detail) => {
      handle.body.innerHTML = processDetailHtml(detail);
      const ask = handle.body.querySelector("[data-ask]");
      ask?.addEventListener("click", () => {
        appCtx.explain({
          prompt: `Explain process ${detail.name} (PID ${detail.pid}) and its current resource use.`,
          focus: { type: "process", pid: detail.pid, label: `${detail.name} · PID ${detail.pid}` },
        });
      });
    }).catch((error) => {
      handle.body.innerHTML = errorState("Cannot read this process", error.message);
    });
  }

  load();
  timer = setInterval(load, 5000);

  return {
    update(state) {
      const sample = state.now?.sample;
      if (sample && !local.loading) renderStats(el, local, sample);
    },
    destroy() {
      disposed = true;
      clearInterval(timer);
      closeDrawer();
    },
  };
}

function renderStats(el, local, sample) {
  const host = el.querySelector("#proc-stats");
  if (!host) return;
  const rows = local.rows;
  const totalCpu = rows.reduce((sum, row) => sum + (row.cpu_pct || 0), 0);
  const totalMem = rows.reduce((sum, row) => sum + (row.bytes || 0), 0);
  const top = [...rows].sort((a, b) => (b.cpu_pct || 0) - (a.cpu_pct || 0))[0];
  const sleeping = rows.filter((row) => (row.state || "").toUpperCase().startsWith("S")).length;
  host.innerHTML = [
    stat("Processes", String(local.total), `${rows.length} in the current view`),
    stat("CPU across list", `${number(totalCpu, 0)}%`, top ? `top: ${esc(top.name)} ${number(top.cpu_pct, 0)}%` : ""),
    stat("Resident memory", bytes(totalMem), "sum of RSS/footprint in the view"),
    stat("Sleeping", String(sleeping), `${rows.length - sleeping} running or waiting`),
    stat("Sampler", sample ? `${stateInterval()} s` : "—", "processes refresh every cycle"),
  ].join("");
}

function stateInterval() {
  return 5;
}

function renderCategoryOptions(select, categories) {
  if (!categories?.length || select.dataset.filled) return;
  select.dataset.filled = "1";
  const current = select.value;
  select.innerHTML = `<option value="">All categories</option>` + categories
    .map((item) => `<option value="${esc(item.id)}">${esc(item.label)}</option>`)
    .join("");
  select.value = current;
}

function renderHeader(el, local) {
  for (const header of el.querySelectorAll("th[data-sort]")) {
    const key = header.dataset.sort;
    const label = header.textContent.replace(/[▲▼]/g, "").trim();
    header.innerHTML = `${esc(label)}${local.sort === key ? `<span class="sort-arrow">${local.order === "asc" ? "▲" : "▼"}</span>` : ""}`;
  }
}

function renderTable(el, local, ctx) {
  const body = el.querySelector("#proc-body");
  if (!body) return;
  if (local.error) {
    body.innerHTML = `<tr><td colspan="8">${errorState("Cannot list processes", local.error)}</td></tr>`;
    return;
  }
  if (local.loading) return;
  if (!local.rows.length) {
    body.innerHTML = `<tr><td colspan="8" class="empty">No processes match this filter.</td></tr>`;
    return;
  }
  const labels = Object.fromEntries((local.categories || []).map((item) => [item.id, item.label]));
  body.innerHTML = local.rows.map((row) => {
    const cpu = row.cpu_pct || 0;
    const cls = cpu >= 90 ? "hot" : cpu >= 50 ? "busy" : "";
    return `<tr data-pid="${row.pid}" class="${cls}">
      <td class="name" title="${esc(row.path)}"><span class="mono">${esc(row.name)}</span></td>
      <td class="num">${row.pid}</td>
      <td>${esc(row.user)}</td>
      <td>${categoryBadge(row.category, labels[row.category] || row.category)}</td>
      <td class="num cpu">${row.cpu_pct != null ? number(row.cpu_pct, 1) : "—"}</td>
      <td class="num" title="${row.measured === "footprint" ? "Physical footprint" : "Resident set size"}">${bytes(row.bytes)}</td>
      <td>${esc(row.state || "—")}</td>
      <td class="num">${row.elapsed_s != null ? uptime(row.elapsed_s) : "—"}</td>
    </tr>`;
  }).join("");
}

function startedLabel(value) {
  if (!value) return "—";
  const ms = Date.parse(value);
  return Number.isFinite(ms) ? dateTime(ms) : esc(value);
}

function processDetailHtml(detail) {
  const children = (detail.children || []).length
    ? detail.children.map((child) => `<span class="chip mono">${esc(child.name)} · ${child.pid}</span>`).join("")
    : '<span class="muted">No direct children.</span>';
  const ports = (detail.ports || []).length
    ? detail.ports.map((port) => `<span class="chip mono">${esc(port)}</span>`).join("")
    : `<span class="muted">${detail.ports_available ? "No listening TCP ports visible." : "Port information unavailable."}</span>`;
  return `
    <div class="drawer-section">
      <h4>Identity</h4>
      <dl class="kv">
        <dt>PID</dt><dd>${detail.pid}</dd>
        <dt>Parent</dt><dd>${esc(detail.parent || "—")}</dd>
        <dt>User</dt><dd>${esc(detail.user || "—")}</dd>
        <dt>Category</dt><dd>${esc(CATEGORY_LABELS[detail.category] || detail.category || "—")}</dd>
        <dt>State</dt><dd>${esc(detail.state || "—")}</dd>
        <dt>Started</dt><dd>${startedLabel(detail.started)}</dd>
        <dt>Elapsed</dt><dd>${detail.elapsed_s != null ? uptime(detail.elapsed_s) : "—"}</dd>
      </dl>
    </div>
    <div class="drawer-section">
      <h4>Resources</h4>
      <dl class="kv">
        <dt>CPU</dt><dd>${pct(detail.cpu_pct)}</dd>
        <dt>Memory (${esc(detail.measured || "rss")})</dt><dd>${bytes(detail.bytes)}</dd>
        <dt>Resident RSS</dt><dd>${bytes(detail.rss)}</dd>
        <dt>Virtual size</dt><dd>${bytes(detail.vsz)}</dd>
        <dt>Disk I/O</dt><dd>Not available without root access</dd>
      </dl>
    </div>
    <div class="drawer-section">
      <h4>Path</h4>
      <pre class="command">${esc(detail.path || "—")}</pre>
    </div>
    <div class="drawer-section">
      <h4>Command line</h4>
      <pre class="command">${esc(detail.command || "—")}</pre>
    </div>
    <div class="drawer-section">
      <h4>Children</h4>
      <div class="ports">${children}</div>
    </div>
    <div class="drawer-section">
      <h4>Listening TCP ports</h4>
      <div class="ports">${ports}</div>
    </div>
    <div class="drawer-section">
      <button class="btn" data-ask>${icon("copilot", 14)} Ask Copilot about this process</button>
    </div>`;
}

export default { meta, mount };
