"""Where traffic goes: per-socket counters from nettop, no root, no capture.

`nettop -m tcp -L 1` prints one CSV snapshot of every TCP socket visible to the
current user: process, local and remote endpoint, connection state and the bytes
counted on each direction of that socket. Nothing is captured or inspected, so
the module can tell you *where* bytes go (endpoint, process, port) but not what
they contain.

The monitor diffs consecutive snapshots to get rates, remembers the first time
each remote endpoint was seen, and keeps one hour of aggregate egress. A
destination appearing for the first time is visible instead of silently normal.
"""
import csv
import ipaddress
import shutil
import subprocess
import threading
import time
from collections import deque

import netinfo

SAMPLE_SECONDS = 8
HISTORY_SECONDS = 3600
MAX_SEEN = 500
MAX_SOCKETS = 300
COMMON_PORTS = {22, 53, 80, 123, 443, 587, 993, 995, 5223, 5228, 8443, 9418}

NETTOP = shutil.which("nettop")

LOCAL_SCOPES = {"local"}
SCOPE_LABEL = {
    "local": "local",
    "tailnet": "tailnet",
    "private": "private",
    "internet": "internet",
    "unknown": "unknown",
}

_COMMON_PORT_LABEL = {
    22: "ssh", 53: "dns", 80: "http", 123: "ntp", 443: "https", 587: "smtp",
    993: "imaps", 995: "pop3s", 5223: "apns", 5228: "fcm", 8443: "https-alt",
    9418: "git",
}


def _run(args, timeout=8):
    try:
        result = subprocess.run(args, capture_output=True, text=True, timeout=timeout)
        return result.stdout or ""
    except Exception:
        return ""


def scope_of(host):
    """Classify an address so the UI can separate LAN noise from internet egress."""
    if not host or host == "*":
        return "unknown"
    try:
        address = ipaddress.ip_address(host.split("%", 1)[0])
    except ValueError:
        return "unknown"
    if address.is_loopback or address.is_unspecified or address.is_link_local:
        return "local"
    if address.version == 4 and address in ipaddress.ip_network("100.64.0.0/10"):
        return "tailnet"
    if address.version == 6 and address.is_private:
        # Tailscale uses fd7a:115c:a1e0::/48; other ULA space is just "private".
        return "tailnet" if str(address).startswith("fd7a:115c:a1e0") else "private"
    if address.is_private:
        return "private"
    if address.is_multicast or address.is_reserved:
        return "unknown"
    return "internet"


def _split_endpoint(proto, text):
    """'192.168.0.1:443' or 'fd7a::1.443' -> (host, port). nettop uses ':' for
    IPv4 and '.' for IPv6, because IPv6 already contains colons."""
    text = (text or "").strip()
    if text in ("", "*", "*:*", "*.*"):
        return None, None
    sep = "." if proto == "tcp6" else ":"
    if sep not in text:
        return text, None
    host, _, port = text.rpartition(sep)
    host = host.strip()
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    port = port.strip()
    if port in ("", "*"):
        return (host or None), None
    try:
        return host, int(port)
    except ValueError:
        return host, None


def parse_nettop(text):
    """Turn the CSV into (processes, sockets).

    nettop prints a process summary line, then its sockets, then the next
    process, so a socket belongs to the last process summary seen. Column
    positions change between macOS releases (and with -J), so they are read
    from the header row.
    """
    processes = {}
    sockets = []
    reader = csv.reader(text.splitlines())
    rows = [row for row in reader if row]
    if not rows:
        return processes, sockets
    header = [cell.strip() for cell in rows[0]]
    try:
        name_col = 1 if header[0] == "time" else 0
        state_col = header.index("state", name_col)
        in_col = header.index("bytes_in", name_col)
        out_col = header.index("bytes_out", name_col)
    except ValueError:
        state_col, in_col, out_col = 1, 2, 3
        name_col = 0
    current = None
    for row in rows[1:]:
        if len(row) <= max(name_col, state_col, in_col, out_col):
            continue
        name, state = row[name_col].strip(), row[state_col].strip()
        if not name:
            continue
        bytes_in, bytes_out = row[in_col].strip(), row[out_col].strip()
        try:
            in_bytes = int(bytes_in) if bytes_in else 0
            out_bytes = int(bytes_out) if bytes_out else 0
        except ValueError:
            in_bytes = out_bytes = 0
        if name.startswith(("tcp4 ", "tcp6 ", "tcp4\t", "tcp6\t")):
            local_text, _, remote_text = name.partition("<->")
            proto, _, local_text = local_text.partition(" ")
            local_host, local_port = _split_endpoint(proto, local_text.strip())
            remote_host, remote_port = _split_endpoint(proto, remote_text)
            sockets.append({
                "proto": proto,
                "process": current[0] if current else None,
                "pid": current[1] if current else None,
                "local_host": local_host,
                "local_port": local_port,
                "host": remote_host,
                "port": remote_port,
                "state": state or None,
                "bytes_in": in_bytes,
                "bytes_out": out_bytes,
            })
            continue
        label, _, pid_text = name.rpartition(".")
        try:
            pid = int(pid_text)
        except ValueError:
            label, pid = name, None
        current = (label, pid)
        if pid is not None:
            processes[pid] = {"pid": pid, "name": label, "bytes_in": in_bytes, "bytes_out": out_bytes}
    return processes, sockets


