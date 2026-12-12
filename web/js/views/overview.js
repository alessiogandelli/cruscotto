/* Overview: health verdict, six KPI cards and the first charts. */

import {
  bytes, bytesParts, pct, rate, rateParts, temp, watt, number, uptime,
  delta, trendHtml, sliceSeries, pairs, sumPairs, escapeHtml as esc,
} from "../format.js";
import { kpiCard, panelHead, emptyState } from "../components.js";
import {
  initChart, setChartOption, sparkline, baseOption, lineSeries, valueAxis,
  COLORS,
} from "../charts.js";

const meta = {
  title: "Overview",
  subtitle: "Live health of the machine at a glance",
};

const KPIS = [
  {
    id: "cpu", label: "CPU", spark: "spark-cpu",
    explain: "Explain the current CPU usage and what is driving it.",
    focus: { type: "metric", field: "cpu_busy", label: "CPU busy", unit: "%" },
  },
  {
    id: "memory", label: "Memory", spark: "spark-memory",
    explain: "Explain the current memory usage and pressure.",
    focus: { type: "metric", field: "ram_used", label: "RAM used", unit: "bytes" },
  },
  {
    id: "temp", label: "Temperature", spark: "spark-temp",
    explain: "Explain the current CPU temperature and fan behaviour.",
    focus: { type: "metric", field: "cpu_temp", label: "CPU temperature", unit: "°C" },
  },
  {
    id: "power", label: "Power", spark: "spark-power",
    explain: "Explain the current power draw and where it goes.",
    focus: { type: "metric", field: "power_wall", label: "Wall power", unit: "W" },
  },
  {
    id: "disk", label: "Disk", spark: "spark-disk",
    explain: "Explain the current disk usage and free space.",
    focus: { type: "metric", field: "disk_used", label: "Disk used", unit: "bytes" },
  },
  {
    id: "network", label: "Network", spark: "spark-network",
    explain: "Explain the current network throughput.",
    focus: { type: "metric", field: "net_in_rate", label: "Download rate", unit: "B/s" },
  },
];

function mount(el, ctx) {
  el.innerHTML = `
    <div class="health-strip" id="health"></div>
    <div class="kpi-grid">
      ${KPIS.map((kpi) => kpiCard({
        id: `kpi-${kpi.id}`,
        label: kpi.label,
        sparkId: kpi.spark,
        explain: kpi.explain,
        focus: kpi.focus,
      })).join("")}
    </div>
    <div class="grid-12">
      <section class="panel span-6">
        ${panelHead("CPU & load", "Busy percentage against the 1-minute load average")}
        <div class="chart" id="chart-cpu"></div>
      </section>
      <section class="panel span-6">
        ${panelHead("Memory", "RAM in use and swap over the selected window")}
        <div class="chart" id="chart-memory"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Thermal & power", "CPU / GPU temperature and wall power")}
        <div class="chart" id="chart-thermal"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Network", "Physical interfaces, bytes per second")}
        <div class="chart" id="chart-network"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Disk throughput", "Read plus write, all disks")}
        <div class="chart" id="chart-disk"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Top processes by CPU")}
        <div class="mini-list" id="top-cpu"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Top processes by memory")}
        <div class="mini-list" id="top-mem"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Services", "launchd agents, brew services and tracked processes")}
        <div class="mini-list" id="services-mini"></div>
      </section>
    </div>
    <p class="footer-note">
      Data sources: macmon, top, vm_stat, iostat, netstat, ps, launchctl, tailscale and the oMLX API.
      Everything is sampled locally every 5 seconds and kept in memory for 24 hours.
      Values that the machine cannot report are shown as — .
    </p>`;

  const charts = {
    cpu: initChart(el.querySelector("#chart-cpu")),
    memory: initChart(el.querySelector("#chart-memory")),
    thermal: initChart(el.querySelector("#chart-thermal")),
    network: initChart(el.querySelector("#chart-network")),
    disk: initChart(el.querySelector("#chart-disk")),
  };

  return {
    update(state) {
      const sample = state.now?.sample;
      if (!sample) return;
      const series = sliceSeries(state.history, state.range);
      updateHealth(el, state);
      updateKpis(el, sample, series);
      drawCpu(charts.cpu, series);
      drawMemory(charts.memory, series);
      drawThermal(charts.thermal, series);
      drawNetwork(charts.network, series);
      drawDisk(charts.disk, series);
      renderTop(el.querySelector("#top-cpu"), sample.processes || [], "cpu");
      renderTop(el.querySelector("#top-mem"), sample.ram_processes || [], "mem");
      renderServices(el.querySelector("#services-mini"), state.services);
    },
    destroy() {
      for (const chart of Object.values(charts)) chart?.dispose();
    },
  };
}

