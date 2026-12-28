#!/usr/bin/env python3
"""Ember Playtime: counts the time spent in games against a rolling limit.

  playtime.py run                 tracker loop (started by the systemd user unit)
  playtime.py status              JSON for the widget
  playtime.py config key=value …  change settings, prints the new status
  playtime.py add NAME MINUTES [YYYY-MM-DD]  book time by hand (negative to correct)
  playtime.py install|uninstall   systemd user unit ember-playtime.service

The limit applies to a sliding window: the current day plus the six days
before it. There is no weekly reset, so the budgets of two weeks cannot be
spent back to back around a week boundary.
"""
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

HOME = Path.home()
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config") / "ember-playtime" / "config.json"
DATA = Path(os.environ.get("XDG_DATA_HOME") or HOME / ".local/share") / "ember-playtime" / "data.json"
RUNTIME = Path(os.environ.get("XDG_RUNTIME_DIR") or "/tmp") / "ember-playtime.json"
UNIT = Path(os.environ.get("XDG_CONFIG_HOME") or HOME / ".config") / "systemd/user/ember-playtime.service"

TICK = 30            # seconds between samples
SESSION_GAP = 300    # a pause longer than this starts a new session
WINDOW_DAYS = 7
KEEP_DAYS = 120

DEFAULTS = {
    "limit_minutes": 840,   # allowed playtime within the window
    "warn_percent": 80,     # first warning at this share of the limit
    "nag_minutes": 5,       # reminder interval once over the limit (0 = once)
    "remind_minutes": 30,   # while playing, say what is left this often (0 = never)
    "sound": True,          # play an alert sound with urgent warnings
    "day_start": 4,         # hour at which a new day begins
    "extra": "",            # further games: "Name=text in command line; …"
    "ignore": "",           # game names or Steam app ids that do not count
    "language": "en",
}


# ---- storage ---------------------------------------------------------------

def load_json(path, fallback):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return fallback


def save_json(path, obj):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    with open(tmp, "w") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1)
    os.replace(tmp, path)


def convert(default, value):
    if isinstance(default, bool):
        return value if isinstance(value, bool) else str(value).lower() in ("1", "true", "yes", "on")
    return type(default)(value)


def load_config():
    cfg = dict(DEFAULTS)
    stored = load_json(CONFIG, {})
    for key, default in DEFAULTS.items():
        if key in stored:
            try:
                cfg[key] = convert(default, stored[key])
            except (TypeError, ValueError):
                pass
    cfg["limit_minutes"] = max(1, cfg["limit_minutes"])
    cfg["warn_percent"] = min(100, max(1, cfg["warn_percent"]))
    cfg["day_start"] = min(23, max(0, cfg["day_start"]))
    return cfg


def load_data():
    data = load_json(DATA, {})
    data.setdefault("hours", {})
    return data


def gaming_day(moment, cfg):
    """The day a moment counts for; days begin at the configured hour."""
    return (moment - dt.timedelta(hours=cfg["day_start"])).date()


def add_time(game, seconds, cfg, hour=None):
    now = dt.datetime.now()
    data = load_data()
    bucket = data["hours"].setdefault(hour or now.strftime("%Y-%m-%dT%H"), {})
    bucket[game] = round(bucket.get(game, 0) + seconds, 1)
    if bucket[game] <= 0:
        del bucket[game]
    oldest = (now - dt.timedelta(days=KEEP_DAYS)).strftime("%Y-%m-%dT%H")
    for key in [k for k in data["hours"] if k < oldest]:
        del data["hours"][key]
    save_json(DATA, data)


# ---- detecting games -------------------------------------------------------

UID = os.getuid()
_steam_names = {}


def processes():
    for entry in os.listdir("/proc"):
        if not entry.isdigit() or int(entry) == os.getpid():
            continue
        try:
            if os.stat(f"/proc/{entry}").st_uid != UID:
                continue
            with open(f"/proc/{entry}/cmdline", "rb") as f:
                cmd = f.read().replace(b"\0", b" ").decode(errors="replace").strip()
        except OSError:
            continue
        if cmd:
            yield int(entry), cmd


