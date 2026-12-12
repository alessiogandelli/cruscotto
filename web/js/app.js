/* Shell: hash router, sidebar, top bar and the shared polling loop. */

import { initStore, state, subscribe, setRange, refreshAll, RANGES } from "./store.js";
import { initCopilot, copilot } from "./copilot.js";
import { icon, esc } from "./components.js";
import { clock, uptime } from "./format.js";
import { resizeAll } from "./charts.js";
import { closeDrawer } from "./drawer.js";
import overview from "./views/overview.js";
import ai from "./views/ai.js";
import resources from "./views/resources.js";
import processes from "./views/processes.js";
import infra from "./views/infra.js";
import services from "./views/services.js";
import history from "./views/history.js";

const VIEWS = { overview, ai, resources, processes, infra, services, history };

const NAV = [
  {
    label: "Monitor",
    items: [
      { id: "overview", label: "Overview", icon: "overview" },
      { id: "ai", label: "AI & Workloads", icon: "ai" },
      { id: "resources", label: "Resources", icon: "resources" },
      { id: "processes", label: "Processes", icon: "processes" },
      { id: "infra", label: "Storage & Network", icon: "storage" },
      { id: "services", label: "Services", icon: "services" },
    ],
  },
  {
    label: "Analysis",
    items: [{ id: "history", label: "History & Diagnostics", icon: "history" }],
  },
];

const appEl = document.getElementById("app");
const contentEl = document.getElementById("content");
const viewEl = document.getElementById("view");
const bannerEl = document.getElementById("banner-slot");
const navEl = document.getElementById("nav");
const rangeEl = document.getElementById("range");
const titleEl = document.getElementById("page-title");
const subtitleEl = document.getElementById("page-subtitle");
const lastUpdateEl = document.getElementById("last-update");
const uptimeEl = document.getElementById("uptime");
const connDot = document.getElementById("conn-dot");
const samplerText = document.getElementById("sampler-text");
const samplerSub = document.getElementById("sampler-sub");

let mounted = null; // { id, instance }
let currentRoute = null;
let lastRange = null;

/* ------------------------------------------------------------------ nav */

function buildNav() {
  navEl.innerHTML = NAV.map((group) => `
    <div class="nav-label">${esc(group.label)}</div>
    ${group.items.map((item) => `
      <a class="nav-item" id="nav-${item.id}" href="#/${item.id}" data-route="${item.id}">
        ${icon(item.icon, 16)}
        <span class="label">${esc(item.label)}</span>
        <span class="nav-badge hidden" id="badge-${item.id}"></span>
      </a>`).join("")}
  `).join("");
}

function setActiveNav(id) {
  for (const link of navEl.querySelectorAll(".nav-item")) {
    link.classList.toggle("active", link.dataset.route === id);
  }
}

function buildRange() {
  rangeEl.innerHTML = RANGES.map((range) => (
    `<button type="button" data-seconds="${range.seconds}" aria-pressed="false">${esc(range.label)}</button>`
  )).join("");
  rangeEl.addEventListener("click", (event) => {
    const button = event.target.closest("button[data-seconds]");
    if (!button) return;
    setRange(Number(button.dataset.seconds));
  });
}

function updateRangeButtons() {
  if (lastRange === state.range) return;
  lastRange = state.range;
  for (const button of rangeEl.querySelectorAll("button")) {
    const active = Number(button.dataset.seconds) === state.range;
    button.classList.toggle("active", active);
    button.setAttribute("aria-pressed", active ? "true" : "false");
  }
}

/* --------------------------------------------------------------- router */

