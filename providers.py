"""Unified chat-provider registry.

oMLX, the local OpenAI-compatible servers discovered by inference.py and one
optional remote OpenAI fallback when a key is configured server-side. The app
never sees keys: it picks a provider id and model id and talks to this server.

Local-only by default. OpenAI appears only when OPENAI_API_KEY (or
CRUSCOTTO_OPENAI_API_KEY) is present in the server environment.
"""
import json
import os
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

import ai
import inference

OPENAI_CACHE_SECONDS = 60
_openai_lock = threading.Lock()
_openai_cache = (0.0, None)


def openai_key():
    return (os.environ.get("CRUSCOTTO_OPENAI_API_KEY") or os.environ.get("OPENAI_API_KEY") or "").strip() or None


def openai_base_url():
    return (os.environ.get("OPENAI_BASE_URL") or "https://api.openai.com/v1").strip().rstrip("/")


def _openai_models(key, base_url):
    global _openai_cache
    now = time.time()
    with _openai_lock:
        if _openai_cache[1] is not None and now - _openai_cache[0] < OPENAI_CACHE_SECONDS:
            return _openai_cache[1]
    request = Request(base_url + "/models", headers={
        "Accept": "application/json",
        "Authorization": "Bearer " + key,
    })
    models = []
    error = None
    try:
        with urlopen(request, timeout=6) as response:
            payload = json.loads(response.read().decode("utf-8", "replace") or "{}")
        for item in payload.get("data") or []:
            model_id = item.get("id") if isinstance(item, dict) else None
            if model_id:
                models.append(str(model_id))
    except HTTPError as exc:
        error = "HTTP %s from %s/models" % (exc.code, base_url)
    except (URLError, OSError, ValueError) as exc:
        error = "Cannot reach OpenAI at %s: %s" % (base_url, getattr(exc, "reason", exc))
    result = {"models": sorted(set(models)), "error": error}
    with _openai_lock:
        _openai_cache = (now, result)
    return result


def _omlx_provider():
    status = ai.status()
    catalog = ai.models().get("models") or []
    regular = [
        model for model in catalog
        if not model.get("is_helper") and not model.get("is_hidden") and model.get("id")
        and "embed" not in str(model.get("id")).lower()
    ]
    model_ids = [model["id"] for model in regular]
    default_model = None
    if status.get("available") and regular:
        try:
            default_model = ai.choose_model(None)
        except Exception:
            default_model = None
    if default_model not in model_ids:
        loaded = [model_id for model_id in (status.get("loaded_models") or []) if model_id in model_ids]
        default_model = loaded[0] if loaded else (model_ids[0] if model_ids else None)
    return {
        "id": "omlx",
        "name": "oMLX",
        "kind": "omlx",
        "base_url": status.get("base_url") or ai.BASE_URL,
        "available": bool(status.get("available")),
        "error": status.get("error"),
        "models": model_ids,
        "loaded_models": status.get("loaded_models") or [],
        "default_model": default_model,
        "local": True,
        "auth": "server",
    }


def _local_provider(provider):
    models = list(provider.get("models") or [])
    active = provider.get("active_model")
    if active and active not in models:
        models.insert(0, active)
    default_model = active if active in models else (models[0] if models else None)
    return {
        "id": provider.get("id"),
        "name": provider.get("name") or provider.get("kind") or "Local server",
        "kind": provider.get("kind") or "openai",
        "base_url": provider.get("base_url"),
        "available": bool(provider.get("available")),
        "error": provider.get("error"),
        "models": models,
        "loaded_models": provider.get("loaded_models") or [],
        "default_model": default_model,
        "local": True,
        "auth": "none",
    }


