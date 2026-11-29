#!/bin/bash
# Installe le chain opencode-v2 dans le codespace. IDEMPOTENT : peut etre
# relance a chaque reconstruction de la machine.
#
# (2026-11-29) L'image du codespace a change (alpine/musl -> puis ubuntu) :
# on detecte la libc et on installe le bon binaire opencode.
set -u

CHAIN="${CHAIN_DIR:-/workspaces/relais-tufani}"
HOME_DIR="${HOME_DIR:-$HOME}"
BIN_DIR="$HOME_DIR/.opencode/bin"
DEST="$HOME_DIR/opencode-v2"
OC_VER="v2.4.1"

log() { echo "[install-chain] $*"; }

log "HOME=$HOME_DIR CHAIN=$CHAIN"

mkdir -p "$BIN_DIR" "$DEST/logs" "$DEST/secrets" \
  "$HOME_DIR/.config/opencode" "$HOME_DIR/.local/share/opencode" || exit 1

# --- binaire opencode (adapter a la libc) --------------------------------
if "$BIN_DIR/opencode" --version 2>/dev/null | grep -q "$OC_VER"; then
  log "opencode $OC_VER deja installe"
else
  ASSET="opencode-linux-x64-musl.tar.gz"
  if command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | head -1 | grep -qi musl; then
    ASSET="opencode-linux-x64-musl.tar.gz"
  elif command -v ldd >/dev/null 2>&1 && ldd --version 2>&1 | head -1 | grep -qi glibc; then
    ASSET="opencode-linux-x64.tar.gz"
  else
    # pas de ldd (alpine minimal) -> musl par defaut
    ASSET="opencode-linux-x64-musl.tar.gz"
  fi
  log "installation opencode $OC_VER ($ASSET)"
  cd /tmp || exit 1
  rm -rf ocx oc.tar.gz
  if curl -fsSL -o oc.tar.gz \
      "https://github.com/sst/opencode/releases/download/$OC_VER/$ASSET"; then
    mkdir -p ocx && tar xzf oc.tar.gz -C ocx
    BIN=$(find /tmp/ocx -maxdepth 3 -type f -name opencode | head -1)
    if [ -n "$BIN" ]; then
      cp "$BIN" "$BIN_DIR/opencode" && chmod +x "$BIN_DIR/opencode"
    fi
  fi
  log "version : $("$BIN_DIR/opencode" --version 2>&1 | head -1)"
fi

# --- compatibilite /home/codespace (les scripts existants pointent la) --
if [ ! -e /home/codespace ] && [ "$HOME_DIR" != "/home/codespace" ]; then
  sudo ln -sfn "$HOME_DIR" /home/codespace 2>/dev/null \
    && log "lien /home/codespace -> $HOME_DIR cree" \
    || log "WARNING: impossible de creer le lien /home/codespace"
fi

# --- config opencode canonique ------------------------------------------
cp -f "$CHAIN/scripts/opencode-v2-opencode.json" \
  "$HOME_DIR/.config/opencode/opencode.json" 2>/dev/null \
  && log "config opencode.json installee"

# --- chain dir : on prefere /home/vscode/opencode-v2 (meme chemin que
#     le lien /home/codespace/opencode-v2) -------------------------------
cp -f "$CHAIN/scripts/opencode-v2-supervisor-cs.sh" "$DEST/supervisor.sh" 2>/dev/null
cp -f "$CHAIN/scripts/opencode-v2-http-socks-bridge.py" "$DEST/http-socks-bridge.py" 2>/dev/null
cp -f "$CHAIN/scripts/opencode-v2-rotate-tor-cs.sh" "$DEST/rotate-tor.sh" 2>/dev/null
cp -f "$CHAIN/scripts/opencode-v2-adapter.py" "$DEST/opencode-v2-adapter.py" 2>/dev/null
cp -f "$CHAIN/scripts/opencode-v2-opencode.json" "$DEST/opencode.json" 2>/dev/null
chmod +x "$DEST/supervisor.sh" "$DEST/rotate-tor.sh" 2>/dev/null
log "scripts copies dans $DEST"

# --- lanceur pour le tunnel local ---------------------------------------
cat > "$HOME_DIR/start-supervisor.sh" <<'EOS'
#!/bin/bash
setsid bash /home/codespace/opencode-v2/supervisor.sh >/dev/null 2>&1 &
sleep 2
echo lance
EOS
chmod +x "$HOME_DIR/start-supervisor.sh"

log "INSTALL_FINI"
