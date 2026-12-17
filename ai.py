"""Client for the locally running oMLX / Splash inference server.

The API key is read from ~/.omlx/settings.json (or OMLX_API_KEY) and never
leaves the Python process. All functions are read-only except chat streaming.
"""
import json
import os
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

BASE_URL = os.environ.get("OMLX_BASE_URL", "http://127.0.0.1:8000").rstrip("/")
SETTINGS_PATH = os.path.expanduser("~/.omlx/settings.json")
MODEL_CACHE_SECONDS = 20
STATUS_CACHE_SECONDS = 3
USAGE_CACHE_SECONDS = 60
USAGE_RANGES = ("today", "yesterday", "7d", "30d", "90d", "month")

_lock = threading.Lock()
_key_cache = (0.0, None)
_status_cache = (0.0, None)
_models_cache = (0.0, None)
_usage_cache = {}


class AIError(Exception):
    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


def api_key():
    """Current key, re-read when the settings file changes."""
    global _key_cache
    env = os.environ.get("OMLX_API_KEY")
    if env:
        return env
    try:
        mtime = os.stat(SETTINGS_PATH).st_mtime
    except OSError:
        return None
    with _lock:
        if _key_cache[1] is not None and _key_cache[0] == mtime:
            return _key_cache[1]
    try:
        with open(SETTINGS_PATH, "r", encoding="utf-8") as handle:
            data = json.load(handle)
        key = (data.get("auth") or {}).get("api_key")
    except (OSError, ValueError):
        key = None
    with _lock:
        _key_cache = (mtime, key)
    return key


def _request(path, timeout=5, method="GET", payload=None):
    key = api_key()
    headers = {"Accept": "application/json"}
    if key:
        headers["Authorization"] = "Bearer " + key
    data = None
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    request = Request(BASE_URL + path, data=data, method=method, headers=headers)
    try:
        with urlopen(request, timeout=timeout) as response:
            body = response.read().decode("utf-8", "replace")
            return json.loads(body) if body else {}
    except HTTPError as error:
        detail = ""
        try:
            detail = error.read().decode("utf-8", "replace")[:300]
        except Exception:
            pass
        message = detail
        try:
            payload_error = json.loads(detail)
            message = (payload_error.get("error") or {}).get("message") or payload_error.get("detail") or detail
        except (ValueError, AttributeError):
            pass
        if error.code == 401:
            message = "oMLX rejected the API key (401). Update auth.api_key in ~/.omlx/settings.json."
        raise AIError(str(message or error.reason), error.code) from error
    except (URLError, OSError) as error:
        reason = getattr(error, "reason", error)
        raise AIError("Cannot reach oMLX at %s: %s" % (BASE_URL, reason)) from error


def _try(path, timeout=3):
    try:
        return _request(path, timeout=timeout), None
    except AIError as error:
        return None, str(error)


