"""Discover the services that actually run on this machine.

Only standard-library tools are used: launchctl, brew services, lsof,
tailscale and ps. Anything that cannot be detected is simply not listed;
nothing is guessed. Results are cached briefly because the collector asks
for them on every sample.
"""
import json
import os
import re
import shutil
import subprocess
import threading
import time

import tailscale_cli

CACHE_SECONDS = 8
PROCESS_CACHE_SECONDS = 5
PORT_CACHE_SECONDS = 8
BREW_CACHE_SECONDS = 120
TAILSCALE_CACHE_SECONDS = 15

TAILSCALE = tailscale_cli.command()
LSOF = shutil.which("lsof")
BREW = shutil.which("brew")

# Friendly names for the non-Apple launchd agents installed on this machine.
LABEL_NAMES = {
    "ai.hermes.gateway": "Hermes gateway",
    "com.minicruscotto.server": "minicruscotto",
    "com.ovocraft.backup": "Ovocraft backup",
    "com.ovocraft.maps": "Ovocraft maps",
    "com.ovocraft.telegram-bot": "Ovocraft Telegram bot",
    "com.ovocraft.webapp": "Ovocraft web app",
    "com.openssh.ssh-agent": "SSH agent",
    "sh.brew.tailscale": "Tailscale daemon",
}

_lock = threading.Lock()
_cache = (0.0, None)
_process_cache = (0.0, None)
_port_cache = (0.0, None)
_brew_cache = (0.0, None)
_tailscale_cache = (0.0, None)
_state_since = {}
_last_seen = {}


def _run(args, timeout=6):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout).stdout
    except Exception:
        return ""


def _num(text):
    try:
        return float(str(text).strip().replace(",", "."))
    except (TypeError, ValueError):
        return None


def _seconds(text):
    """ps etime -> seconds ('03:28', '1-02:03:04')."""
    if not text:
        return None
    text = text.strip()
    days = 0
    if "-" in text:
        day_part, _, text = text.partition("-")
        days = int(day_part) if day_part.isdigit() else 0
    parts = text.split(":")
    try:
        parts = [int(p) for p in parts]
    except ValueError:
        return None
    if len(parts) == 3:
        hours, minutes, seconds = parts
    elif len(parts) == 2:
        hours, minutes, seconds = 0, parts[0], parts[1]
    elif len(parts) == 1:
        hours, minutes, seconds = 0, 0, parts[0]
    else:
        return None
    return days * 86400 + hours * 3600 + minutes * 60 + seconds


def _processes():
    """pid -> {pid, cpu_pct, rss, elapsed_s, command} for every process."""
    global _process_cache
    now = time.time()
    if _process_cache[1] is not None and now - _process_cache[0] < PROCESS_CACHE_SECONDS:
        return _process_cache[1]
    out = _run(["ps", "-Axo", "pid,pcpu,rss,etime,comm"])
    rows = {}
    for line in out.splitlines()[1:]:
        parts = line.strip().split(None, 4)
        if len(parts) < 5:
            continue
        pid, cpu, rss = _num(parts[0]), _num(parts[1]), _num(parts[2])
        if pid is None or cpu is None or rss is None:
            continue
        rows[int(pid)] = {
            "pid": int(pid),
            "cpu_pct": cpu,
            "rss": int(rss) * 1024,
            "elapsed_s": _seconds(parts[3]),
            "command": parts[4],
        }
    _process_cache = (now, rows)
    return rows


def _ports():
    """TCP listening port -> pid, visible to the current user."""
    global _port_cache
    now = time.time()
    if _port_cache[1] is not None and now - _port_cache[0] < PORT_CACHE_SECONDS:
        return _port_cache[1]
    mapping = {}
    if not LSOF:
        _port_cache = (now, mapping)
        return mapping
    out = _run([LSOF, "-nP", "-iTCP", "-sTCP:LISTEN", "-F", "pn"], timeout=5)
    pid = None
    for line in out.splitlines():
        if line.startswith("p") and line[1:].isdigit():
            pid = int(line[1:])
        elif line.startswith("n") and ":" in line:
            port = line.rsplit(":", 1)[-1]
            if port.isdigit() and pid is not None:
                mapping.setdefault(int(port), pid)
    _port_cache = (now, mapping)
    return mapping


