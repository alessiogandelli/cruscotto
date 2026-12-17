"""Client for the local image-studio API (mflux on the Mac mini).

image-studio runs separately on 127.0.0.1:8899 and owns the queue, the models
and the PNG gallery. This module only proxies it so the native app talks to a
single host (server.py), and its keys/images stay reachable over Tailscale too.
No writes to the image-studio project; nothing here starts or stops it.
"""
import json
import os
import re
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen

DEFAULT_URL = "http://127.0.0.1:8899"
IMAGE_SUFFIXES = (".png", ".jpg", ".jpeg", ".webp")
JOB_RE = re.compile(r"^[0-9a-f]{10}$")
GENERATE_FIELDS = ("model", "prompt", "negative_prompt", "width", "height", "steps", "seed")


class ImageEngineError(Exception):
    def __init__(self, message, code=None):
        super().__init__(message)
        self.code = code


def engine_url():
    return (os.environ.get("CRUSCOTTO_IMAGE_URL") or DEFAULT_URL).strip().rstrip("/")


def clean_name(name):
    return name if name and os.path.basename(name) == name and not name.startswith(".") else None


def _request_json(path, method="GET", payload=None, timeout=5):
    base = engine_url()
    headers = {"Accept": "application/json"}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    request = Request(base + path, data=data, method=method, headers=headers)
    try:
        with urlopen(request, timeout=timeout) as response:
            body = response.read().decode("utf-8", "replace")
            return json.loads(body) if body else {}
    except HTTPError as error:
        detail = ""
        try:
            detail = error.read().decode("utf-8", "replace")[:400]
        except Exception:
            pass
        message = detail or str(error.reason)
        try:
            parsed = json.loads(detail)
            if isinstance(parsed, dict) and parsed.get("error"):
                message = str(parsed["error"])
        except ValueError:
            pass
        raise ImageEngineError(str(message), error.code) from error
    except (URLError, OSError) as error:
        reason = getattr(error, "reason", error)
        raise ImageEngineError("Image engine not reachable at %s: %s" % (base, reason)) from error


def _unavailable(error):
    return {"available": False, "engine_url": engine_url(), "error": str(error)}


def _proxy_preview(url):
    """Rewrite image-studio's /preview/ URL to this server's proxy path."""
    if not isinstance(url, str) or not url.startswith("/preview/"):
        return url
    path, sep, query = url.partition("?")
    proxied = "/api/images/preview/" + path[len("/preview/"):]
    return proxied + (("?" + query) if sep else "")


def status():
    try:
        snapshot = _request_json("/api/status", timeout=3)
    except ImageEngineError as error:
        return _unavailable(error)
    if not isinstance(snapshot, dict):
        snapshot = {}
    snapshot["preview_url"] = _proxy_preview(snapshot.get("preview_url"))
    image_url = snapshot.get("image_url")
    if isinstance(image_url, str) and image_url.startswith("/image/"):
        snapshot["image_url"] = "/api/images/file/" + image_url[len("/image/"):]
    snapshot["available"] = True
    snapshot["engine_url"] = engine_url()
    snapshot["error"] = None
    return snapshot


def models():
    try:
        payload = _request_json("/api/models", timeout=3)
    except ImageEngineError as error:
        return {**_unavailable(error), "models": []}
    return {
        "available": True,
        "engine_url": engine_url(),
        "error": None,
        "models": payload.get("models") or [],
    }


def gallery():
    try:
        payload = _request_json("/api/images", timeout=5)
    except ImageEngineError as error:
        return {**_unavailable(error), "images": []}
    images = []
    for item in payload.get("images") or []:
        if not isinstance(item, dict):
            continue
        name = clean_name(str(item.get("name") or ""))
        if not name:
            continue
        # Proxy the file through this server so the client only needs one base URL.
        images.append({
            **item,
            "proxy_url": "/api/images/file/" + quote(name),
        })
    return {
        "available": True,
        "engine_url": engine_url(),
        "error": None,
        "images": images,
    }


def generate(payload):
    if not isinstance(payload, dict):
        raise ImageEngineError("invalid request", 400)
    body = {key: payload[key] for key in GENERATE_FIELDS if key in payload and payload[key] is not None}
    if isinstance(body.get("prompt"), str):
        body["prompt"] = body["prompt"].strip()
    if isinstance(body.get("negative_prompt"), str):
        body["negative_prompt"] = body["negative_prompt"].strip()
    try:
        result = _request_json("/api/generate", method="POST", payload=body, timeout=8)
    except ImageEngineError as error:
        code = error.code if error.code in (400, 409) else 502
        raise ImageEngineError(str(error), code) from error
    job = result.get("job") if isinstance(result, dict) else None
    return {"job": job if isinstance(job, dict) else result}


def cancel():
    try:
        _request_json("/api/cancel", method="POST", payload={}, timeout=5)
    except ImageEngineError as error:
        code = error.code if error.code in (400, 409) else 502
        raise ImageEngineError(str(error), code) from error
    return {"ok": True}


def delete(name):
    clean = clean_name(str(name or ""))
    if not clean or not clean.lower().endswith(IMAGE_SUFFIXES):
        raise ImageEngineError("Invalid image name.", 400)
    try:
        _request_json("/api/delete", method="POST", payload={"name": clean}, timeout=5)
    except ImageEngineError as error:
        code = error.code if error.code in (400, 404) else 502
        raise ImageEngineError(str(error), code) from error
    return {"ok": True}


def _fetch_asset(path):
    base = engine_url()
    request = Request(base + path, headers={"Accept": "image/*"})
    try:
        with urlopen(request, timeout=10) as response:
            content_type = response.headers.get("Content-Type") or "image/png"
            body = response.read()
            return content_type, body
    except HTTPError as error:
        code = 404 if error.code == 404 else 502
        raise ImageEngineError("Image not found." if code == 404 else "HTTP %s from image engine" % error.code, code) from error
    except (URLError, OSError) as error:
        raise ImageEngineError("Image engine not reachable at %s: %s" % (base, getattr(error, "reason", error)), 502) from error


def asset(name):
    clean = clean_name(str(name or ""))
    if not clean or not clean.lower().endswith(IMAGE_SUFFIXES):
        raise ImageEngineError("Invalid image name.", 400)
    return _fetch_asset("/image/" + quote(clean))


def preview(job_id, name):
    if not JOB_RE.fullmatch(str(job_id or "")):
        raise ImageEngineError("Invalid job id.", 400)
    clean = clean_name(str(name or ""))
    if not clean or not clean.lower().endswith(IMAGE_SUFFIXES):
        raise ImageEngineError("Invalid preview name.", 400)
    return _fetch_asset("/preview/%s/%s" % (job_id, quote(clean)))
