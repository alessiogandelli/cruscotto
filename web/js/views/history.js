/* History & Diagnostics: peaks, events and what ran at the peak. */

import {
  bytes, pct, number, temp, watt, rate, hhmm, dateTime, relative, duration, sliceSeries, pairs, rangeLabel, escapeHtml as esc,
} from "../format.js";
import { getJSON } from "../api.js";
import { icon, panelHead, stat, emptyState, errorState, severityTone } from "../components.js";
import {
  initChart, setChartOption, baseOption, lineSeries, valueAxis, COLORS,
} from "../charts.js";

const meta = {
  title: "History & Diagnostics",
  subtitle: "What happened in the selected window, and why",
};

function mount(el, ctx) {
  const local = {
    data: null,
    error: null,
    selected: null,
    lastRange: null,
    timer: null,
    disposed: false,
  };

  el.innerHTML = `
    <div class="stat-strip" id="hist-stats"></div>
    <div class="grid-12">
      <section class="panel span-12">
        ${panelHead("Range overview", "CPU, memory pressure and load for the selected window")}
        <div class="chart tall" id="hist-chart"></div>
      </section>
      <section class="panel span-12" style="padding-bottom:12px">
        ${panelHead("Peaks", "Click a peak to see the processes sampled at that moment")}
        <div class="peaks" id="peaks"></div>
      </section>
      <section class="panel span-7">
        ${panelHead("Timeline", "Collector and threshold events in the window")}
        <div class="timeline" id="timeline"></div>
      </section>
      <section class="panel span-5" id="peak-detail">
        ${panelHead("At the peak", "Nearest process sample within 2 minutes")}
        <div id="peak-body"><div class="loading-row">Select a peak above.</div></div>
      </section>
    </div>`;

  const chart = initChart(el.querySelector("#hist-chart"));

  async function load() {
    if (local.disposed) return;
    const seconds = ctx.state.range;
    local.lastRange = seconds;
    try {
      const data = await getJSON(`api/diagnostics?seconds=${seconds}`, { timeout: 20000 });
      if (local.disposed) return;
      local.data = data;
      local.error = null;
      if (local.selected && !(data.peaks || []).some((peak) => peak.key === local.selected)) {
        local.selected = null;
      }
      if (!local.selected && data.peaks?.length) local.selected = data.peaks[0].key;
    } catch (error) {
      if (local.disposed) return;
      local.error = error.message;
    }
    render(el, local, chart);
  }

  el.querySelector("#peaks").addEventListener("click", (event) => {
    const button = event.target.closest("[data-peak]");
    if (!button) return;
    local.selected = button.dataset.peak;
    render(el, local, chart);
  });

  load();
  local.timer = setInterval(load, 30000);

  return {
    update(state) {
      local.state = state;
      if (state.range !== local.lastRange) load();
      drawChart(chart, state, local);
    },
    destroy() {
      local.disposed = true;
      clearInterval(local.timer);
      chart?.dispose();
    },
  };
}

function render(el, local, chart) {
  renderStats(el, local);
  if (local.error) {
    el.querySelector("#peaks").innerHTML = errorState("Diagnostics unavailable", local.error);
    el.querySelector("#timeline").innerHTML = "";
    return;
  }
  renderPeaks(el, local);
  renderTimeline(el, local);
  renderPeakDetail(el, local);
  drawChart(chart, local.state || null, local);
}

/* The chart needs the history series, which lives in the store. The update()
   path already has it; render() is only called after a fetch, so the caller
   passes the current state through this module-level reference. */

function renderStats(el, local) {
  const host = el.querySelector("#hist-stats");
  if (!host) return;
  const data = local.data;
  if (!data) {
    host.innerHTML = stat("Window", rangeLabel(local.lastRange || 1800), "loading…");
    return;
  }
  const span = data.start && data.end ? (data.end - data.start) / 1000 : null;
  host.innerHTML = [
    stat("Samples", String(data.samples ?? "—"), `${rangeLabel(data.seconds)} requested`),
    stat("Covered", span != null ? duration(span) : "—",
      data.start ? `${hhmm(data.start)} → ${hhmm(data.end)}` : ""),
    stat("Peaks tracked", String((data.peaks || []).length), "maxima and minima"),
    stat("Events", String((data.events || []).length), "threshold and state changes"),
    stat("Process samples", String((data.process_samples || []).length), "every 30 seconds"),
  ].join("");
}

function renderPeaks(el, local) {
  const host = el.querySelector("#peaks");
  if (!host) return;
  const peaks = local.data?.peaks || [];
  if (!peaks.length) {
    host.innerHTML = `<div class="empty" style="grid-column:1/-1">No peaks yet: history needs at least one full sample.</div>`;
    return;
  }
  host.innerHTML = peaks.map((peak) => `
    <button class="peak ${local.selected === peak.key ? "selected" : ""}" data-peak="${esc(peak.key)}" type="button">
      <div class="peak-label">${esc(peak.label)}</div>
      <div class="peak-value">${formatPeak(peak)}</div>
      <div class="peak-time">${hhmm(peak.ts)} · ${relative(peak.ts)}</div>
    </button>`).join("");
}

