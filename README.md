# Ember Plasmoids

Three small desktop widgets for KDE Plasma 6 sharing one look: the
[Cinzel](https://fonts.google.com/specimen/Cinzel) typeface in ember red
(`#D15C40`) on a dark wallpaper.

| Widget | Id | What it does |
|---|---|---|
| Ember Clock | `org.lemonsupreme.emberclock` | Time and German date |
| Ember Words | `org.lemonsupreme.emberwords` | Fades through the lines of a text file |
| Ember Lights | `org.lemonsupreme.emberlights` | Controls the Philips Hue lights of one room |

## Install

Install the Cinzel font, then clone this repository as your user's plasmoid
folder (or copy the `org.lemonsupreme.*` folders into it):

```sh
git clone https://github.com/Zatorg/ember-plasmoids.git ~/.local/share/plasma/plasmoids
```

Add the widgets from the desktop's "Add Widgets" dialog. After editing a QML
file, reload with `plasmashell --replace`.

## Ember Lights

Talks to the Hue Bridge directly over its local API, using only Python 3
(`contents/code/huebridge.py`). Pair once: press the button on the bridge,
then run

```sh
python3 ~/.local/share/plasma/plasmoids/org.lemonsupreme.emberlights/contents/code/huebridge.py pair <bridge-ip>
```

This writes the bridge address and key to `~/.config/ember-lights/bridge.json`.

- Master switch for the room, one switch and brightness slider per light
  (drag or mouse wheel), the room's scenes as buttons
- Caramelldansen mode: flashes the colour lights through party colours on the
  beat (`contents/code/caramelldansen.py`); the previous light state comes
  back on stop or after five minutes. If you put the song at
  `~/.local/share/ember-lights/caramelldansen.<ext>`, it is played with mpv
  and the lights follow the song position (the audio file is not part of this
  repository; tempo and beat offset are constants at the top of the script)
- Room name, heading, refresh interval and language (English by default,
  German optional) are set in the widget's configuration dialog; an empty
  room name shows all lights

## Ember Words

Reads `~/Documents/ember-words.txt` by default: one message per line, `#`
starts a comment, `\n` inside a line is a line break. Interval, fade, order
and font size are configurable.

## License

MIT