def _launchctl():
    rows = []
    for line in _run(["launchctl", "list"]).splitlines()[1:]:
        parts = line.split(None, 2)
        if len(parts) < 3:
            continue
        pid = int(parts[0]) if parts[0].isdigit() else None
        code = None
        try:
            code = int(parts[1])
        except ValueError:
            pass
        rows.append({"pid": pid, "code": code, "label": parts[2].strip()})
    return rows


def _brew_services():
    global _brew_cache
    now = time.time()
    if _brew_cache[1] is not None and now - _brew_cache[0] < BREW_CACHE_SECONDS:
        return _brew_cache[1]
    rows = {}
    if BREW:
        for line in _run([BREW, "services", "list"], timeout=10).splitlines()[1:]:
            parts = line.split()
            if len(parts) >= 2:
                rows[parts[0]] = parts[1]
    _brew_cache = (now, rows)
    return rows


def _tailscale():
    global _tailscale_cache
    now = time.time()
    if _tailscale_cache[1] is not None and now - _tailscale_cache[0] < TAILSCALE_CACHE_SECONDS:
        return _tailscale_cache[1]
    data = {}
    if TAILSCALE:
        out = _run([TAILSCALE, "status", "--json"], timeout=5)
        try:
            raw = json.loads(out)
            if isinstance(raw, dict) and raw.get("BackendState") is not None:
                peers = list((raw.get("Peer") or {}).values())
                data = {
                    "available": True,
                    "backend_state": raw.get("BackendState"),
                    "version": raw.get("Version"),
                    "self_online": (raw.get("Self") or {}).get("Online"),
                    "self_ip": ((raw.get("Self") or {}).get("TailscaleIPs") or [None])[0],
                    "dns_name": (raw.get("Self") or {}).get("DNSName"),
                    "tailnet": (raw.get("CurrentTailnet") or {}).get("Name"),
                    "magic_dns": (raw.get("CurrentTailnet") or {}).get("MagicDNSSuffix"),
                    "peers_total": len(peers),
                    "peers_online": sum(1 for p in peers if p.get("Online")),
                }
        except (ValueError, TypeError):
            data = {}
    _tailscale_cache = (now, data)
    return data


def _prettify(label):
    name = LABEL_NAMES.get(label)
    if name:
        return name
    cleaned = re.sub(r"^com\.|^ai\.|^sh\.brew\.", "", label)
    cleaned = cleaned.replace(".", " ").replace("-", " ").replace("_", " ")
    return " ".join(part.capitalize() for part in cleaned.split())


def _resources(pid, processes):
    row = processes.get(pid) if pid else None
    if not row:
        return None, None, None
    return row["cpu_pct"], row["rss"], row["elapsed_s"]


def _observe(identifier, status, now):
    """Return the timestamp of the last observed status change, or None."""
    previous = _last_seen.get(identifier)
    _last_seen[identifier] = status
    if previous is None:
        _state_since.setdefault(identifier, None)
        return None
    if previous != status:
        _state_since[identifier] = now
        return now
    return _state_since.get(identifier)


def _make_service(identifier, name, status, detail, source, now,
                  pid=None, processes=None, extra=None):
    cpu, mem, uptime = _resources(pid, processes or {})
    service = {
        "id": identifier,
        "name": name,
        "status": status,
        "detail": detail or "",
        "source": source,
        "pid": pid,
        "cpu_pct": cpu,
        "mem_bytes": mem,
        "uptime_s": uptime,
        "last_change_ts": _observe(identifier, status, now),
    }
    if extra:
        service.update(extra)
    return service


