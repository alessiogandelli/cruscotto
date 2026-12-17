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
  GET  /api/ai/providers        -> chat providers for the Playground (oMLX, local, optional OpenAI)
  GET  /api/ai/playground/models-> providers, model metadata and machine memory for the Model Manager
  POST /api/ai/models/load      -> load one oMLX model into memory
  POST /api/ai/models/unload    -> unload one oMLX model from memory
  POST /api/ai/chat             -> streaming Copilot chat proxy with machine context (SSE)
  POST /api/ai/playground/chat  -> streaming plain chat proxy, no machine context (SSE)
  GET  /api/images/status       -> image-studio job status through the local proxy
  GET  /api/images/models       -> image models available in image-studio
  GET  /api/images/gallery      -> generated images with proxy URLs
  GET  /api/images/file/<name>  -> image bytes from image-studio
  GET  /api/images/preview/<job>/<name> -> live preview bytes from image-studio
  POST /api/images/generate     -> start a generation in image-studio
  POST /api/images/cancel       -> cancel the running generation
  POST /api/images/delete       -> delete one generated image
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
from urllib.parse import parse_qs, unquote, urlparse

HERE = os.path.dirname(os.path.abspath(__file__))


def _load_dotenv(path):
    """Load KEY=VALUE lines from .env without overriding the real environment."""
    if not os.path.isfile(path):
        return
    try:
        with open(path, "r", encoding="utf-8") as handle:
            for raw in handle:
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                if line.startswith("export "):
                    line = line[len("export "):].strip()
                key, sep, value = line.partition("=")
                key = key.strip()
                if not sep or not key or key in os.environ:
                    continue
                value = value.strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
                    value = value[1:-1]
                os.environ[key] = value
    except OSError:
        pass


_load_dotenv(os.path.join(HERE, ".env"))
sys.path.insert(0, HERE)
import ai
import chat
import collector
import images
import inference
import providers
import services
import traffic
import vllm_metrics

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
            if url.path == "/api/ai/providers":
                return self.send_json({
                    "providers": providers.providers(),
                    "generated_at": int(time.time() * 1000),
                })
            if url.path == "/api/ai/playground/models":
                snapshot = (COLLECTOR.now().get("sample") or {}) if COLLECTOR else {}
                return self.send_json(providers.chat_catalog(INFO, snapshot))
            if url.path == "/api/images/status":
                return self.send_json(images.status())
            if url.path == "/api/images/models":
                return self.send_json(images.models())
            if url.path == "/api/images/gallery":
                return self.send_json(images.gallery())
            if url.path.startswith("/api/images/file/"):
                content_type, body = images.asset(unquote(url.path[len("/api/images/file/"):]))
                return self.send_bytes(content_type, body)
            if url.path.startswith("/api/images/preview/"):
                rest = url.path[len("/api/images/preview/"):]
                parts = rest.split("/", 1)
                if len(parts) != 2:
                    return self.send_json({"error": "invalid preview path"}, 400)
                content_type, body = images.preview(unquote(parts[0]), unquote(parts[1]))
                return self.send_bytes(content_type, body)
            if url.path.startswith("/download/"):
                return self.download(url.path)
            if url.path.startswith("/api/"):
                return self.send_json({"error": "unknown endpoint"}, 404)
            return super().do_GET()
        except images.ImageEngineError as error:
            self.send_json({"error": str(error)}, error.code or 502)
        except (BrokenPipeError, ConnectionResetError):
            pass  # the browser closed the connection, nothing to report
        except Exception as error:
            self.send_json({"error": f"{type(error).__name__}: {error}"}, 500)

    def send_bytes(self, content_type, body):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def read_payload(self, limit=512 * 1024, allow_empty=False):
        """Read one JSON object body or send the matching error response."""
        try:
            length = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            length = 0
        if length <= 0:
            if allow_empty:
                return {}
            self.send_json({"error": "empty request body"}, 400)
            return None
        if length > limit:
            self.send_json({"error": "request body too large"}, 413)
            return None
        try:
            payload = json.loads(self.rfile.read(length).decode("utf-8", "replace"))
        except ValueError:
            self.send_json({"error": "invalid JSON"}, 400)
            return None
        if not isinstance(payload, dict):
            self.send_json({"error": "invalid request"}, 400)
            return None
        return payload

    def do_POST(self):
        url = urlparse(self.path)
        path = url.path
        try:
            if path == "/api/ai/chat":
                return self.post_copilot_chat()
            if path == "/api/ai/playground/chat":
                return self.post_playground_chat()
            if path in ("/api/ai/models/load", "/api/ai/models/unload"):
                payload = self.read_payload(limit=16 * 1024)
                if payload is None:
                    return
                provider_id = str(payload.get("provider") or "omlx")
                if provider_id != "omlx":
                    raise ai.AIError("Only oMLX supports manual load/unload; %s is managed by its own process." % provider_id, 400)
                model_id = str(payload.get("model") or "").strip()
                if not model_id:
                    raise ai.AIError("model is required", 400)
                if path.endswith("/load"):
                    result = ai.load_model(model_id)
                else:
                    result = ai.unload_model(model_id)
                return self.send_json({"ok": True, "provider": "omlx", "model": model_id, "result": result})
            if path == "/api/images/generate":
                payload = self.read_payload(limit=64 * 1024)
                if payload is None:
                    return
                return self.send_json(images.generate(payload))
            if path == "/api/images/cancel":
                payload = self.read_payload(limit=4096, allow_empty=True)
                if payload is None:
                    return
                return self.send_json(images.cancel())
            if path == "/api/images/delete":
                payload = self.read_payload(limit=4096)
                if payload is None:
                    return
                return self.send_json(images.delete(payload.get("name")))
            return self.send_json({"error": "unknown endpoint"}, 404)
        except ai.AIError as error:
            return self.send_json({"error": str(error)}, 502 if not error.code or error.code >= 500 else error.code)
        except images.ImageEngineError as error:
            return self.send_json({"error": str(error)}, error.code or 502)
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as error:
            return self.send_json({"error": f"{type(error).__name__}: {error}"}, 500)

    def post_copilot_chat(self):
        payload = self.read_payload()
        if payload is None:
            return
        mode = payload.get("mode")
        if mode not in ("chat", "diagnose", "explain"):
            mode = "chat"
        focus = payload.get("focus") if isinstance(payload.get("focus"), dict) else None
        seconds = int(payload.get("range_seconds") or 1800)
        seconds = min(max(seconds, 60), collector.HISTORY_SECONDS)
        context, context_text = ai.build_context(COLLECTOR, INFO, mode, focus, seconds, traffic=TRAFFIC)
        response, model = ai.prepare_chat(payload, context_text, mode)
        self.relay_stream(response, {
            "X-Cruscotto-Model": model or "",
            "X-Cruscotto-Mode": mode,
        })

    def post_playground_chat(self):
        payload = self.read_payload()
        if payload is None:
            return
        response, info = chat.prepare_playground_chat(payload)
        self.relay_stream(response, {
            "X-Cruscotto-Model": info.get("model") or "",
            "X-Cruscotto-Provider": info.get("provider") or "",
        })

    def relay_stream(self, response, headers):
        """Relay an upstream OpenAI-style SSE stream to the client."""
        try:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.send_header("X-Accel-Buffering", "no")
            for key, value in (headers or {}).items():
                self.send_header(key, value)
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
