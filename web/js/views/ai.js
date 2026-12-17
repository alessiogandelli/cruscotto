/* AI & Workloads: oMLX runtime, installed models and RAM attribution. */

import {
  bytes, bytesParts, number, uptime, pct, duration, escapeHtml as esc,
} from "../format.js";
import { getJSON } from "../api.js";
import { icon, panelHead, stat, emptyState, errorState } from "../components.js";
import { initChart, setChartOption, COLORS } from "../charts.js";

const meta = {
  title: "AI & Workloads",
  subtitle: "Local inference servers and what occupies the machine",
};

const CATEGORY_LABELS = {
  model: "AI model",
  agents: "Coding agents",
  system: "System",
  apps: "Apps and others",
  other: "Other processes",
  kernel: "Kernel and cache",
};

const CATEGORY_COLORS = {
  model: COLORS.category.modello,
  agents: COLORS.category.agenti,
  system: COLORS.category.sistema,
  apps: COLORS.category.app,
  other: COLORS.category.other,
  kernel: COLORS.category.unattributed,
};

function mount(el, ctx) {
  el.innerHTML = `
    <div id="ai-warning"></div>
    <div class="stat-strip" id="ai-providers"></div>
    <div class="stat-strip" id="ai-stats"></div>
    <div class="grid-12">
      <section class="panel span-12" id="engines-panel" style="display:none">
        ${panelHead("Engines", "Prometheus /metrics from vLLM Metal: throughput, queue depth and latency")}
        <div id="engines-body"></div>
      </section>
      <section class="panel span-5" id="model-panel">
        ${panelHead("Loaded model", "What the inference server holds in memory")}
        <div id="model-body"></div>
      </section>
      <section class="panel span-7">
        ${panelHead("Inference server", "oMLX / Splash, read-only details")}
        <div id="server-body"></div>
      </section>
      <section class="panel span-7">
        ${panelHead("Models available", "oMLX registry and OpenAI-compatible /v1/models")}
        <div class="table-wrap" style="max-height:330px">
          <table class="data">
            <thead><tr><th>Model</th><th>Provider</th><th>Type</th><th class="num">Context</th><th class="num">Size on disk</th><th>State</th></tr></thead>
            <tbody id="models-body"><tr><td colspan="6" class="loading-row">Loading models…</td></tr></tbody>
          </table>
        </div>
      </section>
      <section class="panel span-5">
        ${panelHead("Memory map", "RAM grouped by what is using it")}
        <div class="treemap" id="ai-treemap"></div>
      </section>
      <section class="panel span-6">
        ${panelHead("Workload attribution", "Footprint where available, resident memory otherwise")}
        <div class="mini-list" id="attribution"></div>
      </section>
      <section class="panel span-6">
        ${panelHead("Usage today", "oMLX request and token counters for the current day")}
        <div id="usage-body"></div>
      </section>
    </div>`;

  const treemap = initChart(el.querySelector("#ai-treemap"));
  let models = null;
  let modelsError = null;
  let usage = null;
  let usageError = null;
  let disposed = false;

  async function loadModels() {
    try {
      const data = await getJSON("api/ai/models", { timeout: 12000 });
      if (disposed) return;
      models = data.models || [];
      modelsError = null;
    } catch (error) {
      if (disposed) return;
      modelsError = error.message;
    }
    renderModels(el, models, modelsError);
  }

  async function loadUsage() {
    try {
      const data = await getJSON("api/ai/usage?range=today", { timeout: 15000 });
      if (disposed) return;
      usage = data;
      usageError = data.available === false ? data.error || "Usage history is not available" : null;
    } catch (error) {
      if (disposed) return;
      usageError = error.message;
    }
    renderUsage(el, usage, usageError);
  }

  loadModels();
  loadUsage();
  const modelsTimer = setInterval(loadModels, 30000);
  const usageTimer = setInterval(loadUsage, 60000);

  return {
    update(state) {
      renderWarning(el, state);
      renderProviders(el, state.ai);
      renderStats(el, state.ai);
      renderEngines(el, state.ai);
      renderModel(el, state.ai);
      renderServer(el, state.ai);
      renderAttribution(el, state.now?.sample);
      drawTreemap(treemap, state.now?.sample);
    },
    destroy() {
      disposed = true;
      clearInterval(modelsTimer);
      clearInterval(usageTimer);
      treemap?.dispose();
    },
  };
}

