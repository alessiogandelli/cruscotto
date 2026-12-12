/* Dashboard for cruscotto-b: polls /api/now and /api/history every few seconds. */

const GB = 1024 ** 3;
const REFRESH_MS = 5000;
let rangeSeconds = 1800;
let info = null;
let failures = 0;

const charts = {};
const timeAxis = { type: "time" };

const CATEGORY_COLORS = {
  modello: "#f472b6",
  agenti: "#4f9cf9",
  sistema: "#f59e0b",
  app: "#34d399",
  other: "#64748b",
  unattributed: "#334155",
};
const CATEGORY_LABEL = {
  modello: "Modello AI", agenti: "Coding agent", sistema: "Sistema", app: "App e altro",
  other: "Altri processi", unattributed: "Kernel e cache",
};
const GROUP_SERIES = [
  ["modello", "mem_model"], ["agenti", "mem_agents"], ["sistema", "mem_system"],
  ["app", "mem_app"], ["other", "mem_other"], ["unattributed", "mem_unattributed"],
];
const PRESSURE_LABEL = { 0: "normale", 1: "attenzione", 2: "critica" };

const format = {
  bytes(value) {
    if (value == null) return "—";
    const units = ["B", "KB", "MB", "GB", "TB"];
    let i = 0;
    while (value >= 1024 && i < units.length - 1) { value /= 1024; i++; }
    return value.toFixed(i ? 1 : 0) + " " + units[i];
  },
  rate(value) { return value == null ? "—" : format.bytes(value) + "/s"; },
  pct(value) { return value == null ? "—" : value.toFixed(1) + "%"; },
  temp(value) { return value == null ? "—" : value.toFixed(0) + " °C"; },
  watt(value) { return value == null ? "—" : value.toFixed(1) + " W"; },
  uptime(seconds) {
    if (seconds == null) return "—";
    const d = Math.floor(seconds / 86400);
    const h = Math.floor(seconds % 86400 / 3600);
    const m = Math.floor(seconds % 3600 / 60);
    return (d ? d + "g " : "") + h + "h " + m + "m";
  },
  clock(ms) { return new Date(ms).toLocaleTimeString("it-IT"); },
};

