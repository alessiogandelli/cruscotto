/* Shared application state and polling loops. */

import { getJSON } from "./api.js";
import { computeHealth } from "./health.js";

const LISTENERS = new Set();
export const RANGES = [
  { seconds: 300, label: "5m" },
  { seconds: 1800, label: "30m" },
  { seconds: 3600, label: "1h" },
  { seconds: 21600, label: "6h" },
  { seconds: 86400, label: "24h" },
];

export const state = {
  info: null,
  now: null,
  history: null,
  historyFor: 0,
  historySeconds: 0,
  ai: null,
  services: null,
  network: null,
  traffic: null,
  range: 1800,
  interval: 5,
  failures: 0,
  connected: false,
  lastUpdate: null,
  loading: true,
  fatalError: null,
  fetchError: null,
  historyError: null,
  aiError: null,
  servicesError: null,
  networkError: null,
  trafficError: null,
  errors: {},
  health: computeHealth(null, null),
  view: "overview",
};

let started = false;
let historyTimer = null;
let slowTimer = null;
let nowTimer = null;
let historyRequest = 0;

export function subscribe(listener) {
  LISTENERS.add(listener);
  return () => LISTENERS.delete(listener);
}

export function emit() {
  for (const listener of LISTENERS) {
    try {
      listener(state);
    } catch (error) {
      console.error(error);
    }
  }
}

export function historySecondsFor(seconds) {
  if (seconds >= 86400) return 86400;
  return Math.min(86400, seconds * 2);
}

export async function initStore() {
  if (started) return;
  started = true;
  try {
    state.info = await getJSON("api/info");
  } catch (error) {
    state.fatalError = `Cannot load machine information: ${error.message}`;
    state.loading = false;
    emit();
    return;
  }
  await Promise.allSettled([pollNow(), pollHistory(), pollSlow()]);
  state.loading = false;
  emit();
  scheduleNow();
  scheduleHistory();
  scheduleSlow();
  document.addEventListener("visibilitychange", onVisibility);
  window.addEventListener("online", refreshAll);
  window.addEventListener("offline", () => {
    state.connected = false;
    state.fetchError = "The browser is offline.";
    emit();
  });
}

export async function retryInit() {
  started = false;
  state.fatalError = null;
  state.loading = true;
  emit();
  await initStore();
}

function scheduleNow() {
  clearTimeout(nowTimer);
  nowTimer = setTimeout(async () => {
    await pollNow();
    scheduleNow();
  }, 5000);
}

function scheduleHistory() {
  clearTimeout(historyTimer);
  historyTimer = setTimeout(async () => {
    await pollHistory();
    scheduleHistory();
  }, 10000);
}

function scheduleSlow() {
  clearTimeout(slowTimer);
  slowTimer = setTimeout(async () => {
    await pollSlow();
    scheduleSlow();
  }, 8000);
}

function onVisibility() {
  if (document.hidden) return;
  pollNow();
  pollHistory();
  pollSlow();
}

export async function pollNow() {
  if (document.hidden) return;
  try {
    const now = await getJSON("api/now", { timeout: 15000 });
    if (!now.sample) return;
    state.now = now;
    state.errors = now.errors || {};
    state.interval = now.interval || 5;
    state.lastUpdate = now.sample.ts;
    state.failures = 0;
    state.connected = true;
    state.fetchError = null;
    state.health = computeHealth(now.sample, state.info, state.errors);
  } catch (error) {
    state.failures += 1;
    if (state.failures >= 2) {
      state.connected = false;
      state.fetchError = `The server is not responding (${error.message}). Retrying every 5 seconds…`;
    }
  }
  emit();
}

export async function pollHistory() {
  if (document.hidden) return;
  const request = ++historyRequest;
  const seconds = historySecondsFor(state.range);
  try {
    const history = await getJSON(`api/history?seconds=${seconds}`, { timeout: 20000 });
    if (request !== historyRequest) return; // a newer range was requested
    state.history = history.series;
    state.historyFor = seconds;
    state.historySeconds = seconds;
    state.historyError = null;
  } catch (error) {
    state.historyError = error.message;
  }
  emit();
}

export async function pollSlow() {
  if (document.hidden) return;
  const [aiResult, servicesResult, networkResult, trafficResult] = await Promise.allSettled([
    getJSON("api/ai/status", { timeout: 12000 }),
    getJSON("api/services", { timeout: 15000 }),
    getJSON("api/network", { timeout: 15000 }),
    getJSON("api/traffic?seconds=3600", { timeout: 15000 }),
  ]);
  if (aiResult.status === "fulfilled") {
    state.ai = aiResult.value;
    state.aiError = null;
  } else {
    state.aiError = aiResult.reason?.message || "oMLX unavailable";
  }
  if (servicesResult.status === "fulfilled") {
    state.services = servicesResult.value;
    state.servicesError = null;
  } else {
    state.servicesError = servicesResult.reason?.message || "Service discovery unavailable";
  }
  if (networkResult.status === "fulfilled") {
    state.network = networkResult.value;
    state.networkError = null;
  } else {
    state.networkError = networkResult.reason?.message || "Network detail unavailable";
  }
  if (trafficResult.status === "fulfilled") {
    state.traffic = trafficResult.value;
    state.trafficError = trafficResult.value?.available === false
      ? trafficResult.value.error || "Traffic monitor unavailable"
      : null;
  } else {
    state.trafficError = trafficResult.reason?.message || "Traffic monitor unavailable";
  }
  emit();
}

export function setRange(seconds) {
  if (state.range === seconds) return;
  state.range = seconds;
  emit();
  pollHistory();
}

export async function refreshAll() {
  await Promise.allSettled([pollNow(), pollHistory(), pollSlow()]);
}

export function stopPolling() {
  clearTimeout(nowTimer);
  clearTimeout(historyTimer);
  clearTimeout(slowTimer);
  document.removeEventListener("visibilitychange", onVisibility);
}
