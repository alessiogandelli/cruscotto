"""Prometheus metrics from the local vLLM servers, sampled on the collector tick.

vLLM (and therefore vLLM Metal) exposes `/metrics` in Prometheus text format:
aggregate counters, gauges and histograms labelled only by `model_name`. There is
no client identity and no request id in that payload, so this module can say how
fast the engine generates, how deep the queue is and how much KV cache it holds;
it cannot say who generated a given token. What it can add on the "who" side is a
snapshot of the local processes that hold an established connection to the port,
read from `lsof` with no root.

Values are computed by differencing two scrapes, not by trusting the counters:
`…_total` are monotonic and reset when the server restarts, so a reset yields
`None` instead of a negative rate. Histograms are cumulative too, so a percentile
comes from the delta between the oldest sample inside the window and the newest.

Nothing here is invented. A family the server does not export stays `None`, and a
failed scrape keeps the last numbers with their age, flagged as stale.
"""

from __future__ import annotations

import math
import re
import subprocess
import threading
import time
from collections import deque
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen

import inference

SCRAPE_TIMEOUT = 1.2
TARGET_REFRESH = 30.0
WINDOW_SECONDS = 300
MAX_SNAPSHOTS = 240
CLIENTS_TTL = 3.0
MAX_BODY = 4 * 1024 * 1024

# Family names as exported by vLLM, without the `vllm:` prefix and without the
# `_total` suffix that prometheus_client appends to counters.
GAUGES = (
    "num_requests_running", "num_requests_waiting", "kv_cache_usage_perc",
)
COUNTERS = (
    "prompt_tokens", "generation_tokens", "request_success",
    "prefix_cache_queries", "prefix_cache_hits", "num_preemptions",
)
HISTOGRAMS = (
    "time_to_first_token_seconds", "inter_token_latency_seconds",
    "e2e_request_latency_seconds", "request_queue_time_seconds",
    "request_time_per_output_token_seconds",
)

_SAMPLE_RE = re.compile(r"^([A-Za-z_:][A-Za-z0-9_:]*)(?:\{(.*)\})?\s+(\S+)\s*$")
_LABEL_RE = re.compile(r'([A-Za-z_][A-Za-z0-9_]*)="((?:[^"\\]|\\.)*)"')

_lock = threading.Lock()
_state = {}
_targets = []
_targets_at = 0.0
_clients_cache = {}


class _State:
    """What we remember about one server: its scrapes and the last error."""

    __slots__ = ("samples", "error")

    def __init__(self):
        self.samples = deque(maxlen=MAX_SNAPSHOTS)
        self.error = None


def _run(command, timeout=2.5):
    try:
        done = subprocess.run(command, capture_output=True, text=True, timeout=timeout,
                              check=False)
        return done.stdout if done.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def _labels(text):
    return {name: value.replace('\\"', '"').replace("\\\\", "\\")
            for name, value in _LABEL_RE.findall(text or "")}


def parse(text):
    """Split a Prometheus payload into scalar series and grouped histograms."""
    scalars = {}
    histograms = {}

    def entry_for(base, labels):
        key = (base, tuple(sorted(labels.items())))
        found = histograms.get(key)
        if found is None:
            found = histograms[key] = {"labels": labels, "buckets": {}, "count": 0.0, "sum": 0.0}
        return found

    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        match = _SAMPLE_RE.match(line)
        if not match:
            continue
        name, raw_labels, raw_value = match.groups()
        try:
            value = float(raw_value)
        except ValueError:
            continue
        if math.isnan(value):
            continue
        labels = _labels(raw_labels)

        if name.endswith("_bucket"):
            base = name[: -len("_bucket")]
            bound = labels.pop("le", None)
            try:
                bound = float(bound)
            except (TypeError, ValueError):
                continue
            entry_for(base, labels)["buckets"][bound] = value
        elif name.endswith("_count") or name.endswith("_sum"):
            suffix = "_count" if name.endswith("_count") else "_sum"
            base = name[: -len(suffix)]
            key = (base, tuple(sorted(labels.items())))
            if key not in histograms:
                continue  # not a histogram we saw buckets for
            if suffix == "_count":
                histograms[key]["count"] = value
            else:
                histograms[key]["sum"] = value
        else:
            scalars.setdefault(name, []).append({"labels": labels, "value": value})

    return scalars, histograms