/* ----------------------------------------------------------------- kpis */
function sparkData(series, keys, reducer) {
  if (!series?.ts) return [];
  if (keys.length === 1) return pairs(series, keys[0]);
  return sumPairs(series, keys);
}

function setKpi(el, id, { value, unit = "", sub = "", tone = "", trend = null, sparks }) {
  const card = el.querySelector(`#kpi-${id}`);
  if (!card) return;
  card.className = `kpi ${tone ? `tone-${tone}` : ""}`;
  card.querySelector(".kpi-value").innerHTML = `${value}${unit ? `<span class="unit">${esc(unit)}</span>` : ""}`;
  card.querySelector(".kpi-sub").innerHTML = sub;
  const foot = card.querySelector(".kpi-foot");
  const sparkHost = card.querySelector(".kpi-spark");
  const color = tone === "crit" ? COLORS.critical : tone === "warn" ? COLORS.warning : COLORS.primary;

  let trendEl = foot.querySelector(".kpi-trend");
  const html = trendHtml(trend);
  if (html) {
    if (!trendEl) {
      trendEl = document.createElement("span");
      foot.appendChild(trendEl);
    }
    trendEl.outerHTML = html;
  } else if (trendEl) {
    trendEl.remove();
  }
  sparkline(sparkHost, sparks, color);
}

