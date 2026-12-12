/* Integrated AI Copilot: streaming chat against the local oMLX model.

   The conversation lives in memory only. Every request carries the mode, the
   selected focus and the time range; the server rebuilds the context from live
   metrics, so the browser never handles the API key. */

import { postSSE, ApiError } from "./api.js";
import { state, subscribe } from "./store.js";
import { icon, esc } from "./components.js";
import { renderMarkdown } from "./markdown.js";
import { rangeLabel, number } from "./format.js";

const MODES = [
  { id: "chat", label: "Chat" },
  { id: "diagnose", label: "Diagnose" },
  { id: "explain", label: "Explain" },
];

const SUGGESTIONS = {
  chat: [
    "What is using the most memory right now?",
    "Is the current CPU load normal for this machine?",
    "Which services are running, and which are stopped?",
    "How fast is the local model generating tokens?",
  ],
  diagnose: [
    "Diagnose the current state of the machine.",
    "Is there a memory pressure problem right now?",
    "Check disk, swap and thermal headroom.",
  ],
  explain: [],
};

const conversations = [];
let mode = "chat";
let focus = null;
let focusLabel = "";
let streaming = false;
let controller = null;
let modelName = null;
let thinking = false;

let appEl = null;
let panelEl = null;
let els = {};
let frame = 0;

export function initCopilot(app) {
  appEl = app.appEl;
  panelEl = app.panelEl;
  build();
  let lastAi = undefined;
  let lastRange = null;
  subscribe(() => {
    if (!panelEl) return;
    if (state.ai !== lastAi) {
      lastAi = state.ai;
      updateAvailability();
    }
    if (state.range !== lastRange) {
      lastRange = state.range;
      els.range.textContent = `${rangeLabel(state.range)} history`;
    }
  });
}

function build() {
  panelEl.innerHTML = `
    <div class="copilot-head">
      <span class="brand-mark">${icon("copilot", 15)}</span>
      <div>
        <div class="title">Copilot</div>
        <div class="sub" id="copilot-model">local oMLX</div>
      </div>
      <div class="spacer"></div>
      <button class="icon-btn" id="copilot-new" title="New conversation" aria-label="New conversation">${icon("refresh", 14)}</button>
      <button class="icon-btn" id="copilot-close" title="Close" aria-label="Close Copilot">${icon("close", 14)}</button>
    </div>
    <div class="copilot-modes" role="tablist" aria-label="Copilot mode"></div>
    <div class="copilot-ai-state">
      <span class="dot" id="copilot-dot"></span>
      <span id="copilot-state">Checking oMLX…</span>
      <span class="spacer"></span>
      <span id="copilot-range"></span>
    </div>
    <div class="messages" id="copilot-messages" aria-live="polite"></div>
    <div class="suggestions" id="copilot-suggestions"></div>
    <div class="composer">
      <div class="composer-focus hidden" id="copilot-focus-row">
        <span class="chip primary" id="copilot-focus-chip"></span>
        <button class="icon-btn" id="copilot-focus-clear" title="Remove focus" aria-label="Remove focus">${icon("close", 12)}</button>
      </div>
      <div class="composer-box">
        <textarea id="copilot-input" rows="1" placeholder="Ask about this machine…" aria-label="Message"></textarea>
        <div class="composer-actions">
          <button class="btn primary btn-icon" id="copilot-send" title="Send" aria-label="Send">${icon("send", 15)}</button>
        </div>
      </div>
      <div class="composer-hint">
        <button class="think-toggle" id="copilot-think" type="button" aria-pressed="false"
          title="Let the model reason before answering. Slower on this machine (about 7 tokens/s).">Think</button>
        <span>Context built server-side · read-only</span>
        <span class="spacer"></span>
        <span id="copilot-hint">Enter to send</span>
      </div>
    </div>`;

  els = {
    model: panelEl.querySelector("#copilot-model"),
    modes: panelEl.querySelector(".copilot-modes"),
    dot: panelEl.querySelector("#copilot-dot"),
    state: panelEl.querySelector("#copilot-state"),
    range: panelEl.querySelector("#copilot-range"),
    messages: panelEl.querySelector("#copilot-messages"),
    suggestions: panelEl.querySelector("#copilot-suggestions"),
    focusRow: panelEl.querySelector("#copilot-focus-row"),
    focusChip: panelEl.querySelector("#copilot-focus-chip"),
    focusClear: panelEl.querySelector("#copilot-focus-clear"),
    input: panelEl.querySelector("#copilot-input"),
    send: panelEl.querySelector("#copilot-send"),
    hint: panelEl.querySelector("#copilot-hint"),
    think: panelEl.querySelector("#copilot-think"),
  };

  for (const item of MODES) {
    const button = document.createElement("button");
    button.type = "button";
    button.dataset.mode = item.id;
    button.setAttribute("role", "tab");
    button.textContent = item.label;
    button.addEventListener("click", () => setMode(item.id));
    els.modes.appendChild(button);
  }

  panelEl.querySelector("#copilot-close").addEventListener("click", () => api.close());
  panelEl.querySelector("#copilot-new").addEventListener("click", reset);
  els.focusClear.addEventListener("click", () => setFocus(null));
  els.send.addEventListener("click", () => send());
  els.think.addEventListener("click", () => {
    thinking = !thinking;
    els.think.classList.toggle("active", thinking);
    els.think.setAttribute("aria-pressed", thinking ? "true" : "false");
    els.think.title = thinking
      ? "Reasoning is on: answers take longer. Click to answer directly."
      : "Let the model reason before answering. Slower on this machine (about 7 tokens/s).";
  });
  els.input.addEventListener("keydown", (event) => {
    if (event.key === "Enter" && !event.shiftKey) {
      event.preventDefault();
      send();
    }
  });
  els.input.addEventListener("input", autosize);
  els.messages.addEventListener("click", (event) => {
    const toggle = event.target.closest("details.reasoning > summary");
    if (toggle) event.preventDefault();
  });

  setMode("chat");
  updateAvailability();
  renderEmpty();
  panelEl.inert = true;
}

