"""Which network an address belongs to: ASN, organization, country, PTR.

Everything comes from DNS, so there is no API key and no third-party package:

  * Team Cymru's free service maps an address to its origin ASN and the
    registry's country code (`origin.asn.cymru.com` / `origin6.asn.cymru.com`),
    then the ASN to its holder (`asn.cymru.com`).
  * A PTR lookup adds a hostname when the operator publishes one, which is often
    the most readable clue: `edge-star-mini-shv-01-frt3.facebook.com` says more
    than an address does.

Answers are cached in memory (12 h for hits, 30 min for misses) and resolved by
background threads, so a slow resolver can never delay the sampler. The only
data sent is the address being looked up. Set `CRUSCOTTO_NO_DNS=1` to disable.
"""
import ipaddress
import os
import queue
import shutil
import subprocess
import threading
import time

DIG = shutil.which("dig")
WHOIS = shutil.which("whois")
CACHE_TTL = 12 * 3600
MISS_TTL = 120
QUEUE_MAX = 256

# Organization name -> short label, matched against the registry string.
ALIASES = [
    ("CLOUDFLARENET", "Cloudflare"), ("CLOUDFLARE", "Cloudflare"),
    ("FACEBOOK", "Meta"), ("META PLATFORMS", "Meta"),
    ("GOOGLE", "Google"), ("APPLE", "Apple"), ("MICROSOFT", "Microsoft"),
    ("AMAZON", "Amazon"), ("AKAMAI", "Akamai"), ("FASTLY", "Fastly"),
    ("TELEGRAM", "Telegram"), ("HETZNER", "Hetzner"),
    ("DIGITALOCEAN", "DigitalOcean"), ("OVH", "OVH"), ("LINODE", "Linode"),
    ("GITHUB", "GitHub"), ("NETFLIX", "Netflix"), ("OPENAI", "OpenAI"),
    ("ANTHROPIC", "Anthropic"), ("ORACLE", "Oracle"), ("TWITTER", "X"),
    ("X CORP", "X"), ("SPOTIFY", "Spotify"), ("DISCORD", "Discord"),
    ("SLACK", "Slack"), ("ZOOM", "Zoom"), ("DROPBOX", "Dropbox"),
    ("M247", "M247"), ("CONTABO", "Contabo"), ("SCALEWAY", "Scaleway"),
    ("VULTR", "Vultr"), ("LEASEWEB", "Leaseweb"), ("CHOOPA", "Choopa"),
    ("GODADDY", "GoDaddy"), ("NAMECHEAP", "Namecheap"), ("SENTRY", "Sentry"),
    ("DATADOG", "Datadog"), ("CLOUDFRONT", "Amazon CloudFront"),
]

COUNTRY_NAMES = {
    "US": "United States", "GB": "United Kingdom", "DE": "Germany",
    "FR": "France", "NL": "Netherlands", "IE": "Ireland", "SE": "Sweden",
    "CH": "Switzerland", "IT": "Italy", "ES": "Spain", "PL": "Poland",
    "FI": "Finland", "NO": "Norway", "DK": "Denmark", "AT": "Austria",
    "BE": "Belgium", "PT": "Portugal", "CZ": "Czechia", "RO": "Romania",
    "UA": "Ukraine", "RU": "Russia", "TR": "Türkiye", "IL": "Israel",
    "AE": "United Arab Emirates", "SA": "Saudi Arabia", "IN": "India",
    "SG": "Singapore", "JP": "Japan", "KR": "South Korea", "KP": "North Korea",
    "CN": "China", "HK": "Hong Kong", "TW": "Taiwan", "AU": "Australia",
    "NZ": "New Zealand", "CA": "Canada", "BR": "Brazil", "AR": "Argentina",
    "MX": "Mexico", "CL": "Chile", "CO": "Colombia", "ZA": "South Africa",
    "NG": "Nigeria", "KE": "Kenya", "EG": "Egypt", "MA": "Morocco",
    "IR": "Iran", "IQ": "Iraq", "SY": "Syria", "AF": "Afghanistan",
    "PK": "Pakistan", "BD": "Bangladesh", "VN": "Vietnam", "TH": "Thailand",
    "MY": "Malaysia", "ID": "Indonesia", "PH": "Philippines", "KZ": "Kazakhstan",
    "BY": "Belarus", "MD": "Moldova", "GE": "Georgia", "AM": "Armenia",
    "AZ": "Azerbaijan", "RS": "Serbia", "BG": "Bulgaria", "GR": "Greece",
    "HU": "Hungary", "LT": "Lithuania", "LV": "Latvia", "EE": "Estonia",
}