def _rate(current, previous, elapsed):
    if previous is None or current is None or elapsed <= 0 or current < previous:
        return None
    return int((current - previous) / elapsed)


def _iso(ms):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.localtime(ms / 1000)) if ms else None


class TrafficMonitor(threading.Thread):
    """Samples nettop forever and keeps per-destination state in memory."""

    def __init__(self, interval=SAMPLE_SECONDS):
        super().__init__(daemon=True)
        self.interval = interval
        self.available = bool(NETTOP)
        self.error = None if self.available else "nettop is not installed"
        self.lock = threading.Lock()
        self.latest = None
        self.history = deque(maxlen=HISTORY_SECONDS // interval)
        self.seen = {}
        self.countries = {}
        self.resolver = netinfo.Resolver()
        self._previous = None
        self._previous_at = None

    def run(self):
        while True:
            started = time.time()
            try:
                self._sample(started)
            except Exception as error:  # never let the loop die
                self.error = f"{type(error).__name__}: {error}"
            time.sleep(max(0.5, self.interval - (time.time() - started)))

    def _sample(self, now):
        if not NETTOP:
            with self.lock:
                self.latest = {"ts": int(now * 1000), "available": False, "error": self.error,
                               "totals": {}, "processes": [], "destinations": [],
                               "new_destinations": [], "sockets": 0}
            return
        text = _run([NETTOP, "-n", "-m", "tcp", "-x", "-L", "1", "-s", "1"], timeout=10)
        processes, sockets = parse_nettop(text)
        if not text.strip():
            self.error = "nettop returned no data"
            return
        self.error = None

        elapsed = now - self._previous_at if self._previous_at else None
        previous_sockets = (self._previous or {}).get("sockets") or {}
        previous_processes = (self._previous or {}).get("processes") or {}

        socket_rates = {}
        for socket in sockets:
            key = (socket["pid"], socket["local_host"], socket["local_port"],
                   socket["host"], socket["port"])
            before = previous_sockets.get(key)
            if before is not None and elapsed:
                socket["in_rate"] = _rate(socket["bytes_in"], before[0], elapsed)
                socket["out_rate"] = _rate(socket["bytes_out"], before[1], elapsed)
            else:
                socket["in_rate"] = None
                socket["out_rate"] = None
            socket["scope"] = scope_of(socket["host"])
            socket_rates[key] = (socket["bytes_in"], socket["bytes_out"])

        external = [socket for socket in sockets if socket["scope"] in ("internet", "private", "tailnet")]

        process_rows = []
        for pid, process in processes.items():
            before = previous_processes.get(pid)
            rate_in = _rate(process["bytes_in"], before[0], elapsed) if before else None
            rate_out = _rate(process["bytes_out"], before[1], elapsed) if before else None
            process_rows.append({**process, "in_rate": rate_in, "out_rate": rate_out})
        process_rows.sort(key=lambda row: (row["out_rate"] or 0, row["bytes_out"] or 0), reverse=True)

        external_processes = {}
        for socket in external:
            pid = socket["pid"]
            if pid is None:
                continue
            entry = external_processes.setdefault(pid, {
                "pid": pid,
                "name": socket["process"] or f"pid {pid}",
                "out_rate": 0,
                "in_rate": 0,
                "bytes_out": 0,
                "bytes_in": 0,
            })
            entry["out_rate"] += socket["out_rate"] or 0
            entry["in_rate"] += socket["in_rate"] or 0
            entry["bytes_out"] += socket["bytes_out"] or 0
            entry["bytes_in"] += socket["bytes_in"] or 0
        external_processes = sorted(external_processes.values(),
                                    key=lambda row: (row["out_rate"], row["bytes_out"]),
                                    reverse=True)[:15]

        destinations = {}
        for socket in sockets:
            host, port = socket["host"], socket["port"]
            if not host or host == "*" or not port or socket["state"] in ("Listen", "Listen "):
                continue
            key = f"{host}|{port}"
            entry = destinations.get(key)
            if entry is None:
                entry = destinations[key] = {
                    "host": host,
                    "port": port,
                    "service": _COMMON_PORT_LABEL.get(port),
                    "scope": socket["scope"],
                    "bytes_in": 0,
                    "bytes_out": 0,
                    "in_rate": None,
                    "out_rate": None,
                    "connections": 0,
                    "processes": [],
                    "first_seen": None,
                    "uncommon_port": socket["scope"] == "internet" and port not in COMMON_PORTS,
                    "net": None,
                }
                if socket["scope"] == "internet":
                    self.resolver.ensure(host)
            entry["net"] = self.resolver.as_dict(host) if socket["scope"] == "internet" else None
            entry["connections"] += 1
            entry["bytes_in"] += socket["bytes_in"]
            entry["bytes_out"] += socket["bytes_out"]
            if socket["in_rate"] is not None:
                entry["in_rate"] = (entry["in_rate"] or 0) + socket["in_rate"]
            if socket["out_rate"] is not None:
                entry["out_rate"] = (entry["out_rate"] or 0) + socket["out_rate"]
            if socket["process"] and socket["process"] not in entry["processes"]:
                entry["processes"].append(socket["process"])

        ts_ms = int(now * 1000)
        for key, entry in destinations.items():
            code = ((entry.get("net") or {}).get("country") or "").upper() or None
            if code:
                first = self.countries.get(code)
                if first is None:
                    self.countries[code] = ts_ms
                    first = ts_ms
                entry["new_country"] = first == ts_ms and entry["scope"] == "internet"
                entry["country_first_seen"] = first
            else:
                entry["new_country"] = False
                entry["country_first_seen"] = None

            record = self.seen.get(key)
            if record is None:
                record = {
                    "key": key,
                    "host": entry["host"],
                    "port": entry["port"],
                    "service": entry["service"],
                    "scope": entry["scope"],
                    "first_seen": ts_ms,
                    "last_seen": ts_ms,
                    "bytes_out": entry["bytes_out"],
                    "bytes_in": entry["bytes_in"],
                    "process": entry["processes"][0] if entry["processes"] else None,
                    "uncommon_port": entry["uncommon_port"],
                    "net": entry["net"],
                    "new_country": entry["new_country"],
                    "country_first_seen": entry["country_first_seen"],
                }
                self.seen[key] = record
            else:
                record["last_seen"] = ts_ms
                record["bytes_out"] = max(record["bytes_out"], entry["bytes_out"])
                record["bytes_in"] = max(record["bytes_in"], entry["bytes_in"])
                record["net"] = entry["net"]
                record["new_country"] = entry["new_country"]
                record["country_first_seen"] = entry["country_first_seen"]
                if entry["processes"]:
                    record["process"] = entry["processes"][0]
            entry["first_seen"] = record["first_seen"]

        if len(self.seen) > MAX_SEEN:
            ordered = sorted(self.seen.items(), key=lambda item: item[1]["last_seen"])
            for key, _ in ordered[:len(self.seen) - MAX_SEEN]:
                self.seen.pop(key, None)

        destination_rows = sorted(destinations.values(),
                                  key=lambda row: (row["out_rate"] or 0, row["bytes_out"]),
                                  reverse=True)[:60]
        for row in destination_rows:
            row["processes"] = row["processes"][:4]
            row["first_seen_iso"] = _iso(row["first_seen"])
            if row["in_rate"] is None:
                row["in_rate"] = 0 if row["bytes_in"] else None
            if row["out_rate"] is None:
                row["out_rate"] = 0 if row["bytes_out"] else None

        total_in = sum(socket["in_rate"] or 0 for socket in sockets)
        total_out = sum(socket["out_rate"] or 0 for socket in sockets)
        external_in = sum(socket["in_rate"] or 0 for socket in external)
        external_out = sum(socket["out_rate"] or 0 for socket in external)
        public = [row for row in destination_rows if row["scope"] == "internet"]
        new_destinations = [
            {**record, "first_seen_iso": _iso(record["first_seen"])}
            for record in self.seen.values()
            if record["scope"] in ("internet", "private", "tailnet")
        ]
        new_destinations.sort(key=lambda row: row["first_seen"], reverse=True)

        snapshot = {
            "ts": ts_ms,
            "available": True,
            "error": None,
            "interval": self.interval,
            "totals": {
                "in_rate": total_in,
                "out_rate": total_out,
                "in_bytes": sum(socket["bytes_in"] for socket in sockets),
                "out_bytes": sum(socket["bytes_out"] for socket in sockets),
                "external_in_rate": external_in,
                "external_out_rate": external_out,
                "external_in_bytes": sum(socket["bytes_in"] for socket in external),
                "external_out_bytes": sum(socket["bytes_out"] for socket in external),
                "sockets": len(sockets),
                "external_sockets": len(external),
                "processes": len(processes),
                "destinations": len(destinations),
                "internet": len(public),
                "uncommon": len([row for row in public if row["uncommon_port"]]),
            },
            "processes": process_rows[:40],
            "processes_external": external_processes,
            "destinations": destination_rows,
            "new_destinations": new_destinations[:40],
            "seen_count": len(self.seen),
            "countries_count": len(self.countries),
            "netinfo": {"enabled": self.resolver.enabled},
        }

        # Sockets are kept only for diffing the next sample.
        self._previous = {"sockets": socket_rates, "processes": {
            pid: (row["bytes_in"], row["bytes_out"]) for pid, row in processes.items()}}
        self._previous_at = now

        with self.lock:
            self.history.append({"ts": ts_ms, "in_rate": total_in, "out_rate": total_out})
            self.latest = snapshot

    def snapshot(self, seconds=1800):
        seconds = max(60, min(int(seconds), HISTORY_SECONDS))
        cutoff = (time.time() - seconds) * 1000
        with self.lock:
            latest = dict(self.latest or {"available": self.available, "error": self.error})
            rows = [row for row in self.history if row["ts"] >= cutoff]
        latest["series"] = {
            "ts": [row["ts"] for row in rows],
            "in_rate": [row["in_rate"] for row in rows],
            "out_rate": [row["out_rate"] for row in rows],
        }
        latest["seconds"] = seconds
        latest["new_destinations"] = [
            row for row in latest.get("new_destinations") or []
            if row["first_seen"] >= cutoff
        ]
        return latest

    def summary(self):
        """Small block for the Copilot context."""
        with self.lock:
            latest = self.latest or {}
            countries = dict(self.countries)
        totals = latest.get("totals") or {}
        destinations = sorted(
            (
                {"endpoint": f"{row['host']}:{row['port']}", "scope": row["scope"],
                 "process": (row["processes"] or [None])[0],
                 "out_bytes": row["bytes_out"], "in_bytes": row["bytes_in"],
                 "owner": _owner(row.get("net")), "country": _country(row.get("net")),
                 "asn": (row.get("net") or {}).get("asn")}
                for row in (latest.get("destinations") or []) if row["scope"] != "local"
            ),
            key=lambda row: row["out_bytes"] or 0,
            reverse=True,
        )[:8]
        return {
            "available": latest.get("available", False),
            "out_rate": totals.get("external_out_rate"),
            "in_rate": totals.get("external_in_rate"),
            "sockets": totals.get("external_sockets"),
            "internet_destinations": totals.get("internet"),
            "uncommon_port_destinations": totals.get("uncommon"),
            "top_destinations": destinations,
            "new_destinations_recent": [
                {"endpoint": f"{row['host']}:{row['port']}", "process": row.get("process"),
                 "scope": row["scope"], "first_seen": row.get("first_seen_iso"),
                 "owner": _owner(row.get("net")), "country": _country(row.get("net"))}
                for row in (latest.get("new_destinations") or [])[:5]
            ],
            "countries": [
                {"country": code, "first_seen": _iso(ts)}
                for code, ts in sorted(countries.items(), key=lambda item: -item[1])[:8]
            ],
        }


def _owner(net):
    if not net or net.get("status") != "ok":
        return None
    return net.get("org") or net.get("org_raw")


def _country(net):
    if not net or net.get("status") != "ok":
        return None
    return net.get("country")


if __name__ == "__main__":
    import json
    monitor = TrafficMonitor()
    monitor._sample(time.time())
    data = monitor.snapshot(600)
    print(json.dumps({key: data[key] for key in ("totals", "destinations")}, indent=1, default=str)[:4000])
