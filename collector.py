"""System metrics for macOS, read only through command-line tools.

Everything here comes from macmon, top, vm_stat, sysctl, netstat, iostat, ps,
footprint, df, ifconfig, lsof and tailscale. There is no ctypes, no root and no
third-party Python package, so a failing tool can never crash the process: it
only leaves a value empty (None) and gets listed in the "errors" dictionary.

Each measure_* function returns a flat dict of numbers (bytes, percent, watts,
celsius). Collector.sample() joins them into one snapshot.
"""
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
from collections import deque

import history_store
import services
import tailscale_cli
import vllm_metrics

SAMPLE_INTERVAL = 5
HISTORY_SECONDS = 24 * 3600
FOOTPRINT_PROCESSES = 40  # processes read with `footprint` (the largest by RSS)
FOOTPRINT_TTL = 30
PROCESS_HISTORY_INTERVAL = 30
EVENT_MAX = 500

MACMON = shutil.which("macmon")
HOME = os.path.expanduser("~")

# How processes are grouped in the RAM map. Order matters: first match wins.
CATEGORY_ORDER = ["modello", "agenti", "sistema", "app"]
CATEGORY_LABEL = {"modello": "AI model", "agenti": "Coding agent",
                  "sistema": "System", "app": "Apps and others", "other": "Other processes",
                  "unattributed": "Kernel and cache"}
AGENT_NAMES = {"opencode", "pi", "hermes", "claude", "codex", "gemini", "cursor"}
MODEL_NAMES = {"splash", "omlx-server"}
PRESSURE_LEVEL = {0: "normal", 1: "warning", 2: "critical"}

_UNITS = {"": 1, "B": 1, "K": 1024, "M": 1024 ** 2, "G": 1024 ** 3, "T": 1024 ** 4, "P": 1024 ** 5}

_footprint_cache = {}
_footprint_lock = threading.Lock()
_hardware_ports_cache = (0, {})
_tailscale_cache = (0, None)
_connection_cache = (0, None)


def _run(args, timeout=6):
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=timeout).stdout
    except Exception:
        return ""


def _num(text):
    """'244,56' or '3.5' -> float; None when it is not a number."""
    try:
        return float(str(text).strip().replace(",", "."))
    except (TypeError, ValueError):
        return None


def _size(text):
    """'1024,00M', '4.5G', '700K', '224 MB' -> bytes."""
    match = re.match(r"^\s*([\d.,]+)\s*([KMGTPE]?)(?:B)?\s*$", text or "")
    if not match:
        return None
    value = _num(match.group(1))
    if value is None:
        return None
    return int(value * _UNITS[match.group(2).upper()])


def _last(pattern, text):
    """Last regex match in text (top prints one block per sample)."""
    found = re.findall(pattern, text)
    return found[-1] if found else None


def _sysctl(name):
    return _run(["sysctl", "-n", name]).strip()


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
        parts = [int(part) for part in parts]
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
    """All processes as (pid, rss_bytes, user, full path), largest first."""
    rows = []
    for line in _run(["ps", "-Axo", "pid,rss,user,comm"]).splitlines()[1:]:
        parts = line.strip().split(None, 3)
        if len(parts) < 4:
            continue
        pid, rss = _num(parts[0]), _num(parts[1])
        if pid is None or rss is None:
            continue
        rows.append((int(pid), int(rss) * 1024, parts[2], parts[3]))
    rows.sort(key=lambda row: -row[1])
    return rows


def category_of(name, user, path):
    lowered, name = path.lower(), name.lower()
    if name in MODEL_NAMES or "/cellar/splash/" in lowered or lowered.startswith(HOME.lower() + "/.omlx"):
        return "modello"
    if name in AGENT_NAMES or "/.hermes/" in lowered or "/.orca" in lowered or "orca-remote" in lowered:
        return "agenti"
    if user == "root" or user.startswith("_") or lowered.startswith(("/system/", "/usr/", "/library/apple/")):
        return "sistema"
    return "app"


def _footprint(pid, ttl=FOOTPRINT_TTL):
    """Real memory of a process, including graphics memory that RSS hides."""
    now = time.time()
    with _footprint_lock:
        cached = _footprint_cache.get(pid)
        if cached and now - cached[0] < ttl:
            return cached[1]
    out = _run(["footprint", str(pid)], timeout=4)
    match = re.search(r"Footprint:\s+([\d.,]+)\s*([KMGT]?B)", out)
    value = _size(match.group(1) + match.group(2)) if match else None
    with _footprint_lock:
        _footprint_cache[pid] = (now, value)
        if len(_footprint_cache) > 300:
            stale = [key for key, (at, _) in _footprint_cache.items() if now - at > 120]
            for key in stale:
                _footprint_cache.pop(key, None)
    return value


