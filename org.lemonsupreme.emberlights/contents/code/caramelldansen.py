#!/usr/bin/env python3
"""Caramelldansen mode: cycle Hue lights through party colours on the beat.

Usage: caramelldansen.py <light-id> [<light-id> ...]

Talks to the bridge directly (one kept-alive HTTPS connection) because the
openhue CLI needs about 0.3 s per call. Bridge address and key come from
~/.openhue/config.yaml.

If a file ~/.local/share/ember-lights/caramelldansen.<ext> exists it is played
with mpv and the lights follow the song position; the mode then ends with the
song. Without the file the lights run silently for MAX_SECONDS. The previous
state of every light is restored at the end or on SIGTERM/SIGINT.
"""
import fcntl
import glob
import http.client
import json
import os
import re
import signal
import socket
import ssl
import subprocess
import sys
import time

BPM = 164.74              # measured tempo of the song
PHASE = 0.057             # song position of a beat, in seconds
LEAD = 0.09               # send this much early: request plus lamp reaction time
MAX_SECONDS = 300         # safety stop when no music is playing
MUSIC_GLOB = "~/.local/share/ember-lights/caramelldansen.*"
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


class Player:
    """mpv playing the song, queried for its position over the IPC socket."""

    def __init__(self, path):
        self.sock_path = os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "caramelldansen-mpv.sock")
        try:
            os.unlink(self.sock_path)
        except OSError:
            pass
        self.proc = subprocess.Popen(
            ["mpv", "--no-video", "--really-quiet", "--no-terminal", "--no-config",
             "--input-ipc-server=" + self.sock_path, path],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.sock = None
        self.buf = b""

    def running(self):
        return self.proc.poll() is None

    def position(self):
        """Song position in seconds, or None while mpv is starting or gone."""
        try:
            if self.sock is None:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.settimeout(0.2)
                s.connect(self.sock_path)
                self.sock = s
            self.sock.sendall(b'{"command":["get_property","playback-time"],"request_id":7}\n')
            deadline = time.monotonic() + 0.2
            while time.monotonic() < deadline:
                while b"\n" in self.buf:
                    line, self.buf = self.buf.split(b"\n", 1)
                    msg = json.loads(line)
                    if msg.get("request_id") == 7:
                        return msg.get("data") if msg.get("error") == "success" else None
                self.buf += self.sock.recv(4096)
        except (OSError, ValueError):
            self.sock = None
            self.buf = b""
        return None

    def stop(self):
        if self.running():
            self.proc.terminate()
            try:
                self.proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        try:
            os.unlink(self.sock_path)
        except OSError:
            pass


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
    files = sorted(glob.glob(os.path.expanduser(MUSIC_GLOB)))
    player = None
    if files:
        try:
            player = Player(files[0])
        except OSError:
            player = None

    def show(n, first):
        for i, lid in enumerate(saved):
            x, y = PALETTE[(n + i * 3) % len(PALETTE)]
            body = {"color": {"xy": {"x": x, "y": y}}, "dynamics": {"duration": 0}}
            if first:
                body["on"] = {"on": True}
                body["dimming"] = {"brightness": 100}
            bridge.put(lid, body)
            if stop["now"]:
                return

    try:
        # `origin` is the monotonic time at which the song position was zero.
        origin = None
        if player is None:
            origin = time.monotonic() - PHASE
        started = time.monotonic()
        synced = 0.0
        last = None
        first = True
        while not stop["now"]:
            now = time.monotonic()
            if player is not None:
                if not player.running():
                    break
                if origin is None or now - synced > 3.0:
                    pos = player.position()
                    now = time.monotonic()
                    if pos is not None:
                        origin = now - pos
                        synced = now
                    elif origin is None:
                        if now - started > 8:      # mpv never came up: go on without it
                            player.stop()
                            player = None
                            origin = now - PHASE
                        time.sleep(0.03)
                        continue
            elif now - started > MAX_SECONDS:
                break
            n = int((now + LEAD - origin - PHASE) // beat)
            if n != last:
                show(n, first)
                first = False
                last = n
            next_beat = origin + PHASE + (n + 1) * beat - LEAD
            time.sleep(max(0.005, min(0.05, next_beat - time.monotonic())))
    finally:
        if player is not None:
            player.stop()
        time.sleep(0.15)
        for lid, snap in saved.items():
            restore(bridge, lid, snap)


if __name__ == "__main__":
    main()
