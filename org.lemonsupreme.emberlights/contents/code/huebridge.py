#!/usr/bin/env python3
"""Philips Hue Bridge client and background helper for the Ember Lights widget.

  huebridge.py pair <bridge-ip>        press the bridge button first; writes the config
  huebridge.py trust                   accept the bridge's current certificate again
  huebridge.py toggle [<room>]         switch a room on or off (for keyboard shortcuts)
  huebridge.py dim <+n|-n> [<room>]    change a room's brightness by n percent
  huebridge.py state [<room>]          print lights and scenes of a room as JSON
  huebridge.py put <type> <id> <json>  change a light, grouped_light or scene
  huebridge.py ensure                  start the helper if needed, print its port and token
  huebridge.py serve                   run the helper (normally started by `ensure`)

The helper keeps one connection to the bridge open, follows the bridge's
event stream and serves the widget over HTTP on 127.0.0.1: the widget
long-polls /state and posts changes to /put. It exits by itself when no
widget has asked for a while.

Bridge address, application key, bridge id and the certificate fingerprint
are stored in ~/.config/ember-lights/bridge.json. Only the Python standard
library is used.
"""
import fcntl
import hashlib
import http.client
import http.server
import json
import os
import secrets
import signal
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
CONFIG = os.path.expanduser("~/.config/ember-lights/bridge.json")
RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
RUNTIME = os.path.join(RUNTIME_DIR, "ember-lights.json")
TYPES = ("light", "room", "scene", "grouped_light", "zigbee_connectivity")
IDLE_EXIT = 90            # seconds without a widget request before the helper exits
GAPS = {"grouped_light": 0.4, "scene": 0.2, "light": 0.08}   # minimum spacing of commands


class NotPaired(Exception):
    pass


class CertificateChanged(Exception):
    pass


def load_config():
    try:
        with open(CONFIG) as fh:
            cfg = json.load(fh)
        cfg["bridge"], cfg["key"]
        return cfg
    except (OSError, ValueError, KeyError):
        raise NotPaired()


def save_config(cfg):
    os.makedirs(os.path.dirname(CONFIG), exist_ok=True)
    tmp = CONFIG + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump(cfg, fh, indent=1)
    os.replace(tmp, CONFIG)


class _PinnedConnection(http.client.HTTPSConnection):
    """HTTPS to the bridge. Its certificate is not signed by a public CA, so the
    first certificate seen is remembered and every later one must match it."""

    def __init__(self, host, pin, on_first, timeout):
        super().__init__(host, timeout=timeout, context=ssl._create_unverified_context())
        self.pin = pin
        self.on_first = on_first

    def connect(self):
        super().connect()
        seen = hashlib.sha256(self.sock.getpeercert(binary_form=True)).hexdigest()
        if self.pin and seen != self.pin:
            self.close()
            raise CertificateChanged()
        if not self.pin:
            self.pin = seen
            self.on_first(seen)


class Bridge:
    """One kept-alive connection to the bridge's CLIP v2 API."""

    def __init__(self, cfg=None):
        self.cfg = cfg if cfg is not None else load_config()
        self.lock = threading.Lock()
        self.conn = None

    def _remember(self, fingerprint):
        self.cfg["fingerprint"] = fingerprint
        save_config(self.cfg)

    def connection(self, timeout=4):
        return _PinnedConnection(self.cfg["bridge"], self.cfg.get("fingerprint"), self._remember, timeout)

    def reset(self):
        with self.lock:
            self.conn = None

    def raw(self, method, url, body=None):
        headers = {"Content-Type": "application/json"}
        if self.cfg.get("key"):
            headers["hue-application-key"] = self.cfg["key"]
        with self.lock:
            for attempt in (1, 2):
                try:
                    if self.conn is None:
                        self.conn = self.connection()
                    self.conn.request(method, url, body=json.dumps(body) if body is not None else None,
                                      headers=headers)
                    resp = self.conn.getresponse()
                    return resp.status, resp.read()
                except CertificateChanged:
                    self.conn = None
                    raise
                except (OSError, http.client.HTTPException):
                    self.conn = None
                    if attempt == 2:
                        return 0, b""

    def request(self, method, path, body=None):
        return self.raw(method, "/clip/v2/resource/" + path, body)

    def get(self, rtype):
        status, data = self.request("GET", rtype)
        if status != 200:
            raise RuntimeError("bridge answered %s for %s" % (status or "nothing", rtype))
        return json.loads(data)["data"]

    def light(self, lid):
        status, data = self.request("GET", "light/" + lid)
        if status != 200:
            return None
        return json.loads(data)["data"][0]

    def put(self, lid, body):
        return self.request("PUT", "light/" + lid, body)[0]

    def bridge_id(self):
        status, data = self.raw("GET", "/api/0/config")
        if status != 200:
            return ""
        return str(json.loads(data).get("bridgeid", "")).lower()


