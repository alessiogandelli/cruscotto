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