function renderWarning(el, state) {
  const host = el.querySelector("#ai-warning");
  if (!host) return;
  if (state.aiError) {
    host.innerHTML = `<div class="banner" style="background:#2a2418;border-color:#66552f;color:#f0d9a8">
      ${icon("alert", 15)}<div><strong>oMLX is not reachable.</strong> ${esc(state.aiError)}.
      The Copilot needs the local inference server on port 8000. Everything else on this page is measured directly.</div></div>`;
  } else if (state.ai && state.ai.available === false) {
    const others = (state.ai.providers || []).filter((provider) => provider.id !== "omlx" && provider.available);
    const suffix = others.length
      ? ` ${others.map((provider) => provider.name).join(", ")} is still listed above.`
      : "";
    host.innerHTML = `<div class="banner" style="background:#2a2418;border-color:#66552f;color:#f0d9a8">
      ${icon("alert", 15)}<div><strong>oMLX reports a problem.</strong> ${esc(state.ai.error || "The inference server is not healthy.")}${esc(suffix)}</div></div>`;
  } else {
    host.innerHTML = "";
  }
}

function renderProviders(el, ai) {
  const host = el.querySelector("#ai-providers");
  if (!host) return;
  const providers = ai?.providers || [];
  if (!providers.length) {
    host.innerHTML = "";
    host.style.display = "none";
    return;
  }
  host.style.display = "";
  host.innerHTML = providers.map((provider) => {
    const available = provider.available === true;
    const model = provider.active_model
      ? String(provider.active_model).split("/").pop()
      : "No model loaded";
    const uptimeS = provider.uptime_s ?? provider.process?.uptime_s;
    const memory = provider.process?.rss_bytes ?? provider.memory?.used_bytes;
    const cpu = provider.process?.cpu_pct;
    const extra = provider.kind === "omlx"
      ? `${provider.totals?.requests ?? "—"} requests`
      : `${(provider.models || []).length} models`;
    const engine = provider.engine || null;
    const speed = engine?.available && engine.generation_tps != null
      ? `${number(engine.generation_tps, 0)} tok/s` : null;
    const batch = engine?.available
      ? `${engine.running ?? 0} running${engine.waiting ? ` · ${engine.waiting} waiting` : ""}`
      : null;
    const sub = [
      provider.base_url ? esc(provider.base_url) : null,
      uptimeS != null ? uptime(uptimeS) : null,
      memory != null ? bytes(memory) : null,
      cpu != null ? `${number(cpu, 1)}% CPU` : null,
      speed,
      batch,
      extra,
    ].filter(Boolean).join(" · ");
    return `<div class="stat">
      <div class="stat-label"><span class="dot ${available ? "ok" : "crit"}"></span> ${esc(provider.name)} <span class="muted-2">${esc(provider.kind || "")}</span></div>
      <div class="stat-value" title="${esc(provider.active_model || "")}">${esc(model)}</div>
      <div class="stat-sub">${sub}</div>
    </div>`;
  }).join("");
}

function statValue(value, sub = "", label = "") {
  return stat(label, value, sub);
}

function renderStats(el, ai) {
  const host = el.querySelector("#ai-stats");
  if (!host) return;
  const model = ai?.active_model;
  const memory = ai?.memory || {};
  const totals = ai?.totals || {};
  const memoryText = memory.used_bytes != null
    ? `${bytesParts(memory.used_bytes).value} ${bytesParts(memory.used_bytes).unit}`
    : "—";
  host.innerHTML = [
    statValue(model ? `<span class="mono">${esc(model)}</span>` : "None loaded",
      !ai?.available ? "server unavailable" : model ? "resident in oMLX" : "loads on the next request", "Active model"),
    statValue(memoryText, memory.max_bytes ? `of ${bytes(memory.max_bytes)} ceiling` : "memory ceiling unknown", "Model memory"),
    statValue(totals.avg_generation_tps != null ? `${number(totals.avg_generation_tps, 1)} tok/s` : "—",
      totals.avg_prefill_tps != null ? `${number(totals.avg_prefill_tps, 0)} tok/s prefill` : "", "Generation speed"),
    statValue(totals.cache_efficiency != null ? pct(totals.cache_efficiency) : "—",
      totals.cached_tokens ? `${number(totals.cached_tokens / 1e6, 1)}M cached tokens` : "", "Prompt cache"),
    statValue(totals.requests != null ? String(totals.requests) : "—",
      `${totals.active_requests || 0} active · ${totals.waiting_requests || 0} waiting`, "Requests served"),
  ].join("");
}