def status(force=False):
    """Combined health, server statistics and live model activity."""
    global _status_cache
    now = time.time()
    with _lock:
        if not force and _status_cache[1] is not None and now - _status_cache[0] < STATUS_CACHE_SECONDS:
            return _status_cache[1]

    health, health_error = _try("/health", timeout=2)
    server, server_error = _try("/api/status", timeout=3)
    activity, activity_error = _try("/admin/api/activity", timeout=3)

    errors = [e for e in (server_error, activity_error) if e]
    authenticated = bool(server or activity)
    available = bool(server and server.get("status") == "ok") or bool(health and health.get("status") == "healthy")

    loaded = list((server or {}).get("loaded_models") or [])
    activity_models = (activity or {}).get("active_models") or {}
    active_models = list(activity_models.get("models") or [])
    if not loaded:
        loaded = [m.get("id") for m in active_models if not m.get("is_loading") and m.get("actual_size")]
    loading = list((server or {}).get("models_loading_ids") or [])
    loading += [m.get("id") for m in active_models if m.get("is_loading")]
    default_model = (server or {}).get("default_model") or (health or {}).get("default_model")
    # A model is "active" only while it is actually resident. The oMLX default is
    # often a helper model, which cannot be loaded on its own, so it is not a
    # substitute for a loaded model.
    active_model = loaded[0] if loaded else None

    memory = {
        "used_bytes": (server or {}).get("model_memory_used"),
        "max_bytes": (server or {}).get("model_memory_max"),
        "used_formatted": (server or {}).get("model_memory_used_formatted"),
        "max_formatted": (server or {}).get("model_memory_max_formatted"),
        "pressure_level": (((activity_models.get("memory_pressure") or {}).get("pressure_level"))),
        "final_ceiling_bytes": ((health or {}).get("engine_pool") or {}).get("final_ceiling"),
        "current_model_memory_bytes": ((health or {}).get("engine_pool") or {}).get("current_model_memory"),
        "soft_bytes": ((activity_models.get("memory_pressure") or {}).get("soft_bytes")),
        "hard_bytes": ((activity_models.get("memory_pressure") or {}).get("hard_bytes")),
    }

    result = {
        "available": available,
        "authenticated": authenticated,
        "base_url": BASE_URL,
        "error": "; ".join(errors) if errors else (health_error if not health else None),
        "health": health,
        "server": server,
        "activity": activity,
        "model_activity": [
            {
                "id": model.get("id"),
                "actual_size": model.get("actual_size"),
                "actual_size_formatted": model.get("actual_size_formatted"),
                "estimated_size": model.get("estimated_size"),
                "idle_seconds": model.get("idle_seconds"),
                "is_loading": model.get("is_loading"),
                "loading_elapsed_seconds": model.get("loading_elapsed_seconds"),
                "loading_estimated_seconds": model.get("loading_estimated_seconds"),
                "active_requests": model.get("active_requests"),
                "waiting_requests": model.get("waiting_requests"),
                "pinned": model.get("pinned"),
            }
            for model in active_models
        ],
        "loaded_models": [m for m in loaded if m],
        "loading_models": [m for m in loading if m],
        "active_model": active_model,
        "default_model": default_model,
        "generated_at": int(now * 1000),
        "totals": {
            "requests": (server or {}).get("total_requests"),
            "active_requests": (server or {}).get("active_requests"),
            "waiting_requests": (server or {}).get("waiting_requests"),
            "prompt_tokens": (server or {}).get("total_prompt_tokens"),
            "completion_tokens": (server or {}).get("total_completion_tokens"),
            "cached_tokens": (server or {}).get("total_cached_tokens"),
            "cache_efficiency": (server or {}).get("cache_efficiency"),
            "avg_generation_tps": (server or {}).get("avg_generation_tps"),
            "avg_prefill_tps": (server or {}).get("avg_prefill_tps"),
        },
        "version": (server or {}).get("version"),
        "uptime_s": (server or {}).get("uptime_seconds"),
        "memory": memory,
    }
    with _lock:
        _status_cache = (now, result)
    return result


def compact_status(data=None):
    data = data or status()
    return {
        "available": data.get("available"),
        "error": data.get("error"),
        "version": data.get("version"),
        "active_model": data.get("active_model"),
        "default_model": data.get("default_model"),
        "loaded_models": data.get("loaded_models"),
        "loading_models": data.get("loading_models"),
        "active_requests": (data.get("totals") or {}).get("active_requests"),
        "waiting_requests": (data.get("totals") or {}).get("waiting_requests"),
        "avg_generation_tps": (data.get("totals") or {}).get("avg_generation_tps"),
        "avg_prefill_tps": (data.get("totals") or {}).get("avg_prefill_tps"),
        "total_requests": (data.get("totals") or {}).get("requests"),
        "cache_efficiency": (data.get("totals") or {}).get("cache_efficiency"),
        "memory_used_bytes": (data.get("memory") or {}).get("used_bytes"),
        "memory_max_bytes": (data.get("memory") or {}).get("max_bytes"),
        "memory_pressure": (data.get("memory") or {}).get("pressure_level"),
        "uptime_s": data.get("uptime_s"),
    }


def models(force=False):
    """Installed models, compacted for the dashboard."""
    global _models_cache
    now = time.time()
    with _lock:
        if not force and _models_cache[1] is not None and now - _models_cache[0] < MODEL_CACHE_SECONDS:
            return _models_cache[1]
    try:
        raw = _request("/admin/api/models", timeout=5)
    except AIError as error:
        return {"models": [], "error": str(error), "generated_at": int(now * 1000)}
    items = []
    for model in raw.get("models") or []:
        items.append({
            "id": model.get("id"),
            "display_name": model.get("display_name"),
            "loaded": bool(model.get("loaded")),
            "is_loading": bool(model.get("is_loading")),
            "is_default": bool(model.get("is_default")),
            "is_hidden": bool(model.get("is_hidden")),
            "is_favorite": bool(model.get("is_favorite")),
            "is_helper": bool(model.get("is_helper")),
            "engine_type": model.get("engine_type"),
            "model_type": model.get("model_type"),
            "actual_size": model.get("actual_size"),
            "actual_size_formatted": model.get("actual_size_formatted"),
            "estimated_size": model.get("estimated_size"),
            "estimated_size_formatted": model.get("estimated_size_formatted"),
            "context_length": model.get("model_context_length"),
            "source_repo_id": model.get("source_repo_id"),
            "pinned": bool(model.get("pinned")),
            "path": model.get("model_path") or model.get("source_path"),
        })
    result = {"models": items, "generated_at": int(now * 1000), "error": None}
    with _lock:
        _models_cache = (now, result)
    return result


