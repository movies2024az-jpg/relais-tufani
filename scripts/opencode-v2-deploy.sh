#!/bin/bash
# Deploie la chaine du pont OpenCode v2 dans un Codespace.
# Utilise base64 sur ssh : le transport gh codespace ssh corrompt les fichiers
# binaires et le texte contenant des octets non-ASCII.
#
# ROBUSTE (2026-11-29) : l'image du Codespace peut changer (utilisateur
# vscode au lieu de codespace, libc musl au lieu de glibc). Le script detecte
# l'utilisateur reel et la libc, et installe le bon binaire opencode.
set -eu

CS="${CS:-ominous-space-fishstick-w955gwxpp7w35qp9}"
export PATH=/home/fantome/.local/bin:/usr/local/bin:/usr/bin:/bin
export GH_TOKEN="${GH_TOKEN:-$(cat /home/fantome/.config/opencode-v2/gh_token_movies2024az-jpg)}"
export GITHUB_TOKEN="$GH_TOKEN"

cssh() {
  timeout 90 gh codespace ssh -c "$CS" -- "$1" 2>&1
}

# --- 1. detecter l'environnement reel du codespace -----------------------
echo "=== detection de l'image du codespace ==="
ENV=$(cssh 'echo "USER=$(whoami) HOME=$HOME LIBC=$(ldd --version 2>&1 | head -1)"' | tr -d '\r')
echo "  $ENV"

REMOTE_USER=$(printf '%s' "$ENV" | sed -n 's/.*USER=\([^ ]*\).*/\1/p')
REMOTE_HOME=$(printf '%s' "$ENV" | sed -n 's/.*HOME=\([^ ]*\).*/\1/p')
[ -n "$REMOTE_USER" ] || REMOTE_USER=codespace
[ -n "$REMOTE_HOME" ] || REMOTE_HOME=/home/codespace

# Si /home/codespace n'existe pas (image vscode), on installe dans le home
# reel et on cree un lien /home/codespace -> home reel pour que tous les
# scripts existants (tunnel, superviseur, backup) continuent de fonctionner.
DEST="$REMOTE_HOME/opencode-v2"
echo "  home reel : $REMOTE_HOME"
echo "  destination : $DEST"

cssh "mkdir -p '$REMOTE_HOME/.opencode/bin' '$DEST/logs' '$DEST/secrets' \
  '$REMOTE_HOME/.config/opencode' '$REMOTE_HOME/.local/share/opencode'" >/dev/null

if [ "$REMOTE_USER" != "codespace" ]; then
  echo "  creation du lien /home/codespace -> $REMOTE_HOME"
  cssh "sudo ln -sfn '$REMOTE_HOME' /home/codespace" >/dev/null || \
    cssh "mkdir -p '$REMOTE_HOME/codespace-link'" >/dev/null
fi

# --- 2. installer opencode (binaire adapte a la libc) -------------------
echo "=== installation opencode v2.4.1 ==="
if cssh "test -x '$REMOTE_HOME/.opencode/bin/opencode' && '$REMOTE_HOME/.opencode/bin/opencode' --version 2>/dev/null | grep -q 'v2.4.1'" | grep -q "v2.4.1"; then
  echo "  deja installe et fonctionnel"
else
  ASSET="opencode-linux-x64-musl.tar.gz"
  cssh "ldd --version 2>&1 | head -1" | grep -qi musl || ASSET="opencode-linux-x64.tar.gz"
  echo "  asset : $ASSET"
  cssh "cd /tmp && rm -rf ocx oc.tar.gz && \
    curl -fsSL -o oc.tar.gz https://github.com/sst/opencode/releases/download/v2.4.1/$ASSET && \
    mkdir -p ocx && tar xzf oc.tar.gz -C ocx && \
    BIN=\$(find /tmp/ocx -maxdepth 3 -type f -name opencode | head -1) && \
    cp \"\$BIN\" '$REMOTE_HOME/.opencode/bin/opencode' && \
    chmod +x '$REMOTE_HOME/.opencode/bin/opencode' && \
    '$REMOTE_HOME/.opencode/bin/opencode' --version" | tail -1
fi

# --- 3. deployer les scripts --------------------------------------------
deploy() {
  local src="$1" dst="$2" mode="${3:-644}"
  local b64
  b64=$(base64 -w0 < "$src")
  timeout 90 gh codespace ssh -c "$CS" -- \
    "echo '$b64' | base64 -d > '$dst' && chmod $mode '$dst' && echo OK:$dst" \
    | grep -q "^OK:" && echo "deploye: $dst" || { echo "ECHEC: $dst"; return 1; }
}

deploy /home/fantome/opencode-v2-supervisor-cs.sh "$DEST/supervisor.sh" 755
deploy /home/fantome/opencode-v2-http-socks-bridge.py "$DEST/http-socks-bridge.py" 644
deploy /home/fantome/opencode-v2-rotate-tor-cs.sh "$DEST/rotate-tor.sh" 755
deploy /home/fantome/opencode-v2-adapter.py "$DEST/opencode-v2-adapter.py" 644
deploy /home/fantome/opencode-v2-opencode.json "$DEST/opencode.json" 644

# Config canonique (OPENCODE_CONFIG doit pointer ici)
b64c=$(base64 -w0 < /home/fantome/opencode-v2-opencode.json)
cssh "echo '$b64c' | base64 -d > '$REMOTE_HOME/.config/opencode/opencode.json' && \
  cp -f '$REMOTE_HOME/.config/opencode/opencode.json' '$DEST/opencode.json'" >/dev/null
echo "deploye: $REMOTE_HOME/.config/opencode/opencode.json"

# Lanceur attendu par le tunnel local
timeout 90 gh codespace ssh -c "$CS" -- \
  "printf '#!/bin/bash\nsetsid bash /home/codespace/opencode-v2/supervisor.sh >/dev/null 2>&1 &\nsleep 2\necho lance\n' > '$REMOTE_HOME/start-supervisor.sh' && chmod +x '$REMOTE_HOME/start-supervisor.sh' && echo OK" \
  | grep -q "^OK" && echo "deploye: start-supervisor.sh" || echo "ECHEC: start-supervisor.sh"

# Cookie d'authentification du ControlPort Tor (hex ASCII)
if [ -s /home/fantome/.config/opencode-v2/tor/data/control_auth_cookie ]; then
  HEX=$(xxd -p /home/fantome/.config/opencode-v2/tor/data/control_auth_cookie | tr -d '\n')
  timeout 90 gh codespace ssh -c "$CS" -- \
    "printf '%s' '$HEX' > '$DEST/tor_cookie.hex' && chmod 600 '$DEST/tor_cookie.hex' && echo OK" \
    | grep -q "^OK" && echo "deploye: tor_cookie.hex" || echo "ECHEC: tor_cookie.hex"
fi

echo "=== verification ==="
timeout 60 gh codespace ssh -c "$CS" -- \
  "ls -la '$DEST' | head -15; '$REMOTE_HOME/.opencode/bin/opencode' --version"