def discover(bridge_id):
    """Find the bridge's current IPv4 address via mDNS (needs avahi-browse)."""
    try:
        out = subprocess.run(["avahi-browse", "-rtp", "_hue._tcp"], capture_output=True,
                             text=True, timeout=8).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    for line in out.splitlines():
        f = line.split(";")
        if len(f) >= 10 and f[0] == "=" and f[2] == "IPv4":
            if bridge_id and ("bridgeid=" + bridge_id) not in f[9].lower():
                continue
            return f[7]
    return None


def deep_merge(target, patch):
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(target.get(key), dict):
            deep_merge(target[key], value)
        else:
            target[key] = value


def xy_to_hex(x, y):
    """Approximate screen colour of a CIE xy chromaticity at full brightness."""
    if y <= 0:
        return "#ffffff"
    X, Y, Z = x / y, 1.0, (1.0 - x - y) / y
    rgb = [X * 1.656492 - Y * 0.354851 - Z * 0.255038,
           -X * 0.707196 + Y * 1.655397 + Z * 0.036152,
           X * 0.051713 - Y * 0.121364 + Z * 1.011530]
    rgb = [max(0.0, c) for c in rgb]
    top = max(rgb) or 1.0
    out = []
    for c in rgb:
        c /= top
        c = 12.92 * c if c <= 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055
        out.append(max(0, min(255, round(c * 255))))
    return "#%02x%02x%02x" % tuple(out)


def build_state(cache, room_name):
    """What the widget shows for one room (or all lights when no room is named)."""
    lights = list(cache["light"].values())
    rooms = list(cache["room"].values())
    want = room_name.strip().lower()
    room = None
    if want:
        room = next((r for r in rooms if r["metadata"]["name"].lower() == want), None)
        if room is None:
            return {"error": "room", "rooms": sorted(r["metadata"]["name"] for r in rooms)}
        devices = {c["rid"] for c in room["children"] if c["rtype"] == "device"}
        lights = [l for l in lights if l["owner"]["rid"] in devices]
    offline = {z["owner"]["rid"] for z in cache["zigbee_connectivity"].values()
               if z.get("status") != "connected"}

    def row(l):
        ct = l.get("color_temperature") or {}
        schema = ct.get("mirek_schema") or {}
        xy = (l.get("color") or {}).get("xy")
        return {
            "lid": l["id"],
            "name": l["metadata"]["name"],
            "isOn": bool(l.get("on", {}).get("on")),
            "bri": float(l["dimming"]["brightness"]) if "dimming" in l else 100.0,
            "dimmable": "dimming" in l,
            "hasCt": "color_temperature" in l,
            "ct": float(ct.get("mirek") or 0),
            "ctMin": float(schema.get("mirek_minimum", 153)),
            "ctMax": float(schema.get("mirek_maximum", 500)),
            "hasColor": "color" in l,
            "color": xy_to_hex(xy["x"], xy["y"]) if xy else "#ffd9a0",
            "reachable": l["owner"]["rid"] not in offline,
        }

    out = {
        "group": "", "groupBri": 100.0,
        "lights": sorted((row(l) for l in lights), key=lambda r: r["name"].lower()),
        "scenes": [],
    }
    if room is not None:
        gid = next((s["rid"] for s in room["services"] if s["rtype"] == "grouped_light"), "")
        out["group"] = gid
        group = cache["grouped_light"].get(gid) or {}
        out["groupBri"] = float((group.get("dimming") or {}).get("brightness", 100.0))
        out["scenes"] = sorted(({
            "sid": s["id"],
            "name": s["metadata"]["name"],
            "active": s.get("status", {}).get("active", "inactive") != "inactive",
        } for s in cache["scene"].values() if s["group"]["rid"] == room["id"]),
            key=lambda s: s["name"].lower())
    return out