def providers(force=False):
    """All chat providers, normalised for the native Playground."""
    items = [_omlx_provider()]
    for item in inference.providers(force=force):
        items.append(_local_provider(item))
    key = openai_key()
    if key:
        base_url = openai_base_url()
        info = _openai_models(key, base_url)
        models = info["models"]
        configured = (os.environ.get("OPENAI_MODEL") or "").strip() or None
        if configured and configured not in models:
            models = [configured] + models
        default_model = configured if configured in models else (models[0] if models else None)
        items.append({
            "id": "openai",
            "name": "OpenAI",
            "kind": "openai",
            "base_url": base_url,
            "available": bool(not info["error"] and models),
            "error": info["error"],
            "models": models,
            "loaded_models": [],
            "default_model": default_model,
            "local": False,
            "auth": "server",
        })
    return items


def get_provider(provider_id, force=False):
    wanted = (provider_id or "omlx").strip() or "omlx"
    for item in providers(force=force):
        if item.get("id") == wanted:
            return item
    raise ai.AIError("Unknown provider: %s" % wanted, 400)


def provider_key(provider):
    kind = provider.get("kind")
    if kind == "omlx":
        return ai.api_key()
    if kind == "openai":
        return openai_key()
    return None


# ---------------------------------------------------------------------------
# Rich model catalog for the Playground model manager (metadata + RAM impact)

import re as _re

_DISK_CACHE = {}
_DISK_LOCK = threading.Lock()
DISK_CACHE_SECONDS = 300
_QUANT_RE = _re.compile(
    r"(iq\d[_a-z0-9]*|q\d[_a-z0-9]*|\d+bit|bf16|fp16|fp8|mxfp4)",
    _re.IGNORECASE,
)


def _quantization(model):
    for text in (model.get("id"), model.get("display_name")):
        if not isinstance(text, str):
            continue
        match = _QUANT_RE.search(text)
        if match:
            token = match.group(1).lower()
            if token.endswith("bit"):
                return token.replace("bit", "-bit")
            return token.upper()
    return None


def _disk_size(path):
    """Recursive size of a model directory, cached for a few minutes."""
    if not isinstance(path, str) or not path:
        return None
    now = time.time()
    with _DISK_LOCK:
        hit = _DISK_CACHE.get(path)
        if hit and now - hit[0] < DISK_CACHE_SECONDS:
            return hit[1]
    total = 0
    try:
        if os.path.isfile(path):
            total = os.path.getsize(path)
        elif os.path.isdir(path):
            for root, _dirs, files in os.walk(path):
                for name in files:
                    try:
                        total += os.path.getsize(os.path.join(root, name))
                    except OSError:
                        continue
        else:
            total = None
    except OSError:
        total = None
    if total is not None and total <= 0:
        total = None
    with _DISK_LOCK:
        _DISK_CACHE[path] = (now, total)
    return total


def _omlx_models_detailed():
    catalog = ai.models().get("models") or []
    items = []
    for model in catalog:
        model_id = model.get("id")
        if not model_id or model.get("is_helper") or model.get("is_hidden"):
            continue
        if "embed" in str(model_id).lower() or model.get("model_type") == "embedding":
            continue
        estimated = model.get("estimated_size")
        actual = model.get("actual_size")
        items.append({
            "id": model_id,
            "display_name": model.get("display_name"),
            "provider_id": "omlx",
            "provider": "oMLX",
            "runtime": "oMLX / MLX",
            "loaded": bool(model.get("loaded")),
            "is_loading": bool(model.get("is_loading")),
            "is_default": bool(model.get("is_default")),
            "is_helper": False,
            "engine_type": model.get("engine_type"),
            "model_type": model.get("model_type"),
            "context_length": model.get("context_length"),
            "pinned": bool(model.get("pinned")),
            "quantization": _quantization(model),
            "size_on_disk_bytes": _disk_size(model.get("path")),
            "estimated_ram_bytes": estimated if isinstance(estimated, (int, float)) and estimated > 0 else None,
            "actual_ram_bytes": actual if isinstance(actual, (int, float)) and actual > 0 else None,
            "can_load": not bool(model.get("loaded")) and not bool(model.get("is_loading")),
            "can_unload": bool(model.get("loaded")) and not bool(model.get("is_loading")),
        })
    return items