def environ_of(pid):
    try:
        with open(f"/proc/{pid}/environ", "rb") as f:
            raw = f.read()
    except OSError:
        return {}
    env = {}
    for item in raw.split(b"\0"):
        key, sep, value = item.partition(b"=")
        if sep:
            env[key.decode(errors="replace")] = value.decode(errors="replace")
    return env


def steam_name(appid, cmd=""):
    """Title from the app manifest, else the game's install folder, else the id."""
    if appid in _steam_names:
        return _steam_names[appid]
    name = None
    libraries = set()
    for root in (HOME / ".local/share/Steam", HOME / ".steam/steam"):
        libraries.add(root)
        try:
            text = (root / "steamapps/libraryfolders.vdf").read_text(errors="replace")
        except OSError:
            continue
        libraries.update(Path(p) for p in re.findall(r'"path"\s+"([^"]+)"', text))
    for lib in libraries:
        try:
            text = (lib / f"steamapps/appmanifest_{appid}.acf").read_text(errors="replace")
        except OSError:
            continue
        found = re.search(r'"name"\s+"([^"]*)"', text)
        if found:
            name = found.group(1)
            break
    if not name:
        folders = [f for f in re.findall(r"steamapps/common/([^/]+)/", cmd)
                   if not re.match(r"Proton|Steam ?Linux ?Runtime|Steamworks", f, re.I)]
        name = folders[-1] if folders else None
    if name:
        _steam_names[appid] = name
    return name or f"Steam {appid}"


