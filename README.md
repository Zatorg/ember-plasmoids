# Ember Plasmoids

Four small desktop widgets for KDE Plasma 6 sharing one look: the
[Cinzel](https://fonts.google.com/specimen/Cinzel) typeface in ember red
(`#D15C40`) on a dark wallpaper.

| Widget | Id | What it does |
|---|---|---|
| Ember Clock | `org.lemonsupreme.emberclock` | Time and German date |
| Ember Words | `org.lemonsupreme.emberwords` | Fades through the lines of a text file |
| Ember Lights | `org.lemonsupreme.emberlights` | Controls the Philips Hue lights of one room |
| Ember Playtime | `org.lemonsupreme.emberplaytime` | Counts time spent in games against a rolling seven-day limit and warns before it is reached |

## Install

Install the Cinzel font, then clone this repository as your user's plasmoid
folder (or copy the `org.lemonsupreme.*` folders into it):

```sh
git clone https://github.com/Zatorg/ember-plasmoids.git ~/.local/share/plasma/plasmoids
```

Add the widgets from the desktop's "Add Widgets" dialog. After editing a QML
file, reload with `plasmashell --replace`.

## Ember Lights

Controls the Philips Hue lights of one room, on the desktop or as an icon in
a panel (click opens the controls, middle-click switches the room).

- Room switch and room brightness, one switch and brightness slider per light
  (drag or mouse wheel), the room's scenes as buttons
- Click the colour dot in front of a light for a warm-to-cool slider and
  colour swatches
- Changes made elsewhere (app, wall switch) show up within a fraction of a
  second; lights without connection are greyed out
- Room name, heading and language (English by default, German optional) are
  set in the widget's configuration dialog; an empty room name shows all
  lights

### Setup

Only Python 3 is needed. Pair once: press the button on the bridge, then run

```sh
python3 ~/.local/share/plasma/plasmoids/org.lemonsupreme.emberlights/contents/code/huebridge.py pair <bridge-ip>
```

This writes the bridge address, key, bridge id and certificate fingerprint to
`~/.config/ember-lights/bridge.json`.

### How it works

`contents/code/huebridge.py` talks to the bridge's local API. The widget
starts it as a small background helper that keeps one connection open,
follows the bridge's event stream and serves the widget on 127.0.0.1 (random
port, token-protected). The helper exits by itself about 90 seconds after the
last widget went away.

- If the bridge gets a new address from the router, the helper finds it again
  via mDNS (`avahi-browse`) and updates the config.
- The bridge's certificate is remembered on first contact and checked on
  every connection. If it ever changes legitimately, run `huebridge.py trust`.

### Keyboard shortcuts

`extras/install-shortcuts.sh [<room>]` sets up three global shortcuts:

| Key | Action |
|---|---|
| `Meta+F10` | room on/off |
| `Meta+F11` | dimmer (−10 %) |
| `Meta+F12` | brighter (+10 %) |

Plasma binds `Meta+F10` to KWin's "Present Windows (All desktops)" by
default; move that one first or edit the keys in the script. The shortcuts
run these commands, which you can also bind yourself:

```sh
huebridge.py toggle [<room>]       # room on/off
huebridge.py dim +10 [<room>]      # brighter
huebridge.py dim -10 [<room>]      # dimmer
```

### Caramelldansen mode

Flashes the colour lights through party colours on the beat
(`contents/code/caramelldansen.py`); the previous light state comes back on
stop. If you put the song at `~/.local/share/ember-lights/caramelldansen.<ext>`,
it is played with mpv and the lights follow the song position (the audio file
is not part of this repository; tempo and beat offset are constants at the
top of the script). Without the file the lights run silently for five
minutes.

## Ember Playtime

Shows how much you played in the last seven days, against a limit you set,
and warns with desktop notifications before the limit is reached. Works on
the desktop or as an icon in a panel.

- The limit applies to a sliding window: today plus the six days before.
  There is no weekly reset, so two weekly budgets cannot be spent back to
  back around a week boundary (a full Sunday followed by a full Monday).
  Time only comes back when a day drops out of the window.
- One bar per day; the thin line is the daily average that exactly uses up
  the limit
- Reminders while a game runs: what is left when the game starts, again
  every 30 minutes, three times as often past the warning threshold (80 % by
  default), ten minutes before the limit, and every 5 minutes once over it.
  From the game start and the threshold on they are critical notifications
  (they stay until dismissed, also over a fullscreen game) with an alert
  sound.
- In a panel the icon shows the time that is left next to it
- Days begin at 04:00 by default, so a late night counts for the evening
  before. Time with the screen locked or the computer suspended is not
  counted.
- Limit, warning threshold, reminder intervals, sound, start of day and language are
  set in the widget's configuration dialog and shared by all Ember Playtime
  widgets

### Setup

Only Python 3 is needed (plus `gdbus`, `notify-send` and `pw-play`, which a
Plasma desktop has). Start the tracker once; it runs as a systemd user service from
then on:

```sh
python3 ~/.local/share/plasma/plasmoids/org.lemonsupreme.emberplaytime/contents/code/playtime.py install
```

### What counts as a game

`contents/code/playtime.py run` looks at the running programs every 30
seconds:

- anything launched through Steam (titles come from the app manifests)
- games started by Lutris
- programs registered with Feral GameMode (`gamemoderun`)
- further programs you list under "Further games" as
  `Name=text from the command line`, separated by semicolons

Names or Steam app ids under "Do not count" are skipped. The recorded time
is kept per hour and game in `~/.local/share/ember-playtime/data.json`, the
settings in `~/.config/ember-playtime/config.json`.

```sh
playtime.py status                   # the numbers the widget shows, as JSON
playtime.py detect                   # games found right now
playtime.py add "Name" 90 2026-12-27 # book 90 minutes by hand for a day
playtime.py config limit_minutes=600 # change a setting from the terminal
playtime.py uninstall                # stop and remove the service
```

## Ember Words

Reads `~/Documents/ember-words.txt` by default: one message per line, `#`
starts a comment, `\n` inside a line is a line break. Interval, fade, order
and font size are configurable.

## License

MIT