def _normalise(name):
    for prefix in ("vllm:", "vllm_"):
        if name.startswith(prefix):
            return name[len(prefix):]
    return name


def _series(scalars):
    """Index by base name; counters keep working whether or not `_total` is there."""
    out = {}
    trailing = {}
    for name, entries in scalars.items():
        base = _normalise(name)
        if base.endswith("_total"):
            trailing.setdefault(base[: -len("_total")], []).extend(entries)
        else:
            out.setdefault(base, []).extend(entries)
    for base, entries in trailing.items():
        if base not in out:
            out[base] = entries
    return out


def _value(series, name, mode="sum"):
    entries = series.get(name)
    if not entries:
        return None
    values = [entry["value"] for entry in entries]
    return max(values) if mode == "max" else sum(values)


def _merge(groups):
    buckets, count, total = {}, 0.0, 0.0
    for group in groups:
        for bound, value in group["buckets"].items():
            buckets[bound] = buckets.get(bound, 0.0) + value
        count += group["count"]
        total += group["sum"]
    if not buckets:
        return None
    return {"buckets": buckets, "count": count, "sum": total}


def _scrape_snapshot(text, ts):
    scalars, histograms = parse(text)
    series = _series(scalars)
    counters = {name: _value(series, name) for name in COUNTERS}
    # Requests add up across data-parallel engines; a cache ratio does not.
    gauges = {name: _value(series, name) for name in GAUGES}
    gauges["kv_cache_usage_perc"] = _value(series, "kv_cache_usage_perc", "max")
    merged = {}
    for name in HISTOGRAMS:
        groups = [group for (base, _), group in histograms.items()
                  if _normalise(base) == name]
        if groups:
            value = _merge(groups)
            if value:
                merged[name] = value
    return {"ts": ts, "counters": counters, "gauges": gauges, "histograms": merged}


def _get(url):
    request = Request(url, headers={"Accept": "text/plain"})
    with urlopen(request, timeout=SCRAPE_TIMEOUT) as response:
        return response.read(MAX_BODY).decode("utf-8", "replace")


def _scrape(base_url):
    try:
        text = _get(base_url.rstrip("/") + "/metrics")
        # The counters are a snapshot taken while the response was read: date the
        # sample here, not at the start of the collector tick, or a slow measure
        # elsewhere in the loop would bend every rate computed from it.
        snapshot = _scrape_snapshot(text, time.time())
        if not any(value is not None for value in snapshot["gauges"].values()):
            raise ValueError("no vLLM metrics in /metrics")
    except HTTPError as error:
        message = "HTTP %s from /metrics" % error.code
    except (URLError, OSError, ValueError) as error:
        message = str(getattr(error, "reason", error)) or type(error).__name__
    else:
        message = None

    with _lock:
        state = _state.setdefault(base_url, _State())
        if message:
            state.error = message
        else:
            state.error = None
            state.samples.append(snapshot)
    return state


def tick(now=None):
    """Scrape every known vLLM server once. Called from the collector loop."""
    global _targets, _targets_at
    now = time.time() if now is None else now
    if now - _targets_at >= TARGET_REFRESH:
        _targets_at = now
        try:
            # Keep scraping a server that stopped answering /v1/models: its last
            # numbers stay visible with their age instead of blinking out.
            targets = [provider["base_url"] for provider in inference.providers()
                       if provider.get("kind") == "vllm"]
        except Exception:  # discovery must never break the sampler
            targets = []
        _targets = targets
        with _lock:
            for base_url in list(_state):
                if base_url not in targets:
                    del _state[base_url]
    for base_url in _targets:
        _scrape(base_url)


def _base_sample(samples, cutoff):
    for sample in reversed(samples):
        if sample["ts"] <= cutoff:
            return sample
    return samples[0]