def _build():
    now = time.time()
    processes = _processes()
    ports = _ports()
    tailscale = _tailscale()
    brew = _brew_services()
    items = []
    seen = set()

    # oMLX: the local inference API.
    omlx_pid = ports.get(8000)
    if omlx_pid is None:
        for pid, row in processes.items():
            if os.path.basename(row["command"]) == "omlx-server":
                omlx_pid = pid
                break
    if omlx_pid is not None or os.path.exists(os.path.expanduser("~/.omlx")):
        items.append(_make_service(
            "omlx", "oMLX", "running" if omlx_pid else "stopped",
            "Local inference API on :8000" if omlx_pid else "API not listening on :8000",
            "process", now, pid=omlx_pid, processes=processes))
    seen.add("omlx")

    # Splash: the MLX engine used by oMLX.
    splash_pids = set()
    if ports.get(51526):
        splash_pids.add(ports[51526])
    for pid, row in processes.items():
        if row["command"].endswith("/engine/splash"):
            splash_pids.add(pid)
    splash_pid = ports.get(51526) or (min(splash_pids) if splash_pids else None)
    if splash_pids:
        cpu = sum(processes[p]["cpu_pct"] for p in splash_pids if p in processes)
        mem = sum(processes[p]["rss"] for p in splash_pids if p in processes)
        uptime = processes.get(splash_pid, {}).get("elapsed_s") if splash_pid else None
        item = _make_service(
            "splash", "Splash engine", "running",
            "MLX inference engine · %d process%s" % (len(splash_pids), "" if len(splash_pids) == 1 else "es"),
            "process", now, pid=splash_pid, processes=processes)
        item.update(cpu_pct=round(cpu, 1), mem_bytes=mem, uptime_s=uptime)
        items.append(item)
    seen.add("splash")

    # Tailscale, when the CLI is available.
    if tailscale.get("available"):
        state = tailscale.get("backend_state")
        status = "running" if state == "Running" else ("stopped" if state in ("Stopped", "NoState") else "warning")
        detail_bits = []
        if tailscale.get("tailnet"):
            detail_bits.append(tailscale["tailnet"])
        if tailscale.get("self_ip"):
            detail_bits.append(tailscale["self_ip"])
        if tailscale.get("peers_total"):
            detail_bits.append("%d/%d peers online" % (tailscale.get("peers_online", 0), tailscale["peers_total"]))
        if tailscale.get("version"):
            detail_bits.append("v" + tailscale["version"].split("-")[0])
        items.append(_make_service(
            "tailscale", "Tailscale", status, " · ".join(detail_bits), "tailscale", now,
            extra={"tailscale_state": state}))
        seen.add("tailscale")

    # Non-Apple launchd agents.
    for row in _launchctl():
        label = row["label"]
        if label.startswith("com.apple.") or label.startswith("application."):
            continue
        if label in seen:
            continue
        seen.add(label)
        if row["pid"]:
            status = "running"
            detail = "launchd agent"
        elif row["code"] not in (None, 0):
            status = "error"
            detail = "launchd exited with code %s" % row["code"]
        else:
            status = "stopped"
            detail = "loaded, not running"
        items.append(_make_service(
            label, _prettify(label), status, detail, "launchd", now,
            pid=row["pid"], processes=processes))

    # Homebrew services that are not already represented.
    for name, state in brew.items():
        if name in seen:
            continue
        seen.add(name)
        status = {"started": "running", "none": "stopped", "error": "error"}.get(state, "warning")
        items.append(_make_service(
            "brew:" + name, name, status, "Homebrew service · %s" % state, "brew", now))

    order = {"running": 0, "warning": 1, "error": 2, "stopped": 3, "unknown": 4}
    items.sort(key=lambda s: (order.get(s["status"], 5), s["name"].lower()))
    return {
        "services": items,
        "generated_at": int(now * 1000),
        "counts": {
            key: sum(1 for s in items if s["status"] == key)
            for key in ("running", "warning", "error", "stopped")
        },
    }


def status():
    """Cached list of detected services."""
    global _cache
    now = time.time()
    with _lock:
        if _cache[1] is not None and now - _cache[0] < CACHE_SECONDS:
            return _cache[1]
        result = _build()
        _cache = (now, result)
        return result


if __name__ == "__main__":
    print(json.dumps(status(), indent=2, ensure_ascii=False))
