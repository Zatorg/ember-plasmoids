#!/usr/bin/env python3
"""Caramelldansen mode: cycle Hue lights through party colours on the beat.

Usage: caramelldansen.py <light-id> [<light-id> ...]

Talks to the bridge directly (one kept-alive HTTPS connection) because the
openhue CLI needs about 0.3 s per call. Bridge address and key come from
~/.openhue/config.yaml. The previous state of every light is restored on
SIGTERM/SIGINT or after MAX_SECONDS.
"""
import fcntl
import http.client
import json
import os
import re
import signal
import ssl
import sys
import time

BPM = 165                 # tempo of the song
MAX_SECONDS = 300         # safety stop
PALETTE = [               # CIE xy, saturated
    (0.675, 0.322),       # red
    (0.250, 0.100),       # purple
    (0.160, 0.330),       # cyan
    (0.440, 0.500),       # yellow
    (0.450, 0.200),       # pink
    (0.210, 0.670),       # green
    (0.153, 0.060),       # blue
    (0.580, 0.390),       # orange
]


def config():
    text = open(os.path.expanduser("~/.openhue/config.yaml")).read()
    bridge = re.search(r"^bridge:\s*(\S+)", text, re.M).group(1)
    key = re.search(r"^key:\s*(\S+)", text, re.M).group(1)
    return bridge.strip("\"'"), key.strip("\"'")


class Bridge:
    def __init__(self):
        self.host, self.key = config()
        # The bridge uses a self-signed certificate; it is only reached on the LAN.
        self.ctx = ssl._create_unverified_context()
        self.conn = None

    def request(self, method, path, body=None):
        for attempt in (1, 2):
            try:
                if self.conn is None:
                    self.conn = http.client.HTTPSConnection(self.host, timeout=4, context=self.ctx)
                self.conn.request(method, "/clip/v2/resource/" + path,
                                  body=json.dumps(body) if body is not None else None,
                                  headers={"hue-application-key": self.key,
                                           "Content-Type": "application/json"})
                resp = self.conn.getresponse()
                data = resp.read()
                return resp.status, data
            except (OSError, http.client.HTTPException):
                self.conn = None
                if attempt == 2:
                    return 0, b""

    def light(self, lid):
        status, data = self.request("GET", "light/" + lid)
        if status != 200:
            return None
        return json.loads(data)["data"][0]

    def put(self, lid, body):
        return self.request("PUT", "light/" + lid, body)[0]


def snapshot(light):
    """The part of a light's state that is put back afterwards."""
    snap = {"on": light.get("on", {}).get("on", False)}
    if "dimming" in light:
        snap["brightness"] = light["dimming"]["brightness"]
    ct = light.get("color_temperature") or {}
    if ct.get("mirek_valid") and ct.get("mirek"):
        snap["mirek"] = ct["mirek"]
    elif "color" in light:
        snap["xy"] = light["color"]["xy"]
    return snap


def restore(bridge, lid, snap):
    body = {"on": {"on": True}, "dynamics": {"duration": 400}}
    if "brightness" in snap:
        body["dimming"] = {"brightness": snap["brightness"]}
    if "mirek" in snap:
        body["color_temperature"] = {"mirek": snap["mirek"]}
    elif "xy" in snap:
        body["color"] = {"xy": snap["xy"]}
    bridge.put(lid, body)
    if not snap["on"]:
        time.sleep(0.1)
        bridge.put(lid, {"on": {"on": False}})


def main():
    ids = sys.argv[1:]
    if not ids:
        sys.exit("usage: caramelldansen.py <light-id> ...")
    # Only one instance at a time: a second start is a silent no-op.
    lock = open(os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "caramelldansen.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        return
    bridge = Bridge()

    saved = {}
    for lid in ids:
        light = bridge.light(lid)
        if light and "color" in light:
            saved[lid] = snapshot(light)
    if not saved:
        sys.exit("no colour lights reachable")

    stop = {"now": False}
    def on_signal(*_):
        stop["now"] = True
    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)

    beat = 60.0 / BPM
    start = time.monotonic()
    n = 0
    try:
        while not stop["now"] and time.monotonic() - start < MAX_SECONDS:
            for i, lid in enumerate(saved):
                x, y = PALETTE[(n + i * 3) % len(PALETTE)]
                body = {"color": {"xy": {"x": x, "y": y}}, "dynamics": {"duration": 0}}
                if n == 0:
                    body["on"] = {"on": True}
                    body["dimming"] = {"brightness": 100}
                bridge.put(lid, body)
                if stop["now"]:
                    break
            n = max(n + 1, int((time.monotonic() - start) / beat))   # skip beats if behind
            # Stay on the beat grid even when a request was slow.
            wait = start + n * beat - time.monotonic()
            while wait > 0 and not stop["now"]:
                time.sleep(min(wait, 0.05))
                wait = start + n * beat - time.monotonic()
    finally:
        time.sleep(0.15)
        for lid, snap in saved.items():
            restore(bridge, lid, snap)


if __name__ == "__main__":
    main()