function autosize() {
  els.input.style.height = "auto";
  els.input.style.height = `${Math.min(120, els.input.scrollHeight)}px`;
}

function setMode(next) {
  if (streaming) return;
  mode = next;
  for (const button of els.modes.querySelectorAll("button")) {
    const active = button.dataset.mode === mode;
    button.classList.toggle("active", active);
    button.setAttribute("aria-selected", active ? "true" : "false");
  }
  els.input.placeholder = mode === "explain"
    ? "Ask for an explanation of the selected item…"
    : mode === "diagnose"
      ? "Describe what to diagnose, or leave it empty…"
      : "Ask about this machine…";
  renderSuggestions();
}

function setFocus(next) {
  focus = next || null;
  focusLabel = next?.label || "";
  els.focusRow.classList.toggle("hidden", !focus);
  els.focusChip.textContent = focusLabel;
  els.focusChip.title = focusLabel;
}

function updateAvailability() {
  const ai = state.ai;
  if (state.aiError && !ai) {
    setDot("crit");
    els.state.textContent = "oMLX unreachable";
    els.model.textContent = "server-side key";
    setEnabled(false);
    return;
  }
  if (!ai) {
    setDot("");
    els.state.textContent = "Checking oMLX…";
    setEnabled(false);
    return;
  }
  if (!ai.available) {
    setDot("crit");
    els.state.textContent = ai.error || "oMLX unavailable";
    setEnabled(false);
    return;
  }
  const model = ai.active_model;
  if (ai.active_model) modelName = model;
  setDot("ok");
  els.model.textContent = `oMLX ${ai.version || ""}`.trim();
  const tps = ai.totals?.avg_generation_tps;
  if (model) {
    els.state.textContent = `${model}${tps ? ` · ${number(tps, 1)} tok/s` : ""}`;
    els.state.title = model;
  } else {
    els.state.textContent = "No model resident · loads on demand";
    els.state.title = ai.default_model ? `Default in oMLX: ${ai.default_model}` : "";
  }
  setEnabled(true);
}

function setDot(tone) {
  els.dot.className = `dot ${tone}`.trim();
}

function setEnabled(enabled) {
  const ai = state.ai;
  const modelReady = enabled && ai?.available;
  els.send.disabled = streaming || !modelReady;
  els.input.disabled = !modelReady;
  if (!modelReady && !streaming) {
    els.hint.textContent = ai?.available === false ? "Model unavailable" : "Waiting for oMLX";
  } else if (!streaming) {
    els.hint.textContent = "Enter to send · Shift+Enter newline";
  }
}

