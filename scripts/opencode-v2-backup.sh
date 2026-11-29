#!/bin/bash
# Backup du pont opencode-v2 vers le repo du compte movies2024az-jpg.
set -u
CS=ominous-space-fishstick-w955gwxpp7w35qp9
GH_USER=movies2024az-jpg
STATE_DIR=/home/fantome/.config/opencode-v2
BACKUP_DIR="$STATE_DIR/backup"
export PATH=/home/fantome/.local/bin:/usr/local/bin:/usr/bin:/bin
GH_TOKEN_FILE="$STATE_DIR/gh_token_movies2024az-jpg"
REPO=movies2024az-jpg/relais-tufani
LOG="$STATE_DIR/backup.log"

mkdir -p "$BACKUP_DIR"; chmod 700 "$BACKUP_DIR"
log() { echo "[$(date +%H:%M:%S)] $*" | tee -a "$LOG"; }

load_gh_token() {
  if [ ! -s "$GH_TOKEN_FILE" ]; then
    local t
    t=$(timeout 20 gh auth token --user "$GH_USER" 2>/dev/null || true)
    [ -n "$t" ] || { log "ERREUR token GitHub introuvable"; return 1; }
    printf '%s' "$t" > "$GH_TOKEN_FILE"; chmod 600 "$GH_TOKEN_FILE"
  fi
  GH_TOKEN=$(cat "$GH_TOKEN_FILE")
  export GH_TOKEN GITHUB_TOKEN
}
load_gh_token || exit 1

# --- 1. scripts (non secrets) ---
SCRIPTS="opencode-v2-adapter.py opencode-v2-http-socks-bridge.py opencode-v2-tor.sh opencode-v2-tor-rotate.py opencode-v2-rotate-tor-cs.sh opencode-v2-supervisor-cs.sh opencode-v2-tunnel.sh opencode-v2-deploy.sh opencode-v2-backup.sh opencode-v2-opencode.json opencode-v2-proxy.py"
for f in $SCRIPTS; do
  [ -f "/home/fantome/$f" ] && cp -f "/home/fantome/$f" "$BACKUP_DIR/$f"
done
log "scripts copies (${SCRIPTS// /, })"

# --- 2. etat OpenCode du codespace ---
# MODE ANONYME : on NE sauvegarde PAS le credential opencode. Les modeles
# free sont servis sans compte par le serveur opencode lui-meme ; un
# credential dans le backup ferait rebasculer en mode workspace (quota
# epuise) a la restauration.
CS_STATE=$(timeout 25 env GH_TOKEN="$GH_TOKEN" GITHUB_TOKEN="$GH_TOKEN" gh api "/user/codespaces/$CS" --jq .state 2>/dev/null || echo unknown)
log "etat du codespace: $CS_STATE"
if [ "$CS_STATE" = "Available" ]; then
  timeout 60 env GH_TOKEN="$GH_TOKEN" GITHUB_TOKEN="$GH_TOKEN" gh codespace ssh -c "$CS" -- 'cat $HOME/.config/opencode/opencode.json' > "$BACKUP_DIR/opencode.json" 2>/dev/null && log "config opencode exportee" || log "ECHEC export config"
  # On s'assure que le codespace reste en mode anonyme
  timeout 60 env GH_TOKEN="$GH_TOKEN" GITHUB_TOKEN="$GH_TOKEN" gh codespace ssh -c "$CS" -- 'python3 -c "
import sqlite3
db=\"/home/codespace/.local/share/opencode/opencode.db\"
c=sqlite3.connect(db)
c.execute(\"delete from credential\")
c.commit()
print(\"credentials purges (mode anonyme)\")
"' 2>/dev/null && log "credential opencode purge (mode ANONYME)" || log "ECHEC purge credential"
fi
# Pas d'export de auth.json : le mode anonyme ne doit pas etre casse par le
# backup. On nettoie d eventuelle copie chiffree d avant.
rm -f "$BACKUP_DIR/auth.json" "$BACKUP_DIR/auth.json.enc"

# --- 3. cookie Tor (chiffre) ---
# Tor est DESACTIVE (le quota opencode est indexe sur le compte, pas sur l'IP
# de sortie) : on ne sauvegarde plus son cookie, c'est un secret inutile.
if [ "${TOR_ENABLED:-0}" = "1" ] && [ -s "$STATE_DIR/tor/data/control_auth_cookie" ]; then
  xxd -p "$STATE_DIR/tor/data/control_auth_cookie" | tr -d '\n' > "$BACKUP_DIR/tor_cookie.hex"
fi

# --- 4. chiffrement ---
if command -v openssl >/dev/null 2>&1 && [ -s "$STATE_DIR/passphrase" ]; then
  for f in auth.json tor_cookie.hex; do
    [ -s "$BACKUP_DIR/$f" ] || continue
    openssl enc -aes-256-cbc -pbkdf2 -salt -in "$BACKUP_DIR/$f" -out "$BACKUP_DIR/$f.enc" -pass file:"$STATE_DIR/passphrase" 2>/dev/null \
      && rm -f "$BACKUP_DIR/$f" && log "$f chiffre"
  done
fi

# --- 5. push ---
WORK=/tmp/relais-new
mkdir -p "$WORK"
if [ ! -d "$WORK/.git" ]; then
  rm -rf "$WORK"; mkdir -p "$WORK"
  timeout 90 env GH_TOKEN="$GH_TOKEN" GITHUB_TOKEN="$GH_TOKEN" gh repo clone "$REPO" "$WORK" 2>/dev/null || { mkdir -p "$WORK"; cd "$WORK"; git init -q; }
fi
mkdir -p "$WORK/scripts" "$WORK/state"
for f in $SCRIPTS; do
  [ -f "$BACKUP_DIR/$f" ] && cp -f "$BACKUP_DIR/$f" "$WORK/scripts/$f"
done
[ -s "$BACKUP_DIR/opencode.json" ] && cp -f "$BACKUP_DIR/opencode.json" "$WORK/state/opencode.json"
[ -s "$BACKUP_DIR/auth.json.enc" ] && cp -f "$BACKUP_DIR/auth.json.enc" "$WORK/state/auth.json.enc"
[ -s "$BACKUP_DIR/tor_cookie.hex.enc" ] && cp -f "$BACKUP_DIR/tor_cookie.hex.enc" "$WORK/state/tor_cookie.hex.enc"
cd "$WORK"
git add -A
git -c user.email="fantome@localhost" -c user.name="fantome" commit -q -m "backup pont opencode-v2 $(date '+%F %H:%M')" 2>/dev/null || log "rien a committer"
git remote remove origin 2>/dev/null || true
git remote add origin "https://$GH_USER:$GH_TOKEN@github.com/$REPO.git"
git push -q origin HEAD:main 2>&1 | tail -2
log "depot synchronise sur $REPO"