def machine_info():
    """Static description of the machine, from sysctl and one macmon call."""
    mem = _num(_sysctl("hw.memsize"))
    cores = _num(_sysctl("hw.ncpu"))
    info = {
        "hostname": socket.gethostname(),
        "model": _sysctl("hw.model"),
        "cpu": _sysctl("machdep.cpu.brand_string"),
        "cores": int(cores) if cores else None,
        "mem_total": int(mem) if mem else None,
        "macos": _run(["sw_vers", "-productVersion"]).strip(),
        "kernel": _run(["uname", "-r"]).strip(),
        "cpu_tiers": [],
        "macmon": bool(MACMON),
    }
    out = _run([MACMON, "pipe", "-s", "1", "-i", "200", "--soc-info"], timeout=4) if MACMON else ""
    lines = [line for line in out.splitlines() if line.startswith("{")]
    try:
        soc = json.loads(lines[-1])["soc"]
        info["cpu_tiers"] = [{"label": tier["label"], "cores": tier["cores"]}
                             for tier in soc.get("cpu_tiers", [])]
    except (ValueError, KeyError, IndexError, TypeError):
        pass
    return info


def measure_macmon():
    """Temperature, power, fans, per-core CPU and GPU usage from macmon."""
    if not MACMON:
        raise RuntimeError("macmon is not installed (brew install macmon)")
    out = _run([MACMON, "pipe", "-s", "1", "-i", "200"], timeout=4)
    lines = [line for line in out.splitlines() if line.startswith("{")]
    try:
        sample = json.loads(lines[-1])
    except (ValueError, IndexError):
        return {}

    temp = sample.get("temp") or {}
    memory = sample.get("memory") or {}
    fans = [fan for fan in sample.get("fans") or [] if fan.get("rpm") is not None]
    fan = max(fans, key=lambda f: f["rpm"]) if fans else None
    wall = sample.get("dc_in_power")
    if wall is None:
        wall = sample.get("sys_power")
    result = {
        "cpu_temp": _num(temp.get("cpu_temp_avg")),
        "gpu_temp": _num(temp.get("gpu_temp_avg")),
        "power_wall": _num(wall),
        "power_cpu": _num(sample.get("cpu_power")),
        "power_gpu": _num(sample.get("gpu_power")),
        "power_ram": _num(sample.get("ram_power")),
        "fan_rpm": fan["rpm"] if fan else None,
        "fan_max": fan.get("max_rpm") if fan else None,
        "gpu_mem_used": sample.get("gpu_mem_in_use"),
        "gpu_usage_pct": _num(sample.get("gpu_scaled_ratio")),
        "ram_used": memory.get("ram_usage"),
        "pressure_level": memory.get("pressure_level"),
    }
    result["gpu_usage_pct"] = round(result["gpu_usage_pct"] * 100, 1) if result["gpu_usage_pct"] is not None else None
    for key in ("power_wall", "power_cpu", "power_gpu", "power_ram", "cpu_temp", "gpu_temp"):
        if result[key] is not None:
            result[key] = round(result[key], 1)

    cores = []
    for key in ("ecpu", "pcpu"):
        for core in sample.get(key + "_cores") or []:
            ratio = _num(core.get("active_ratio"))
            freq = _num(core.get("freq_mhz"))
            cores.append({"tier": key[0].upper(), "id": core.get("core_id"),
                          "pct": round(ratio * 100, 1) if ratio is not None else None,
                          "freq_mhz": int(freq) if freq else None})
    result["cores"] = cores
    return result


def measure_cpu():
    # The first sample top prints is computed since boot, so ask for two
    # samples one second apart and keep the second.
    out = _run(["top", "-l", "2", "-s", "1", "-n", "0"])
    cpu = _last(r"CPU usage: ([\d.,]+)% user, ([\d.,]+)% sys, ([\d.,]+)% idle", out)
    load = _last(r"Load Avg: ([\d.,]+), ([\d.,]+), ([\d.,]+)", out)
    result = {}
    if cpu:
        user, sys_, idle = (_num(x) for x in cpu)
        if None not in (user, sys_, idle):
            result.update(cpu_user=user, cpu_sys=sys_, cpu_idle=idle)
    if load:
        one, five, fifteen = (_num(x) for x in load)
        if None not in (one, five, fifteen):
            result.update(load1=one, load5=five, load15=fifteen)
    return result


def measure_memory():
    """RAM by vm_stat category, in bytes."""
    out = _run(["vm_stat"])
    page_match = re.search(r"page size of (\d+) bytes", out)
    pages = {name.replace(" ", "_"): int(count)
             for name, count in re.findall(r"^Pages ([a-z ]+):\s+(\d+)\.", out, re.M)}
    if not page_match or not pages or not mem_total:
        return {}
    page = int(page_match.group(1))
    get = lambda key: pages.get(key, 0) * page
    total = mem_total
    free = get("free") + get("speculative")
    return {
        "mem_total": total,
        "mem_free": free,
        "mem_active": get("active"),
        "mem_inactive": get("inactive"),
        "mem_wired": get("wired_down"),
        # RAM actually held by the compressor (the "stored_in" figure is the
        # larger size before compression and is already part of the other rows).
        "mem_compressed": get("occupied_by_compressor"),
    }