function escapeHtml(text) {
  return String(text).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

function baseOption(extra) {
  return Object.assign({
    animation: false,
    textStyle: { color: "#8b93a5", fontSize: 11 },
    grid: { left: 8, right: 16, top: 36, bottom: 8, containLabel: true },
    legend: { top: 0, icon: "roundRect", itemWidth: 10, itemHeight: 10, textStyle: { color: "#8b93a5", fontSize: 11 } },
    tooltip: { trigger: "axis", valueFormatter: (v) => (v == null ? "—" : typeof v === "number" ? +v.toFixed(2) : v) },
    xAxis: Object.assign({ axisLine: { lineStyle: { color: "#262c38" } }, axisLabel: { hideOverlap: true } }, timeAxis),
    yAxis: { splitLine: { lineStyle: { color: "#1f2530" } } },
  }, extra);
}

function line(name, key, color, extra) {
  return Object.assign({ name, type: "line", showSymbol: false, data: [], color }, extra || {});
}

function fromSeries(series, key) {
  return series.ts.map((ts, i) => [ts, series[key][i]]);
}

function createChart(id, option) {
  const chart = echarts.init(document.getElementById(id));
  chart.setOption(option);
  charts[id] = chart;
  return chart;
}

function buildCharts() {
  const bytesAxis = { axisLabel: { formatter: format.bytes } };
  const percentAxis = { max: 100, splitLine: { lineStyle: { color: "#1f2530" } } };
  const memBytesAxis = { ...bytesAxis, max: info.mem_total };
  const stack = (color) => ({ stack: "s", areaStyle: { opacity: 0.8 }, lineStyle: { width: 0 }, color });

  createChart("c-temp", baseOption({
    yAxis: { scale: true, axisLabel: { formatter: "{value} °C" } },
    series: [line("CPU", "cpu_temp", "#f59e0b"), line("GPU", "gpu_temp", "#f472b6")],
  }));
  createChart("c-power", baseOption({
    yAxis: { min: 0, axisLabel: { formatter: "{value} W" } },
    series: [
      line("dalla presa", "power_wall", "#e6e9ef", { lineStyle: { width: 2 } }),
      line("CPU", "power_cpu", "#4f9cf9", { areaStyle: { opacity: 0.2 } }),
      line("GPU", "power_gpu", "#f472b6"),
      line("RAM", "power_ram", "#a78bfa"),
    ],
  }));
  createChart("c-cpu", baseOption({
    yAxis: percentAxis,
    series: [
      line("user", "cpu_user", "#4f9cf9", { stack: "cpu", areaStyle: { opacity: 0.35 }, lineStyle: { width: 1 } }),
      line("sys", "cpu_sys", "#a78bfa", { stack: "cpu", areaStyle: { opacity: 0.35 }, lineStyle: { width: 1 } }),
    ],
  }));
  createChart("c-groups", baseOption({
    yAxis: memBytesAxis,
    series: GROUP_SERIES.map(([category, key]) => line(CATEGORY_LABEL[category], key, CATEGORY_COLORS[category], stack(CATEGORY_COLORS[category]))),
  }));
  createChart("c-mem", baseOption({
    yAxis: memBytesAxis,
    series: [
      line("attiva", "mem_active", "#34d399", stack("#34d399")),
      line("inattiva", "mem_inactive", "#60a5fa", stack("#60a5fa")),
      line("wired", "mem_wired", "#f59e0b", stack("#f59e0b")),
      line("compressa", "mem_compressed", "#f472b6", stack("#f472b6")),
      line("totale installata", "mem_total", "#e6e9ef", { lineStyle: { width: 1, type: "dashed" } }),
    ],
  }));
  createChart("c-load", baseOption({
    yAxis: { min: 0, minInterval: 1, splitLine: { lineStyle: { color: "#1f2530" } } },
    series: [
      line("1 min", "load1", "#4f9cf9"),
      line("5 min", "load5", "#34d399"),
      line("15 min", "load15", "#a78bfa"),
      { name: "core", type: "line", data: [], showSymbol: false, color: "#8b93a5", lineStyle: { type: "dotted", width: 1 } },
    ],
  }));
  createChart("c-net", baseOption({
    yAxis: { ...bytesAxis, min: 0 },
    series: [line("in download", "net_in_rate", "#34d399"), line("in upload", "net_out_rate", "#60a5fa")],
  }));
  createChart("c-disk", baseOption({
    yAxis: { min: 0, axisLabel: { formatter: (v) => v + " MB/s" } },
    series: [line("lettura + scrittura", "disk_io_mbs", "#a78bfa", { areaStyle: { opacity: 0.2 } })],
  }));
}

function renderHistory(series) {
  const set = (key) => ({ data: fromSeries(series, key) });
  const span = series.ts.length ? [series.ts[0], series.ts[series.ts.length - 1]] : [];
  charts["c-temp"].setOption({ series: [set("cpu_temp"), set("gpu_temp")] });
  charts["c-power"].setOption({ series: [set("power_wall"), set("power_cpu"), set("power_gpu"), set("power_ram")] });
  charts["c-cpu"].setOption({ series: [set("cpu_user"), set("cpu_sys")] });
  charts["c-groups"].setOption({ series: GROUP_SERIES.map(([, key]) => set(key)) });
  charts["c-mem"].setOption({ series: [
    set("mem_active"), set("mem_inactive"), set("mem_wired"), set("mem_compressed"),
    { data: span.map((ts) => [ts, info.mem_total]) },
  ] });
  charts["c-load"].setOption({ series: [set("load1"), set("load5"), set("load15"), { data: span.map((ts) => [ts, info.cores]) }] });
  charts["c-net"].setOption({ series: [set("net_in_rate"), set("net_out_rate")] });
  charts["c-disk"].setOption({ series: [set("disk_io_mbs")] });
}

function card(label, value, sub, ratio, color) {
  const share = ratio == null ? null : Math.min(100, Math.max(0, ratio * 100));
  const bar = share == null ? "" :
    `<div class="bar"><div class="fill${share >= 90 ? " hot" : ""}" style="width:${share}%;${color ? `background:${color}` : ""}"></div></div>`;
  return `<div class="card"><div class="label">${label}</div><div class="value"${color ? ` style="color:${color}"` : ""}>${value}</div><div class="sub">${sub || ""}</div>${bar}</div>`;
}

function renderCards(s) {
  const cpuBusy = s.cpu_user == null ? null : s.cpu_user + s.cpu_sys;
  const cache = s.mem_total != null && s.ram_used != null && s.mem_free != null ? s.mem_total - s.ram_used - s.mem_free : null;
  const modelGpuShare = s.model && s.gpu_mem_used ? s.model.bytes / s.gpu_mem_used : null;
  const power = s.power_source === "batteria"
    ? "batteria" + (s.battery_pct != null ? " " + s.battery_pct + "%" : "")
    : s.power_source === "AC" ? "attaccato alla corrente" : "";
  document.getElementById("cards").innerHTML = [
    card("Modello AI", s.model ? s.model.name : "nessuno",
      s.model ? `${format.bytes(s.model.bytes)} di RAM${s.gpu_usage_pct != null ? ` · GPU al ${format.pct(s.gpu_usage_pct)}` : ""}` : "nessun processo di inferenza attivo",
      modelGpuShare, CATEGORY_COLORS.modello),
    card("CPU", format.pct(cpuBusy), "user " + format.pct(s.cpu_user) + " · sys " + format.pct(s.cpu_sys), cpuBusy == null ? null : cpuBusy / 100),
    card("Temperatura", format.temp(s.cpu_temp), "GPU " + format.temp(s.gpu_temp), s.cpu_temp == null ? null : s.cpu_temp / 100),
    card("Consumo", format.watt(s.power_wall), `CPU ${format.watt(s.power_cpu)} · GPU ${format.watt(s.power_gpu)} · RAM ${format.watt(s.power_ram)}`),
    card("Ventola", s.fan_rpm == null ? "—" : s.fan_rpm + " giri/min", s.fan_max ? `massimo ${s.fan_max}` : "",
      s.fan_rpm != null && s.fan_max ? s.fan_rpm / s.fan_max : null),
    card("RAM in uso", format.bytes(s.ram_used), `libera ${format.bytes(s.mem_free)} · cache ${format.bytes(cache)}`,
      s.ram_used != null && s.mem_total ? s.ram_used / s.mem_total : null),
    card("Pressione memoria", s.pressure_level == null ? "—" : (PRESSURE_LABEL[s.pressure_level] || s.pressure_level),
      "giudizio di macOS", s.pressure_level == null ? null : s.pressure_level / 2, s.pressure_level > 0 ? "#ef4444" : "#34d399"),
    card("Carico", s.load1 == null ? "—" : s.load1.toFixed(2), `5 min ${s.load5 ?? "—"} · 15 min ${s.load15 ?? "—"}`,
      s.load1 != null && info.cores ? s.load1 / info.cores : null),
    card("Swap", format.bytes(s.swap_used), "su " + format.bytes(s.swap_total),
      s.swap_used != null && s.swap_total ? s.swap_used / s.swap_total : null),
    card("Disco", format.bytes(s.disk_used), "libero " + format.bytes(s.disk_free) + " su " + format.bytes(s.disk_total),
      s.disk_used != null && s.disk_total ? s.disk_used / s.disk_total : null),
    card("Rete", "↓ " + format.rate(s.net_in_rate), "↑ " + format.rate(s.net_out_rate)),
    card("Attività disco", s.disk_io_mbs == null ? "—" : s.disk_io_mbs.toFixed(1) + " MB/s", "lettura + scrittura"),
    card("Acceso da", format.uptime(s.uptime_s), power),
  ].join("");
}

function renderRamMap(s) {
  const byCategory = {};
  for (const p of s.ram_processes || []) {
    (byCategory[p.category] = byCategory[p.category] || []).push(p);
  }
  const data = [];
  for (const [category] of GROUP_SERIES) {
    const processes = (byCategory[category] || []).sort((a, b) => b.bytes - a.bytes).slice(0, 12);
    const size = processes.reduce((sum, p) => sum + p.bytes, 0);
    if (!size) continue;
    data.push({
      name: CATEGORY_LABEL[category], value: size, itemStyle: { color: CATEGORY_COLORS[category] },
      children: processes.map((p) => ({ name: p.name, value: p.bytes, pid: p.pid })),
    });
  }
  for (const [category, key] of [["other", "mem_other"], ["unattributed", "mem_unattributed"]]) {
    if (s[key] > 0) data.push({ name: CATEGORY_LABEL[category], value: s[key], itemStyle: { color: CATEGORY_COLORS[category] } });
  }
  if (!charts["ram-map"]) {
    charts["ram-map"] = echarts.init(document.getElementById("ram-map"));
    charts["ram-map"].setOption({
      animation: false,
      tooltip: {
        backgroundColor: "#171b24", borderColor: "#262c38", textStyle: { color: "#e6e9ef", fontSize: 12 },
        formatter: (info) => `${escapeHtml(info.name)}<br>${format.bytes(info.value)}${info.data.pid != null ? `<br><span class="muted">pid ${info.data.pid}</span>` : ""}`,
      },
      series: [{
        type: "treemap", roam: false, nodeClick: false, breadcrumb: { show: false }, data,
        label: { color: "#0b0e13", fontWeight: 600, fontSize: 12, formatter: (p) => `${p.name}\n${format.bytes(p.value)}` },
        upperLabel: { show: true, height: 20, color: "#e6e9ef", fontSize: 11 },
        itemStyle: { borderColor: "#0f1218", borderWidth: 2, gapWidth: 3 },
        levels: [
          { itemStyle: { borderColor: "#0f1218", borderWidth: 0, gapWidth: 6 } },
          { colorSaturation: [0.35, 0.6], itemStyle: { borderColor: "#0f1218", borderWidth: 2, gapWidth: 2 } },
        ],
      }],
    });
  } else {
    charts["ram-map"].setOption({ series: [{ data }] });
  }
  const modelShare = s.ram_used && s.mem_model ? Math.round(s.mem_model / s.ram_used * 100) : null;
  document.getElementById("ram-note").textContent =
    `Ogni rettangolo è proporzionale alla memoria realmente occupata. ` +
    (modelShare != null ? `Il modello AI pesa per il ${modelShare}% della RAM in uso. ` : "") +
    "L'area grigia è memoria usata da kernel e file cache, non attribuita a un processo.";
}

function renderCores(s) {
  const cores = s.cores || [];
  document.getElementById("cores").innerHTML = cores.length ? cores.map((c) => {
    const sameTier = cores.filter((o) => o.tier === c.tier).indexOf(c);
    const pct = c.pct == null ? 0 : Math.min(100, c.pct);
    return `<div class="core"><span class="core-name ${c.tier === "E" ? "efficient" : "performant"}">${c.tier}${sameTier}</span>
      <div class="core-bar"><div class="fill${pct >= 80 ? " hot" : ""}" style="width:${pct}%"></div></div>
      <span class="core-text">${format.pct(c.pct)}${c.freq_mhz ? ` · ${c.freq_mhz} MHz` : ""}</span></div>`;
  }).join("") : '<p class="note">Dati non disponibili (serve macmon).</p>';
}

function renderTable(id, processes) {
  const body = document.querySelector(`#${id} tbody`);
  if (!processes || !processes.length) {
    body.innerHTML = '<tr><td colspan="5" class="empty">Nessun dato</td></tr>';
    return;
  }
  body.innerHTML = processes.map((p) => `
    <tr${p.cpu_pct >= 20 ? ' class="busy"' : ""}>
      <td>${p.pid}</td><td class="name" title="${escapeHtml(p.name)}">${escapeHtml(p.name)}</td><td>${escapeHtml(p.user)}</td>
      <td class="num">${p.cpu_pct == null ? "—" : p.cpu_pct.toFixed(1) + "%"}</td><td class="num">${format.bytes(p.bytes)}</td>
    </tr>`).join("");
}

function renderStatus(now, receivedAt) {
  const errors = Object.entries(now.errors).map(([k, v]) => `${k}: ${v}`).join(" · ");
  document.getElementById("status").textContent =
    `Aggiornato alle ${format.clock(receivedAt)} · ${now.sample_count} campioni in memoria (max 24 ore) · ` +
    "dati da macmon, top, vm_stat, sysctl, netstat, iostat, ps e footprint" + (errors ? " · non disponibili: " + errors : "");
}

function showBanner(message) {
  const banner = document.getElementById("banner");
  banner.textContent = message;
  banner.classList.toggle("hidden", !message);
}

async function refresh() {
  if (document.hidden) return;
  try {
    const [now, history] = await Promise.all([
      fetch("api/now", { cache: "no-store" }).then((r) => r.json()),
      fetch(`api/history?seconds=${rangeSeconds}`, { cache: "no-store" }).then((r) => r.json()),
    ]);
    failures = 0;
    showBanner("");
    if (now.sample) {
      renderCards(now.sample);
      renderRamMap(now.sample);
      renderCores(now.sample);
      renderTable("t-cpu", now.sample.processes);
      renderTable("t-mem", [...(now.sample.ram_processes || [])].sort((a, b) => b.bytes - a.bytes));
      renderStatus(now, now.sample.ts);
    }
    renderHistory(history.series);
  } catch (error) {
    failures += 1;
    if (failures >= 2) showBanner("Il server non risponde. Riprovo ogni 5 secondi…");
  }
}

function describeMachine() {
  const tiers = (info.cpu_tiers || []).map((t) => `${t.cores} ${t.label}`).join(" + ");
  return `${info.cpu}${tiers ? ` · ${tiers} core` : ""} · ${format.bytes(info.mem_total)} di RAM · macOS ${info.macos} · ${info.model}`;
}

async function start() {
  info = await fetch("api/info").then((r) => r.json());
  document.title = `Cruscotto B — ${info.hostname}`;
  document.getElementById("title").textContent = info.hostname;
  document.getElementById("subtitle").textContent = describeMachine();

  buildCharts();
  await refresh();
  setInterval(refresh, REFRESH_MS);
  window.addEventListener("resize", () => Object.values(charts).forEach((c) => c.resize()));

  document.getElementById("ranges").addEventListener("click", (event) => {
    const button = event.target.closest("button");
    if (!button) return;
    rangeSeconds = Number(button.dataset.seconds);
    document.querySelectorAll("#ranges button").forEach((b) => b.classList.toggle("active", b === button));
    refresh();
  });
}

start().catch((error) => showBanner("Impossibile avviare il cruscotto: " + error));