def load_model(model_id, timeout=900):
    """Ask oMLX to load one model into memory (blocks until loaded)."""
    from urllib.parse import quote
    if not model_id:
        raise AIError("model is required", 400)
    return _request(
        "/admin/api/models/%s/load" % quote(str(model_id), safe=""),
        timeout=timeout, method="POST", payload={},
    )


def unload_model(model_id, timeout=120):
    """Ask oMLX to release one loaded model from memory."""
    from urllib.parse import quote
    if not model_id:
        raise AIError("model is required", 400)
    return _request(
        "/admin/api/models/%s/unload" % quote(str(model_id), safe=""),
        timeout=timeout, method="POST", payload={},
    )


def usage(range_name="today", force=False):
    if range_name not in USAGE_RANGES:
        range_name = "today"
    now = time.time()
    cached = _usage_cache.get(range_name)
    if not force and cached and now - cached[0] < USAGE_CACHE_SECONDS:
        return cached[1]
    try:
        raw = _request("/admin/api/usage?range=" + range_name, timeout=6)
    except AIError as error:
        return {"range": range_name, "available": False, "error": str(error)}
    result = {
        "range": raw.get("range", range_name),
        "available": raw.get("available", True),
        "start": raw.get("start"),
        "end": raw.get("end"),
        "timezone": raw.get("timezone"),
        "totals": raw.get("totals") or {},
        "models": raw.get("models") or [],
        "heatmap": raw.get("heatmap") or [],
        "retention_days": raw.get("retention_days"),
        "error": None,
    }
    _usage_cache[range_name] = (now, result)
    return result


# ---------------------------------------------------------------------------
# Context handed to the local model


SUMMARY_FIELDS = {
    "cpu_busy_pct": "CPU busy %",
    "load1": "Load average (1 min)",
    "mem_pressure_pct": "RAM used %",
    "ram_used_bytes": "RAM used (bytes)",
    "cpu_temp_c": "CPU temperature (C)",
    "gpu_temp_c": "GPU temperature (C)",
    "gpu_usage_pct": "GPU utilization %",
    "power_wall_w": "Wall power (W)",
    "fan_rpm": "Fan (rpm)",
    "disk_used_bytes": "Disk used (bytes)",
    "disk_free_bytes": "Disk free (bytes)",
    "disk_io_mbs": "Disk I/O (MB/s)",
    "net_in_bps": "Network download (bytes/s)",
    "net_out_bps": "Network upload (bytes/s)",
    "swap_used_bytes": "Swap used (bytes)",
}


def _value(row, field):
    if field == "cpu_busy_pct":
        user, system = row.get("cpu_user"), row.get("cpu_sys")
        return None if user is None or system is None else round(user + system, 1)
    if field == "mem_pressure_pct":
        return row.get("mem_pressure")
    if field == "ram_used_bytes":
        return row.get("ram_used")
    if field == "cpu_temp_c":
        return row.get("cpu_temp")
    if field == "gpu_temp_c":
        return row.get("gpu_temp")
    if field == "power_wall_w":
        return row.get("power_wall")
    if field == "disk_used_bytes":
        return row.get("disk_used")
    if field == "disk_free_bytes":
        return row.get("disk_free")
    if field == "net_in_bps":
        return row.get("net_in_rate")
    if field == "net_out_bps":
        return row.get("net_out_rate")
    if field == "swap_used_bytes":
        return row.get("swap_used")
    return row.get(field)


def _stats(values):
    values = [v for v in values if isinstance(v, (int, float))]
    if not values:
        return None
    return {
        "min": round(min(values), 2),
        "avg": round(sum(values) / len(values), 2),
        "max": round(max(values), 2),
        "last": round(values[-1], 2),
    }


