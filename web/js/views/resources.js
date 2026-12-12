/* Resources: cores, memory composition, GPU, thermal and power. */

import {
  bytes, bytesParts, number, pct, temp, watt, uptime, sliceSeries, pairs, escapeHtml as esc,
} from "../format.js";
import { panelHead, stat, emptyState } from "../components.js";
import {
  initChart, setChartOption, baseOption, lineSeries, valueAxis, COLORS,
} from "../charts.js";

const meta = {
  title: "Resources",
  subtitle: "CPU, memory, GPU, thermals and power in detail",
};

function mount(el, ctx) {
  el.innerHTML = `
    <div class="stat-strip" id="res-stats"></div>
    <div class="grid-12">
      <section class="panel span-5">
        ${panelHead("CPU cores", "Per-core activity from macmon")}
        <div class="cores" id="cores"></div>
        <div class="panel-foot" id="cores-foot"></div>
      </section>
      <section class="panel span-7">
        ${panelHead("CPU & load", "Busy percentage and 1-minute load average")}
        <div class="chart" id="res-cpu-chart"></div>
      </section>
      <section class="panel span-5">
        ${panelHead("Memory composition", "vm_stat categories, measured")}
        <div id="mem-composition"></div>
      </section>
      <section class="panel span-7">
        ${panelHead("RAM by workload", "Stacked footprint of process groups and kernel memory")}
        <div class="chart" id="res-mem-chart"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("GPU")}
        <div id="gpu-body"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Thermal", "Die temperatures and fan")}
        <div class="chart short" id="res-thermal-chart"></div>
      </section>
      <section class="panel span-4">
        ${panelHead("Power", "Wall draw and package breakdown")}
        <div class="chart short" id="res-power-chart"></div>
      </section>
    </div>`;

  const charts = {
    cpu: initChart(el.querySelector("#res-cpu-chart")),
    mem: initChart(el.querySelector("#res-mem-chart")),
    thermal: initChart(el.querySelector("#res-thermal-chart")),
    power: initChart(el.querySelector("#res-power-chart")),
  };

  return {
    update(state) {
      const sample = state.now?.sample;
      if (!sample) return;
      const series = sliceSeries(state.history, state.range);
      renderStats(el, sample);
      renderCores(el, sample);
      renderComposition(el, sample);
      renderGpu(el, sample);
      drawCpu(charts.cpu, series);
      drawMemory(charts.mem, series);
      drawThermal(charts.thermal, series);
      drawPower(charts.power, series);
    },
    destroy() {
      for (const chart of Object.values(charts)) chart?.dispose();
    },
  };
}

function renderStats(el, sample) {
  const host = el.querySelector("#res-stats");
  if (!host) return;
  const swapPct = sample.swap_total ? (sample.swap_used / sample.swap_total) * 100 : null;
  host.innerHTML = [
    stat("CPU busy", pct(sample.cpu_busy), `user ${pct(sample.cpu_user)} · sys ${pct(sample.cpu_sys)}`),
    stat("P cores", pct(sample.pcpu_avg), "performance cluster"),
    stat("E cores", pct(sample.ecpu_avg), "efficiency cluster"),
    stat("Load", number(sample.load1, 2), `${number(sample.load5, 2)} · ${number(sample.load15, 2)}`),
    stat("RAM in use", pct(sample.mem_pressure), `${bytes(sample.ram_used)} of ${bytes(sample.mem_total)}`),
    stat("Swap", swapPct != null ? pct(swapPct) : "—", `${bytes(sample.swap_used)} of ${bytes(sample.swap_total)}`),
  ].join("");
}

function renderCores(el, sample) {
  const host = el.querySelector("#cores");
  if (!host) return;
  const cores = sample.cores || [];
  if (!cores.length) {
    host.innerHTML = emptyState("Per-core data unavailable (macmon)");
    return;
  }
  const maxFreq = Math.max(...cores.map((core) => core.freq_mhz || 0), 1);
  host.innerHTML = cores.map((core) => {
    const value = core.pct ?? 0;
    const tone = value >= 85 ? "crit" : value >= 60 ? "hot" : "";
    const tier = (core.tier || "").toLowerCase();
    return `<div class="core" title="Core ${esc(core.id)} · ${core.freq_mhz || "—"} MHz">
      <span class="core-name ${tier}">${esc((core.tier || "?").toUpperCase())}${esc(core.id ?? "")}</span>
      <span class="core-bar"><span class="fill ${tone}" style="width:${Math.min(100, value).toFixed(1)}%"></span></span>
      <span class="core-text">${pct(core.pct)} · ${core.freq_mhz ? `${(core.freq_mhz / 1000).toFixed(1)} GHz` : "—"}</span>
    </div>`;
  }).join("");
  const foot = el.querySelector("#cores-foot");
  if (foot) {
    const p = cores.filter((core) => core.tier === "P");
    const e = cores.filter((core) => core.tier === "E");
    foot.textContent = `${p.length} performance + ${e.length} efficiency cores · max clock seen ${(maxFreq / 1000).toFixed(2)} GHz`;
  }
}

