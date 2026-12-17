"""Durable history for the collector, standard library only.

Samples are appended as one JSON object per line, grouped in hourly UTC files
under `~/Library/Application Support/Cruscotto/history`. The loader reads the
retention window back at startup so a server restart no longer erases the last
24 hours. Rows are tiny (~400 bytes each, ~7 MB per day at a 5 s interval).

Set CRUSCOTTO_DATA_DIR to use another directory (tests, throwaway instances).
"""

from __future__ import annotations

import json
import os
import threading
import time
from datetime import datetime, timezone
from pathlib import Path

RETENTION_SECONDS = 24 * 3600

KINDS = ("metrics", "process", "events")


def default_directory() -> Path:
    override = os.environ.get("CRUSCOTTO_DATA_DIR")
    if override:
        return Path(override).expanduser()
    return Path.home() / "Library" / "Application Support" / "Cruscotto" / "history"


def _hour_key(ts_ms: float) -> str:
    return datetime.fromtimestamp(ts_ms / 1000, timezone.utc).strftime("%Y%m%dT%H")


def _valid_ts(value) -> bool:
    return isinstance(value, (int, float)) and value == value  # not NaN


class HistoryStore:
    """Append-only NDJSON store with 24-hour retention."""

    def __init__(self, directory: Path | str | None = None, retention: int = RETENTION_SECONDS):
        self.directory = Path(directory) if directory is not None else default_directory()
        self.retention = retention
        self.error: str | None = None
        self._lock = threading.Lock()
        self._handles: dict[str, tuple[str, object]] = {}
        self._ensure_directory()

    # -- setup ------------------------------------------------------------

    def _ensure_directory(self) -> bool:
        try:
            self.directory.mkdir(parents=True, exist_ok=True)
            self.error = None
            return True
        except OSError as exc:
            self.error = f"{type(exc).__name__}: {exc}"
            return False

    # -- reading ----------------------------------------------------------

    def load(self, kind: str, cutoff_ms: float, limit: int | None = None) -> list[dict]:
        """Return the rows of `kind` newer than cutoff_ms, oldest first."""
        if not self.directory.is_dir():
            return []
        rows: list[dict] = []
        seen: set = set()
        for path in sorted(self.directory.glob(f"{kind}-*.jsonl")):
            try:
                with path.open("r", encoding="utf-8") as handle:
                    for line in handle:
                        line = line.strip()
                        if not line:
                            continue
                        try:
                            row = json.loads(line)
                        except ValueError:
                            # A crash can leave a partial last line; skip it.
                            continue
                        if not isinstance(row, dict):
                            continue
                        ts = row.get("ts")
                        if not _valid_ts(ts) or ts < cutoff_ms:
                            continue
                        key = self._identity(kind, row)
                        if key in seen:
                            continue
                        seen.add(key)
                        rows.append(row)
            except OSError as exc:
                self.error = f"{type(exc).__name__}: {exc}"
        rows.sort(key=lambda row: row.get("ts", 0))
        if limit is not None and len(rows) > limit:
            rows = rows[-limit:]
        return rows

    @staticmethod
    def _identity(kind: str, row: dict):
        if kind == "events":
            return (row.get("ts"), row.get("kind"), row.get("title"), row.get("detail"))
        return row.get("ts")

    # -- writing ----------------------------------------------------------

    def append(self, kind: str, row: dict) -> None:
        ts = row.get("ts")
        if not _valid_ts(ts):
            return
        if not self.directory.is_dir() and not self._ensure_directory():
            return
        with self._lock:
            try:
                key = _hour_key(ts)
                current = self._handles.get(kind)
                if current is None or current[0] != key:
                    if current is not None:
                        try:
                            current[1].close()
                        except OSError:
                            pass
                    path = self.directory / f"{kind}-{key}.jsonl"
                    current = (key, path.open("a", encoding="utf-8"))
                    self._handles[kind] = current
                current[1].write(json.dumps(row, separators=(",", ":"), ensure_ascii=False) + "\n")
                current[1].flush()
                self.error = None
            except OSError as exc:
                self.error = f"{type(exc).__name__}: {exc}"
                handle = self._handles.pop(kind, None)
                if handle is not None:
                    try:
                        handle[1].close()
                    except OSError:
                        pass

    # -- maintenance ------------------------------------------------------

    def prune(self, now_ms: float | None = None) -> None:
        """Delete files whose last write is older than retention + one hour."""
        if not self.directory.is_dir():
            return
        now = (now_ms if now_ms is not None else time.time() * 1000) / 1000
        cutoff = now - self.retention - 3600
        for path in self.directory.glob("*.jsonl"):
            try:
                if path.stat().st_mtime < cutoff:
                    path.unlink()
            except OSError:
                continue

    def close(self) -> None:
        with self._lock:
            for _, handle in self._handles.values():
                try:
                    handle.close()
                except OSError:
                    pass
            self._handles.clear()