def _summary(rows):
    result = {}
    for field, label in SUMMARY_FIELDS.items():
        values = [_value(row, field) for row in rows]
        stats = _stats(values)
        if stats:
            result[field] = {"label": label, **stats}
    return result


def _curated_snapshot(snapshot):
    names = [
        "ts", "cpu_user", "cpu_sys", "cpu_idle", "load1", "load5", "load15",
        "cpu_temp", "gpu_temp", "power_wall", "power_cpu", "power_gpu", "power_ram",
        "fan_rpm", "fan_max", "gpu_usage_pct", "gpu_mem_used", "ram_used", "mem_total",
        "mem_free", "mem_active", "mem_inactive", "mem_wired", "mem_compressed",
        "mem_pressure", "pressure_level", "swap_total", "swap_used",
        "disk_total", "disk_used", "disk_free", "disk_io_mbs",
        "net_in_rate", "net_out_rate", "uptime_s", "power_source", "battery_pct",
        "pcpu_avg", "ecpu_avg",
    ]
    data = {name: snapshot.get(name) for name in names if snapshot.get(name) is not None}
    model = snapshot.get("model") or None
    if model:
        data["model"] = {"name": model.get("name"), "bytes": model.get("bytes")}
    volumes = snapshot.get("volumes")
    if volumes:
        data["volumes"] = volumes
    return data


def _process_brief(process):
    return {
        "pid": process.get("pid"),
        "name": process.get("name"),
        "user": process.get("user"),
        "cpu_pct": process.get("cpu_pct"),
        "mem_bytes": process.get("bytes"),
        "category": process.get("category"),
    }


def _focus_context(collector, info, focus):
    if not isinstance(focus, dict):
        return None
    kind = focus.get("type")
    if kind == "process":
        try:
            pid = int(focus.get("pid"))
        except (TypeError, ValueError):
            return None
        detail = collector.process_detail(pid)
        if not detail:
            return {"type": "process", "pid": pid, "available": False}
        command = (detail.get("command") or "")[:400]
        return {
            "type": "process",
            "available": True,
            "pid": pid,
            "name": detail.get("name"),
            "user": detail.get("user"),
            "state": detail.get("state"),
            "category": detail.get("category"),
            "cpu_pct": detail.get("cpu_pct"),
            "mem_bytes": detail.get("bytes"),
            "mem_source": detail.get("measured"),
            "elapsed_s": detail.get("elapsed_s"),
            "parent": detail.get("parent"),
            "children": (detail.get("children") or [])[:10],
            "ports": (detail.get("ports") or [])[:6],
            "path": (detail.get("path") or "")[:300],
            "command": command,
        }
    if kind == "service":
        wanted = str(focus.get("id") or focus.get("name") or "")
        for service in collector.services_now().get("services") or []:
            if service.get("id") == wanted or service.get("name") == wanted:
                return {"type": "service", **service}
        return {"type": "service", "id": wanted, "available": False}
    if kind == "metric":
        field = str(focus.get("field") or "")
        rows = collector.history(3600)
        return {
            "type": "metric",
            "label": focus.get("label") or field,
            "field": field,
            "unit": focus.get("unit"),
            "stats": _stats([_value(row, field) for row in rows]),
            "snapshot_value": _value(collector.latest or {}, field),
        }
    if kind == "event":
        ts = focus.get("ts")
        for event in collector.events_since(24 * 3600):
            if event.get("ts") == ts:
                return {"type": "event", **event}
        return {"type": "event", "ts": ts, "title": focus.get("title"), "available": False}
    if kind == "range":
        return {"type": "range", "seconds": int(focus.get("seconds") or 0)}
    if kind == "ai":
        return {"type": "ai", "status": compact_status()}
    return focus