function parseRoute() {
  const raw = window.location.hash.replace(/^#\/?/, "").split("?")[0].trim();
  return VIEWS[raw] ? raw : "overview";
}

function route() {
  const id = parseRoute();
  if (id === currentRoute) return;
  currentRoute = id;

  if (mounted?.instance?.destroy) {
    try {
      mounted.instance.destroy();
    } catch (error) {
      console.error(error);
    }
  }
  mounted = null;
  closeDrawer();
  viewEl.innerHTML = "";

  const view = VIEWS[id];
  titleEl.textContent = view.meta.title;
  subtitleEl.textContent = view.meta.subtitle;
  document.title = `${view.meta.title} — Control Center`;
  setActiveNav(id);
  appEl.classList.remove("nav-open");

  try {
    const instance = view.mount(viewEl, context);
    mounted = { id, instance };
    if (instance?.update) instance.update(state);
  } catch (error) {
    console.error(error);
    viewEl.innerHTML = `<div class="ai-error"><strong>This view failed to load</strong>${esc(error.message)}</div>`;
  }
  requestAnimationFrame(() => resizeAll());
}

const context = {
  state,
  openCopilot: (options) => copilot.open(options),
  explain: (options) => copilot.explain(options),
  setRange,
  refreshAll,
  navigate: (id) => {
    window.location.hash = `#/${id}`;
  },
};

/* -------------------------------------------------------------- banners */

let lastBannerKey = null;

function renderBanners() {
  const key = `${state.fatalError || ""}|${state.fetchError || ""}|${state.historyError || ""}`;
  if (key === lastBannerKey) return;
  lastBannerKey = key;
  bannerEl.innerHTML = "";

  if (state.fatalError) {
    const div = document.createElement("div");
    div.className = "banner";
    div.innerHTML = `${icon("alert", 15)}<div><strong>Cannot reach the server.</strong> ${esc(state.fatalError)}
      <div style="margin-top:6px"><button class="btn btn-sm" data-retry>Retry</button></div></div>`;
    div.querySelector("[data-retry]").addEventListener("click", () => window.location.reload());
    bannerEl.appendChild(div);
    return;
  }
  if (state.fetchError) {
    const div = document.createElement("div");
    div.className = "banner";
    div.innerHTML = `${icon("alert", 15)}<div>${esc(state.fetchError)}</div>
      <button class="btn btn-sm banner-close" data-retry>Retry now</button>`;
    div.querySelector("[data-retry]").addEventListener("click", refreshAll);
    bannerEl.appendChild(div);
    return;
  }
  if (state.historyError) {
    const div = document.createElement("div");
    div.className = "banner";
    div.style.background = "#2a2418";
    div.style.borderColor = "#66552f";
    div.style.color = "#f0d9a8";
    div.innerHTML = `${icon("alert", 15)}<div>History is unavailable: ${esc(state.historyError)}</div>`;
    bannerEl.appendChild(div);
  }
}

/* ------------------------------------------------------------- topbar */

function updateTopbar() {
  updateRangeButtons();
  lastUpdateEl.textContent = state.lastUpdate ? clock(state.lastUpdate) : "—";
  const seconds = state.now?.sample?.uptime_s;
  uptimeEl.textContent = seconds != null ? uptime(seconds) : "—";
  connDot.className = `dot ${state.connected ? "ok" : state.failures >= 2 ? "crit" : "warn"}`;
  lastUpdateEl.title = state.lastUpdate ? new Date(state.lastUpdate).toLocaleString() : "";

  const count = state.now?.sample_count;
  if (samplerText) {
    samplerText.textContent = state.connected ? "Sampler connected" : state.loading ? "Connecting…" : "Reconnecting…";
  }
  if (samplerSub) {
    samplerSub.textContent = count != null
      ? `${count} samples in memory · ${state.interval || 5} s`
      : "local only · read-only";
  }

  const counts = state.services?.counts || {};
  const issues = (counts.error || 0) + (counts.warning || 0);
  const badge = document.getElementById("badge-services");
  if (badge) {
    badge.textContent = issues ? String(issues) : "";
    badge.classList.toggle("hidden", !issues);
    badge.className = `nav-badge ${issues ? "" : "hidden"}`;
  }
}

/* --------------------------------------------------------------- boot */

function onEventDelegation() {
  contentEl.addEventListener("click", (event) => {
    const button = event.target.closest("[data-explain-btn]");
    if (!button) return;
    let focus = null;
    const raw = button.dataset.focus;
    if (raw) {
      try {
        focus = JSON.parse(raw);
      } catch {
        focus = null;
      }
    }
    copilot.explain({ prompt: button.dataset.explainBtn, focus });
  });
}

function onKey(event) {
  if (event.key !== "Escape") return;
  if (document.querySelector(".drawer")) return closeDrawer();
  if (copilot.isOpen()) return copilot.close();
  appEl.classList.remove("nav-open");
}

function onStoreChange() {
  updateTopbar();
  renderBanners();
  if (mounted?.instance?.update) {
    try {
      mounted.instance.update(state);
    } catch (error) {
      console.error(error);
    }
  }
}

function boot() {
  appEl.querySelector("#brand-mark").innerHTML = icon("server", 16);
  appEl.querySelector("#copilot-toggle").innerHTML = `${icon("copilot", 15)}<span class="copilot-label">Copilot</span>`;
  appEl.querySelector("#menu-btn").innerHTML = icon("menu", 17);
  document.getElementById("nav-backdrop").addEventListener("click", () => appEl.classList.remove("nav-open"));
  document.getElementById("menu-btn").addEventListener("click", () => appEl.classList.toggle("nav-open"));
  document.getElementById("copilot-toggle").addEventListener("click", () => copilot.toggle({
    prompt: "",
  }));

  buildNav();
  buildRange();
  onEventDelegation();
  document.addEventListener("keydown", onKey);
  observeResize();

  initCopilot({ appEl, panelEl: document.getElementById("copilot") });
  subscribe(onStoreChange);
  initStore();
  route();
}

/* Charts are canvas-based: whenever the content box changes width (window
   resize, sidebar collapse, Copilot opening) ECharts has to be told. */
function observeResize() {
  let frameId = 0;
  const schedule = () => {
    if (frameId) return;
    frameId = requestAnimationFrame(() => {
      frameId = 0;
      resizeAll();
    });
  };
  if (typeof ResizeObserver === "function") {
    const observer = new ResizeObserver(schedule);
    observer.observe(contentEl);
    window.addEventListener("resize", schedule);
  } else {
    window.addEventListener("resize", () => resizeAll());
  }
  // The Copilot panel animates for 200 ms; resize once it has settled.
  const panel = document.getElementById("copilot");
  panel.addEventListener("transitionend", (event) => {
    if (event.propertyName === "transform") resizeAll();
  });
}

window.addEventListener("hashchange", route);
boot();
