"""Discover local OpenAI-compatible inference servers.

oMLX has its own admin API and lives in ai.py. Everything else on the machine
(mlx_lm.server, vLLM Metal, lmstudio, ...) speaks the OpenAI /v1 API and often
has no admin surface. This module scans the process table for those servers,
probes /health and /v1/models, and reports the process footprint we can see.
vLLM also exposes Prometheus counters at /metrics; vllm_metrics.py reads them on
its own, so discovery and measurement stay separate.

No new dependencies, no writes, short timeouts. Results are cached briefly
because the dashboard polls every few seconds.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import threading
import time
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

CACHE_SECONDS = 4
PROBE_TIMEOUT = 1.5

_lock = threading.Lock()
_cache = (0.0, None)

# Match the interpreter invocation, not a venv path that happens to contain
# "vllm" (andycraft keeps an unused .venv-vllm next to an mlx_lm server).
VLLM_PATTERN = re.compile(r"(?:-m\s+vllm(?:\.|\s)|vllm\s+serve|vllm\.entrypoints)", re.I)
MLX_PATTERN = re.compile(r"(?:-m\s+mlx_lm(?:\.|\s)|mlx_lm\.server)", re.I)
OMLX_PATTERN = re.compile(r"(?:^|[/\s])omlx(?:-server)?(?:\s|$)", re.I)


def _run(command: list[str], timeout: float = 3) -> str:
    try:
        done = subprocess.run(
            command,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return done.stdout if done.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def _process_rows() -> list[tuple[int, str]]:
    rows: list[tuple[int, str]] = []
    for line in _run(["ps", "-axo", "pid=,command="]).splitlines():
        line = line.strip()
        if not line:
            continue
        pid_text, _, command = line.partition(" ")
        try:
            pid = int(pid_text)
        except ValueError:
            continue
        rows.append((pid, command.strip()))
    return rows


def _arg(command: str, name: str, default: str | None = None) -> str | None:
    match = re.search(r"--%s(?:=|\s+)(\"[^\"]*\"|'[^']*'|\S+)" % re.escape(name), command)
    if not match:
        return default
    return match.group(1).strip("\"'")


def _port(command: str) -> int | None:
    for name in ("port", "api-port"):
        raw = _arg(command, name)
        if raw:
            try:
                return int(raw)
            except ValueError:
                continue
    return None


def _host(command: str) -> str:
    raw = _arg(command, "host")
    if not raw or raw in ("0.0.0.0", "::", "*"):
        return "127.0.0.1"
    return raw


def _elapsed_seconds(text: str) -> float | None:
    """Parse macOS etime: MM:SS, HH:MM:SS or D-HH:MM:SS."""
    text = text.strip()
    if not text:
        return None
    days = 0
    if "-" in text:
        day_text, _, text = text.partition("-")
        try:
            days = int(day_text)
        except ValueError:
            return None
    parts = text.split(":")
    try:
        numbers = [int(part) for part in parts]
    except ValueError:
        return None
    if len(numbers) == 3:
        hours, minutes, seconds = numbers
    elif len(numbers) == 2:
        hours, minutes, seconds = 0, numbers[0], numbers[1]
    else:
        return None
    return days * 86400 + hours * 3600 + minutes * 60 + seconds


def _process_stats(pid: int) -> dict | None:
    output = _run(["ps", "-p", str(pid), "-o", "rss=,pcpu=,etime="]).strip()
    if not output:
        return None
    parts = output.split()
    if len(parts) < 3:
        return None
    try:
        rss_kb = int(parts[0])
        cpu_pct = float(parts[1].replace(",", "."))
    except ValueError:
        return None
    elapsed = _elapsed_seconds(parts[2])
    return {
        "pid": pid,
        "rss_bytes": rss_kb * 1024,
        "cpu_pct": cpu_pct,
        "uptime_s": elapsed,
    }


def _get_json(url: str) -> dict:
    request = Request(url, headers={"Accept": "application/json"})
    with urlopen(request, timeout=PROBE_TIMEOUT) as response:
        body = response.read().decode("utf-8", "replace")
    data = json.loads(body) if body else {}
    return data if isinstance(data, dict) else {}


def _probe(name: str, kind: str, base_url: str, pid: int | None, command: str | None) -> dict:
    base_url = base_url.rstrip("/")
    models: list[str] = []
    error: str | None = None
    health_ok = False
    try:
        payload = _get_json(base_url + "/v1/models")
        for item in payload.get("data") or []:
            model_id = item.get("id") if isinstance(item, dict) else None
            if model_id:
                models.append(str(model_id))
    except HTTPError as exc:
        error = "HTTP %s from /v1/models" % exc.code
    except (URLError, OSError, ValueError) as exc:
        error = str(getattr(exc, "reason", exc))
    if not error:
        try:
            _get_json(base_url + "/health")
            health_ok = True
        except (HTTPError, URLError, OSError, ValueError):
            # /health is optional; /v1/models already answered.
            health_ok = True
    served = _arg(command or "", "model")
    active = served or (models[0] if models else None)
    loaded = [served] if served else []
    stats = _process_stats(pid) if pid else None
    uptime_s = (stats or {}).get("uptime_s")
    rss = (stats or {}).get("rss_bytes")
    notes = None
    return {
        "id": "%s-%s" % (kind, base_url.rsplit(":", 1)[-1]),
        "name": name,
        "kind": kind,
        "base_url": base_url,
        "available": bool(models) or health_ok,
        "authenticated": None,
        "error": error,
        "version": None,
        "active_model": active,
        "loaded_models": loaded,
        "models": models,
        "uptime_s": uptime_s,
        "process": ({**stats, "command": command} if stats or command else None),
        "totals": {},
        "memory": {
            "used_bytes": rss,
            "max_bytes": None,
            "pressure_level": None,
        },
        "notes": notes,
    }


def _discover_processes() -> list[dict]:
    found: dict[str, dict] = {}
    for pid, command in _process_rows():
        if OMLX_PATTERN.search(command):
            continue
        if VLLM_PATTERN.search(command):
            name, kind = "vLLM Metal", "vllm"
        elif MLX_PATTERN.search(command):
            name, kind = "MLX Metal", "mlx_lm"
        else:
            continue
        port = _port(command)
        if port is None:
            continue
        base_url = "http://%s:%d" % (_host(command), port)
        if base_url in found:
            continue
        found[base_url] = {"name": name, "kind": kind, "base_url": base_url,
                           "pid": pid, "command": command}
    return list(found.values())


def _configured() -> list[dict]:
    """Servers declared by hand, with an explicit kind when the URL cannot say."""
    entries: list[tuple[str, str | None]] = []
    for key, kind in (("VLLM_BASE_URL", "vllm"), ("MLX_BASE_URL", "mlx_lm")):
        value = os.environ.get(key)
        if value:
            entries.append((value, kind))
    for part in os.environ.get("CRUSCOTTO_INFERENCE_URLS", "").split(","):
        part = part.strip()
        if not part:
            continue
        kind = None
        if "@" in part:
            prefix, _, rest = part.partition("@")
            if prefix in ("vllm", "mlx_lm"):
                part, kind = rest, prefix
        entries.append((part, kind))

    out = []
    for url, kind in entries:
        url = url.strip().rstrip("/")
        if not url.startswith(("http://", "https://")):
            continue
        if kind is None:
            kind = "vllm" if "vllm" in url.lower() else "mlx_lm"
        name = "vLLM Metal" if kind == "vllm" else "MLX Metal"
        out.append({"name": name, "kind": kind, "base_url": url, "pid": None,
                    "command": None})
    return out


def providers(force: bool = False) -> list[dict]:
    """All non-oMLX OpenAI-compatible servers, cached for a few seconds."""
    global _cache
    now = time.time()
    with _lock:
        if not force and _cache[1] is not None and now - _cache[0] < CACHE_SECONDS:
            return _cache[1]

    targets = _discover_processes()
    seen = {item["base_url"] for item in targets}
    for item in _configured():
        if item["base_url"] not in seen:
            seen.add(item["base_url"])
            targets.append(item)

    result = []
    for target in targets:
        try:
            result.append(_probe(
                target["name"], target["kind"], target["base_url"],
                target.get("pid"), target.get("command"),
            ))
        except Exception as error:  # never let a probe break the API
            result.append({
                "id": "%s-%s" % (target["kind"], target["base_url"].rsplit(":", 1)[-1]),
                "name": target["name"],
                "kind": target["kind"],
                "base_url": target["base_url"],
                "available": False,
                "authenticated": None,
                "error": "%s: %s" % (type(error).__name__, error),
                "version": None,
                "active_model": None,
                "loaded_models": [],
                "models": [],
                "uptime_s": None,
                "process": None,
                "totals": {},
                "memory": {},
                "notes": None,
                "instances": [],
            })
    result = _collapse_duplicates(result)
    with _lock:
        _cache = (now, result)
    return result


def _collapse_duplicates(providers: list[dict]) -> list[dict]:
    """One entry per kind+model, noting extra ports instead of repeating them."""
    groups: dict[tuple, list[dict]] = {}
    order: list[tuple] = []
    for provider in providers:
        key = (provider.get("kind"), provider.get("active_model") or provider.get("base_url"))
        if key not in groups:
            groups[key] = []
            order.append(key)
        groups[key].append(provider)

    collapsed = []
    for key in order:
        group = groups[key]
        if len(group) == 1:
            provider = group[0]
            provider.setdefault("instances", [])
            collapsed.append(provider)
            continue
        group.sort(key=lambda item: (
            not item.get("available"),
            item.get("uptime_s") if item.get("uptime_s") is not None else 10**9,
        ))
        kept = group[0]
        kept["instances"] = [item["base_url"] for item in group]
        collapsed.append(kept)
    return collapsed


def omlx_provider(status: dict) -> dict:
    """Normalise the oMLX status into the provider shape used by the UI."""
    return {
        "id": "omlx",
        "name": "oMLX",
        "kind": "omlx",
        "base_url": status.get("base_url"),
        "available": status.get("available"),
        "authenticated": status.get("authenticated"),
        "error": status.get("error"),
        "version": status.get("version"),
        "active_model": status.get("active_model"),
        "loaded_models": status.get("loaded_models") or [],
        "models": status.get("loaded_models") or [],
        "uptime_s": status.get("uptime_s"),
        "process": None,
        "totals": status.get("totals") or {},
        "memory": status.get("memory") or {},
        "notes": None,
        "instances": [],
    }


def models_for(provider: dict) -> list[dict]:
    """Tag the /v1/models entries with their provider for the merged list."""
    items = []
    seen = set()
    for model_id in provider.get("models") or []:
        if model_id in seen:
            continue
        seen.add(model_id)
        items.append({
            "id": model_id,
            "display_name": None,
            "loaded": model_id == provider.get("active_model"),
            "is_loading": False,
            "is_default": False,
            "is_hidden": False,
            "is_favorite": False,
            "is_helper": False,
            "engine_type": provider.get("kind"),
            "model_type": provider.get("kind"),
            "actual_size": None,
            "actual_size_formatted": None,
            "estimated_size": None,
            "estimated_size_formatted": None,
            "context_length": None,
            "source_repo_id": None,
            "pinned": False,
            "provider": provider.get("name"),
            "provider_kind": provider.get("kind"),
            "provider_id": provider.get("id"),
        })
    return items