function renderEmpty() {
  els.messages.innerHTML = `<div class="copilot-empty">
    <strong>Ask the machine.</strong>
    Every answer is generated locally by oMLX from a read-only snapshot of CPU, memory,
    storage, network, services and the AI runtime. Nothing leaves this Mac.
  </div>`;
}

function renderSuggestions() {
  const list = SUGGESTIONS[mode] || [];
  if (conversations.length || streaming) {
    els.suggestions.innerHTML = "";
    return;
  }
  if (mode === "explain" && !focus) {
    els.suggestions.innerHTML = `<div class="copilot-empty" style="padding:2px 7px 8px">
      Select a metric, process or service and press the Copilot button, or ask below.
    </div>`;
    return;
  }
  els.suggestions.innerHTML = list
    .map((text) => `<button class="suggestion" type="button" data-suggestion="${esc(text)}">${esc(text)}</button>`)
    .join("");
  for (const button of els.suggestions.querySelectorAll("[data-suggestion]")) {
    button.addEventListener("click", () => {
      els.input.value = button.dataset.suggestion;
      autosize();
      send();
    });
  }
}

/* ------------------------------------------------------------- rendering */

function scrollIfPinned() {
  const el = els.messages;
  return el.scrollHeight - el.scrollTop - el.clientHeight < 120;
}

function messageShell(role) {
  const wrap = document.createElement("div");
  wrap.className = `msg ${role}`;
  const label = document.createElement("div");
  label.className = "msg-role";
  label.textContent = role === "user" ? "You" : "Copilot";
  const body = document.createElement("div");
  body.className = "msg-body";
  wrap.append(label, body);
  els.messages.appendChild(wrap);
  return { wrap, body };
}

function addUser(text) {
  const { body } = messageShell("user");
  body.textContent = text;
  els.messages.scrollTop = els.messages.scrollHeight;
}

function addAssistant() {
  const { wrap, body } = messageShell("assistant");
  body.innerHTML = `<span class="cursor"></span>`;
  els.messages.scrollTop = els.messages.scrollHeight;
  return { wrap, body, reasoning: "", content: "", usage: null, error: null };
}

function paintAssistant(target, { streaming: live = true } = {}) {
  const parts = [];
  if (target.reasoning && !target.content) {
    parts.push(`<details class="reasoning"${live ? " open" : ""}><summary>${live ? "Reasoning…" : "Reasoning"}</summary><div>${esc(target.reasoning)}</div></details>`);
  } else if (target.reasoning) {
    parts.push(`<details class="reasoning"><summary>Reasoning</summary><div>${esc(target.reasoning)}</div></details>`);
  }
  if (target.content) {
    parts.push(`<div class="md">${renderMarkdown(target.content)}</div>`);
  } else if (live && !target.reasoning) {
    parts.push(`<span class="muted">Thinking…</span> <span class="cursor"></span>`);
  } else if (live) {
    parts.push(`<span class="cursor"></span>`);
  }
  if (target.error) {
    parts.push(`<div class="msg-error">${esc(target.error)}</div>`);
  }
  if (target.usage) {
    parts.push(`<div class="msg-usage">${usageText(target.usage)}</div>`);
  }
  target.body.innerHTML = parts.join("");
}

function usageText(usage) {
  const chunks = [];
  const completion = usage.completion_tokens ?? usage.output_tokens;
  const prompt = usage.prompt_tokens ?? usage.input_tokens;
  const thought = usage.completion_tokens_details?.reasoning_tokens;
  if (completion) chunks.push(`${completion} tokens out${thought ? ` (${thought} reasoning)` : ""}`);
  if (prompt) chunks.push(`${prompt} in`);
  const tps = usage.generation_tokens_per_second;
  if (tps) chunks.push(`${Number(tps).toFixed(1)} tok/s`);
  const total = usage.total_time;
  if (total) chunks.push(`${Number(total).toFixed(1)} s`);
  return chunks.join(" · ");
}

/* ---------------------------------------------------------------- send */