function updateKpis(el, sample, series) {
  const cpu = sample.cpu_busy;
  const cpuTone = cpu >= 95 ? "crit" : cpu >= 85 ? "warn" : "";
  const cores = sample.cores || [];
  const pCores = cores.filter((core) => core.tier === "P").length;
  const eCores = cores.filter((core) => core.tier === "E").length;
  setKpi(el, "cpu", {
    value: cpu != null ? number(cpu, 1) : "—",
    unit: cpu != null ? "%" : "",
    sub: `<span class="mono">load ${number(sample.load1, 2)}</span> · ${pCores}P + ${eCores}E cores`,
    tone: cpuTone,
    trend: delta(series, "cpu_busy", 300),
    sparks: sparkData(series, ["cpu_busy"]),
  });

  const ram = bytesParts(sample.ram_used);
  const memTone = sample.pressure_level >= 1 || sample.mem_pressure >= 85 ? "warn" : "";
  const pressureLabel = { 0: "normal", 1: "warning", 2: "critical" }[sample.pressure_level] || "unknown";
  setKpi(el, "memory", {
    value: ram.value,
    unit: ram.unit,
    sub: `${pct(sample.mem_pressure)} of ${bytes(sample.mem_total)} · pressure <span class="mono">${pressureLabel}</span>`,
    tone: memTone,
    trend: delta(series, "ram_used", 300),
    sparks: sparkData(series, ["ram_used"]),
  });

  const cpuTemp = sample.cpu_temp;
  const tempTone = cpuTemp >= 95 ? "crit" : cpuTemp >= 85 ? "warn" : "";
  setKpi(el, "temp", {
    value: cpuTemp != null ? number(cpuTemp, 0) : "—",
    unit: cpuTemp != null ? "°C" : "",
    sub: `GPU ${temp(sample.gpu_temp)} · fan <span class="mono">${sample.fan_rpm ? `${sample.fan_rpm} / ${sample.fan_max || "—"} rpm` : "—"}</span>`,
    tone: tempTone,
    trend: delta(series, "cpu_temp", 300),
    sparks: sparkData(series, ["cpu_temp"]),
  });

  const wall = sample.power_wall;
  setKpi(el, "power", {
    value: wall != null ? number(wall, 1) : "—",
    unit: wall != null ? "W" : "",
    sub: `CPU ${watt(sample.power_cpu)} · GPU ${watt(sample.power_gpu)} · RAM ${watt(sample.power_ram)}`,
    trend: delta(series, "power_wall", 300),
    sparks: sparkData(series, ["power_wall"]),
  });

  const diskPct = sample.disk_total ? (sample.disk_used / sample.disk_total) * 100 : null;
  const freePct = sample.disk_total ? (sample.disk_free / sample.disk_total) * 100 : null;
  const diskTone = freePct != null && freePct < 5 ? "crit" : freePct != null && freePct < 10 ? "warn" : "";
  setKpi(el, "disk", {
    value: diskPct != null ? number(diskPct, 1) : "—",
    unit: diskPct != null ? "% used" : "",
    sub: `<span class="mono">${bytes(sample.disk_free)}</span> free of ${bytes(sample.disk_total)}`,
    tone: diskTone,
    trend: delta(series, "disk_used", 300),
    sparks: sparkData(series, ["disk_used"]),
  });

  const netIn = sample.net_in_rate;
  const netOut = sample.net_out_rate;
  const combined = netIn != null || netOut != null ? (netIn || 0) + (netOut || 0) : null;
  const combinedParts = rateParts(combined);
  setKpi(el, "network", {
    value: combinedParts.value,
    unit: combinedParts.unit,
    sub: `<span class="mono">↓ ${rate(netIn)} · ↑ ${rate(netOut)}</span>`,
    trend: delta(series, "net_in_rate", 300),
    sparks: sparkData(series, ["net_in_rate", "net_out_rate"]),
  });
}

function updateHealth(el, state) {
  const health = state.health;
  const strip = el.querySelector("#health");
  if (!strip) return;
  const reasons = health.reasons
    .map((reason) => `<span class="health-reason">${esc(reason.text)}</span>`)
    .join("");
  strip.innerHTML = `
    <div class="health-verdict">
      <span class="dot ${health.tone === "crit" ? "crit" : health.tone === "warn" ? "warn" : "ok"}"></span>
      <strong>${esc(health.label)}</strong>
    </div>
    <div class="health-reasons">${reasons}</div>
    <div class="health-note">Measured thresholds · RAM 85/92% · CPU 85/95 °C · disk free 10/5%</div>`;
}

/* ---------------------------------------------------------------- lists */

function renderTop(host, processes, kind) {
  if (!host) return;
  const rows = [...processes].slice(0, 8);
  if (!rows.length) {
    host.innerHTML = emptyState("No process data yet");
    return;
  }
  const max = Math.max(...rows.map((row) => (kind === "cpu" ? row.cpu_pct || 0 : row.bytes || 0)), 1);
  host.innerHTML = rows.map((row) => {
    const raw = kind === "cpu" ? row.cpu_pct : row.bytes;
    const width = Math.max(2, ((raw || 0) / max) * 100);
    const value = kind === "cpu"
      ? (row.cpu_pct != null ? `${number(row.cpu_pct, 0)}%` : "—")
      : bytes(row.bytes);
    const tone = kind === "cpu" && (row.cpu_pct || 0) >= 80 ? "warn" : "";
    return `<div class="mini-row" title="${esc(row.name)} · PID ${row.pid}">
      <span class="name mono">${esc(row.name)}</span>
      <span class="bar"><span class="fill ${tone}" style="width:${width.toFixed(1)}%"></span></span>
      <span class="val">${value}</span>
    </div>`;
  }).join("");
}