function renderComposition(el, sample) {
  const host = el.querySelector("#mem-composition");
  if (!host) return;
  const total = sample.mem_total || 1;
  const rows = [
    { label: "Wired", value: sample.mem_wired, color: COLORS.warning },
    { label: "Active", value: sample.mem_active, color: COLORS.primary },
    { label: "Compressed", value: sample.mem_compressed, color: COLORS.purple },
    { label: "Inactive (cache)", value: sample.mem_inactive, color: COLORS.muted },
    { label: "Free", value: sample.mem_free, color: COLORS.success },
  ].filter((row) => row.value != null);
  host.innerHTML = `
    <div class="volume" style="margin-bottom:12px">
      <div class="volume-head"><span>RAM in use</span><span class="pct">${bytes(sample.ram_used)} / ${bytes(sample.mem_total)} · ${pct(sample.mem_pressure)}</span></div>
      <div class="meter"><span class="fill ${sample.mem_pressure >= 92 ? "crit" : sample.mem_pressure >= 85 ? "warn" : ""}" style="width:${Math.min(100, sample.mem_pressure || 0).toFixed(1)}%"></span></div>
      <div class="volume-sub">macOS pressure level ${esc({ 0: "normal", 1: "warning", 2: "critical" }[sample.pressure_level] || "unknown")}</div>
    </div>
    ${rows.map((row) => `
      <div class="mini-row">
        <span class="dot" style="background:${row.color}"></span>
        <span class="name">${esc(row.label)}</span>
        <span class="bar"><span class="fill" style="width:${Math.max(1, (row.value / total) * 100).toFixed(1)}%;background:${row.color}"></span></span>
        <span class="val">${bytes(row.value)}</span>
      </div>`).join("")}
    <div class="panel-foot">Categories come from vm_stat and can overlap; free includes speculative pages.</div>`;
}

function renderGpu(el, sample) {
  const host = el.querySelector("#gpu-body");
  if (!host) return;
  const usage = sample.gpu_usage_pct;
  const memoryUsed = sample.gpu_mem_used;
  const total = sample.mem_total;
  host.innerHTML = `
    <dl class="kv">
      <dt>Utilization</dt><dd>${pct(usage)}</dd>
      <dt>Temperature</dt><dd>${temp(sample.gpu_temp)}</dd>
      <dt>Unified memory</dt><dd>${bytes(memoryUsed)}${total ? ` (${pct((memoryUsed / total) * 100)})` : ""}</dd>
      <dt>Power</dt><dd>${watt(sample.power_gpu)}</dd>
      <dt>Model footprint</dt><dd>${bytes(sample.mem_model)}</dd>
    </dl>
    <div class="panel-foot">GPU shares unified memory with the CPU, so model memory is not a separate allocation.</div>`;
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
      lineSeries("CPU busy", pairs(series, "cpu_busy"), COLORS.primary, { areaStyle: { color: COLORS.primary, opacity: 0.07 } }),
      lineSeries("P cores", pairs(series, "pcpu_avg"), COLORS.purple, { lineStyle: { width: 1, color: COLORS.purple } }),
      lineSeries("E cores", pairs(series, "ecpu_avg"), COLORS.cyan, { lineStyle: { width: 1, color: COLORS.cyan } }),
      lineSeries("Load 1m", pairs(series, "load1"), COLORS.warning, { yAxisIndex: 1 }),
    ],
  }));
}

function drawMemory(chart, series) {
  const rows = [
    ["AI model", "mem_model", COLORS.category.modello],
    ["Agents", "mem_agents", COLORS.category.agenti],
    ["System", "mem_system", COLORS.category.sistema],
    ["Apps", "mem_app", COLORS.category.app],
    ["Other", "mem_other", COLORS.category.other],
    ["Kernel / cache", "mem_unattributed", COLORS.category.unattributed],
  ];
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: (value) => axisBytes(value) } })],
    series: rows.map(([name, key, color]) => lineSeries(name, pairs(series, key), color, {
      stack: "memory",
      areaStyle: { color, opacity: 0.35 },
      lineStyle: { width: 0.8, color },
    })),
  }));
}

function drawThermal(chart, series) {
  setChartOption(chart, baseOption({
    grid: { left: 5, right: 8, top: 30, bottom: 4, containLabel: true },
    xAxis: {},
    yAxis: [
      valueAxis({ axisLabel: { formatter: "{value}°" } }),
      valueAxis({ position: "right", splitLine: { show: false }, axisLabel: { formatter: "{value}" } }),
    ],
    series: [
      lineSeries("CPU", pairs(series, "cpu_temp"), COLORS.critical),
      lineSeries("GPU", pairs(series, "gpu_temp"), COLORS.warning),
      lineSeries("Fan", pairs(series, "fan_rpm"), COLORS.muted, { yAxisIndex: 1, lineStyle: { width: 1, color: COLORS.muted } }),
    ],
  }));
}

function drawPower(chart, series) {
  setChartOption(chart, baseOption({
    grid: { left: 5, right: 8, top: 30, bottom: 4, containLabel: true },
    xAxis: {},
    yAxis: [valueAxis({ min: 0, axisLabel: { formatter: "{value}W" } })],
    series: [
      lineSeries("Wall", pairs(series, "power_wall"), COLORS.primary),
      lineSeries("CPU", pairs(series, "power_cpu"), COLORS.warning),
      lineSeries("GPU", pairs(series, "power_gpu"), COLORS.pink),
      lineSeries("RAM", pairs(series, "power_ram"), COLORS.cyan, { lineStyle: { width: 1, color: COLORS.cyan } }),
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