def measure_memory_map():
    """What occupies the RAM: processes grouped by category, plus a model name."""
    groups = {key: 0 for key in CATEGORY_ORDER}
    processes = []
    model = None
    rows = _processes()
    for index, (pid, rss, user, path) in enumerate(rows):
        name = os.path.basename(path)
        category = category_of(name, user, path)
        footprint = _footprint(pid) if index < FOOTPRINT_PROCESSES else None
        size = footprint if footprint is not None else rss
        groups[category] += size
        if index >= FOOTPRINT_PROCESSES:
            continue
        processes.append({"pid": pid, "name": name, "user": user, "category": category,
                          "bytes": size, "measured": "footprint" if footprint is not None else "rss"})
        if category == "modello" and model is None:
            command = _run(["ps", "-ww", "-o", "command=", "-p", str(pid)])
            match = (re.search(r"--model\s+(\S+)", command)
                     or re.search(r"--cache-dir\s+(\S+)", command))
            if match:  # strip folders and the trailing revision hash: "Name-4bit-449c5c4d" -> "Name-4bit"
                model = re.sub(r"-[0-9a-f]{8,}$", "", match.group(1).rsplit("/", 1)[-1])
    return {"processes": processes, "groups": groups,
            "other": sum(row[1] for row in rows[FOOTPRINT_PROCESSES:]),
            "model": {"name": model, "bytes": groups["modello"]} if model else None}


def measure_swap():
    match = re.search(r"total = (\S+)\s+used = (\S+)\s+free", _sysctl("vm.swapusage"))
    if not match:
        return {}
    total, used = _size(match.group(1)), _size(match.group(2))
    if total is None or used is None:
        return {}
    return {"swap_total": total, "swap_used": used}


def _volumes():
    """Mounted APFS volumes as {mount, label, total, used, free, percent}."""
    out = _run(["df", "-k"])
    volumes = []
    for line in out.splitlines()[1:]:
        parts = line.split(None, 8)
        if len(parts) < 9:
            continue
        filesystem, blocks, used, avail = parts[0], _num(parts[1]), _num(parts[2]), _num(parts[3])
        mount = parts[8].strip()
        if None in (blocks, used, avail):
            continue
        if not (mount == "/" or mount == "/System/Volumes/Data" or mount.startswith("/Volumes/")):
            continue
        if filesystem.startswith("devfs") or not mount:
            continue
        total = int(blocks * 1024)
        used_bytes = int(used * 1024)
        free_bytes = int(avail * 1024)
        if mount == "/System/Volumes/Data":
            label = "Data"
        elif mount == "/":
            label = "System"
        else:
            label = os.path.basename(mount) or mount
        volumes.append({
            "mount": mount,
            "label": label,
            "total": total,
            "used": used_bytes,
            "free": free_bytes,
            "percent": round(used_bytes / total * 100, 1) if total else None,
        })
    order = {"/System/Volumes/Data": 0, "/": 1}
    volumes.sort(key=lambda v: order.get(v["mount"], 2))
    return volumes


def measure_disk():
    volumes = _volumes()
    data = next((v for v in volumes if v["mount"] == "/System/Volumes/Data"), None)
    root = next((v for v in volumes if v["mount"] == "/"), None)
    chosen = data or root
    if chosen:
        return {
            "disk_total": chosen["total"],
            "disk_used": chosen["used"],
            "disk_free": chosen["free"],
            "volumes": volumes,
        }
    try:
        usage = shutil.disk_usage("/")
    except OSError:
        return {}
    return {"disk_total": usage.total, "disk_used": usage.used, "disk_free": usage.free,
            "volumes": volumes}


def measure_network():
    """Cumulative bytes in and out of the physical interfaces."""
    lines = _run(["netstat", "-ib"]).splitlines()
    if not lines:
        return {}
    # Rows end with: Ipkts Ierrs Ibytes Opkts Oerrs Obytes [Coll]. Counting from
    # the end avoids guessing whether a MAC address column is present.
    width = 7 if "Coll" in lines[0].split() else 6
    skipped = ("lo", "gif", "stf", "utun", "awdl", "llw", "ap", "bridge", "anpi")
    total_in = total_out = 0
    seen = set()
    for line in lines[1:]:
        parts = line.split()
        if len(parts) < width or not any(p.startswith("<Link#") for p in parts):
            continue
        name = parts[0]
        if name.startswith(skipped) or name in seen:
            continue
        tail = [_num(p) for p in parts[-width:]]
        if None in tail:
            continue
        total_in += tail[2]
        total_out += tail[5]
        seen.add(name)
    if not seen:
        return {}
    return {"net_in": int(total_in), "net_out": int(total_out)}


def _hardware_ports():
    """en0 -> 'Ethernet' etc, from networksetup (no root required)."""
    global _hardware_ports_cache
    now = time.time()
    if now - _hardware_ports_cache[0] < 300:
        return _hardware_ports_cache[1]
    mapping = {}
    port = None
    for line in _run(["networksetup", "-listallhardwareports"]).splitlines():
        line = line.strip()
        if line.startswith("Hardware Port:"):
            port = line.split(":", 1)[1].strip()
        elif line.startswith("Device:") and port:
            mapping[line.split(":", 1)[1].strip()] = port
            port = None
    _hardware_ports_cache = (now, mapping)
    return mapping