def _dig(*args):
    """One short-lived dig call, with a public resolver as a fallback.

    The local resolver on this network intermittently fails on the deep
    origin.asn.cymru.com names while general DNS keeps working, and Cloudflare's
    resolver is rate limited for them, so 8.8.8.8 is tried when the system
    resolver returns nothing. dig prints its timeout marker on stdout, which is
    filtered out instead of being mistaken for an answer. Never raises.
    """
    if not DIG:
        return ""
    for server in (None, "8.8.8.8", "1.1.1.1"):
        command = [DIG, "+short", "+time=1", "+tries=1"]
        if server:
            command.append("@" + server)
        command.extend(args)
        try:
            result = subprocess.run(command, capture_output=True, text=True, timeout=4)
        except Exception:
            continue
        lines = [
            line.strip()
            for line in (result.stdout or "").splitlines()
            if line.strip() and not line.strip().startswith(";")
        ]
        if lines:
            return "\n".join(lines)
    return ""


def _txt_fields(text):
    """First TXT answer as ['13335', '104.18.0.0/20', 'US', 'arin', 'date']."""
    for line in text.splitlines():
        line = line.strip().strip('"')
        if "|" in line:
            return [part.strip() for part in line.split("|")]
    return []


def _cymru_whois(ip):
    """Fallback over port 43: one line with ASN, prefix, CC and AS name.

    The DNS service is fast but occasionally drops the deep origin names on this
    network; Cymru's whois returns the same registry data and is not affected.
    Only the address is sent.
    """
    if not WHOIS:
        return []
    try:
        result = subprocess.run(
            [WHOIS, "-h", "whois.cymru.com", f" -v {ip}"],
            capture_output=True, text=True, timeout=6,
        )
    except Exception:
        return []
    for line in (result.stdout or "").splitlines():
        if "|" not in line:
            continue
        parts = [part.strip() for part in line.split("|")]
        if len(parts) >= 7 and parts[0].isdigit():
            return parts
    return []


def _origin_qname(address):
    if address.version == 4:
        reversed_octets = ".".join(reversed(str(address).split(".")))
        return f"{reversed_octets}.origin.asn.cymru.com"
    nibbles = address.exploded.replace(":", "")
    return f"{'.'.join(reversed(nibbles))}.origin6.asn.cymru.com"


def _friendly_org(raw):
    """'CLOUDFLARENET - Cloudflare, Inc., US' -> 'Cloudflare'."""
    if not raw:
        return None
    upper = raw.upper()
    for alias, label in ALIASES:
        if alias in upper:
            return label
    name = raw.split(" - ", 1)[1] if " - " in raw else raw
    if name.count(",") >= 1 and len(name.rsplit(", ", 1)[-1]) == 2:
        name = name.rsplit(", ", 1)[0]
    return name.strip() or None


