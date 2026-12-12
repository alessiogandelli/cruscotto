/* ECharts helpers and the shared visual theme. */

export const COLORS = {
  primary: "#64a6ff",
  success: "#39c99a",
  warning: "#f5b84b",
  critical: "#f06b78",
  purple: "#a78bfa",
  pink: "#f472b6",
  cyan: "#5dd8e8",
  text: "#e7ebf2",
  muted: "#8b93a5",
  muted2: "#667086",
  grid: "#202633",
  border: "#2a3040",
  surface: "#191d26",
  deep: "#151922",
  category: {
    modello: "#f472b6",
    agenti: "#64a6ff",
    sistema: "#f5b84b",
    app: "#39c99a",
    other: "#64748b",
    unattributed: "#334155",
  },
};

const registry = new Set();

export function initChart(el) {
  if (!el) return null;
  const existing = echarts.getInstanceByDom(el);
  if (existing) {
    registry.delete(existing);
    existing.dispose();
  }
  const chart = echarts.init(el, null, { renderer: "canvas" });
  registry.add(chart);
  return chart;
}

export function disposeChart(chart) {
  if (!chart) return;
  registry.delete(chart);
  try {
    chart.dispose();
  } catch {
    /* already disposed */
  }
}

export function disposeCharts(charts) {
  for (const chart of Object.values(charts || {})) disposeChart(chart);
}

export function resizeAll() {
  for (const chart of registry) {
    try {
      chart.resize();
    } catch {
      /* ignore */
    }
  }
}

export function connectGroup(name, charts) {
  for (const chart of Object.values(charts || {})) {
    if (chart) chart.group = name;
  }
  try {
    echarts.connect(name);
  } catch {
    /* ignore */
  }
}

const baseText = {
  color: COLORS.muted,
  fontSize: 10,
  fontFamily: '-apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", sans-serif',
};

export function baseOption(extra = {}) {
  const base = {
    animation: false,
    textStyle: baseText,
    grid: { left: 5, right: 12, top: 28, bottom: 4, containLabel: true },
    legend: {
      top: 0,
      left: 0,
      icon: "roundRect",
      itemWidth: 8,
      itemHeight: 8,
      itemGap: 11,
      textStyle: { color: COLORS.muted, fontSize: 10 },
      pageTextStyle: { color: COLORS.muted },
    },
    tooltip: {
      trigger: "axis",
      backgroundColor: "#151922",
      borderColor: COLORS.border,
      borderWidth: 1,
      padding: [7, 9],
      textStyle: { color: COLORS.text, fontSize: 11 },
      axisPointer: {
        type: "cross",
        lineStyle: { color: "#3a4359", width: 1 },
        crossStyle: { color: "#3a4359", width: 1 },
        label: { backgroundColor: "#202633", color: COLORS.text, fontSize: 10, borderColor: COLORS.border, borderWidth: 1 },
      },
      extraCssText: "box-shadow: 0 10px 28px rgba(0,0,0,.4); border-radius: 6px;",
    },
    xAxis: {
      type: "time",
      axisLine: { lineStyle: { color: COLORS.border } },
      axisTick: { show: false },
      axisLabel: { color: COLORS.muted2, fontSize: 9.5, hideOverlap: true },
      splitLine: { show: false },
      axisPointer: { label: { formatter: (params) => formatAxisTime(params.value) } },
    },
    yAxis: {
      type: "value",
      scale: true,
      axisLine: { show: false },
      axisTick: { show: false },
      axisLabel: { color: COLORS.muted2, fontSize: 9.5 },
      splitLine: { lineStyle: { color: COLORS.grid, type: [2, 3] } },
      splitNumber: 4,
    },
  };
  const option = { ...base, ...extra };
  option.grid = { ...base.grid, ...(extra.grid || {}) };
  option.legend = { ...base.legend, ...(extra.legend || {}) };
  option.tooltip = { ...base.tooltip, ...(extra.tooltip || {}) };
  if (Array.isArray(extra.xAxis)) option.xAxis = extra.xAxis;
  else option.xAxis = { ...base.xAxis, ...(extra.xAxis || {}) };
  if (Array.isArray(extra.yAxis)) option.yAxis = extra.yAxis;
  else option.yAxis = { ...base.yAxis, ...(extra.yAxis || {}) };
  return option;
}