def fetch_cache(bridge):
    return {t: {r["id"]: r for r in bridge.get(t)} for t in TYPES}


# ---- background helper ---------------------------------------------------------

class Helper:
    def __init__(self):
        self.token = secrets.token_urlsafe(16)
        self.bridge = None
        self.cache = None
        self.error = ""
        self.fails = 0
        self.version = 0
        self.cond = threading.Condition()
        self.pending = {}
        self.qcond = threading.Condition()
        self.wake_refresh = threading.Event()
        self.last_seen = time.monotonic()
        self.proc = None
        self.dlock = threading.Lock()
        self.stop = False

    # -- state

    def bump(self):
        with self.cond:
            self.version += 1
            self.cond.notify_all()

    def dancing(self):
        return self.proc is not None and self.proc.poll() is None

    def state(self, room):
        if self.error:
            out = {"error": self.error}
        elif self.cache is None:
            out = {"error": "bridge"}
        else:
            try:
                out = build_state(self.cache, room)
            except (KeyError, TypeError):
                out = {"error": "bridge"}
        out["v"] = self.version
        out["dancing"] = self.dancing()
        return out

    def wait_state(self, known, room):
        self.last_seen = time.monotonic()
        with self.cond:
            if self.cache is None and not self.error:
                self.cond.wait(5)
            if self.version == known:
                self.cond.wait(25)
            return self.state(room)

    # -- bridge

    def refresh(self):
        try:
            if self.bridge is None:
                self.bridge = Bridge()
            new = fetch_cache(self.bridge)
        except NotPaired:
            self.error = "config"
            self.bump()
            return
        except CertificateChanged:
            self.error = "cert"
            self.bump()
            return
        except (RuntimeError, ValueError, KeyError):
            self.fails += 1
            self.error = "bridge"
            self.bump()
            if self.rediscover():
                self.wake_refresh.set()          # new address: try again right away
            return
        with self.cond:
            self.cache = new
            self.error = ""
            self.fails = 0
        self.bump()
        if not self.bridge.cfg.get("id"):
            try:
                found = self.bridge.bridge_id()
            except CertificateChanged:
                found = ""
            if found:
                self.bridge.cfg["id"] = found
                save_config(self.bridge.cfg)

    def rediscover(self):
        """The bridge may have a new address from the router: look it up again."""
        address = discover(self.bridge.cfg.get("id", ""))
        if address and address != self.bridge.cfg["bridge"]:
            self.bridge.cfg["bridge"] = address
            save_config(self.bridge.cfg)
            self.bridge.reset()
            return True
        return False

    def refresher(self):
        while not self.stop:
            self.refresh()
            self.wake_refresh.wait(60 if not self.error else 10)
            self.wake_refresh.clear()

    def events(self):
        while not self.stop:
            conn = None
            if self.bridge is None or self.cache is None:     # first refresh not done yet
                time.sleep(0.2)
                continue
            try:
                conn = self.bridge.connection(timeout=300)
                conn.request("GET", "/eventstream/clip/v2",
                             headers={"hue-application-key": self.bridge.cfg["key"],
                                      "Accept": "text/event-stream"})
                resp = conn.getresponse()
                if resp.status != 200:
                    raise OSError("event stream refused")
                self.wake_refresh.set()          # resync after every (re)connect
                while not self.stop:
                    line = resp.readline()
                    if not line:
                        break
                    if line.startswith(b"data:"):
                        self.on_events(json.loads(line[5:]))
            except (CertificateChanged, OSError, http.client.HTTPException, ValueError):
                pass
            finally:
                if conn is not None:
                    conn.close()
            time.sleep(3)

    def on_events(self, batch):
        changed = stale = False
        with self.cond:
            if self.cache is None:
                return
            for event in batch:
                for item in event.get("data", []):
                    rtype = item.get("type")
                    if rtype not in TYPES:
                        continue
                    known = self.cache[rtype].get(item.get("id"))
                    if event.get("type") == "update" and known is not None:
                        deep_merge(known, item)
                        changed = True
                    else:
                        stale = True
        if changed and not self.dancing():       # the dance would flood the widget
            self.bump()
        if stale:
            self.wake_refresh.set()

    # -- commands: per resource only the newest value is sent, in order

    def enqueue(self, rtype, rid, body):
        with self.qcond:
            key = (rtype, rid)
            if key in self.pending:
                deep_merge(self.pending[key], body)
            else:
                self.pending[key] = body
            self.qcond.notify()

    def worker(self):
        last = {}
        while not self.stop:
            with self.qcond:
                if not self.pending:
                    self.qcond.wait(1)
                    continue
                due = lambda k: last.get(k, 0) + GAPS.get(k[0], 0.1)
                key = min(self.pending, key=due)
                wait = due(key) - time.monotonic()
                if wait > 0:
                    self.qcond.wait(wait)
                    continue
                body = self.pending.pop(key)
            status = 0
            try:
                if self.bridge is not None:
                    status = self.bridge.request("PUT", key[0] + "/" + key[1], body)[0]
            except CertificateChanged:
                pass
            last[key] = time.monotonic()
            if status == 0:
                self.wake_refresh.set()

    # -- Caramelldansen

    def dance(self, request):
        with self.dlock:
            running = self.dancing()
            action = request.get("action", "toggle")
            if action == "stop" or (action == "toggle" and running):
                if running:
                    self.proc.terminate()
                return
            if running:
                return
            ids = [str(i) for i in request.get("ids", [])]
            if not ids:
                return
            self.proc = subprocess.Popen(
                [sys.executable, "-B", os.path.join(HERE, "caramelldansen.py")] + ids,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            threading.Thread(target=self._dance_end, args=(self.proc,), daemon=True).start()
        self.bump()

    def _dance_end(self, proc):
        proc.wait()
        time.sleep(0.6)
        self.wake_refresh.set()
        self.bump()


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    helper = None

    def log_message(self, *args):
        pass

    def reply(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def allowed(self):
        if secrets.compare_digest(self.headers.get("X-Token", ""), self.helper.token):
            return True
        self.reply(403, {"error": "token"})
        return False

    def do_GET(self):
        if not self.allowed():
            return
        url = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(url.query)
        if url.path == "/ping":
            self.reply(200, {})
        elif url.path == "/state":
            try:
                known = int(query.get("v", ["-1"])[0])
            except ValueError:
                known = -1
            self.reply(200, self.helper.wait_state(known, query.get("room", [""])[0]))
        else:
            self.reply(404, {})

    def do_POST(self):
        if not self.allowed():
            return
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", "0"))))
        except ValueError:
            self.reply(400, {})
            return
        if self.path == "/put" and body.get("type") in GAPS and isinstance(body.get("body"), dict):
            self.helper.enqueue(body["type"], str(body.get("id", "")), body["body"])
            self.reply(200, {})
        elif self.path == "/dance":
            self.helper.dance(body)
            self.reply(200, {})
        else:
            self.reply(400, {})


def serve():
    lock = open(os.path.join(RUNTIME_DIR, "ember-lights.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return
    helper = Helper()
    Handler.helper = helper
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.daemon_threads = True
    fd = os.open(RUNTIME, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump({"port": server.server_address[1], "token": helper.token, "pid": os.getpid(),
                   "code": os.path.getmtime(__file__)}, fh)
    for target in (server.serve_forever, helper.refresher, helper.events, helper.worker):
        threading.Thread(target=target, daemon=True).start()

    def on_signal(*_):
        helper.stop = True
    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)
    try:
        while not helper.stop:
            time.sleep(1)
            if time.monotonic() - helper.last_seen > IDLE_EXIT and not helper.dancing():
                break
    finally:
        if helper.dancing():
            helper.proc.terminate()
        try:
            os.unlink(RUNTIME)
        except OSError:
            pass


def running_helper():
    """Port and token of a live helper running this version of the code, else None."""
    try:
        with open(RUNTIME) as fh:
            info = json.load(fh)
        conn = http.client.HTTPConnection("127.0.0.1", info["port"], timeout=1)
        conn.request("GET", "/ping", headers={"X-Token": info["token"]})
        alive = conn.getresponse().status == 200
        conn.close()
    except (OSError, ValueError, KeyError, http.client.HTTPException):
        return None
    if not alive:
        return None
    if info.get("code") != os.path.getmtime(__file__):     # the script was updated
        try:
            os.kill(info["pid"], signal.SIGTERM)
        except OSError:
            pass
        for _ in range(30):
            time.sleep(0.1)
            if not os.path.exists(RUNTIME):
                break
        return None
    return info


def ensure():
    info = running_helper()
    if info is None:
        subprocess.Popen([sys.executable, "-B", os.path.abspath(__file__), "serve"],
                         start_new_session=True, stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(60):
            time.sleep(0.1)
            info = running_helper()
            if info is not None:
                break
    print(json.dumps({"port": info["port"], "token": info["token"]} if info else {"error": "helper"}))


# ---- command line --------------------------------------------------------------

def pair(host):
    if not host:
        sys.exit("usage: huebridge.py pair <bridge-ip>   (press the bridge button first)")
    cfg = {"bridge": host, "key": ""}
    bridge = Bridge(cfg)
    bridge._remember = lambda fingerprint: cfg.__setitem__("fingerprint", fingerprint)
    status, data = bridge.raw("POST", "/api", {"devicetype": "ember-lights#desktop", "generateclientkey": True})
    try:
        answer = json.loads(data)[0]
    except (ValueError, IndexError, KeyError):
        sys.exit("no answer from %s" % host)
    if "success" not in answer:
        sys.exit(answer.get("error", {}).get("description", "pairing failed"))
    cfg["key"] = answer["success"]["username"]
    cfg["id"] = bridge.bridge_id()
    save_config(cfg)
    print("paired, config written to " + CONFIG)


def trust():
    cfg = load_config()
    cfg.pop("fingerprint", None)
    bridge = Bridge(cfg)
    if bridge.raw("GET", "/api/0/config")[0] != 200:
        sys.exit("bridge not reachable at %s" % cfg["bridge"])
    print("certificate of %s accepted" % cfg["bridge"])


def room_group(bridge, room_name):
    rooms = bridge.get("room")
    want = room_name.strip().lower()
    room = next((r for r in rooms if not want or r["metadata"]["name"].lower() == want), None)
    if room is None:
        sys.exit("no such room; available: " + ", ".join(r["metadata"]["name"] for r in rooms))
    return next(s["rid"] for s in room["services"] if s["rtype"] == "grouped_light")


def main():
    args = sys.argv[1:]
    cmd = args[0] if args else ""
    try:
        if cmd == "serve":
            serve()
        elif cmd == "ensure":
            ensure()
        elif cmd == "state":
            try:
                print(json.dumps(build_state(fetch_cache(Bridge()), args[1] if len(args) > 1 else "")))
            except (OSError, RuntimeError, KeyError, ValueError) as exc:
                print(json.dumps({"error": "bridge", "detail": str(exc)}))
        elif cmd == "put" and len(args) == 4:
            status = Bridge().request("PUT", args[1] + "/" + args[2], json.loads(args[3]))[0]
            print(status)
            sys.exit(0 if status in (200, 207) else 1)
        elif cmd == "toggle":
            bridge = Bridge()
            gid = room_group(bridge, args[1] if len(args) > 1 else "")
            status, data = bridge.request("GET", "grouped_light/" + gid)
            on = json.loads(data)["data"][0]["on"]["on"] if status == 200 else False
            bridge.request("PUT", "grouped_light/" + gid, {"on": {"on": not on}})
        elif cmd == "dim" and len(args) >= 2:
            delta = float(args[1])
            bridge = Bridge()
            gid = room_group(bridge, args[2] if len(args) > 2 else "")
            bridge.request("PUT", "grouped_light/" + gid, {"dimming_delta": {
                "action": "up" if delta > 0 else "down", "brightness_delta": abs(delta)}})
        elif cmd == "pair":
            pair(args[1] if len(args) > 1 else "")
        elif cmd == "trust":
            trust()
        else:
            sys.exit(__doc__.strip())
    except NotPaired:
        sys.exit("not paired yet: press the bridge button, then run  huebridge.py pair <bridge-ip>")
    except CertificateChanged:
        sys.exit("the bridge's certificate changed; if that is expected run  huebridge.py trust")


if __name__ == "__main__":
    main()