def _memory_snapshot(status, info, snapshot):
    total = info.get("mem_total") or snapshot.get("mem_total")
    used = snapshot.get("ram_used")
    available = None
    if isinstance(total, (int, float)) and isinstance(used, (int, float)):
        available = max(total - used, 0)
    memory = status.get("memory") or {}
    engine_used = memory.get("used_bytes")
    engine_ceiling = memory.get("max_bytes")
    if engine_used is None:
        engine_used = ((status.get("server") or {}).get("model_memory_used"))
    if engine_ceiling is None:
        engine_ceiling = ((status.get("server") or {}).get("model_memory_max"))
    return {
        "physical_ram_bytes": total,
        "current_used_bytes": used,
        "available_bytes": available,
        "swap_used_bytes": snapshot.get("swap_used"),
        "pressure_pct": snapshot.get("mem_pressure"),
        "engine_used_bytes": engine_used,
        "engine_ceiling_bytes": engine_ceiling,
        "active_model": status.get("active_model"),
        "loaded_models": status.get("loaded_models") or [],
        "loading_models": status.get("loading_models") or [],
    }


def chat_catalog(info=None, snapshot=None):
    """Providers plus per-model metadata and the machine memory snapshot."""
    info = info or {}
    snapshot = snapshot or {}
    status = ai.status()
    memory = _memory_snapshot(status, info, snapshot)
    omlx = _omlx_provider()
    omlx_models = _omlx_models_detailed()
    omlx["models"] = [model["id"] for model in omlx_models]
    omlx["model_details"] = omlx_models
    omlx["can_load"] = True
    omlx["can_unload"] = True
    result = [omlx]

    for item in inference.providers():
        simple = _local_provider(item)
        simple["can_load"] = False
        simple["can_unload"] = False
        simple["runtime"] = item.get("name") or item.get("kind") or "Local server"
        details = []
        for model_id in simple.get("models") or []:
            details.append({
                "id": model_id,
                "display_name": None,
                "provider_id": simple["id"],
                "provider": simple["name"],
                "runtime": simple["runtime"],
                "loaded": model_id == item.get("active_model"),
                "is_loading": False,
                "is_default": model_id == simple.get("default_model"),
                "is_helper": False,
                "engine_type": simple.get("kind"),
                "model_type": simple.get("kind"),
                "context_length": None,
                "pinned": False,
                "quantization": _quantization({"id": model_id}),
                "size_on_disk_bytes": None,
                "estimated_ram_bytes": None,
                "actual_ram_bytes": None,
                "can_load": False,
                "can_unload": False,
            })
        simple["model_details"] = details
        result.append(simple)

    key = openai_key()
    if key:
        base_url = openai_base_url()
        found = _openai_models(key, base_url)
        models = found["models"]
        configured = (os.environ.get("OPENAI_MODEL") or "").strip() or None
        if configured and configured not in models:
            models = [configured] + models
        default_model = configured if configured in models else (models[0] if models else None)
        details = [{
            "id": model_id,
            "display_name": None,
            "provider_id": "openai",
            "provider": "OpenAI",
            "runtime": "OpenAI API",
            "loaded": True,
            "is_loading": False,
            "is_default": model_id == default_model,
            "is_helper": False,
            "engine_type": "openai",
            "model_type": "llm",
            "context_length": None,
            "pinned": False,
            "quantization": None,
            "size_on_disk_bytes": None,
            "estimated_ram_bytes": None,
            "actual_ram_bytes": None,
            "can_load": False,
            "can_unload": False,
        } for model_id in models]
        result.append({
            "id": "openai",
            "name": "OpenAI",
            "kind": "openai",
            "base_url": base_url,
            "available": bool(not found["error"] and models),
            "error": found["error"],
            "models": models,
            "default_model": default_model,
            "local": False,
            "auth": "server",
            "can_load": False,
            "can_unload": False,
            "runtime": "OpenAI API",
            "model_details": details,
        })

    return {
        "generated_at": int(time.time() * 1000),
        "memory": memory,
        "providers": result,
    }
