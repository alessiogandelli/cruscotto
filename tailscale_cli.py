"""Locate the Tailscale CLI that talks to the active daemon.

On macOS the standalone app owns the daemon and exposes its socket at
/var/run/tailscaled.socket. A Homebrew `tailscale` binary without that socket
reports a different, stopped daemon (stale backend state), while the app bundle
executable refuses to act as a CLI when the GUI is already running. Prefer the
Homebrew CLI pointed at the system socket, then the app binary, then plain PATH.
"""
import os
import shutil

APP_BINARY = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
SOCKET = "/var/run/tailscaled.socket"


def command():
    """Return the CLI prefix as a list, or an empty list when unavailable."""
    binary = shutil.which("tailscale")
    if binary and os.path.exists(SOCKET):
        return [binary, "--socket=" + SOCKET]
    if os.path.exists(APP_BINARY) and os.path.exists(SOCKET):
        return [APP_BINARY, "--socket=" + SOCKET]
    return [binary] if binary else []
