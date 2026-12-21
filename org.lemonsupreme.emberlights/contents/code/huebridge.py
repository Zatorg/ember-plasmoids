#!/usr/bin/env python3
"""Minimal Philips Hue Bridge client for the Ember Lights widget.

  huebridge.py pair [<bridge-ip>]         press the bridge button first; writes the config
  huebridge.py state [<room name>]        lights and scenes of a room as JSON (no name: all lights)
  huebridge.py put <type> <id> '<json>'   change a light, grouped_light or scene

Bridge address and application key are stored in
~/.config/ember-lights/bridge.json. Only the Python standard library is used.
"""
import http.client
import json
import os
import ssl
import sys

CONFIG = os.path.expanduser("~/.config/ember-lights/bridge.json")


def load_config():
    with open(CONFIG) as fh:
        cfg = json.load(fh)
    return cfg["bridge"], cfg["key"]


class Bridge:
    """One kept-alive HTTPS connection to the bridge's CLIP v2 API."""

    def __init__(self, host=None, key=None):
        if host is None:
            host, key = load_config()
        self.host, self.key = host, key
        # The bridge uses a self-signed certificate; it is only reached on the LAN.
        self.ctx = ssl._create_unverified_context()
        self.conn = None

    def raw(self, method, url, body=None):
        headers = {"Content-Type": "application/json"}
        if self.key:
            headers["hue-application-key"] = self.key
        for attempt in (1, 2):
            try:
                if self.conn is None:
                    self.conn = http.client.HTTPSConnection(self.host, timeout=4, context=self.ctx)
                self.conn.request(method, url, body=json.dumps(body) if body is not None else None,
                                  headers=headers)
                resp = self.conn.getresponse()
                return resp.status, resp.read()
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


def state(room_name):
    bridge = Bridge()
    lights = bridge.get("light")
    rooms = bridge.get("room")
    want = room_name.strip().lower()
    room = None
    if want:
        room = next((r for r in rooms if r["metadata"]["name"].lower() == want), None)
        if room is None:
            return {"error": "room", "rooms": [r["metadata"]["name"] for r in rooms]}
        devices = {c["rid"] for c in room["children"] if c["rtype"] == "device"}
        lights = [l for l in lights if l["owner"]["rid"] in devices]
    out = {
        "group": "",
        "lights": sorted(({
            "lid": l["id"],
            "name": l["metadata"]["name"],
            "isOn": bool(l.get("on", {}).get("on")),
            "bri": float(l["dimming"]["brightness"]) if "dimming" in l else 100.0,
            "dimmable": "dimming" in l,
        } for l in lights), key=lambda l: l["name"].lower()),
        "scenes": [],
    }
    if room is not None:
        out["group"] = next((s["rid"] for s in room["services"] if s["rtype"] == "grouped_light"), "")
        out["scenes"] = sorted(({
            "sid": s["id"],
            "name": s["metadata"]["name"],
            "active": s.get("status", {}).get("active", "inactive") != "inactive",
        } for s in bridge.get("scene") if s["group"]["rid"] == room["id"]),
            key=lambda s: s["name"].lower())
    return out


def pair(host):
    if not host:
        sys.exit("usage: huebridge.py pair <bridge-ip>   (press the bridge button first)")
    bridge = Bridge(host, "")
    status, data = bridge.raw("POST", "/api", {"devicetype": "ember-lights#desktop", "generateclientkey": True})
    try:
        answer = json.loads(data)[0]
    except (ValueError, IndexError, KeyError):
        sys.exit("no answer from %s" % host)
    if "success" not in answer:
        sys.exit(answer.get("error", {}).get("description", "pairing failed"))
    os.makedirs(os.path.dirname(CONFIG), exist_ok=True)
    fd = os.open(CONFIG, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as fh:
        json.dump({"bridge": host, "key": answer["success"]["username"]}, fh)
    print("paired, config written to " + CONFIG)


def main():
    args = sys.argv[1:]
    cmd = args[0] if args else ""
    if cmd == "state":
        try:
            print(json.dumps(state(args[1] if len(args) > 1 else "")))
        except (OSError, RuntimeError, KeyError, ValueError) as exc:
            print(json.dumps({"error": "bridge", "detail": str(exc)}))
    elif cmd == "put" and len(args) == 4:
        status, _ = Bridge().request("PUT", args[1] + "/" + args[2], json.loads(args[3]))
        print(status)
        sys.exit(0 if status == 200 or status == 207 else 1)
    elif cmd == "pair":
        pair(args[1] if len(args) > 1 else "")
    else:
        sys.exit(__doc__.strip())


if __name__ == "__main__":
    main()