function formatPeak(peak) {
  const value = peak.value;
  if (value == null) return "—";
  if (peak.unit === "%") return pct(value, 1);
  if (peak.unit === "bytes") return bytes(value);
  if (peak.unit === "°C") return temp(value);
  if (peak.unit === "W") return watt(value);
  if (peak.unit === "MB/s") return `${number(value, 2)} MB/s`;
  if (peak.unit === "B/s") return rate(value);
  return number(value, 2);
}

function renderTimeline(el, local) {
  const host = el.querySelector("#timeline");
  if (!host) return;
  const events = local.data?.events || [];
  if (!events.length) {
    host.innerHTML = emptyState("No events in this window. The machine stayed inside the thresholds.", "check");
    return;
  }
  host.innerHTML = events.map((event) => {
    const tone = severityTone(event.severity === "warning" ? 1 : event.severity === "critical" ? 2 : 0);
    return `<div class="event">
      <span class="event-dot dot ${tone === "crit" ? "crit" : tone === "warn" ? "warn" : "ok"}"></span>
      <div class="event-main">
        <div class="event-title">${esc(event.title)}</div>
        <div class="event-detail">${esc(event.detail || "")}</div>
      </div>
      <span class="event-time" title="${dateTime(event.ts)}">${hhmm(event.ts)}</span>
    </div>`;
  }).join("");
}

function renderPeakDetail(el, local) {
  const host = el.querySelector("#peak-body");
  if (!host) return;
  const peak = (local.data?.peaks || []).find((item) => item.key === local.selected);
  if (!peak) {
    host.innerHTML = `<div class="empty">Select a peak to inspect the processes at that moment.</div>`;
    return;
  }
  const processes = peak.processes;
  const cpuRows = (processes?.cpu || []).slice(0, 6);
  const memRows = (processes?.mem || []).slice(0, 5);
  host.innerHTML = `
    <div style="margin-bottom:8px">
      <span class="chip primary">${esc(peak.label)}</span>
      <span class="chip mono">${formatPeak(peak)}</span>
      <span class="chip mono">${dateTime(peak.ts)}</span>
      <button class="icon-btn" data-explain-btn="Explain the selected peak: ${esc(peak.label)} reached ${esc(formatPeak(peak))} at ${esc(dateTime(peak.ts))}. What likely caused it?"
        title="Explain this peak with Copilot" aria-label="Explain this peak with Copilot">${icon("copilot", 13)}</button>
    </div>
    ${cpuRows.length ? `<h4 style="margin:6px 0 2px;font-size:10px;letter-spacing:.08em;text-transform:uppercase;color:var(--muted-2)">CPU at the time</h4>
      <div class="mini-list">${cpuRows.map((process) => `<div class="mini-row">
        <span class="name mono">${esc(process.name)}</span>
        <span class="val">${pct(process.cpu_pct)} · ${bytes(process.bytes)}</span>
      </div>`).join("")}</div>` : ""}
    ${memRows.length ? `<h4 style="margin:10px 0 2px;font-size:10px;letter-spacing:.08em;text-transform:uppercase;color:var(--muted-2)">Memory at the time</h4>
      <div class="mini-list">${memRows.map((process) => `<div class="mini-row">
        <span class="name mono">${esc(process.name)}</span>
        <span class="val">${bytes(process.bytes)}</span>
      </div>`).join("")}</div>` : ""}
    ${!cpuRows.length && !memRows.length ? '<div class="empty">No process sample within two minutes of this peak.</div>' : ""}`;
}

function drawChart(chart, state, local) {
  if (!chart || !state?.history) return;
  const series = sliceSeries(state.history, state.range);
  const peak = (local.data?.peaks || []).find((item) => item.key === local.selected);
  const markLine = peak ? {
    silent: true,
    symbol: "none",
    lineStyle: { color: COLORS.warning, type: "dashed", width: 1 },
    label: { formatter: "peak", color: COLORS.warning, fontSize: 9 },
    data: [{ xAxis: peak.ts }],
  } : undefined;
  setChartOption(chart, baseOption({
    xAxis: {},
    yAxis: [
      valueAxis({ min: 0, max: 100, axisLabel: { formatter: "{value}%" } }),
      valueAxis({ position: "right", splitLine: { show: false }, axisLabel: { formatter: (value) => number(value, 1) } }),
    ],
    series: [
      lineSeries("CPU busy", pairs(series, "cpu_busy"), COLORS.primary, {
        areaStyle: { color: COLORS.primary, opacity: 0.07 },
        markLine,
      }),
      lineSeries("Memory used", pairs(series, "mem_pressure"), COLORS.success),
      lineSeries("Load 1m", pairs(series, "load1"), COLORS.warning, { yAxisIndex: 1, lineStyle: { width: 1, color: COLORS.warning } }),
    ],
  }));
}

export default { meta, mount };
