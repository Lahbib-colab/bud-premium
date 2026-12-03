#!/bin/bash
# Les machines virtuelles de la CI refusent la multidiffusion de matter.js
# (EHOSTUNREACH) : ses annonces Bonjour sont relayées par mDNSResponder.
#   relay.sh <journal de matter.js>
seen=""
tail -n +1 -F "$1" | sed -u $'s/\x1b\\[[0-9;]*m//g' | grep --line-buffered -oE "qname: [^ ]+ port: [0-9]+" |
while read -r _ q _ p; do
  case " $seen " in *" $q "*) continue;; esac
  seen="$seen $q"
  inst="${q%%._*}"; type="${q#*.}"; type="${type%.local}"
  echo "relais : $inst $type $p"
  if [ "$type" = "_matterc._udp" ]; then
    dns-sd -R "$inst" "_matterc._udp,_L3840,_S15,_CM" local "$p" D=3840 CM=1 VP=65521+32768 >/dev/null 2>&1 &
  else
    dns-sd -R "$inst" "$type" local "$p" >/dev/null 2>&1 &
  fi
done
