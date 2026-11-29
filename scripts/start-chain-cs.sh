#!/bin/bash
# Demarre le chain opencode-v2 (superviseur) au demarrage / rattachement du
# codespace. IDEMPOTENT : si le superviseur tourne deja, ne fait rien.
set -u

CHAIN="${CHAIN_DIR:-/workspaces/relais-tufani}"
HOME_DIR="${HOME_DIR:-$HOME}"
DEST="$HOME_DIR/opencode-v2"
PIDFILE="$DEST/secrets/supervisor.pid"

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
setsid bash "$DEST/supervisor.sh" > "$DEST/logs/supervisor.log" 2>&1 < /dev/null &
echo $! > "$PIDFILE"
sleep 3
echo "[start-chain] superviseur lance (pid $(cat "$PIDFILE"))"
