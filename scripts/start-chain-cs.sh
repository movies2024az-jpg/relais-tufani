#!/bin/bash
# Demarre le chain opencode-v2 (superviseur) au demarrage / rattachement du
# codespace. IDEMPOTENT : si le superviseur tourne deja, ne fait rien.
#
# TOR_MODE=1 est OBLIGATOIRE : en IP directe, le quota free opencode est
# epuise sur TOUS les modeles (mesure du 2026-11-30 : 10/10 en QUOTA via IP
# directe, 3/3 OK via Tor). Le serveur opencode DOIT sortir par Tor.
set -u

CHAIN="${CHAIN_DIR:-/workspaces/relais-tufani}"
HOME_DIR="${HOME_DIR:-$HOME}"
DEST="$HOME_DIR/opencode-v2"
PIDFILE="$DEST/secrets/supervisor.pid"
BRIDGE_PORT=8899
SOCKS_PORT=19050

if [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
  echo "[start-chain] superviseur deja actif (pid $(cat "$PIDFILE"))"
  exit 0
fi

if [ ! -f "$DEST/supervisor.sh" ]; then
  echo "[start-chain] installation absente -> rien a faire"
  exit 0
fi

mkdir -p "$DEST/logs" "$DEST/secrets"
cd "$DEST" || exit 1

# Sortie par Tor (le relais Tor du PC est expose sur 19050 via le tunnel SSH).
export HTTP_PROXY="http://127.0.0.1:$BRIDGE_PORT"
export HTTPS_PROXY="http://127.0.0.1:$BRIDGE_PORT"
export http_proxy="$HTTP_PROXY"
export https_proxy="$HTTPS_PROXY"
export ALL_PROXY="socks5h://127.0.0.1:$SOCKS_PORT"
export all_proxy="$ALL_PROXY"
# CRUCIAL : opencode se parle a lui-meme en local (adaptateur ->
# 127.0.0.1:49375). Sans NO_PROXY, la connexion locale part aussi dans le
# pont Tor et echoue en "SOCKS5 connect refused" -> 502 sur toute requete.
export NO_PROXY="127.0.0.1,localhost,::1"
export no_proxy="$NO_PROXY"
export TOR_MODE=1

setsid bash "$DEST/supervisor.sh" > "$DEST/logs/supervisor.log" 2>&1 < /dev/null &
echo $! > "$PIDFILE"
sleep 3
echo "[start-chain] superviseur lance en TOR_MODE=1 (pid $(cat "$PIDFILE"))"