function formatAxisTime(value) {
  const date = new Date(value);
  return date.toLocaleTimeString("en-GB", { hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false });
}

export function lineSeries(name, data, color, extra = {}) {
  return {
    name,
    type: "line",
    showSymbol: false,
    symbol: "circle",
    symbolSize: 3,
    data,
    connectNulls: false,
    lineStyle: { width: 1.5, color },
    itemStyle: { color },
    emphasis: { focus: "series" },
    ...extra,
  };
}

export function areaStyle(color, opacity = 0.12) {
  return { color, opacity };
}

export function timeAxis(extra = {}) {
  const { axisLabel, ...rest } = extra;
  return {
    type: "time",
    axisLine: { lineStyle: { color: COLORS.border } },
    axisTick: { show: false },
    splitLine: { show: false },
    ...rest,
    axisLabel: { color: COLORS.muted2, fontSize: 9.5, hideOverlap: true, ...(axisLabel || {}) },
  };
}

export function valueAxis(extra = {}) {
  const { axisLabel, ...rest } = extra;
  return {
    type: "value",
    scale: true,
    axisLine: { show: false },
    axisTick: { show: false },
    splitLine: { lineStyle: { color: COLORS.grid, type: [2, 3] } },
    splitNumber: 4,
    ...rest,
    axisLabel: { color: COLORS.muted2, fontSize: 9.5, ...(axisLabel || {}) },
  };
}

export function axisBytes() {
  return { axisLabel: { formatter: (value) => byteAxis(value) } };
}

export function axisRate() {
  return { axisLabel: { formatter: (value) => `${byteAxis(value)}/s` } };
}

export function axisPercent(max = 100) {
  return { min: 0, max, interval: max === 100 ? 25 : undefined, axisLabel: { formatter: "{value}%" } };
}

export function axisTemp() {
  return { axisLabel: { formatter: "{value}°" }, scale: true };
}

export function axisWatt() {
  return { min: 0, axisLabel: { formatter: "{value}W" } };
}

export function axisMB() {
  return { min: 0, axisLabel: { formatter: "{value} MB/s" } };
}

function byteAxis(value) {
  const units = ["B", "K", "M", "G", "T"];
  let number = Math.abs(value);
  let index = 0;
  while (number >= 1024 && index < units.length - 1) {
    number /= 1024;
    index += 1;
  }
  return `${Math.round(number * 10) / 10}${units[index]}`;
}

export const tooltipFormat = {
  bytes: (value) => (value == null ? "—" : `${byteAxis(value)}B`),
  rate: (value) => (value == null ? "—" : `${byteAxis(value)}B/s`),
  percent: (value) => (value == null ? "—" : `${Number(value).toFixed(1)}%`),
  temp: (value) => (value == null ? "—" : `${Number(value).toFixed(1)} °C`),
  watt: (value) => (value == null ? "—" : `${Number(value).toFixed(1)} W`),
  mbps: (value) => (value == null ? "—" : `${Number(value).toFixed(2)} MB/s`),
  number: (value) => (value == null ? "—" : Number(value).toFixed(2)),
};

export function sparkline(el, data, color, { area = true } = {}) {
  if (!el) return null;
  const chart = echarts.getInstanceByDom(el) || initChart(el);
  if (!chart) return null;
  chart.setOption({
    animation: false,
    grid: { left: 0, right: 0, top: 2, bottom: 2 },
    xAxis: { type: "time", show: false, boundaryGap: false },
    yAxis: { type: "value", show: false, scale: true },
    tooltip: { show: false },
    series: [{
      type: "line",
      data,
      showSymbol: false,
      connectNulls: false,
      lineStyle: { width: 1.4, color },
      itemStyle: { color },
      areaStyle: area ? { color, opacity: 0.1 } : undefined,
    }],
  }, { notMerge: true, lazyUpdate: true });
  return chart;
}

export function setChartOption(chart, option) {
  if (!chart) return;
  chart.setOption(option, { notMerge: true, lazyUpdate: true });
}

export function chartResize(chart) {
  if (chart) chart.resize();
}
