#!/bin/sh
# Fast path for the widget: PUT a JSON body to one light on the Hue Bridge.
# Usage: hue-put.sh <light-id> '<json>'
# About three times quicker than the openhue CLI, which loads the whole home
# first. Bridge address and key come from ~/.openhue/config.yaml; the key is
# passed to curl on stdin so it does not show up in the process list.
cfg="$HOME/.openhue/config.yaml"
ip=$(sed -n 's/^bridge: *//p' "$cfg" | tr -d "\"'")
key=$(sed -n 's/^key: *//p' "$cfg" | tr -d "\"'")
printf 'hue-application-key: %s\n' "$key" |
    curl -sk -m 3 -o /dev/null -w '%{http_code}\n' -X PUT -H @- -d "$2" \
         "https://$ip/clip/v2/resource/light/$1"
