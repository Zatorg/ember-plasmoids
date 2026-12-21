#!/bin/bash
# Global keyboard shortcuts for Ember Lights (KDE Plasma 6):
#   Meta+F10  room on/off      Meta+F11  dimmer      Meta+F12  brighter
# Usage: install-shortcuts.sh [<room name>]     (no name: the first room)
#
# Writes three hidden launchers with X-KDE-Shortcuts to
# ~/.local/share/applications; KDE's shortcut service picks them up after
# kbuildsycoca6. Note: Plasma binds Meta+F10 to KWin's "Present Windows (All
# desktops)" by default. Move that one first (System Settings → Shortcuts →
# KWin) or change the keys below.
set -euo pipefail
ROOM=${1:-}
HUE="$HOME/.local/share/plasma/plasmoids/org.lemonsupreme.emberlights/contents/code/huebridge.py"
APPS="$HOME/.local/share/applications"
mkdir -p "$APPS"

launcher() {  # <id> <name> <key> <command...>
    local id=$1 name=$2 key=$3; shift 3
    local exec="python3 -B \"$HUE\" $*"
    [[ -n $ROOM ]] && exec+=" \"$ROOM\""
    printf '%s\n' '[Desktop Entry]' 'Type=Application' "Name=$name" "Exec=$exec" \
        'Icon=redshift-status-on' 'NoDisplay=true' 'StartupNotify=false' \
        "X-KDE-Shortcuts=$key" > "$APPS/$id.desktop"
    # Forget an earlier binding so the key above is applied.
    gdbus call --session --dest org.kde.kglobalaccel --object-path /kglobalaccel \
        --method org.kde.KGlobalAccel.unregister "$id.desktop" "_launch" >/dev/null 2>&1 || true
}

launcher ember-lights-toggle   "Ember Lights: room on/off" "Meta+F10" toggle
launcher ember-lights-dimmer   "Ember Lights: dimmer"      "Meta+F11" dim -10
launcher ember-lights-brighter "Ember Lights: brighter"    "Meta+F12" dim +10
kbuildsycoca6 >/dev/null 2>&1
echo "Shortcuts installed: Meta+F10 on/off, Meta+F11 dimmer, Meta+F12 brighter"