def measure_interfaces():
    """Active and physical interfaces with address, status and hardware kind."""
    ports = _hardware_ports()
    blocks = []
    current = None
    for line in _run(["ifconfig", "-a"]).splitlines():
        if line and not line[0].isspace():
            match = re.match(r"^([^\s:]+):", line)
            current = {"name": match.group(1) if match else None, "lines": [line]} if match else None
            if current:
                blocks.append(current)
        elif current:
            current["lines"].append(line.strip())
    rows = []
    for block in blocks:
        name = block["name"]
        if not (re.match(r"^en\d+$", name) or re.match(r"^utun\d+$", name)):
            continue
        text = "\n".join(block["lines"])
        status = re.search(r"status:\s+(\w+)", text)
        inet = re.search(r"\binet\s+(\d+\.\d+\.\d+\.\d+)", text)
        inet6 = re.search(r"\binet6\s+([0-9a-f:]+)", text, re.I)
        if name.startswith("utun") and not (inet and inet.group(1).startswith("100.")):
            continue
        rows.append({
            "name": name,
            "kind": ports.get(name) or ("Tailscale" if name.startswith("utun") else "Network"),
            "status": status.group(1) if status else ("active" if inet else "unknown"),
            "inet": inet.group(1) if inet else None,
            "inet6": inet6.group(1) if inet6 else None,
            "loopback": False,
        })
    return rows


def _tailscale():
    """Tailscale state and peers, cached for 15 s."""
    global _tailscale_cache
    now = time.time()
    if _tailscale_cache[1] is not None and now - _tailscale_cache[0] < 15:
        return _tailscale_cache[1]
    command = tailscale_cli.command()
    data = {"available": False}
    if command:
        try:
            raw = json.loads(_run(command + ["status", "--json"], timeout=5) or "{}")
        except ValueError:
            raw = {}
        if isinstance(raw, dict) and raw.get("BackendState") is not None:
            self_data = raw.get("Self") or {}
            peers = []
            for peer in (raw.get("Peer") or {}).values():
                peers.append({
                    "hostname": peer.get("HostName"),
                    "os": peer.get("OS"),
                    "online": bool(peer.get("Online")),
                    "active": bool(peer.get("Active")),
                    "ip": (peer.get("TailscaleIPs") or [None])[0],
                    "relay": peer.get("Relay"),
                    "exit_node": bool(peer.get("ExitNode")),
                    "last_seen": peer.get("LastSeen"),
                })
            peers.sort(key=lambda p: (not p["online"], p["hostname"] or ""))
            data = {
                "available": True,
                "backend_state": raw.get("BackendState"),
                "version": raw.get("Version"),
                "online": bool(self_data.get("Online")),
                "ip": (self_data.get("TailscaleIPs") or [None])[0],
                "dns_name": self_data.get("DNSName"),
                "tailnet": (raw.get("CurrentTailnet") or {}).get("Name"),
                "magic_dns": (raw.get("CurrentTailnet") or {}).get("MagicDNSSuffix"),
                "relay": self_data.get("Relay"),
                "peers_total": len(peers),
                "peers_online": sum(1 for p in peers if p["online"]),
                "peers": peers[:20],
            }
    _tailscale_cache = (now, data)
    return data


def measure_connections():
    """TCP sockets visible to the current user, cached for 15 s."""
    global _connection_cache
    now = time.time()
    if _connection_cache[1] is not None and now - _connection_cache[0] < 15:
        return _connection_cache[1]
    lsof = shutil.which("lsof")
    result = {"available": False, "established": None, "listening": None}
    if lsof:
        established = _run([lsof, "-nP", "-iTCP", "-sTCP:ESTABLISHED"], timeout=6)
        listening = _run([lsof, "-nP", "-iTCP", "-sTCP:LISTEN"], timeout=6)
        result = {
            "available": True,
            "established": max(0, len(established.splitlines()) - 1),
            "listening": max(0, len(listening.splitlines()) - 1),
            "note": "Visible to the current user only",
        }
    _connection_cache = (now, result)
    return result


def network_detail():
    return {"interfaces": measure_interfaces(), "tailscale": _tailscale(),
            "connections": measure_connections(), "generated_at": int(time.time() * 1000)}


def measure_disk_io():
    """Disk throughput over the last second, in MB/s (read + write, all disks)."""
    out = _run(["iostat", "-d", "-w", "1", "-c", "2"])
    rows = [line.split() for line in out.splitlines() if line.strip()]
    if len(rows) < 2:
        return {}
    speeds = [_num(x) for x in rows[-1][2::3]]
    speeds = [s for s in speeds if s is not None]
    return {"disk_io_mbs": round(sum(speeds), 2)} if speeds else {}


def measure_uptime():
    match = re.search(r"sec = (\d+)", _sysctl("kern.boottime"))
    if not match:
        return {}
    return {"uptime_s": round(time.time() - int(match.group(1)))}


def measure_power_source():
    out = _run(["pmset", "-g", "batt"])
    source = "AC" if "AC Power" in out else "battery" if "Battery Power" in out else None
    percent = _num(_last(r"(\d+)%;", out))
    return {"power_source": source, "battery_pct": percent}


def measure_processes(limit=10):
    """Top processes by CPU, with live CPU%, resident memory and state."""
    processes = []
    out = _run(["ps", "-Axo", "pid,pcpu,rss,user,state,comm", "-r"])
    for line in out.splitlines()[1:]:
        parts = line.strip().split(None, 5)
        if len(parts) < 6 or len(processes) >= limit:
            break
        pid, cpu, rss = _num(parts[0]), _num(parts[1]), _num(parts[2])
        if pid is None or cpu is None or rss is None:
            continue
        processes.append({"pid": int(pid), "name": os.path.basename(parts[5]), "user": parts[3],
                          "state": parts[4], "cpu_pct": cpu, "bytes": int(rss) * 1024})
    return processes