def build_context(collector, info, mode="chat", focus=None, seconds=1800, traffic=None):
    now = collector.now()
    snapshot = now.get("sample") or {}
    seconds = int(min(max(seconds or 1800, 60), 86400))
    rows = collector.history(seconds)
    diagnostics = collector.diagnostics(seconds, with_processes=False)
    events = diagnostics.get("events") or []
    proc_samples = collector.process_samples(seconds)[-4:]
    proc_samples = [
        {
            "ts": sample.get("ts"),
            "cpu": [{k: p.get(k) for k in ("name", "pid", "cpu_pct")}
                    for p in (sample.get("cpu") or [])[:5]],
            "mem": [{k: p.get(k) for k in ("name", "pid", "bytes")}
                    for p in (sample.get("mem") or [])[:3]],
        }
        for sample in proc_samples
    ]
    peaks = diagnostics.get("peaks") or []
    peaks = [{k: p.get(k) for k in ("key", "label", "unit", "value", "ts")} for p in peaks[:9]]

    focus_data = _focus_context(collector, info, focus)

    services = collector.services_now()
    service_items = [
        {k: s.get(k) for k in ("name", "status", "detail", "pid", "cpu_pct", "mem_bytes")}
        for s in (services.get("services") or []) if s.get("status") in ("running", "warning", "error")
    ][:12]

    top_cpu = [_process_brief(p) for p in (snapshot.get("processes") or [])[:8]]
    top_mem = [_process_brief(p) for p in (snapshot.get("ram_processes") or [])[:8]]

    context = {
        "captured_at": _iso(snapshot.get("ts")),
        "mode": mode,
        "machine": {
            "hostname": info.get("hostname"),
            "model": info.get("model"),
            "cpu": info.get("cpu"),
            "cores": info.get("cores"),
            "cpu_tiers": info.get("cpu_tiers"),
            "mem_total_bytes": info.get("mem_total"),
            "macos": info.get("macos"),
            "kernel": info.get("kernel"),
        },
        "snapshot": _curated_snapshot(snapshot),
        "collector_errors": now.get("errors") or {},
        "range": {
            "seconds": seconds,
            "samples": len(rows),
            "start": _iso(rows[0]["ts"]) if rows else None,
            "end": _iso(rows[-1]["ts"]) if rows else None,
            "metrics": _summary(rows),
            "peaks": peaks,
        },
        "events": events[:12],
        "processes": {"top_cpu": top_cpu, "top_mem": top_mem},
        "process_samples": proc_samples,
        "services": service_items,
        "ai": compact_status(),
        "focus": focus_data,
    }
    if traffic is not None:
        try:
            context["traffic"] = traffic.summary()
        except Exception as error:  # the Copilot must work even if nettop hiccups
            context["traffic"] = {"available": False, "error": f"{type(error).__name__}: {error}"}

    text = json.dumps(context, ensure_ascii=False, default=str, separators=(",", ":"))
    if len(text) > 10000:
        context["events"] = context["events"][:6]
        context["processes"] = {"top_cpu": top_cpu[:5], "top_mem": top_mem[:5]}
        context["process_samples"] = proc_samples[-2:]
        context["services"] = service_items[:6]
        if isinstance(context.get("focus"), dict):
            for key in ("command", "path"):
                if isinstance(context["focus"].get(key), str):
                    context["focus"][key] = context["focus"][key][:180]
        text = json.dumps(context, ensure_ascii=False, default=str, separators=(",", ":"))
        if len(text) > 10000:
            text = text[:10000] + "\n... (context truncated)"
    return context, text


def _iso(ts_ms):
    if not ts_ms:
        return None
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(ts_ms / 1000))


SYSTEM_PROMPT = """You are the on-device AI copilot inside a Mac mini control center.
All inference happens locally on this machine.

The JSON context is the only source of truth. Rules:
- Never invent numbers, processes, services, endpoints or model names. If a value is missing, say it is not available.
- Cite the captured_at timestamp when you quote a measurement.
- The data comes from macmon, ps, vm_stat, netstat, iostat, launchctl, nettop, tailscale and the oMLX API. It is observed, not estimated.
- In the traffic block, endpoints may carry an owner (ASN organization, registry country, PTR). Treat it as registry metadata, not as a reputation verdict.
- You can recommend actions, but you cannot execute them. Everything in this dashboard is read-only.
- Be concise, technical and calm. Use Markdown. Do not repeat the whole context back to the user.
"""

MODE_PROMPTS = {
    "chat": """Answer the user's question using the context. If they ask about a spike, mention when it happened and which process is the likely contributor when the data supports it. Keep the answer under 250 words unless the question requires more.""",
    "diagnose": """Produce a diagnosis. Use exactly these Markdown sections:
## Verdict
## Evidence
## Likely causes
## Recommendations
## Confidence
## Data gaps
In Evidence, quote concrete values with timestamps. In Confidence, use low/medium/high and justify it. In Data gaps, list metrics that the context does not contain. Recommendations must be safe and read-only or clearly manual.""",
    "explain": """Explain the selected item (see focus in the context). Cover: what it is, what the current data shows, why it matters on this machine, and what to watch next. Keep it under 180 words. Do not speculate beyond the context.""",
}