function ms(value) {
  return value == null ? "—" : `${number(value, value < 10 ? 1 : 0)} ms`;
}

function tps(value) {
  return value == null ? "—" : `${number(value, value < 10 ? 1 : 0)} tok/s`;
}

function renderEngines(el, ai) {
  const panel = el.querySelector("#engines-panel");
  const host = el.querySelector("#engines-body");
  if (!panel || !host) return;
  const providers = (ai?.providers || []).filter((provider) => provider.kind === "vllm");
  if (!providers.length) {
    panel.style.display = "none";
    host.innerHTML = "";
    return;
  }
  panel.style.display = "";
  host.innerHTML = providers.map(renderEngine).join("");
}

function renderEngine(provider) {
  const engine = provider.engine || {};
  const head = `<div class="mini-row">
    <span class="dot ${provider.available ? "ok" : "crit"}"></span>
    <span class="name"><strong>${esc(provider.name)}</strong>
      <span class="muted-2 mono" style="margin-left:6px">${esc(provider.base_url || "")}</span></span>
    <span class="val">${engine.error ? '<span class="chip warn">last scrape failed</span> ' : ""}${esc(provider.active_model || "no model")}</span>
  </div>`;

  if (!engine.available) {
    return `<div style="padding-bottom:10px">${head}
      ${errorState("No engine counters", engine.error || provider.error || "The first /metrics scrape has not run yet.")}
      <div class="panel-foot">Throughput and queue depth come from the Prometheus endpoint; a server without /metrics only reports its process footprint.</div>
    </div>`;
  }

  const stale = engine.age_s != null && engine.age_s > 15;
  const clients = provider.clients || [];
  const cards = [
    stat("Generation", tps(engine.generation_tps),
      engine.generation_tps_avg != null ? `${tps(engine.generation_tps_avg)} avg ${duration(engine.window_s || 300)}` : "waiting for a second scrape"),
    stat("Prefill", tps(engine.prompt_tps),
      engine.prompt_tps_avg != null ? `${tps(engine.prompt_tps_avg)} avg` : "prompt tokens per second"),
    stat("Completed", engine.requests_per_s != null ? `${number(engine.requests_per_s, 2)} req/s` : "—",
      engine.requests_total != null ? `${number(engine.requests_total, 0)} since start` : ""),
    stat("KV cache", engine.kv_cache_perc != null ? pct(engine.kv_cache_perc) : "—",
      "of the serving budget"),
  ].join("");

  const batch = engine.running == null && engine.waiting == null
    ? "—"
    : `${engine.running ?? 0} running · ${engine.waiting ?? 0} waiting`;
  const ttft = engine.ttft_ms_p50 == null && engine.ttft_ms_p95 == null
    ? "—" : `p50 ${ms(engine.ttft_ms_p50)} · p95 ${ms(engine.ttft_ms_p95)}`;
  const itl = engine.itl_ms_p50 == null && engine.itl_ms_p95 == null
    ? "—" : `p50 ${ms(engine.itl_ms_p50)} · p95 ${ms(engine.itl_ms_p95)}`;
  const tpot = engine.tpot_ms_p50 == null && engine.tpot_ms_p95 == null
    ? "—" : `p50 ${ms(engine.tpot_ms_p50)} · p95 ${ms(engine.tpot_ms_p95)}`;
  const e2e = engine.e2e_s_p50 == null && engine.e2e_s_p95 == null
    ? "—" : `p50 ${number(engine.e2e_s_p50, 1)} s · p95 ${number(engine.e2e_s_p95, 1)} s`;
  const tokens = engine.prompt_tokens == null && engine.generation_tokens == null
    ? "—"
    : `${number(engine.prompt_tokens || 0, 0)} in · ${number(engine.generation_tokens || 0, 0)} out`;
  const connections = clients.length
    ? clients.map((client) => `<span class="chip mono" title="${esc(client.user)} · pid ${client.pid}">${esc(client.command)}${client.connections > 1 ? ` ×${client.connections}` : ""}</span>`).join(" ")
    : '<span class="muted">no local process connected</span>';

  return `<div style="padding-bottom:12px">
    ${head}
    <div class="stat-strip" style="margin:10px 0">${cards}</div>
    <dl class="kv">
      <dt>Batch</dt><dd>${batch}</dd>
      <dt>TTFT</dt><dd>${ttft}</dd>
      <dt>Inter-token</dt><dd>${itl}</dd>
      <dt>Per output token</dt><dd>${tpot}</dd>
      <dt>End to end</dt><dd>${e2e}</dd>
      <dt>Queue p95</dt><dd>${engine.queue_s_p95 != null ? `${number(engine.queue_s_p95, 2)} s` : "—"}</dd>
      <dt>Prefix cache</dt><dd>${engine.prefix_cache_hit_perc != null ? pct(engine.prefix_cache_hit_perc) : "—"}</dd>
      <dt>Preemptions</dt><dd>${engine.preemptions != null ? number(engine.preemptions, 0) : "—"}</dd>
      <dt>Tokens</dt><dd>${tokens}</dd>
      <dt>Connected</dt><dd>${connections}</dd>
    </dl>
    <div class="panel-foot">
      Sampled ${engine.age_s != null ? `${number(engine.age_s, 0)} s ago` : "—"} from <span class="mono">/metrics</span>${stale ? " · stale, the last scrape failed" : ""}.
      These are aggregate engine counters: vLLM labels them by model only, so the dashboard cannot attribute a token to a client. "Connected" comes from lsof and says who holds a socket, not who generated what.
    </div>
    ${engine.error ? `<div class="panel-foot" style="color:var(--warning)">${esc(engine.error)}</div>` : ""}
  </div>`;
}

