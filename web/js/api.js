/* Thin fetch helpers. All calls are same-origin. */

export class ApiError extends Error {
  constructor(message, status = 0) {
    super(message);
    this.name = "ApiError";
    this.status = status;
  }
}

export async function getJSON(path, { timeout = 15000, signal } = {}) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeout);
  const abort = () => controller.abort();
  if (signal) {
    if (signal.aborted) controller.abort();
    else signal.addEventListener("abort", abort, { once: true });
  }
  try {
    const response = await fetch(path, { cache: "no-store", signal: controller.signal });
    if (!response.ok) {
      let detail = "";
      try {
        const text = await response.text();
        try {
          const parsed = JSON.parse(text);
          detail = parsed.error || parsed.detail?.message || parsed.detail || text;
        } catch {
          detail = text;
        }
      } catch {
        /* ignore */
      }
      throw new ApiError(detail || `HTTP ${response.status}`, response.status);
    }
    return await response.json();
  } catch (error) {
    if (error.name === "AbortError") throw new ApiError("Request timed out", 0);
    throw error;
  } finally {
    clearTimeout(timer);
    if (signal) signal.removeEventListener("abort", abort);
  }
}

/**
 * POST a JSON body and consume an SSE stream.
 * onEvent receives each parsed JSON payload; the function resolves when [DONE]
 * arrives or the stream closes.
 */
export async function postSSE(path, body, { signal, onEvent } = {}) {
  const response = await fetch(path, {
    method: "POST",
    headers: { "Content-Type": "application/json", Accept: "text/event-stream" },
    body: JSON.stringify(body),
    signal,
    cache: "no-store",
  });
  if (!response.ok) {
    let detail = `HTTP ${response.status}`;
    try {
      const text = await response.text();
      try {
        const parsed = JSON.parse(text);
        detail = parsed.error || parsed.detail || text;
      } catch {
        detail = text || detail;
      }
    } catch {
      /* ignore */
    }
    throw new ApiError(detail, response.status);
  }
  if (!response.body) throw new ApiError("Streaming is not supported by this browser", 0);

  const model = response.headers.get("X-Cruscotto-Model") || null;
  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "";

  const consume = (block) => {
    for (const rawLine of block.split(/\r?\n/)) {
      const line = rawLine.trim();
      if (!line || line.startsWith(":")) continue;
      if (!line.startsWith("data:")) continue;
      const payload = line.slice(5).trim();
      if (!payload) continue;
      if (payload === "[DONE]") return true;
      try {
        const parsed = JSON.parse(payload);
        onEvent?.(parsed);
      } catch {
        /* an incomplete or non-JSON keepalive, ignore */
      }
    }
    return false;
  };

  let done = false;
  while (!done) {
    const { value, done: finished } = await reader.read();
    if (finished) break;
    buffer += decoder.decode(value, { stream: true });
    let index;
    while ((index = buffer.search(/\r?\n\r?\n/)) >= 0) {
      const block = buffer.slice(0, index);
      buffer = buffer.slice(index + (buffer[index] === "\r" ? 4 : 2));
      if (consume(block)) {
        done = true;
        break;
      }
    }
  }
  if (!done && buffer.trim()) consume(buffer);
  return { model };
}
