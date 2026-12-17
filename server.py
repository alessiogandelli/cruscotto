"""HTTP server for cruscotto-b: JSON API + static dashboard, standard library only.

Endpoints:
  GET  /api/now                 -> latest snapshot (live metrics + top processes)
  GET  /api/history?seconds=    -> downsampled series for the charts
  GET  /api/info                -> machine description
  GET  /api/processes           -> full process list (sort, search, filter)
  GET  /api/process/<pid>       -> process detail
  GET  /api/services            -> detected launchd / brew / process services
  GET  /api/network             -> interfaces, Tailscale, TCP connections
  GET  /api/traffic?seconds=    -> per-destination egress from nettop counters
  GET  /api/storage             -> volumes, disk, swap
  GET  /api/diagnostics?seconds=-> peaks, events, process samples at peaks
  GET  /api/ai/status           -> oMLX + local OpenAI-compatible servers
  GET  /api/ai/models           -> installed and served models, tagged by provider
  GET  /api/ai/usage?range=     -> oMLX usage history
  POST /api/ai/chat             -> streaming chat proxy (SSE)
  GET  /download/<file>         -> app releases for the client updater
  GET  /                        -> the dashboard in web/
"""
import argparse
import json
import os
import re
import socket
import sys
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ai
import collector
import inference
import services
import traffic
import vllm_metrics

HERE = os.path.dirname(os.path.abspath(__file__))
WEB_DIR = os.path.join(HERE, "web")
RELEASE_DIR = os.path.join(HERE, "mac", "dist", "release")

HISTORY_FIELDS = [
    "cpu_user", "cpu_sys", "cpu_busy", "cpu_idle", "load1", "load5", "load15",
    "cpu_temp", "gpu_temp", "power_wall", "power_cpu", "power_gpu", "power_ram",
    "fan_rpm", "fan_max", "gpu_usage_pct", "gpu_mem_used",
    "ram_used", "mem_total", "mem_free", "mem_active", "mem_inactive", "mem_wired",
    "mem_compressed", "mem_pressure", "pressure_level",
    "mem_model", "mem_agents", "mem_system", "mem_app", "mem_other", "mem_unattributed",
    "swap_total", "swap_used",
    "disk_total", "disk_used", "disk_free", "disk_io_mbs",
    "net_in_rate", "net_out_rate", "pcpu_avg", "ecpu_avg", "uptime_s", "battery_pct",
]
MAX_POINTS = 600

_cache_lock = threading.Lock()
_cache = {}

COLLECTOR = None
INFO = {}
TRAFFIC = None


def cached(key, ttl, producer):
    now = time.time()
    with _cache_lock:
        hit = _cache.get(key)
        if hit and now - hit[0] < ttl:
            return hit[1]
    value = producer()
    with _cache_lock:
        _cache[key] = (now, value)
    return value


def downsample(rows, points):
    """Keep at most `points` evenly spaced rows, always including the last one."""
    if len(rows) > points:
        step = len(rows) / points
        picked = [rows[int(i * step)] for i in range(points - 1)] + [rows[-1]]
    else:
        picked = rows
    series = {"ts": [row["ts"] for row in picked]}
    for field in HISTORY_FIELDS:
        series[field] = [row.get(field) for row in picked]
    return series


def _int_param(query, name, default, minimum=None, maximum=None):
    try:
        value = int(query.get(name, [str(default)])[0])
    except (TypeError, ValueError):
        return default
    if minimum is not None:
        value = max(value, minimum)
    if maximum is not None:
        value = min(value, maximum)
    return value


RELEASE_TYPES = {
    ".zip": "application/zip",
    ".json": "application/json; charset=utf-8",
    ".sh": "text/plain; charset=utf-8",
    ".txt": "text/plain; charset=utf-8",
}


