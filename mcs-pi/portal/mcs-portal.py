#!/usr/bin/env python3
"""mcs-portal: the show network's landing page and sign-in pop-up.

Runs behind Caddy on 127.0.0.1:8099. Python standard library only.

- Answers the "is there internet?" checks that phones, tablets and laptops make when they join
  Wi-Fi. A device in the Wi-Fi pool that hasn't tapped Continue yet is sent to the landing page,
  so the phone shows its sign-in pop-up. After Continue (or for show kit outside the pool) the
  checks get the answer each system expects, so the pop-up closes and doesn't come back.
- Serves the landing page (www/) and /api/show, a short summary of what Ontime is doing.
- /ask tells Caddy which names it may make an on-demand certificate for.

Settings come from the environment (see mcs-portal.service).
"""
import ipaddress
import json
import mimetypes
import os
import re
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

LISTEN = os.environ.get("PORTAL_LISTEN", "127.0.0.1:8099")
PAGE_HOST = os.environ.get("PORTAL_HOST", "info.mcs.home.arpa")
PAGE_URL = f"http://{PAGE_HOST}/"
OWN_DOMAIN = os.environ.get("PORTAL_OWN_DOMAIN", "mcs.home.arpa")
WWW = os.environ.get("PORTAL_WWW", "/opt/mcs-portal/www")
STATE = os.environ.get("PORTAL_STATE", "/var/lib/mcs-portal/accepted.json")
ONTIME = os.environ.get("PORTAL_ONTIME", "http://127.0.0.1:4001").rstrip("/")
# Only devices in these ranges get the pop-up. Everything else on the show network (fixed kit,
# reserved tablets, the QLab Macs) is treated as already signed in.
POOLS = [
    tuple(ipaddress.ip_address(x.strip()) for x in r.split("-"))
    for r in os.environ.get("PORTAL_POOL", "10.102.200.50-10.102.200.250").split(",")
    if r.strip()
]

APPLE_HOSTS = {
    "captive.apple.com", "www.apple.com", "apple.com", "www.appleiphonecell.com",
    "www.itools.info", "www.ibook.info", "www.airport.us", "www.thinkdifferent.us",
}
APPLE_OK = b"<HTML><HEAD><TITLE>Success</TITLE></HEAD><BODY>Success</BODY></HTML>"
FIREFOX_CANONICAL = (b'<meta http-equiv="refresh" content="0;url=https://support.mozilla.org/'
                     b'kb/captive-portal"/>')

lock = threading.Lock()


def load_state():
    try:
        with open(STATE) as f:
            d = json.load(f)
            return {"macs": dict(d.get("macs", {})), "ips": dict(d.get("ips", {}))}
    except (OSError, ValueError):
        return {"macs": {}, "ips": {}}


state = load_state()


def save_state():
    tmp = STATE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(state, f, indent=1)
    os.replace(tmp, STATE)


def mac_of(ip):
    """The device's MAC from the Pi's ARP table (same network, so it's always there)."""
    try:
        with open("/proc/net/arp") as f:
            next(f)
            for line in f:
                p = line.split()
                if len(p) >= 4 and p[0] == ip and p[3] != "00:00:00:00:00:00":
                    return p[3].lower()
    except OSError:
        pass
    return None


def in_pool(ip):
    try:
        a = ipaddress.ip_address(ip)
    except ValueError:
        return False
    return any(lo <= a <= hi for lo, hi in POOLS)


def signed_in(ip):
    if not in_pool(ip):
        return True
    with lock:
        if ip in state["ips"]:
            return True
        m = mac_of(ip)
        return bool(m and m in state["macs"])


def accept(ip):
    m = mac_of(ip)
    now = time.strftime("%Y-%m-%d %H:%M:%S")
    with lock:
        if m:
            state["macs"][m] = now
        else:
            state["ips"][ip] = now
        save_state()


# ---- Ontime summary for the page ----------------------------------------------------------
_cache = {}


def ontime_get(path, ttl):
    hit = _cache.get(path)
    if hit and time.monotonic() - hit[0] < ttl:
        return hit[1]
    with urllib.request.urlopen(ONTIME + path, timeout=2) as r:
        data = json.load(r)
    _cache[path] = (time.monotonic(), data)
    return data


def brief(ev):
    if not ev:
        return None
    return {
        "cue": ev.get("cue", ""),
        "title": ev.get("title", ""),
        "start": ev.get("timeStart"),
        "scene": (ev.get("custom") or {}).get("Scene", ""),
    }


