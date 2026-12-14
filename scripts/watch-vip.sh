#!/bin/bash
# Sonde la VIP toutes les 0,5 s : heure, code HTTP (000 = echec), noeud qui repond.
VIP=${1:-192.168.56.100}
while true; do
  r=$(curl -s -o /dev/null --max-time 0.4 -w '%{http_code} %header{x-served-by}' "http://$VIP/health")
  echo "$(date +%T.%3N) $r"
  sleep 0.5
done