def release_type(path):
    return RELEASE_TYPES.get(os.path.splitext(path)[1], "application/octet-stream")


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=WEB_DIR, **kwargs)

    def log_message(self, fmt, *args):  # only failures, one line each
        if args and str(args[1])[0] in "45":
            sys.stderr.write("%s %s\n" % (self.address_string(), fmt % args))

    def send_json(self, obj, status=200):
        body = json.dumps(obj, default=str).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def download(self, path):
        """Serve the app releases written by mac/scripts/release.sh.

        Only bare file names are allowed: no subdirectories, no dotfiles and no
        traversal out of RELEASE_DIR. The directory is git-ignored, so build
        artifacts never enter the repository.
        """
        target = self.release_file(path)
        if target is None:
            return self.send_json({"error": "not found"}, 404)
        try:
            with open(target, "rb") as handle:
                body = handle.read()
        except OSError as error:
            return self.send_json({"error": str(error)}, 500)
        self.send_response(200)
        self.send_header("Content-Type", release_type(target))
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_HEAD(self):
        url = urlparse(self.path)
        if url.path.startswith("/download/"):
            target = self.release_file(url.path)
            if target is None:
                return self.send_json({"error": "not found"}, 404)
            self.send_response(200)
            self.send_header("Content-Type", release_type(target))
            self.send_header("Content-Length", str(os.path.getsize(target)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        return super().do_HEAD()

    @staticmethod
    def release_file(path):
        name = path[len("/download/"):]
        if not name or "/" in name or name.startswith("."):
            return None
        target = os.path.join(RELEASE_DIR, name)
        return target if os.path.isfile(target) else None

    # -- routes ------------------------------------------------------------

    def do_GET(self):
        url = urlparse(self.path)
        query = parse_qs(url.query)
        try:
            if url.path == "/api/now":
                return self.send_json(COLLECTOR.now())
            if url.path == "/api/history":
                return self.history(query)
            if url.path == "/api/info":
                return self.send_json(INFO)
            if url.path == "/api/processes":
                return self.processes(query)
            if url.path.startswith("/api/process/"):
                return self.process_detail(url.path)
            if url.path == "/api/services":
                return self.send_json(services.status())
            if url.path == "/api/network":
                return self.network()
            if url.path == "/api/traffic":
                seconds = _int_param(query, "seconds", 1800, 60, traffic.HISTORY_SECONDS)
                return self.send_json(TRAFFIC.snapshot(seconds) if TRAFFIC else {"available": False})
            if url.path == "/api/storage":
                return self.storage()
            if url.path == "/api/diagnostics":
                seconds = _int_param(query, "seconds", 1800, 60, collector.HISTORY_SECONDS)
                return self.send_json(cached(("diagnostics", seconds), 4,
                                             lambda: COLLECTOR.diagnostics(seconds)))
            if url.path == "/api/ai/status":
                status = dict(ai.status())
                status["providers"] = [inference.omlx_provider(status)] + [
                    vllm_metrics.attach(provider) for provider in inference.providers()
                ]
                return self.send_json(status)
            if url.path == "/api/ai/models":
                result = dict(ai.models())
                merged = [
                    dict(model, provider="oMLX", provider_kind="omlx", provider_id="omlx")
                    for model in result.get("models") or []
                ]
                for provider in inference.providers():
                    merged.extend(inference.models_for(provider))
                result["models"] = merged
                return self.send_json(result)
            if url.path == "/api/ai/usage":
                range_name = (query.get("range", ["today"])[0] or "today")
                return self.send_json(ai.usage(range_name))
            if url.path.startswith("/download/"):
                return self.download(url.path)
            if url.path.startswith("/api/"):
                return self.send_json({"error": "unknown endpoint"}, 404)
            return super().do_GET()
        except (BrokenPipeError, ConnectionResetError):
            pass  # the browser closed the connection, nothing to report
        except Exception as error:
            self.send_json({"error": f"{type(error).__name__}: {error}"}, 500)

    def do_POST(self):
        url = urlparse(self.path)
        if url.path != "/api/ai/chat":
            return self.send_json({"error": "unknown endpoint"}, 404)
        try:
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0:
                return self.send_json({"error": "empty request body"}, 400)
            if length > 512 * 1024:
                return self.send_json({"error": "request body too large"}, 413)
            try:
                payload = json.loads(self.rfile.read(length).decode("utf-8", "replace"))
            except ValueError:
                return self.send_json({"error": "invalid JSON"}, 400)
            if not isinstance(payload, dict):
                return self.send_json({"error": "invalid request"}, 400)
            mode = payload.get("mode")
            if mode not in ("chat", "diagnose", "explain"):
                mode = "chat"
            focus = payload.get("focus") if isinstance(payload.get("focus"), dict) else None
            seconds = int(payload.get("range_seconds") or 1800)
            seconds = min(max(seconds, 60), collector.HISTORY_SECONDS)
            context, context_text = ai.build_context(COLLECTOR, INFO, mode, focus, seconds, traffic=TRAFFIC)
            response, model = ai.prepare_chat(payload, context_text, mode)
        except ai.AIError as error:
            return self.send_json({"error": str(error)}, 502 if not error.code or error.code >= 500 else error.code)
        except Exception as error:
            return self.send_json({"error": f"{type(error).__name__}: {error}"}, 500)

        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.send_header("X-Accel-Buffering", "no")
            self.send_header("X-Cruscotto-Model", model or "")
            self.send_header("X-Cruscotto-Mode", mode)
            self.end_headers()
            self.close_connection = True
            self.wfile.write(b": connected\n\n")
            self.wfile.flush()
            for line in response:
                if not line:
                    continue
                self.wfile.write(line)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass
        except socket.timeout:
            try:
                self.wfile.write(b'data: {"error": "The model stopped responding (timeout)."}\n\n')
                self.wfile.flush()
            except Exception:
                pass
        except Exception as error:
            try:
                self.wfile.write(('data: ' + json.dumps({"error": f"{type(error).__name__}: {error}"}) + "\n\n").encode())
                self.wfile.flush()
            except Exception:
                pass
        finally:
            try:
                response.close()
            except Exception:
                pass

    # -- handlers ----------------------------------------------------------

    def history(self, query):
        try:
            seconds = int(query.get("seconds", ["1800"])[0])
        except ValueError:
            return self.send_json({"error": "seconds must be an integer"}, 400)
        seconds = min(max(seconds, 10), collector.HISTORY_SECONDS)
        rows = COLLECTOR.history(seconds)
        return self.send_json({"interval": COLLECTOR.interval,
                               "oldest_ts": COLLECTOR.oldest_ts(),
                               "series": downsample(rows, MAX_POINTS)})

    def processes(self, query):
        result = cached("processes", 2, collector.process_list)
        query_text = (query.get("q", [""])[0] or "").strip().lower()
        category = (query.get("category", [""])[0] or "").strip()
        sort = (query.get("sort", ["cpu"])[0] or "cpu").strip()
        order = (query.get("order", [""])[0] or "").strip().lower()
        limit = _int_param(query, "limit", 250, 1, 1000)
        offset = _int_param(query, "offset", 0, 0)

        key = {
            "cpu": "cpu_pct", "memory": "bytes", "mem": "bytes", "rss": "bytes",
            "name": "name", "pid": "pid", "user": "user", "state": "state",
            "category": "category", "started": "elapsed_s", "elapsed": "elapsed_s",
        }.get(sort, "cpu_pct")

        rows = result
        if category:
            rows = [row for row in rows if row.get("category") == category]
        if query_text:
            rows = [row for row in rows
                    if query_text in (row.get("name") or "").lower()
                    or query_text in (row.get("user") or "").lower()
                    or query_text in (row.get("path") or "").lower()]

        if not order:
            order = "asc" if key in ("name", "user", "state", "category") else "desc"
        reverse = order != "asc"
        valued = [row for row in rows if row.get(key) is not None]
        missing = [row for row in rows if row.get(key) is None]
        # Empty values always sort last, in both directions.
        valued.sort(key=lambda row: row.get(key), reverse=reverse)
        rows = valued + missing
        total = len(rows)
        page = rows[offset:offset + limit]
        return self.send_json({
            "processes": page,
            "total": total,
            "offset": offset,
            "limit": limit,
            "sort": sort,
            "order": order,
            "categories": collector.process_categories(),
            "generated_at": int(time.time() * 1000),
        })

    def process_detail(self, path):
        match = re.match(r"^/api/process/(\d+)$", path)
        if not match:
            return self.send_json({"error": "invalid pid"}, 400)
        pid = int(match.group(1))
        detail = cached(("process", pid), 2, lambda: collector.process_detail(pid))
        if not detail:
            return self.send_json({"error": "process not found"}, 404)
        return self.send_json(detail)

    def network(self):
        detail = collector.network_detail()
        sample = (COLLECTOR.now().get("sample") or {})
        detail["rates"] = {
            "in_bps": sample.get("net_in_rate"),
            "out_bps": sample.get("net_out_rate"),
            "in_total": sample.get("net_in"),
            "out_total": sample.get("net_out"),
        }
        return self.send_json(detail)

    def storage(self):
        sample = (COLLECTOR.now().get("sample") or {})
        return self.send_json({
            "volumes": sample.get("volumes") or [],
            "disk_total": sample.get("disk_total"),
            "disk_used": sample.get("disk_used"),
            "disk_free": sample.get("disk_free"),
            "disk_io_mbs": sample.get("disk_io_mbs"),
            "swap_total": sample.get("swap_total"),
            "swap_used": sample.get("swap_used"),
            "generated_at": int(time.time() * 1000),
        })


def main():
    parser = argparse.ArgumentParser(description="cruscotto-b server")
    parser.add_argument("--host", default="127.0.0.1", help="address to listen on")
    parser.add_argument("--port", type=int, default=8766)
    parser.add_argument("--interval", type=int, default=collector.SAMPLE_INTERVAL)
    args = parser.parse_args()

    global COLLECTOR, INFO, TRAFFIC
    INFO = collector.machine_info()
    COLLECTOR = collector.Collector(args.interval)
    COLLECTOR.start()
    TRAFFIC = traffic.TrafficMonitor()
    TRAFFIC.start()

    try:
        server = ThreadingHTTPServer((args.host, args.port), Handler)
    except OSError as error:
        sys.exit(f"Cannot listen on {args.host}:{args.port}: {error}")
    print(f"cruscotto-b on http://{args.host}:{args.port}/  (sampling every {args.interval}s)", flush=True)
    print(f"history: {COLLECTOR.history_store.directory}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
