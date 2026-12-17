"""Locate the Tailscale CLI that talks to the active daemon.

On this Mac the only Tailscale is the Homebrew standalone daemon
(`sh.brew.tailscale`, binary /opt/homebrew/opt/tailscale/bin/tailscaled),
which exposes its socket at /var/run/tailscaled.socket. The GUI app
(Tailscale.app) was removed on 2026-12-14 and must not be used: pointing
its bundle executable at the Homebrew socket mixed two builds and hung.
"""
import os
import shutil

BREW_BINARY = "/opt/homebrew/bin/tailscale"
SOCKET = "/var/run/tailscaled.socket"


def command():
    """Return the CLI prefix as a list, or an empty list when unavailable."""
    if os.path.exists(BREW_BINARY):
        binary = BREW_BINARY
    else:
        binary = shutil.which("tailscale")
    if not binary:
        return []
    if os.path.exists(SOCKET):
        return [binary, "--socket=" + SOCKET]
    return [binary]