def _rate(latest, base, key):
    if base is None:
        return None
    elapsed = latest["ts"] - base["ts"]
    if elapsed < 1:
        return None
    before = base["counters"].get(key)
    now = latest["counters"].get(key)
    if before is None or now is None or now < before:
        return None  # counter reset: the server restarted
    return (now - before) / elapsed


def _quantile(buckets, fraction):
    total = buckets.get(float("inf"))
    if not total or total <= 0:
        return None
    target = fraction * total
    previous_bound, previous_count = 0.0, 0.0
    for bound in sorted(buckets):
        count = buckets[bound]
        if count >= target:
            if math.isinf(bound):
                return previous_bound
            if count == previous_count:
                return bound
            span = (target - previous_count) / (count - previous_count)
            return previous_bound + (bound - previous_bound) * span
        previous_bound, previous_count = bound, count
    return previous_bound


def _histogram_delta(latest, base, name):
    current = latest["histograms"].get(name)
    if not current:
        return None
    before = (base or {}).get("histograms", {}).get(name)
    if not before:
        return current
    buckets = {}
    for bound, value in current["buckets"].items():
        earlier = before["buckets"].get(bound, 0.0)
        if value < earlier:
            return None  # reset
        buckets[bound] = value - earlier
    return {"buckets": buckets, "count": current["count"], "sum": current["sum"]}


def _summary(base_url, now):
    with _lock:
        state = _state.get(base_url)
        samples = list(state.samples) if state else []
        error = state.error if state else None

    summary = {
        "available": bool(samples),
        "error": error,
        "scraped_at": int(samples[-1]["ts"] * 1000) if samples else None,
        "age_s": round(now - samples[-1]["ts"], 1) if samples else None,
        "window_s": WINDOW_SECONDS,
    }
    for key in ("running", "waiting", "kv_cache_perc", "generation_tps", "prompt_tps",
                "total_tps", "generation_tps_avg", "prompt_tps_avg", "requests_per_s",
                "ttft_ms_p50", "ttft_ms_p95", "itl_ms_p50", "itl_ms_p95",
                "tpot_ms_p50", "tpot_ms_p95",
                "e2e_s_p50", "e2e_s_p95", "queue_s_p95", "prefix_cache_hit_perc",
                "preemptions", "prompt_tokens", "generation_tokens", "requests_total"):
        summary[key] = None
    if not samples:
        return summary

    latest = samples[-1]
    recent = _base_sample(samples, latest["ts"] - 15)
    window = _base_sample(samples, latest["ts"] - WINDOW_SECONDS)

    running = latest["gauges"].get("num_requests_running")
    waiting = latest["gauges"].get("num_requests_waiting")
    if running is not None:
        summary["running"] = int(running)
    if waiting is not None:
        summary["waiting"] = int(waiting)

    cache = latest["gauges"].get("kv_cache_usage_perc")
    if cache is not None:
        # vLLM exports a fraction in most versions and a percentage in some;
        # normalise to percent instead of guessing from the panel.
        summary["kv_cache_perc"] = round(cache * 100 if cache <= 1.0 else cache, 1)

    prompt_rate = _rate(latest, recent, "prompt_tokens")
    generation_rate = _rate(latest, recent, "generation_tokens")
    summary["prompt_tps"] = round(prompt_rate, 1) if prompt_rate is not None else None
    summary["generation_tps"] = round(generation_rate, 1) if generation_rate is not None else None
    if prompt_rate is not None or generation_rate is not None:
        summary["total_tps"] = round((prompt_rate or 0) + (generation_rate or 0), 1)

    prompt_avg = _rate(latest, window, "prompt_tokens")
    generation_avg = _rate(latest, window, "generation_tokens")
    summary["prompt_tps_avg"] = round(prompt_avg, 1) if prompt_avg is not None else None
    summary["generation_tps_avg"] = round(generation_avg, 1) if generation_avg is not None else None

    success_rate = _rate(latest, recent, "request_success")
    summary["requests_per_s"] = round(success_rate, 2) if success_rate is not None else None

    queries = latest["counters"].get("prefix_cache_queries")
    hits = latest["counters"].get("prefix_cache_hits")
    base_queries = window["counters"].get("prefix_cache_queries")
    base_hits = window["counters"].get("prefix_cache_hits")
    if None not in (queries, hits, base_queries, base_hits) and queries >= base_queries and hits >= base_hits:
        asked = queries - base_queries
        if asked > 0:
            summary["prefix_cache_hit_perc"] = round((hits - base_hits) / asked * 100, 1)

    for name, key in (("time_to_first_token_seconds", "ttft"),
                      ("inter_token_latency_seconds", "itl"),
                      ("request_time_per_output_token_seconds", "tpot")):
        delta = _histogram_delta(latest, window, name)
        if not delta:
            continue
        p50 = _quantile(delta["buckets"], 0.5)
        p95 = _quantile(delta["buckets"], 0.95)
        if p50 is not None:
            summary[key + "_ms_p50"] = round(p50 * 1000, 1)
        if p95 is not None:
            summary[key + "_ms_p95"] = round(p95 * 1000, 1)

    for name, key in (("e2e_request_latency_seconds", "e2e"),
                      ("request_queue_time_seconds", "queue")):
        delta = _histogram_delta(latest, window, name)
        if not delta:
            continue
        if key == "queue":
            p95 = _quantile(delta["buckets"], 0.95)
            if p95 is not None:
                summary["queue_s_p95"] = round(p95, 3)
        else:
            p50 = _quantile(delta["buckets"], 0.5)
            p95 = _quantile(delta["buckets"], 0.95)
            if p50 is not None:
                summary["e2e_s_p50"] = round(p50, 2)
            if p95 is not None:
                summary["e2e_s_p95"] = round(p95, 2)

    counters = latest["counters"]
    for name, key in (("num_preemptions", "preemptions"),
                      ("prompt_tokens", "prompt_tokens"),
                      ("generation_tokens", "generation_tokens"),
                      ("request_success", "requests_total")):
        value = counters.get(name)
        if value is not None:
            summary[key] = int(value)
    return summary