function renderModel(el, ai) {
  const host = el.querySelector("#model-body");
  if (!host) return;
  if (!ai?.available) {
    host.innerHTML = emptyState("oMLX is not running, so no model is loaded", "ai");
    return;
  }
  const activity = (ai.model_activity || []).find((model) => model.id === ai.active_model) || (ai.model_activity || [])[0];
  if (!activity) {
    host.innerHTML = `${emptyState("No model is resident right now. oMLX loads one on the next request.")}
      <dl class="kv" style="margin-top:8px">
        <dt>Default model</dt><dd>${esc(ai.default_model || "—")}</dd>
        <dt>Memory ceiling</dt><dd>${bytes(ai.memory?.max_bytes)}</dd>
      </dl>`;
    return;
  }
  const memory = ai.memory || {};
  const used = memory.used_bytes ?? activity.actual_size;
  const max = memory.max_bytes;
  const width = used && max ? Math.min(100, (used / max) * 100) : null;
  const pressure = memory.pressure_level;
  const pressureTone = pressure === "critical" || pressure === "hard" ? "crit" : pressure === "warning" || pressure === "soft" ? "warn" : pressure === "ok" ? "ok" : "";
  host.innerHTML = `
    <div class="model-card">
      <div class="model-name" title="${esc(activity.id)}">${esc(activity.id || "—")}</div>
      <div class="model-meta">
        ${esc(ai.default_model && ai.default_model === activity.id ? "Default model" : "Loaded on demand")}
        · idle ${activity.idle_seconds != null ? duration(activity.idle_seconds) : "—"}
      </div>
      <div style="display:flex;gap:5px;flex-wrap:wrap;margin:6px 0 2px">
        <span class="chip ok">${activity.is_loading ? "loading" : "resident"}</span>
        ${activity.pinned ? '<span class="chip primary">pinned</span>' : ""}
        ${pressureTone ? `<span class="chip ${pressureTone}">pressure ${esc(pressure)}</span>` : ""}
      </div>
      ${width != null ? `<div class="meter-row"><span>RAM</span><span class="meter"><span class="fill ${width > 90 ? "crit" : width > 75 ? "warn" : ""}" style="width:${width.toFixed(1)}%"></span></span><span>${bytes(used)} / ${bytes(max)}</span></div>` : ""}
      <dl class="kv" style="margin-top:8px">
        <dt>Actual size</dt><dd>${bytes(activity.actual_size)}</dd>
        <dt>Estimated size</dt><dd>${activity.estimated_size ? bytes(activity.estimated_size) : "—"}</dd>
        <dt>Requests</dt><dd>${activity.active_requests || 0} active · ${activity.waiting_requests || 0} waiting</dd>
        <dt>Load state</dt><dd>${activity.is_loading ? `loading for ${Math.round(activity.loading_elapsed_seconds || 0)} s` : "ready"}</dd>
      </dl>
    </div>`;
}