function renderServices(host, services) {
  if (!host) return;
  const list = [...(services?.services || [])].sort((a, b) => {
    const order = { running: 0, warning: 1, error: 2, stopped: 3 };
    return (order[a.status] ?? 9) - (order[b.status] ?? 9);
  }).slice(0, 8);
  if (!list.length) {
    host.innerHTML = emptyState("Service discovery unavailable");
    return;
  }
  host.innerHTML = list.map((service) => {
    const dot = service.status === "running" ? "ok" : service.status === "warning" ? "warn" : service.status === "error" ? "crit" : "";
    return `<div class="mini-row" title="${esc(service.detail || "")}">
      <span class="dot ${dot}"></span>
      <span class="name">${esc(service.name)}</span>
      <span class="val">${service.status === "running" && service.uptime_s != null ? uptime(service.uptime_s) : esc(service.status)}</span>
    </div>`;
  }).join("");
}

/* --------------------------------------------------------------- charts */

function drawCpu(chart, series) {
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [
      valueAxis({ min: 0, max: 100, axisLabel: { formatter: "{value}%" } }),
      valueAxis({ position: "right", splitLine: { show: false }, axisLabel: { formatter: (value) => number(value, 1) } }),
    ],
    series: [
      lineSeries("CPU busy", pairs(series, "cpu_busy"), COLORS.primary, {
        areaStyle: { color: COLORS.primary, opacity: 0.08 },
      }),
      lineSeries("Load 1m", pairs(series, "load1"), COLORS.warning, { yAxisIndex: 1, lineStyle: { width: 1.2, color: COLORS.warning } }),
    ],
  }));
}

function drawMemory(chart, series) {
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: (value) => axisBytes(value) } })],
    series: [
      lineSeries("RAM used", pairs(series, "ram_used"), COLORS.success, {
        areaStyle: { color: COLORS.success, opacity: 0.08 },
      }),
      lineSeries("Swap used", pairs(series, "swap_used"), COLORS.warning, { lineStyle: { width: 1.1, color: COLORS.warning } }),
      lineSeries("Compressed", pairs(series, "mem_compressed"), COLORS.purple, { lineStyle: { width: 1, color: COLORS.purple } }),
    ],
  }));
}

function drawThermal(chart, series) {
  setChartOption(chart, baseOption({
    grid: { left: 5, right: 10, top: 34, bottom: 4, containLabel: true },
    xAxis: {},
    yAxis: [
      valueAxis({ axisLabel: { formatter: "{value}°" } }),
      valueAxis({ position: "right", splitLine: { show: false }, axisLabel: { formatter: "{value}W" } }),
    ],
    series: [
      lineSeries("CPU", pairs(series, "cpu_temp"), COLORS.critical, { areaStyle: { color: COLORS.critical, opacity: 0.06 } }),
      lineSeries("GPU", pairs(series, "gpu_temp"), COLORS.warning),
      lineSeries("Power", pairs(series, "power_wall"), COLORS.cyan, { yAxisIndex: 1, lineStyle: { width: 1, color: COLORS.cyan } }),
    ],
  }));
}

function drawNetwork(chart, series) {
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: (value) => `${axisBytes(value)}/s` } })],
    series: [
      lineSeries("Down", pairs(series, "net_in_rate"), COLORS.primary, { areaStyle: { color: COLORS.primary, opacity: 0.07 } }),
      lineSeries("Up", pairs(series, "net_out_rate"), COLORS.pink),
    ],
  }));
}

function drawDisk(chart, series) {
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: "{value} MB/s" } })],
    series: [
      lineSeries("Disk I/O", pairs(series, "disk_io_mbs"), COLORS.cyan, {
        areaStyle: { color: COLORS.cyan, opacity: 0.08 },
      }),
    ],
  }));
}

function axisBytes(value) {
  const units = ["B", "K", "M", "G", "T"];
  let size = Math.abs(value);
  let index = 0;
  while (size >= 1024 && index < units.length - 1) {
    size /= 1024;
    index += 1;
  }
  return `${Math.round(size * 10) / 10}${units[index]}`;
}

export default { meta, mount };