def _clean_messages(messages):
    cleaned = []
    total = 0
    for message in messages if isinstance(messages, list) else []:
        if not isinstance(message, dict):
            continue
        role = message.get("role")
        content = message.get("content")
        if role not in ("user", "assistant") or not isinstance(content, str) or not content.strip():
            continue
        content = content.strip()[:4000]
        if total + len(content) > 12000:
            break
        total += len(content)
        cleaned.append({"role": role, "content": content})
    return cleaned[-12:]


_last_model = None


def choose_model(requested=None, refresh=False):
    """Pick a model that can actually answer a chat request.

    Order: an explicitly requested regular model, then a resident model, then the
    one used last, then the largest installed regular model. Helper models (the
    oMLX default is one) are never chosen: they cannot be loaded on their own.
    """
    global _last_model
    catalog = models(force=refresh).get("models") or []
    regular = [m for m in catalog if not m.get("is_helper") and not m.get("is_hidden")]
    if not regular:
        return None
    ids = {m.get("id") for m in regular}
    if requested in ids:
        return requested
    resident = [m for m in regular if m.get("loaded")]
    if resident:
        return resident[0].get("id")
    if _last_model in ids:
        return _last_model
    current = status()
    for model_id in current.get("loaded_models") or []:
        if model_id in ids:
            return model_id
    return max(regular, key=lambda m: (m.get("estimated_size") or 0)).get("id")


def open_chat_stream(base_url, key, body, timeout=600):
    """POST an OpenAI-compatible chat-completions body and return the stream.

    Shared by the oMLX Copilot and the Playground proxy (which may target any
    local server or the optional OpenAI fallback). Raises AIError with the
    upstream message and HTTP code so callers can relay both faithfully.
    """
    headers = {"Content-Type": "application/json", "Accept": "text/event-stream"}
    if key:
        headers["Authorization"] = "Bearer " + key
    request = Request(str(base_url).rstrip("/") + "/v1/chat/completions",
                      data=json.dumps(body).encode(), method="POST", headers=headers)
    try:
        return urlopen(request, timeout=timeout)
    except HTTPError as error:
        detail = ""
        try:
            detail = error.read().decode("utf-8", "replace")[:400]
        except Exception:
            pass
        message = detail
        try:
            payload_error = json.loads(detail)
            err = payload_error.get("error")
            if isinstance(err, dict):
                message = err.get("message") or detail
            elif isinstance(err, str):
                message = err
            else:
                message = payload_error.get("detail") or detail
        except (ValueError, AttributeError):
            pass
        if error.code == 401:
            message = "The provider rejected the API key (401)."
        raise AIError(str(message or error.reason), error.code) from error
    except (URLError, OSError) as error:
        reason = getattr(error, "reason", error)
        raise AIError("Cannot reach the provider at %s: %s" % (base_url, reason)) from error


def prepare_chat(payload, context_text, mode="chat"):
    """Validate the request and return (streaming response, chosen model)."""
    global _last_model
    messages = _clean_messages(payload.get("messages"))
    if not messages or messages[-1].get("role") != "user":
        raise AIError("The last message must be from the user.", 400)

    chosen = choose_model(payload.get("model"))
    if not chosen:
        raise AIError("No usable model is installed in oMLX.", 503)

    system = SYSTEM_PROMPT + "\n" + MODE_PROMPTS.get(mode, MODE_PROMPTS["chat"])
    system += "\nContext (JSON):\n" + context_text
    thinking = bool(payload.get("thinking"))
    body = {
        "model": chosen,
        "messages": [{"role": "system", "content": system}] + messages,
        "stream": True,
        "stream_options": {"include_usage": True},
        "temperature": float(payload.get("temperature", 0.6)),
        "top_p": float(payload.get("top_p", 0.95)),
        "max_tokens": int(min(max(int(payload.get("max_tokens", 1200)), 128), 3000)),
        # Qwen4 is a hybrid-reasoning model. Thinking is opt-in: on this machine
        # it costs minutes because every reasoning token is generated at ~7 tok/s.
        "chat_template_kwargs": {"enable_thinking": thinking},
    }
    response = open_chat_stream(BASE_URL, api_key(), body, timeout=600)
    _last_model = chosen
    return response, chosen


if __name__ == "__main__":
    print(json.dumps({"status": compact_status(), "models": models()}, indent=2, ensure_ascii=False))