async function send(prefill) {
  if (streaming) return;
  const text = (prefill ?? els.input.value).trim();
  if (!text) return;
  const ai = state.ai;
  if (!ai?.available) {
    updateAvailability();
    return;
  }

  if (!conversations.length) els.messages.innerHTML = "";
  els.input.value = "";
  autosize();
  addUser(text);
  conversations.push({ role: "user", content: text });

  const target = addAssistant();
  const pinned = scrollIfPinned();
  streaming = true;
  controller = new AbortController();
  els.send.innerHTML = icon("stop", 14);
  els.send.title = "Stop";
  els.send.setAttribute("aria-label", "Stop generating");
  els.send.disabled = false;
  els.input.disabled = true;
  els.hint.textContent = "Streaming from the local model…";
  renderSuggestions();

  let content = "";
  let reasoning = "";
  const paint = () => {
    if (frame) return;
    frame = requestAnimationFrame(() => {
      frame = 0;
      target.content = content;
      target.reasoning = reasoning;
      paintAssistant(target, { streaming: true });
      if (pinned) els.messages.scrollTop = els.messages.scrollHeight;
    });
  };

  const body = {
    mode,
    messages: conversations.slice(-12),
    range_seconds: state.range,
    thinking,
    max_tokens: thinking ? 1600 : mode === "diagnose" ? 800 : 600,
  };
  if (focus) body.focus = focus;

  let finishReason = null;

  try {
    const result = await postSSE("api/ai/chat", body, {
      signal: controller.signal,
      onEvent: (event) => {
        if (event.error) {
          target.error = String(event.error);
          return;
        }
        if (event.usage) {
          target.usage = event.usage;
          paint();
          return;
        }
        const choice = event.choices?.[0];
        if (choice?.finish_reason) finishReason = choice.finish_reason;
        const delta = choice?.delta;
        if (!delta) return;
        const thought = delta.reasoning_content ?? delta.reasoning;
        if (thought) reasoning += thought;
        if (delta.content) content += delta.content;
        if (thought || delta.content) paint();
      },
    });
    if (result?.model) {
      modelName = result.model;
      if (els.model.textContent) els.model.textContent = `oMLX · ${result.model}`;
    }
  } catch (error) {
    if (error.name === "AbortError") {
      target.error = "Stopped.";
    } else if (error instanceof ApiError) {
      target.error = error.message;
    } else {
      target.error = `${error.name}: ${error.message}`;
    }
  } finally {
    streaming = false;
    controller = null;
    if (frame) {
      cancelAnimationFrame(frame);
      frame = 0;
    }
    if (!target.error && finishReason === "length" && !content.trim()) {
      target.error = thinking
        ? "The model used the whole token budget on reasoning and never reached an answer. Ask a narrower question, or turn Think off."
        : "The answer was cut off before any text was produced. Try a shorter question.";
    } else if (!target.error && finishReason === "length") {
      target.error = "The answer was cut short by the token limit.";
    }
    target.content = content;
    target.reasoning = reasoning;
    paintAssistant(target, { streaming: false });
    if (pinned) els.messages.scrollTop = els.messages.scrollHeight;
    if (content.trim()) conversations.push({ role: "assistant", content });
    els.send.innerHTML = icon("send", 15);
    els.send.title = "Send";
    els.send.setAttribute("aria-label", "Send");
    els.input.disabled = false;
    updateAvailability();
    setEnabled(true);
    els.input.focus();
  }
}

function reset() {
  if (streaming) {
    controller?.abort();
    return;
  }
  conversations.length = 0;
  els.messages.innerHTML = "";
  renderEmpty();
  renderSuggestions();
  els.input.focus();
}

/* ----------------------------------------------------------------- api */

const api = {
  open(options = {}) {
    appEl.classList.add("copilot-open");
    panelEl.setAttribute("aria-hidden", "false");
    panelEl.inert = false;
    if (options.mode) setMode(options.mode);
    if (options.focus) setFocus(options.focus);
    if (options.prompt && !streaming) {
      els.input.value = options.prompt;
      autosize();
    }
    requestAnimationFrame(() => {
      els.input.focus();
      autosize();
      els.input.setSelectionRange(els.input.value.length, els.input.value.length);
    });
  },
  close() {
    appEl.classList.remove("copilot-open");
    panelEl.setAttribute("aria-hidden", "true");
    panelEl.inert = true;
  },
  toggle(options) {
    if (appEl.classList.contains("copilot-open")) api.close();
    else api.open(options);
  },
  isOpen() {
    return appEl.classList.contains("copilot-open");
  },
  explain(options = {}) {
    api.open({ ...options, mode: options.mode || "explain" });
  },
  addMessage() {
    return focusLabel || null;
  },
};

export { api as copilot };