class Resolver:
    """Cached, asynchronous IP ownership lookups."""

    def __init__(self, workers=2):
        self.enabled = bool(DIG) and os.environ.get("CRUSCOTTO_NO_DNS", "").lower() not in ("1", "true", "yes")
        self.cache = {}
        self.pending = set()
        self.lock = threading.Lock()
        self.asn_cache = {}
        self.queue = queue.Queue(maxsize=QUEUE_MAX)
        if self.enabled:
            for index in range(workers):
                threading.Thread(target=self._worker, name=f"netinfo-{index}", daemon=True).start()

    @staticmethod
    def _fresh(entry):
        ttl = CACHE_TTL if entry.get("found") else MISS_TTL
        return time.time() - entry.get("at", 0) < ttl

    def get(self, ip):
        with self.lock:
            entry = self.cache.get(ip)
        return entry if entry and self._fresh(entry) else None

    def ensure(self, ip):
        """Queue a lookup if the answer is missing or stale. Cheap to call often."""
        if not self.enabled or not ip or ip == "*":
            return
        if self.get(ip) is not None:
            return
        with self.lock:
            if ip in self.pending:
                return
            self.pending.add(ip)
        try:
            self.queue.put_nowait(ip)
        except queue.Full:
            with self.lock:
                self.pending.discard(ip)

    def _worker(self):
        while True:
            ip = self.queue.get()
            try:
                entry = self._resolve(ip)
            except Exception as error:
                entry = {"ip": ip, "found": False, "error": f"{type(error).__name__}: {error}",
                         "at": time.time()}
            with self.lock:
                self.cache[ip] = entry
                self.pending.discard(ip)

    def _org_for_asn(self, asn):
        with self.lock:
            cached = self.asn_cache.get(asn)
        if cached and time.time() - cached[0] < CACHE_TTL:
            return cached[1]
        fields = _txt_fields(_dig("TXT", f"AS{asn}.asn.cymru.com"))
        raw = fields[4] if len(fields) > 4 else None
        value = {"raw": raw, "org": _friendly_org(raw)}
        with self.lock:
            self.asn_cache[asn] = (time.time(), value)
        return value

    def _resolve(self, ip):
        entry = {
            "ip": ip, "asn": None, "prefix": None, "country": None,
            "country_name": None, "org": None, "org_raw": None,
            "registry": None, "ptr": None, "found": False, "at": time.time(),
            "error": None,
        }
        try:
            address = ipaddress.ip_address(ip.split("%", 1)[0])
        except ValueError:
            entry["error"] = "not an IP address"
            return entry

        fields = _txt_fields(_dig("TXT", _origin_qname(address)))
        if fields:
            asn_text = (fields[0].split() or [None])[0]
            if asn_text and asn_text.isdigit():
                entry["asn"] = int(asn_text)
            entry["prefix"] = fields[1] if len(fields) > 1 else None
            entry["country"] = (fields[2].upper() if len(fields) > 2 else None) or None
            entry["registry"] = fields[3] if len(fields) > 3 else None
            entry["found"] = bool(entry["asn"])
            if entry["asn"]:
                org = self._org_for_asn(entry["asn"])
                entry["org"] = org["org"]
                entry["org_raw"] = org["raw"]

        if not entry["found"] or not entry["org"]:
            parts = _cymru_whois(str(address))
            if parts:
                asn_text = parts[0]
                if asn_text.isdigit():
                    entry["asn"] = int(asn_text)
                entry["prefix"] = entry["prefix"] or parts[2] or None
                entry["country"] = entry["country"] or (parts[3].upper() or None)
                entry["registry"] = entry["registry"] or parts[4] or None
                name = parts[6] if len(parts) > 6 else None
                entry["org_raw"] = entry["org_raw"] or name
                entry["org"] = entry["org"] or _friendly_org(name)
                entry["found"] = bool(entry["asn"])

        entry["country_name"] = COUNTRY_NAMES.get(entry["country"] or "")

        ptr = _dig("-x", str(address))
        ptr = next((line.strip().rstrip(".") for line in ptr.splitlines() if line.strip()), None)
        entry["ptr"] = ptr
        return entry

    def as_dict(self, ip):
        """Serialise the cached answer for the API, or None while resolving."""
        entry = self.get(ip)
        if entry is None:
            return {"status": "pending"} if self.enabled else {"status": "disabled"}
        return {
            "status": "ok" if entry.get("found") else "unknown",
            "asn": entry.get("asn"),
            "prefix": entry.get("prefix"),
            "country": entry.get("country"),
            "country_name": entry.get("country_name"),
            "org": entry.get("org"),
            "org_raw": entry.get("org_raw"),
            "registry": entry.get("registry"),
            "ptr": entry.get("ptr"),
        }


if __name__ == "__main__":
    import json
    resolver = Resolver()
    for address in ("104.18.10.66", "17.57.146.57", "8.8.8.8", "175.45.176.1", "2606:4700:4700::1111"):
        resolver.ensure(address)
    deadline = time.time() + 8
    while time.time() < deadline:
        if all(resolver.get(address) for address in ("104.18.10.66", "17.57.146.57", "8.8.8.8", "175.45.176.1", "2606:4700:4700::1111")):
            break
        time.sleep(0.2)
    for address in ("104.18.10.66", "17.57.146.57", "8.8.8.8", "175.45.176.1", "2606:4700:4700::1111"):
        print(json.dumps(resolver.as_dict(address), ensure_ascii=False))