def gamemode_pids():
    """Games registered with Feral GameMode (Lutris, gamemoderun)."""
    try:
        out = subprocess.run(
            ["gdbus", "call", "--session", "--dest", "com.feralinteractive.GameMode",
             "--object-path", "/com/feralinteractive/GameMode",
             "--method", "com.feralinteractive.GameMode.ListGames"],
            capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    return [int(pid) for pid in re.findall(r"\((\d+),", out)]


def process_label(cmd):
    exe = re.search(r"([^\\/]+)\.exe\b", cmd, re.I)
    if exe:
        return exe.group(1)
    return os.path.basename(cmd.split(" ")[0]) or "Game"


def parse_extra(text):
    rules = []
    for part in re.split(r"[;\n]", text):
        name, sep, pattern = part.partition("=")
        if sep and name.strip() and pattern.strip():
            rules.append((name.strip(), pattern.strip().lower()))
    return rules


def detect(cfg):
    """Names of the games running right now, most reliable source first."""
    found = []
    rules = parse_extra(cfg["extra"])
    cmds = dict(processes())
    lutris = None
    for pid, cmd in cmds.items():
        steam = re.search(r"SteamLaunch AppId=(\d+)", cmd)
        if steam:
            name = steam_name(steam.group(1), cmd)
            ignored = steam.group(1) in [s.strip() for s in cfg["ignore"].split(",")]
            if not ignored and name not in found:
                found.append(name)
            continue
        low = cmd.lower()
        for name, pattern in rules:
            if pattern in low and name not in found:
                found.append(name)
    if not found:
        for pid in cmds:
            env = environ_of(pid)
            if "LUTRIS_GAME_UUID" in env:
                lutris = env.get("GAME_NAME") or "Lutris"
                break
        if lutris:
            found.append(lutris)
    if not found:
        for pid in gamemode_pids():
            if pid in cmds:
                found.append(process_label(cmds[pid]))
                break
    ignore = [s.strip().lower() for s in cfg["ignore"].split(",") if s.strip()]
    return [g for g in found if not any(i in g.lower() for i in ignore)]


def screen_locked():
    try:
        out = subprocess.run(
            ["gdbus", "call", "--session", "--dest", "org.freedesktop.ScreenSaver",
             "--object-path", "/ScreenSaver", "--method", "org.freedesktop.ScreenSaver.GetActive"],
            capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return False
    return "true" in out


# ---- summary ---------------------------------------------------------------

def summary(cfg):
    now = dt.datetime.now()
    today = gaming_day(now, cfg)
    days = [today - dt.timedelta(days=i) for i in range(WINDOW_DAYS - 1, -1, -1)]
    per_day = {d: 0.0 for d in days}
    per_game = {}
    for key, games in load_data()["hours"].items():
        try:
            day = gaming_day(dt.datetime.strptime(key, "%Y-%m-%dT%H"), cfg)
        except ValueError:
            continue
        if day in per_day:
            for game, seconds in games.items():
                per_day[day] += seconds
                per_game[game] = per_game.get(game, 0) + seconds
    limit = cfg["limit_minutes"] * 60
    used = sum(per_day.values())
    warn_at = limit * cfg["warn_percent"] / 100

    # Days until the window is back under the limit without further play.
    clear_in, rest = 0, used
    for day in days:
        if rest < limit:
            break
        rest -= per_day[day]
        clear_in += 1

    runtime = load_json(RUNTIME, {})
    alive = time.time() - runtime.get("ts", 0) < TICK * 3
    playing = runtime.get("playing") if alive else None
    rollover = (dt.datetime.combine(today + dt.timedelta(days=1), dt.time(cfg["day_start"])))
    return {
        "limit": limit,
        "used": round(used),
        "remaining": round(limit - used),
        "warn_at": round(warn_at),
        "level": 2 if used >= limit else 1 if used >= warn_at else 0,
        "today": round(per_day[today]),
        "days": [{"date": d.isoformat(), "weekday": d.weekday(), "seconds": round(per_day[d])} for d in days],
        "frees": round(per_day[days[0]]),
        "rollover": rollover.strftime("%H:%M"),
        "clear_in_days": clear_in,
        "games": [{"name": n, "seconds": round(s)}
                  for n, s in sorted(per_game.items(), key=lambda kv: -kv[1])[:3]],
        "playing": playing,
        "session": round(time.time() - runtime["since"]) if playing and runtime.get("since") else 0,
        "tracker": alive,
        "config": cfg,
    }


def fmt(seconds):
    minutes = max(0, round(seconds / 60))
    return f"{minutes // 60}h {minutes % 60:02d}m" if minutes >= 60 else f"{minutes}m"


# ---- tracker ---------------------------------------------------------------

SOUNDS = ("/usr/share/sounds/ocean/stereo/dialog-error-critical.oga",
          "/usr/share/sounds/freedesktop/stereo/dialog-warning.oga")


def notify(title, body, critical=False, sound=False):
    try:
        subprocess.run(["notify-send", "-a", "Ember Playtime", "-i", "input-gaming",
                        "-u", "critical" if critical else "normal", title, body], timeout=10)
        clip = next((f for f in SOUNDS if os.path.exists(f)), None)
        if sound and clip:
            subprocess.Popen(["pw-play", clip], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        pass


def warn(cfg, game, started, flags, state):
    """Send at most one notification per tick.

    Urgent ones (critical: they stay on screen until dismissed, also over a
    fullscreen game) come when a game starts, from the warning threshold on
    and above the limit; below the threshold there is a plain reminder of
    what is left. flags remember what was said this session.
    """
    st = summary(cfg)
    de = cfg["language"] == "de"
    now = time.time()
    left, over = fmt(st["remaining"]), fmt(-st["remaining"])
    span = (f"{fmt(st['used'])} von {fmt(st['limit'])} in den letzten 7 Tagen verbraucht." if de
            else f"{fmt(st['used'])} of {fmt(st['limit'])} used in the last 7 days.")

    def due(minutes):
        return minutes and now - state.get("last", 0) >= minutes * 60

    def send(title, body, urgent):
        state["last"] = now
        notify(title, body, critical=urgent, sound=urgent and cfg["sound"])

    if st["level"] == 2:
        if started or "over" not in flags or due(cfg["nag_minutes"]):
            flags.update(("over", "soon", "warn"))
            send(f"{game}: Limit erreicht, aufhören!" if de else f"{game}: limit reached, stop!",
                 span + (f" Du bist {over} drüber." if de else f" You are {over} over."), True)
    elif started:
        if st["level"] == 1:
            flags.add("warn")
        send(f"{game}: noch {left} Spielzeit" if de else f"{game}: {left} of playtime left", span, True)
    elif st["remaining"] <= 600 and st["limit"] - st["warn_at"] > 600 and "soon" not in flags:
        flags.update(("soon", "warn"))
        send("Noch 10 Minuten Spielzeit!" if de else "10 minutes of playtime left!", span, True)
    elif st["level"] == 1 and "warn" not in flags:
        flags.add("warn")
        send(f"Limit rückt näher: noch {left}" if de else f"Close to the limit: {left} left", span, True)
    elif due(cfg["remind_minutes"] if st["level"] == 0 else max(5, cfg["remind_minutes"] // 3)):
        send(f"Noch {left} Spielzeit" if de else f"{left} of playtime left", span, st["level"] == 1)


def run():
    last = time.monotonic()      # does not advance during suspend
    since = None                 # start of the current session (wall clock)
    last_play = 0.0
    flags, state = set(), {}
    while True:
        cfg = load_config()
        tick = time.monotonic()
        elapsed = min(tick - last, TICK * 2)
        last = tick
        try:
            games = detect(cfg)
            playing = games[0] if games and not screen_locked() else None
            now = time.time()
            if playing:
                started = since is None or now - last_play > SESSION_GAP
                if started:
                    since = now - elapsed
                    flags, state = set(), {}
                last_play = now
                add_time(playing, elapsed, cfg)
                warn(cfg, playing, started, flags, state)
            save_json(RUNTIME, {"ts": now, "playing": playing, "since": since if playing else None})
        except Exception as error:  # keep counting whatever happens in one sample
            print(f"sample failed: {error!r}", file=sys.stderr, flush=True)
        time.sleep(TICK)


# ---- commands --------------------------------------------------------------

def set_config(pairs):
    stored = load_json(CONFIG, {})
    for pair in pairs:
        key, sep, value = pair.partition("=")
        if not sep or key not in DEFAULTS:
            sys.exit(f"unknown setting: {pair} (known: {', '.join(DEFAULTS)})")
        try:
            stored[key] = convert(DEFAULTS[key], value)
        except ValueError:
            sys.exit(f"bad value for {key}: {value}")
    save_json(CONFIG, stored)


def install():
    UNIT.parent.mkdir(parents=True, exist_ok=True)
    UNIT.write_text(f"""[Unit]
Description=Ember Playtime tracker (counts time spent in games)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
ExecStart=/usr/bin/env python3 -B {Path(__file__).resolve()} run
Restart=on-failure
RestartSec=10

[Install]
WantedBy=graphical-session.target
""")
    subprocess.run(["systemctl", "--user", "daemon-reload"], check=True)
    subprocess.run(["systemctl", "--user", "enable", "--now", UNIT.name], check=True)
    subprocess.run(["systemctl", "--user", "restart", UNIT.name], check=True)
    print(f"installed and started {UNIT.name}")


def uninstall():
    subprocess.run(["systemctl", "--user", "disable", "--now", UNIT.name])
    UNIT.unlink(missing_ok=True)
    subprocess.run(["systemctl", "--user", "daemon-reload"])
    print(f"removed {UNIT.name} (recorded time stays in {DATA})")


def main():
    command = sys.argv[1] if len(sys.argv) > 1 else "status"
    if command == "run":
        run()
    elif command == "status":
        print(json.dumps(summary(load_config())))
    elif command == "config":
        set_config(sys.argv[2:])
        print(json.dumps(summary(load_config())))
    elif command == "add":
        try:
            name, minutes = sys.argv[2], float(sys.argv[3])
            day = dt.date.fromisoformat(sys.argv[4]) if len(sys.argv) > 4 else None
        except (IndexError, ValueError):
            sys.exit("usage: playtime.py add NAME MINUTES [YYYY-MM-DD]")
        # A given day is booked at noon, safely inside that day.
        add_time(name, minutes * 60, load_config(), day and f"{day.isoformat()}T12")
        print(json.dumps(summary(load_config())))
    elif command == "detect":
        print(json.dumps(detect(load_config())))
    elif command == "install":
        install()
    elif command == "uninstall":
        uninstall()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