def process_list():
    """Every process with CPU, memory, user, state and category.

    Footprint is measured only for the 40 largest by RSS (cached), so this is
    cheap enough to call from the API on demand.
    """
    rows = []
    out = _run(["ps", "-Axo", "pid,ppid,pcpu,pmem,rss,vsz,user,state,etime,comm"])
    for line in out.splitlines()[1:]:
        parts = line.strip().split(None, 9)
        if len(parts) < 10:
            continue
        pid, ppid = _num(parts[0]), _num(parts[1])
        cpu, mem_pct, rss, vsz = _num(parts[2]), _num(parts[3]), _num(parts[4]), _num(parts[5])
        if None in (pid, ppid, cpu, mem_pct, rss, vsz):
            continue
        path = parts[9]
        name = os.path.basename(path)
        user = parts[6]
        rows.append({
            "pid": int(pid),
            "ppid": int(ppid),
            "name": name,
            "path": path,
            "user": user,
            "state": parts[7],
            "elapsed_s": _seconds(parts[8]),
            "cpu_pct": cpu,
            "mem_pct": mem_pct,
            "rss": int(rss) * 1024,
            "vsz": int(vsz) * 1024,
            "category": category_of(name, user, path),
        })
    largest = sorted(rows, key=lambda row: -row["rss"])[:FOOTPRINT_PROCESSES]
    for row in largest:
        footprint = _footprint(row["pid"])
        row["bytes"] = footprint if footprint is not None else row["rss"]
        row["measured"] = "footprint" if footprint is not None else "rss"
    for row in rows:
        row.setdefault("bytes", row["rss"])
        row.setdefault("measured", "rss")
    return rows


def process_detail(pid):
    """One process with command line, path, parent, children and listening ports."""
    out = _run(["ps", "-o", "pid=,ppid=,user=,pcpu=,pmem=,rss=,vsz=,state=,etime=", "-p", str(pid)]).strip()
    if not out:
        return None
    fields = out.split(None, 8)
    if len(fields) < 9:
        return None
    command = _run(["ps", "-ww", "-o", "command=", "-p", str(pid)]).strip()
    path = _run(["ps", "-o", "comm=", "-p", str(pid)]).strip()
    elapsed = _seconds(fields[8])
    # ps lstart follows the system locale; derive the start time from etime so
    # the dashboard always gets an ISO timestamp.
    started = _iso((time.time() - elapsed) * 1000) if elapsed is not None else None
    user = fields[2]
    name = os.path.basename(path or command.split(" ", 1)[0] or str(pid))
    children = []
    try:
        for row in process_list():
            if row["ppid"] == int(pid):
                children.append({"pid": row["pid"], "name": row["name"]})
                if len(children) >= 20:
                    break
    except Exception:
        pass
    ports = []
    lsof = shutil.which("lsof")
    if lsof:
        listing = _run([lsof, "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:LISTEN"], timeout=6)
        for line in listing.splitlines()[1:]:
            parts = line.split()
            if parts:
                ports.append(parts[-1])
    footprint = _footprint(int(pid), ttl=2)
    rss = int(_num(fields[5]) or 0) * 1024
    return {
        "pid": int(pid),
        "ppid": int(fields[1]) if fields[1].isdigit() else None,
        "parent": fields[1],
        "name": name,
        "path": path,
        "command": command,
        "user": user,
        "cpu_pct": _num(fields[3]),
        "mem_pct": _num(fields[4]),
        "rss": rss,
        "vsz": int(_num(fields[6]) or 0) * 1024,
        "bytes": footprint if footprint is not None else rss,
        "measured": "footprint" if footprint is not None else "rss",
        "state": fields[7],
        "elapsed_s": elapsed,
        "started": started,
        "category": category_of(name, user, path),
        "children": children,
        "ports": sorted(set(ports))[:20],
        "ports_available": bool(lsof),
    }


def process_categories():
    return [{"id": key, "label": CATEGORY_LABEL[key]} for key in CATEGORY_ORDER]


def _rate(previous, current, elapsed):
    if previous is None or current is None or current < previous or elapsed <= 0:
        return None
    return round((current - previous) / elapsed)


def _cpu_busy(row):
    user, system = row.get("cpu_user"), row.get("cpu_sys")
    if user is None or system is None:
        return None
    return round(user + system, 1)


def _iso(ts_ms):
    if not ts_ms:
        return None
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(ts_ms / 1000))