function renderServer(el, ai) {
  const host = el.querySelector("#server-body");
  if (!host) return;
  if (!ai?.available) {
    host.innerHTML = errorState("No inference server", ai?.error || "oMLX is not answering on 127.0.0.1:8000.");
    return;
  }
  const server = ai.server || {};
  const totals = ai.totals || {};
  const kernels = server.custom_kernels || {};
  const kernelChips = Object.entries(kernels)
    .map(([name, state]) => `<span class="chip ${state?.available ? "ok" : "crit"}">${esc(name)}</span>`)
    .join("");
  host.innerHTML = `
    <dl class="kv">
      <dt>Endpoint</dt><dd>${esc(ai.base_url || "—")}</dd>
      <dt>Version</dt><dd>${esc(ai.version || "—")}</dd>
      <dt>Uptime</dt><dd>${ai.uptime_s != null ? uptime(ai.uptime_s) : "—"}</dd>
      <dt>Default model</dt><dd>${esc(ai.default_model || "—")}</dd>
      <dt>Models discovered</dt><dd>${server.models_discovered ?? "—"}</dd>
      <dt>Requests</dt><dd>${totals.requests ?? "—"} served · ${totals.active_requests ?? 0} active</dd>
      <dt>Prompt tokens</dt><dd>${totals.prompt_tokens != null ? totals.prompt_tokens.toLocaleString("en-GB") : "—"}</dd>
      <dt>Completion tokens</dt><dd>${totals.completion_tokens != null ? totals.completion_tokens.toLocaleString("en-GB") : "—"}</dd>
      <dt>Cache efficiency</dt><dd>${totals.cache_efficiency != null ? pct(totals.cache_efficiency) : "—"}</dd>
      <dt>Prefill</dt><dd>${totals.avg_prefill_tps != null ? `${number(totals.avg_prefill_tps, 0)} tok/s` : "—"}</dd>
      <dt>Generation</dt><dd>${totals.avg_generation_tps != null ? `${number(totals.avg_generation_tps, 1)} tok/s` : "—"}</dd>
    </dl>
    <div class="drawer-section" style="margin:10px 0 2px">
      <h4>Custom kernels</h4>
      <div class="ports">${kernelChips || '<span class="muted">Not reported</span>'}</div>
    </div>`;
}

function renderModels(el, models, error) {
  const body = el.querySelector("#models-body");
  if (!body) return;
  if (error) {
    body.innerHTML = `<tr><td colspan="6">${errorState("Cannot list models", error)}</td></tr>`;
    return;
  }
  if (!models) return;
  if (!models.length) {
    body.innerHTML = `<tr><td colspan="6" class="empty">No models reported by any provider.</td></tr>`;
    return;
  }
  const sorted = [...models].sort((a, b) => {
    if (a.loaded !== b.loaded) return a.loaded ? -1 : 1;
    if (a.is_default !== b.is_default) return a.is_default ? -1 : 1;
    return (a.id || "").localeCompare(b.id || "");
  });
  body.innerHTML = sorted.map((model) => {
    const stateChip = model.loaded
      ? '<span class="chip ok">loaded</span>'
      : model.is_loading
        ? '<span class="chip warn">loading</span>'
        : model.is_helper
          ? '<span class="chip">helper</span>'
          : model.is_default
            ? '<span class="chip primary">default</span>'
            : '<span class="chip">idle</span>';
    return `<tr title="${esc(model.display_name || model.id)}">
      <td class="name"><span class="mono">${esc(model.id)}</span></td>
      <td><span class="chip">${esc(model.provider || "oMLX")}</span></td>
      <td><span class="chip">${esc(model.model_type || model.engine_type || "—")}</span></td>
      <td class="num">${model.context_length ? `${Math.round(model.context_length / 1024)}K` : "—"}</td>
      <td class="num">${model.actual_size ? bytes(model.actual_size) : model.estimated_size ? bytes(model.estimated_size) : "—"}</td>
      <td>${stateChip}</td>
    </tr>`;
  }).join("");
}