def show_summary():
    try:
        poll = ontime_get("/api/poll", 1)["payload"]
    except Exception:
        return {"ok": False}
    out = {"ok": True, "clock": poll.get("clock")}
    try:
        proj = ontime_get("/data/project", 30)
        out["title"] = proj.get("title", "")
        out["info"] = proj.get("info", "")
    except Exception:
        out["title"] = out["info"] = ""
    t = poll.get("timer") or {}
    out["playback"] = t.get("playback")
    out["remaining"] = t.get("current")
    out["now"] = brief(poll.get("eventNow"))
    out["next"] = brief(poll.get("eventNext"))
    g = poll.get("groupNow")
    out["group"] = g.get("title") if g else None
    out["interval"] = None
    if t.get("playback") in ("play", "roll", "pause") and any(
        re.search(r"\binterval\b", (x or ""), re.I)
        for x in (out["group"], (out["now"] or {}).get("title"))
    ):
        out["interval"] = t.get("current")
    for k in ("auxtimer1", "auxtimer2", "auxtimer3"):
        a = poll.get(k) or {}
        if re.search(r"\binterval\b", a.get("name") or "", re.I) and a.get("playback") == "play":
            out["interval"] = a.get("current")
    # Running order: groups and their events, with planned start times
    try:
        rd = ontime_get("/data/rundowns/current", 30)
        ents = rd.get("entries", {})
        groups = []
        for gid in rd.get("order", []):
            e = ents.get(gid) or {}
            if e.get("type") == "group":
                items = [brief(ents[i]) for i in e.get("entries", [])
                         if ents.get(i, {}).get("type") == "event" and not ents[i].get("skip")]
                groups.append({"title": e.get("title", ""), "start": e.get("timeStart"),
                               "end": e.get("timeEnd"), "items": items})
            elif e.get("type") == "event" and not e.get("skip"):
                groups.append({"title": "", "start": e.get("timeStart"),
                               "end": e.get("timeEnd"), "items": [brief(e)]})
        out["order"] = groups
    except Exception:
        out["order"] = []
    out["nowId"] = (poll.get("eventNow") or {}).get("id")
    return out


# ---- HTTP ---------------------------------------------------------------------------------
class Handler(BaseHTTPRequestHandler):
    server_version = "mcs-portal"
    sys_version = ""

    def log_message(self, fmt, *args):  # quiet: journald would fill up with phone checks
        pass

    def client(self):
        xff = self.headers.get("X-Forwarded-For")
        if xff and self.client_address[0] == "127.0.0.1":
            return xff.split(",")[0].strip()
        return self.client_address[0]

    def send(self, code, body=b"", ctype="text/plain; charset=utf-8", extra=None):
        self.send_response(code)
        if code != 204:
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if code != 204 and self.command != "HEAD":
            self.wfile.write(body)

    def to_page(self):
        self.send(302, b"", extra={"Location": PAGE_URL})

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        url = urlsplit(self.path)
        path = url.path
        host = (self.headers.get("Host") or "").split(":")[0].lower().rstrip(".")
        ip = self.client()

        if path == "/ask" and self.client_address[0] == "127.0.0.1" and "X-Forwarded-For" not in self.headers:
            # Caddy asks before making an on-demand certificate: anything but our own names
            d = (parse_qs(url.query).get("domain") or [""])[0].lower().rstrip(".")
            ok = d and "." in d and not (d == OWN_DOMAIN or d.endswith("." + OWN_DOMAIN))
            return self.send(200 if ok else 404)

        if host == PAGE_HOST or host == "" or _is_ip(host):
            return self.page(path, ip)

        ok = signed_in(ip)
        # The checks each system makes when it joins a network
        if host in APPLE_HOSTS:
            return self.send(200, APPLE_OK, "text/html") if ok else self.to_page()
        if path.endswith("/generate_204") or path.endswith("/gen_204"):
            return self.send(204) if ok else self.to_page()
        if host.endswith("msftconnecttest.com") and path == "/connecttest.txt":
            return self.send(200, b"Microsoft Connect Test") if ok else self.to_page()
        if host.endswith("msftncsi.com") and path == "/ncsi.txt":
            return self.send(200, b"Microsoft NCSI") if ok else self.to_page()
        if host == "detectportal.firefox.com":
            if not ok:
                return self.to_page()
            if path.startswith("/canonical.html"):
                return self.send(200, FIREFOX_CANONICAL, "text/html")
            return self.send(200, b"success\n")
        # Any other address someone types lands on the page
        return self.to_page()

    def do_POST(self):
        url = urlsplit(self.path)
        if url.path == "/api/continue":
            accept(self.client())
            return self.send(200, b'{"ok":true}', "application/json")
        self.send(404)

    def page(self, path, ip):
        if path == "/api/show":
            body = json.dumps(show_summary()).encode()
            return self.send(200, body, "application/json")
        if path == "/api/me":
            body = json.dumps({"signedIn": signed_in(ip), "kit": not in_pool(ip)}).encode()
            return self.send(200, body, "application/json")
        if path in ("/", ""):
            path = "/index.html"
        f = os.path.normpath(os.path.join(WWW, path.lstrip("/")))
        if not f.startswith(os.path.normpath(WWW) + os.sep) or not os.path.isfile(f):
            return self.send(404, b"Not found")
        ctype = mimetypes.guess_type(f)[0] or "application/octet-stream"
        with open(f, "rb") as fh:
            self.send(200, fh.read(), ctype)


def _is_ip(h):
    try:
        ipaddress.ip_address(h)
        return True
    except ValueError:
        return False


if __name__ == "__main__":
    host, port = LISTEN.rsplit(":", 1)
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer((host, int(port)), Handler).serve_forever()