class Collector(threading.Thread):
    """Samples the system forever and keeps the last 24 hours in memory."""

    def __init__(self, interval=SAMPLE_INTERVAL):
        super().__init__(daemon=True)
        self.interval = interval
        self.rows = deque(maxlen=HISTORY_SECONDS // interval)
        self.process_history = deque(maxlen=HISTORY_SECONDS // PROCESS_HISTORY_INTERVAL)
        self.events = deque(maxlen=EVENT_MAX)
        self.lock = threading.Lock()
        self.latest = None
        self.errors = {}
        self.services = {"services": [], "generated_at": 0, "counts": {}}
        self.started_at = time.time()
        self._previous = None
        self._previous_at = None
        self._last_event = {}
        self._last_errors = set()
        self._prev_services = None
        self._prev_pressure = None
        self._prev_model = None
        self._streaks = {}
        self._last_proc_history = 0
        self._last_prune = 0
        self.history_store = history_store.HistoryStore()
        self._restore_history()

    def _restore_history(self):
        """Reload the last 24 hours from disk before the thread starts."""
        now_ms = int(time.time() * 1000)
        cutoff = now_ms - HISTORY_SECONDS * 1000
        try:
            self.history_store.prune(now_ms)
            restored = self.history_store.load("metrics", cutoff, limit=self.rows.maxlen)
            if restored:
                self.rows.extend(restored)
            processes = self.history_store.load(
                "process", cutoff, limit=self.process_history.maxlen)
            if processes:
                self.process_history.extend(processes)
            events = self.history_store.load("events", cutoff, limit=self.events.maxlen)
            if events:
                self.events.extend(events)
                for event in events:
                    key = event.get("key")
                    if key:
                        self._last_event[key] = event.get("ts", 0)
        except Exception as error:  # never stop the collector for a bad archive
            self.errors["history"] = f"{type(error).__name__}: {error}"

    def oldest_ts(self):
        with self.lock:
            return self.rows[0]["ts"] if self.rows else None

    def run(self):
        while True:
            started = time.time()
            try:
                self._sample(started)
            except Exception as error:  # never let the loop die
                self.errors["collector"] = f"{type(error).__name__}: {error}"
            time.sleep(max(0.5, self.interval - (time.time() - started)))

    def _sample(self, now):
        self.errors = {}
        snap = {"ts": int(now * 1000)}

        # vLLM /metrics first, before the tools that can take a second or two:
        # its rates are differences between scrapes, so the cadence has to be
        # as even as the loop allows.
        try:
            vllm_metrics.tick(now)
        except Exception as error:
            self.errors["motori"] = f"{type(error).__name__}: {error}"

        measures = {
            "sensori": measure_macmon, "cpu": measure_cpu, "memoria": measure_memory,
            "swap": measure_swap, "disco": measure_disk, "rete": measure_network,
            "disco_io": measure_disk_io, "uptime": measure_uptime, "alimentazione": measure_power_source,
            "mappa_ram": measure_memory_map, "processi": measure_processes,
        }
        results = {}
        for name, measure in measures.items():
            try:
                results[name] = measure()
            except Exception as error:
                self.errors[name] = f"{type(error).__name__}: {error}"
                results[name] = {}

        try:
            service_state = services.status()
        except Exception as error:
            service_state = {"services": [], "generated_at": int(now * 1000), "counts": {}}
            self.errors["servizi"] = f"{type(error).__name__}: {error}"

        macmon = results["sensori"]
        snap.update(macmon)
        snap.update(results["cpu"])
        snap.update(results["memoria"])
        snap.update(results["swap"])
        snap.update(results["disco"])
        snap.update(results["uptime"])
        snap.update(results["alimentazione"])

        # "In use" follows macOS's own figure (app memory + wired + compressed);
        # the rest of RAM is file cache and free memory.
        used = macmon.get("ram_used")
        if used is None:
            used = (snap.get("mem_active", 0) + snap.get("mem_inactive", 0)
                    + snap.get("mem_wired", 0) + snap.get("mem_compressed", 0)) or None
        snap["ram_used"] = used
        snap["mem_pressure"] = round(used / snap["mem_total"] * 100, 2) if used and snap.get("mem_total") else None
        snap["cpu_busy"] = _cpu_busy(snap)

        memory_map = results["mappa_ram"]
        groups = memory_map.get("groups", {})
        for field, key in (("mem_model", "modello"), ("mem_agents", "agenti"),
                           ("mem_system", "sistema"), ("mem_app", "app")):
            snap[field] = groups.get(key)
        snap["mem_other"] = memory_map.get("other")
        attributed = sum(v for v in (snap["mem_model"], snap["mem_agents"], snap["mem_system"],
                                     snap["mem_app"], snap["mem_other"]) if v)
        snap["mem_unattributed"] = max(0, used - attributed) if used is not None else None
        snap["ram_processes"] = memory_map.get("processes", [])
        snap["model"] = memory_map.get("model")

        sizes = {p["pid"]: p["bytes"] for p in snap["ram_processes"]}
        cpus = {p["pid"]: p.get("cpu_pct") for p in results["processi"]}
        for process in results["processi"]:
            process["bytes"] = sizes.get(process["pid"], process["bytes"])
        for process in snap["ram_processes"]:
            process["cpu_pct"] = cpus.get(process["pid"])
        snap["processes"] = results["processi"]

        cores = snap.get("cores") or []
        for tier, field in (("P", "pcpu_avg"), ("E", "ecpu_avg")):
            values = [core["pct"] for core in cores if core.get("tier") == tier and core.get("pct") is not None]
            snap[field] = round(sum(values) / len(values), 1) if values else None

        snap.update(results["rete"])
        elapsed = now - self._previous_at if self._previous_at else None
        for key, rate_key in (("net_in", "net_in_rate"), ("net_out", "net_out_rate")):
            previous = self._previous.get(key) if self._previous else None
            snap[rate_key] = _rate(previous, snap.get(key), elapsed)
        snap.update(results["disco_io"])

        self._detect_events(snap, service_state, now)
        self._previous, self._previous_at = snap, now
        self.services = service_state

        if now - self._last_proc_history >= PROCESS_HISTORY_INTERVAL:
            self._last_proc_history = now
            record = {
                "ts": int(now * 1000),
                "cpu": [{"pid": p.get("pid"), "name": p.get("name"),
                         "cpu_pct": p.get("cpu_pct"), "bytes": p.get("bytes")}
                        for p in (snap.get("processes") or [])[:10]],
                "mem": [{"pid": p.get("pid"), "name": p.get("name"),
                         "cpu_pct": p.get("cpu_pct"), "bytes": p.get("bytes")}
                        for p in (snap.get("ram_processes") or [])[:5]],
            }
            self.process_history.append(record)
            self.history_store.append("process", record)

        row = {k: v for k, v in snap.items()
               if k not in ("processes", "ram_processes", "cores", "model", "volumes")}
        with self.lock:
            self.rows.append(row)
            self.latest = snap
        self.history_store.append("metrics", row)

        if now - self._last_prune >= 3600:
            self._last_prune = now
            self.history_store.prune(int(now * 1000))

    def _event(self, key, ts_ms, kind, severity, title, detail, cooldown=300):
        last = self._last_event.get(key, 0)
        if ts_ms - last < cooldown * 1000:
            return
        self._last_event[key] = ts_ms
        event = {
            "ts": ts_ms,
            "key": key,
            "kind": kind,
            "severity": severity,
            "title": title,
            "detail": detail,
        }
        self.events.append(event)
        self.history_store.append("events", event)

    def _detect_events(self, snap, service_state, now):
        ts = snap["ts"]

        pressure = snap.get("pressure_level")
        if self._prev_pressure is not None and pressure is not None and pressure != self._prev_pressure:
            severity = "critical" if pressure >= 2 else "warning" if pressure >= 1 else "info"
            self._event("pressure:%s" % pressure, ts, "memory", severity,
                        "Memory pressure is now %s" % PRESSURE_LEVEL.get(pressure, pressure),
                        "macOS pressure level changed from %s to %s. RAM in use: %.1f%%." % (
                            PRESSURE_LEVEL.get(self._prev_pressure, self._prev_pressure),
                            PRESSURE_LEVEL.get(pressure, pressure),
                            snap.get("mem_pressure") or 0),
                        cooldown=120)
        if pressure is not None:
            self._prev_pressure = pressure

        busy = snap.get("cpu_busy")
        if busy is not None:
            if busy >= 90:
                self._streaks["cpu"] = self._streaks.get("cpu", 0) + 1
                if self._streaks["cpu"] >= 3:
                    top = ", ".join("%s %.0f%%" % (p["name"], p.get("cpu_pct") or 0)
                                    for p in (snap.get("processes") or [])[:3])
                    self._event("cpu", ts, "cpu", "warning", "CPU above 90%",
                                "Sustained CPU load (%.0f%%). Top processes: %s." % (busy, top),
                                cooldown=900)
                    self._streaks["cpu"] = 0
            elif busy < 70:
                self._streaks["cpu"] = 0

        temp = snap.get("cpu_temp")
        if temp is not None:
            if temp >= 95:
                self._streaks["temp"] = self._streaks.get("temp", 0) + 1
                if self._streaks["temp"] >= 2:
                    self._event("temp", ts, "thermal", "critical", "CPU temperature above 95 °C",
                                "CPU die at %.1f °C, fan at %s rpm." % (temp, snap.get("fan_rpm") or "—"),
                                cooldown=900)
                    self._streaks["temp"] = 0
            elif temp < 85:
                self._streaks["temp"] = 0

        total, free = snap.get("disk_total"), snap.get("disk_free")
        if total and free is not None:
            free_pct = free / total * 100
            if free_pct < 10:
                self._event("disk", ts, "storage", "warning", "Disk free space below 10%",
                            "%.1f%% free on the Data volume (%s)." % (
                                free_pct, snap.get("disk_free") and "%.1f GB" % (free / 1024 ** 3)),
                            cooldown=3600)

        swap_total, swap_used = snap.get("swap_total"), snap.get("swap_used")
        if swap_total and swap_used is not None and swap_used / swap_total > 0.8:
            self._event("swap", ts, "memory", "warning", "Swap usage above 80%",
                        "%.1f GB of %.1f GB swap in use." % (swap_used / 1024 ** 3, swap_total / 1024 ** 3),
                        cooldown=1800)

        current_errors = set(self.errors)
        new_errors = current_errors - self._last_errors
        for name in new_errors:
            self._event("error:%s" % name, ts, "collector", "warning",
                        "Collector metric unavailable: %s" % name, self.errors.get(name, ""),
                        cooldown=1800)
        self._last_errors = current_errors

        model = snap.get("model") or {}
        model_name = model.get("name")
        if model_name != self._prev_model:
            if model_name:
                self._event("model:" + model_name, ts, "ai", "info",
                            "Inference model detected: %s" % model_name,
                            "Footprint %s." % ("%.1f GB" % (model.get("bytes", 0) / 1024 ** 3)),
                            cooldown=60)
            elif self._prev_model:
                self._event("model:off", ts, "ai", "info", "No inference model detected",
                            "The model process is no longer running.", cooldown=60)
            self._prev_model = model_name

        if self._prev_services is not None:
            previous = {s["id"]: s["status"] for s in self._prev_services.get("services") or []}
            for service in service_state.get("services") or []:
                old = previous.get(service["id"])
                if old and old != service["status"]:
                    severity = "warning" if service["status"] in ("error", "stopped") else "info"
                    self._event("service:%s:%s" % (service["id"], service["status"]), ts,
                                "service", severity,
                                "%s is now %s" % (service["name"], service["status"]),
                                service.get("detail") or "", cooldown=60)
        self._prev_services = service_state

    def now(self):
        with self.lock:
            latest, count = self.latest, len(self.rows)
        errors = dict(self.errors)
        if self.history_store.error:
            errors["history_store"] = self.history_store.error
        return {"sample": latest, "sample_count": count, "errors": errors,
                "started_at": self.started_at, "interval": self.interval,
                "server_time": int(time.time() * 1000)}

    def history(self, seconds):
        cutoff = (time.time() - seconds) * 1000
        with self.lock:
            return [row for row in self.rows if row["ts"] >= cutoff]

    def services_now(self):
        return self.services

    def events_since(self, seconds):
        cutoff = (time.time() - seconds) * 1000
        with self.lock:
            return [event for event in self.events if event["ts"] >= cutoff]

    def process_samples(self, seconds):
        cutoff = (time.time() - seconds) * 1000
        with self.lock:
            return [row for row in self.process_history if row["ts"] >= cutoff]

    def diagnostics(self, seconds, with_processes=True):
        seconds = min(max(int(seconds), 60), HISTORY_SECONDS)
        rows = self.history(seconds)
        events = self.events_since(seconds)
        samples = self.process_samples(seconds)

        def max_peak(key, label, unit, getter, decimals=1):
            values = [(getter(row), row["ts"]) for row in rows]
            values = [(value, ts) for value, ts in values if isinstance(value, (int, float))]
            if not values:
                return None
            value, ts = max(values, key=lambda item: item[0])
            return {"key": key, "label": label, "unit": unit, "value": round(value, decimals),
                    "ts": ts, "kind": "max"}

        def min_peak(key, label, unit, getter, decimals=1):
            values = [(getter(row), row["ts"]) for row in rows]
            values = [(value, ts) for value, ts in values if isinstance(value, (int, float))]
            if not values:
                return None
            value, ts = min(values, key=lambda item: item[0])
            return {"key": key, "label": label, "unit": unit, "value": round(value, decimals),
                    "ts": ts, "kind": "min"}

        peaks = [
            max_peak("cpu", "Peak CPU", "%", _cpu_busy),
            max_peak("load1", "Peak load (1 min)", "", lambda r: r.get("load1"), 2),
            max_peak("ram", "Peak RAM used", "bytes", lambda r: r.get("ram_used"), 0),
            max_peak("memory_pressure", "Peak memory used", "%", lambda r: r.get("mem_pressure"), 1),
            max_peak("cpu_temp", "Peak CPU temperature", "°C", lambda r: r.get("cpu_temp")),
            max_peak("gpu_temp", "Peak GPU temperature", "°C", lambda r: r.get("gpu_temp")),
            max_peak("power", "Peak wall power", "W", lambda r: r.get("power_wall")),
            max_peak("gpu", "Peak GPU utilization", "%", lambda r: r.get("gpu_usage_pct")),
            max_peak("disk_io", "Peak disk I/O", "MB/s", lambda r: r.get("disk_io_mbs")),
            max_peak("net_in", "Peak download", "B/s", lambda r: r.get("net_in_rate"), 0),
            max_peak("net_out", "Peak upload", "B/s", lambda r: r.get("net_out_rate"), 0),
            min_peak("disk_free", "Lowest disk free", "bytes", lambda r: r.get("disk_free"), 0),
        ]
        peaks = [peak for peak in peaks if peak]

        if with_processes:
            for peak in peaks:
                nearest = None
                best = None
                for sample in samples:
                    distance = abs(sample["ts"] - peak["ts"])
                    if best is None or distance < best:
                        best, nearest = distance, sample
                if nearest and best is not None and best <= 120000:
                    peak["processes"] = {"cpu": nearest.get("cpu"), "mem": nearest.get("mem"),
                                         "ts": nearest.get("ts")}

        return {
            "seconds": seconds,
            "samples": len(rows),
            "start": rows[0]["ts"] if rows else None,
            "end": rows[-1]["ts"] if rows else None,
            "peaks": peaks,
            "events": list(reversed(events)),
            "process_samples": samples if with_processes else [],
        }


mem_total = int(_num(_sysctl("hw.memsize")) or 0)

if __name__ == "__main__":
    info = machine_info()
    collector = Collector()
    collector._sample(time.time())
    snap = collector.now()["sample"]
    snap["errors"] = collector.errors
    snap["info"] = info
    snap["services"] = collector.services_now()
    snap["network"] = network_detail()
    print(json.dumps(snap, indent=1, ensure_ascii=False))