function renderAttribution(el, sample) {
  const host = el.querySelector("#attribution");
  if (!host) return;
  if (!sample) {
    host.innerHTML = emptyState("Waiting for the first sample");
    return;
  }
  const items = [
    { key: "model", value: sample.mem_model },
    { key: "agents", value: sample.mem_agents },
    { key: "system", value: sample.mem_system },
    { key: "apps", value: sample.mem_app },
    { key: "other", value: sample.mem_other },
    { key: "kernel", value: sample.mem_unattributed },
  ].filter((item) => item.value != null);
  const total = items.reduce((sum, item) => sum + item.value, 0) || 1;
  host.innerHTML = items.map((item) => {
    const share = (item.value / total) * 100;
    return `<div class="mini-row" title="${esc(CATEGORY_LABELS[item.key])}">
      <span class="dot" style="background:${CATEGORY_COLORS[item.key]}"></span>
      <span class="name">${esc(CATEGORY_LABELS[item.key])}</span>
      <span class="bar"><span class="fill" style="width:${Math.max(1, share).toFixed(1)}%;background:${CATEGORY_COLORS[item.key]}"></span></span>
      <span class="val">${bytes(item.value)} · ${share.toFixed(0)}%</span>
    </div>`;
  }).join("") + `<div class="panel-foot" style="margin-top:6px">Sum ${bytes(total)} of ${bytes(sample.mem_total)} measured by macOS.</div>`;
}

function drawTreemap(chart, sample) {
  if (!chart) return;
  if (!sample) return;
  const items = [
    { name: "AI model", value: sample.mem_model, key: "model" },
    { name: "Agents", value: sample.mem_agents, key: "agents" },
    { name: "System", value: sample.mem_system, key: "system" },
    { name: "Apps", value: sample.mem_app, key: "apps" },
    { name: "Other", value: sample.mem_other, key: "other" },
    { name: "Kernel / cache", value: sample.mem_unattributed, key: "kernel" },
  ].filter((item) => item.value > 0).map((item) => ({
    name: item.name,
    value: item.value,
    itemStyle: { color: CATEGORY_COLORS[item.key], borderColor: "#151922", borderWidth: 2, gapWidth: 2 },
  }));
  if (!items.length) {
    chart.clear();
    return;
  }
  setChartOption(chart, {
    animation: false,
    tooltip: {
      backgroundColor: "#151922",
      borderColor: COLORS.border,
      textStyle: { color: COLORS.text, fontSize: 11 },
      formatter: (info) => `${esc(info.name)}<br><strong>${bytes(info.value)}</strong>`,
    },
    series: [{
      type: "treemap",
      roam: false,
      nodeClick: false,
      breadcrumb: { show: false },
      label: {
        show: true,
        color: "#0d1015",
        fontSize: 10,
        fontWeight: 600,
        formatter: (info) => `${info.name}\n${bytes(info.value)}`,
      },
      upperLabel: { show: false },
      itemStyle: { borderRadius: 3 },
      data: items,
    }],
  });
}

function renderUsage(el, data, error) {
  const host = el.querySelector("#usage-body");
  if (!host) return;
  if (error) {
    host.innerHTML = errorState("Usage history unavailable", error);
    return;
  }
  if (!data) {
    host.innerHTML = `<div class="loading-row">Loading usage…</div>`;
    return;
  }
  const totals = data.totals || {};
  const models = data.models || [];
  host.innerHTML = `
    <div class="stat-strip" style="margin-bottom:10px">
      ${stat("Requests", totals.requests != null ? String(totals.requests) : "—", `${totals.timed_requests || 0} timed`)}
      ${stat("Tokens", totals.total_tokens != null ? `${number(totals.total_tokens / 1e6, 1)}M` : "—",
        `${number((totals.prompt_tokens || 0) / 1e6, 1)}M in · ${number((totals.completion_tokens || 0) / 1e3, 0)}K out`)}
      ${stat("Avg request", totals.average_request_seconds != null ? `${number(totals.average_request_seconds, 1)} s` : "—",
        `${number(totals.generation_tps, 1)} tok/s generation`)}
    </div>
    ${models.length ? `<div class="table-wrap" style="max-height:170px;margin-top:0">
      <table class="data">
        <thead><tr><th>Model</th><th class="num">Requests</th><th class="num">Total tokens</th><th class="num">Cache</th></tr></thead>
        <tbody>${models.map((model) => `<tr>
          <td class="name mono">${esc(model.model_id)}</td>
          <td class="num">${model.requests ?? "—"}</td>
          <td class="num">${model.total_tokens != null ? model.total_tokens.toLocaleString("en-GB") : "—"}</td>
          <td class="num">${model.cache_efficiency != null ? pct(model.cache_efficiency * 100) : "—"}</td>
        </tr>`).join("")}</tbody>
      </table>
    </div>` : ""}
    <div class="panel-foot">Range: ${esc(data.start || "—")} → ${esc(data.end || "—")} (${esc(data.timezone || "server time")})</div>`;
}

export default { meta, mount };