def snapshot(base_url):
    """Latest summary for one server, cheap enough for every API call."""
    return _summary((base_url or "").rstrip("/"), time.time())


def _port(base_url):
    match = re.search(r":(\d+)(?:/|$)", base_url or "")
    return int(match.group(1)) if match else None


def _clients(port):
    output = _run(["lsof", "-nP", "-iTCP:%d" % port, "-sTCP:ESTABLISHED"])
    found = {}
    for line in output.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 9:
            continue
        command, pid, user = parts[0], parts[1], parts[2]
        # macOS lsof appends the state: "127.0.0.1:5010->127.0.0.1:8000 (ESTABLISHED)",
        # so the endpoint is not the last field.
        endpoint = next((part for part in parts if "->" in part), "")
        local, _, remote = endpoint.partition("->")
        if not remote or not remote.endswith(":%d" % port) or local.endswith(":%d" % port):
            continue  # that row is the server side, not the client
        try:
            pid = int(pid)
        except ValueError:
            continue
        entry = found.setdefault((pid, command), {
            "pid": pid, "command": command, "user": user, "connections": 0,
        })
        entry["connections"] += 1
    return sorted(found.values(), key=lambda item: (-item["connections"], item["command"]))


def clients(port):
    """Processes with a live connection to `port`, or [] when lsof cannot tell."""
    if not port:
        return []
    now = time.time()
    with _lock:
        hit = _clients_cache.get(port)
    if hit and now - hit[0] < CLIENTS_TTL:
        return hit[1]
    try:
        result = _clients(port)
    except Exception:
        result = []
    with _lock:
        _clients_cache[port] = (now, result)
    return result


def attach(provider):
    """Add `engine` and `clients` to a provider dict from inference.py."""
    base_url = (provider.get("base_url") or "").rstrip("/")
    if provider.get("kind") == "vllm":
        engine = snapshot(base_url)
        if engine["available"] is False and not engine.get("error"):
            engine["error"] = provider.get("error") or "No /metrics data yet"
        provider["engine"] = engine
    else:
        provider["engine"] = {
            "available": False,
            "error": "This server does not expose a /metrics endpoint",
            "scraped_at": None,
        }
    port = _port(base_url)
    provider["clients"] = clients(port) if provider.get("available") else []
    return provider
