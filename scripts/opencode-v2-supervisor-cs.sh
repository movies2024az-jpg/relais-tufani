#!/bin/bash
# Superviseur OpenCode v2 + pont HTTP->SOCKS + adaptateur Hermes (Codespace opencode-v2).
#
# CHAINE RESEAU (par defaut : IP DIRECTE du Codespace) :
#   Hermes (PC) --SSH -L 8771--> Codespace
#   OpenCode (Codespace) --sans proxy--> opencode.ai
#
# Pourquoi IP directe : les IP de sortie Tor sont blacklistees par OpenCode
# (verifie le 2026-11-25 : via Tor => 429 FreeUsageLimitError meme avec un
# compte neuf et quota intact ; via IP directe => reponse OK). Le quota free
# est donc lie au reseau, mais Tor EST le reseau bloque.
#
# MODE TOR (optionnel, pour les quotas IP par reseau) :
#   TOR_MODE=1 -> le trafic passe par le pont HTTP->SOCKS (relais Tor du PC
#   via le tunnel SSH inverse -R 19050). Le pont force une rotation d'IP
#   (SIGNAL NEWNYM) quand une connexion echoue.
#   A n'utiliser que si les IP directes sont, elles aussi, a quota epuise.
#
# Les secrets (mot de passe du serveur OpenCode) ne sont jamais en clair :
# ils sont generes au premier lancement dans un fichier chmod 600.
set -u

HOME_DIR="${HOME:-/home/codespace}"
CHAIN="$HOME_DIR/opencode-v2"
OC_BIN="$HOME_DIR/.opencode/bin/opencode"
OC_PORT=49375
# Le service opencode PAR DEFAUT de l'image Codespace ("opencode serve
# --service", PPID 1) occupe 49374 et se relance tout seul : on ne peut ni
# l'arreter durablement, ni lui faire appliquer OPENCODE_CONFIG (il l'ignore).
# On lance donc NOTRE serveur sur un port distinct (49375) : il lit bien
# OPENCODE_CONFIG et donc l'agent hermes-brain avec son system prompt FR.
ADAPTER_OC_PORT=49375
ADAPTER_PORT=8771
BRIDGE_PORT=8899
SOCKS_PORT=19050
SECRETS="$CHAIN/secrets"
LOG_DIR="$CHAIN/logs"
TOR_MODE="${TOR_MODE:-0}"

export PATH="$HOME_DIR/.opencode/bin:$HOME_DIR/.local/bin:/usr/local/bin:/usr/bin:/bin"

mkdir -p "$CHAIN" "$LOG_DIR" "$SECRETS"
chmod 700 "$SECRETS"

log() { echo "[$(date '+%F %T')] $*" >> "$LOG_DIR/supervisor.log"; }

tcp_ok() {
  (exec 3<>/dev/tcp/127.0.0.1/"$1") 2>/dev/null && { exec 3>&- 3<&-; return 0; }
  return 1
}

# --- anti doublon ---
if [ -f /tmp/ocv2_supervisor.pid ]; then
  OLD=$(cat /tmp/ocv2_supervisor.pid 2>/dev/null || true)
  if [ -n "${OLD:-}" ] && kill -0 "$OLD" 2>/dev/null && [ "$OLD" != "$$" ]; then
    log "superviseur deja actif (pid $OLD) -> rien a faire"
    exit 0
  fi
fi
echo $$ > /tmp/ocv2_supervisor.pid

# --- secret du serveur OpenCode ---
# L'image Codespace lance deja un serveur opencode :
#   opencode serve --service   (PPID 1, occupe le port 49374)
# et ecrit son mot de passe dans ~/.config/opencode/service.json.
# On NE reutilise PAS ce mot de passe : notre serveur tourne sur un port
# distinct (49375) et possede son propre secret. On ecrit ce secret dans
# service.json pour que le service par defaut et notre serveur partagent le
# meme mot de passe (l'adaptateur s'authentifie sur le notre, mais l'API
# publique reste ainsi accessible avec un seul secret).
OC_PASSWORD=""
SERVICE_JSON="$HOME_DIR/.config/opencode/service.json"
# Base des credentials opencode (mode ANONYME = table vide). Variable globale :
# la boucle du superviseur doit pouvoir la purger.
AUTH_DB="$HOME_DIR/.local/share/opencode/opencode.db"
if [ -s "$SECRETS/server_password" ]; then
  OC_PASSWORD=$(cat "$SECRETS/server_password")
else
  # Premier lancement : on part du mot de passe du service par defaut s'il
  # existe (un seul secret pour les deux serveurs), sinon on en genere un.
  if [ -s "$SERVICE_JSON" ]; then
    OC_PASSWORD=$(python3 -c "
import json
try:
    print(json.load(open('$SERVICE_JSON')).get('password',''))
except Exception:
    print('')
" 2>/dev/null || true)
  fi
  if [ -z "$OC_PASSWORD" ]; then
    OC_PASSWORD=$(head -c 32 /dev/urandom | base64 | tr -d '\n')
    log "mot de passe serveur genere"
  fi
  printf '%s' "$OC_PASSWORD" > "$SECRETS/server_password"
  chmod 600 "$SECRETS/server_password"
fi

start_bridge() {
  log "demarrage pont HTTP->SOCKS (:$BRIDGE_PORT -> socks:$SOCKS_PORT, rotation active)"
  cd "$CHAIN" || exit 1
  setsid python3 "$CHAIN/http-socks-bridge.py" \
    --listen "127.0.0.1:$BRIDGE_PORT" \
    --socks "127.0.0.1:$SOCKS_PORT" \
    --rotate-cmd "bash $CHAIN/rotate-tor.sh" \
    >> "$LOG_DIR/bridge.log" 2>&1 < /dev/null &
  echo $! > "$SECRETS/bridge.pid"
  disown 2>/dev/null
}

start_opencode() {
  if [ "$TOR_MODE" = "1" ]; then
    log "demarrage opencode service (MODE TOR via proxy)"
    PROXY_ENV=(
      HTTP_PROXY="http://127.0.0.1:$BRIDGE_PORT"
      HTTPS_PROXY="http://127.0.0.1:$BRIDGE_PORT"
      http_proxy="http://127.0.0.1:$BRIDGE_PORT"
      https_proxy="http://127.0.0.1:$BRIDGE_PORT"
      ALL_PROXY="socks5h://127.0.0.1:$SOCKS_PORT"
      all_proxy="socks5h://127.0.0.1:$SOCKS_PORT"
      # CRUCIAL : opencode se parle a lui-meme en local (adaptateur ->
      # 127.0.0.1:49375). Sans NO_PROXY, la connexion locale part aussi
      # dans le pont Tor et echoue en "SOCKS5 connect refused" -> 502.
      NO_PROXY="127.0.0.1,localhost,::1"
      no_proxy="127.0.0.1,localhost,::1"
    )
  else
    log "demarrage opencode service (IP DIRECTE du codespace)"
    PROXY_ENV=()
  fi
  cd "$CHAIN" || exit 1
  # GARDE-FOU : en TOR_MODE=1, opencode DOIT avoir le pont Tor disponible.
  # Sans bridge, il sort en IP directe et le quota free opencode est epuise
  # sur TOUS les modeles (mesure du 2026-11-30 : 10/10 en QUOTA en IP
  # directe, 3/3 OK via Tor). On refuse donc de demarrer plutot que de
  # laisser un serveur muet en 429.
  if [ "$TOR_MODE" = "1" ] && ! tcp_ok "$BRIDGE_PORT"; then
    log "REFUS de demarrer opencode : pont Tor ($BRIDGE_PORT) indisponible"
    start_bridge
    sleep 8
    if ! tcp_ok "$BRIDGE_PORT"; then
      log "pont Tor toujours indisponible -> opencode non demarre"
      return 1
    fi
    log "pont Tor disponible -> demarrage opencode via Tor"
  fi
  # La config de l'agent (hermes-brain) doit etre dans le chemin CANONIQUE
  # d'OpenCode v2 : ~/.config/opencode/opencode.json. Le superviseur la copie
  # aussi dans $CHAIN/opencode.json pour la restauration, mais c'est le
  # chemin canonique qui fait autorite.
  mkdir -p "$HOME_DIR/.config/opencode"
  cp -f "$CHAIN/opencode.json" "$HOME_DIR/.config/opencode/opencode.json" 2>/dev/null || true
  # NOTE : on n'ecrit PAS service.json (c'est le fichier du service opencode
  # PAR DEFAUT, relance par l'image Codespace). Notre serveur a son propre
  # secret, partage avec l'adaptateur via le superviseur.
  #
  # MODE ANONYME (doc officielle opencode.ai) : "use the free models. No account
  # needed." Les modeles free sont servis par le serveur opencode LUI-MEME, en
  # anonyme. Des qu'un credential existe (auth login), le serveur bascule en
  # mode workspace/pay-as-you-go : le quota free devient tres petit et
  # chaque modele repond FreeUsageLimitError. On vide donc la table a chaque
  # demarrage pour garantir le mode gratuit.
  if [ -f "$AUTH_DB" ]; then
    AUTH_N=$(python3 -c "
import sqlite3
try:
    c = sqlite3.connect('$AUTH_DB')
    print(list(c.execute('select count(*) from credential'))[0][0])
except Exception:
    print(0)
" 2>/dev/null || echo 0)
    if [ "${AUTH_N:-0}" -gt 0 ]; then
      python3 -c "
import sqlite3
c = sqlite3.connect('$AUTH_DB')
c.execute('delete from credential')
c.commit()
" 2>/dev/null && log "credentials opencode supprimes -> mode ANONYME (modeles free sans compte)"
    fi
  fi
  env OPENCODE_SERVER_PASSWORD="$OC_PASSWORD" \
      OPENCODE_CONFIG="$HOME_DIR/.config/opencode/opencode.json" \
      "${PROXY_ENV[@]}" \
      nohup "$OC_BIN" serve --port "$OC_PORT" --hostname 127.0.0.1 \
      >> "$LOG_DIR/opencode.log" 2>&1 &
  echo $! > "$SECRETS/opencode.pid"
  disown 2>/dev/null
}

start_adapter() {
  log "demarrage adaptateur"
  cd "$CHAIN" || exit 1
  OC_HOST=127.0.0.1 \
  OC_PORT="$OC_PORT" \
  OC_PASSWORD="$OC_PASSWORD" \
  OC_DIR="$CHAIN" \
  OC_MODEL=opencode/deepseek-v4.1-flash-free \
  OC_AGENT=hermes-brain \
  OC_TIMEOUT=300 \
  LISTEN_HOST=127.0.0.1 \
  LISTEN_PORT="$ADAPTER_PORT" \
  TOR_CONTROL_PORT=19051 \
  TOR_COOKIE_FILE="$CHAIN/tor_cookie.hex" \
  TOR_ROTATE_ON_QUOTA=0 \
  QUOTA_MAX_ROTATIONS=2 \
  setsid python3 "$CHAIN/opencode-v2-adapter.py" >> "$LOG_DIR/adapter.log" 2>&1 < /dev/null &
  echo $! > "$SECRETS/adapter.pid"
  disown 2>/dev/null
}

log "=== superviseur opencode-v2 demarre (pid $$) - TOR_MODE=$TOR_MODE ==="

while true; do
  # Mode ANONYME : si un credential opencode reapparait (auth login manuel,
  # restore depuis le backup...), on le purge ET on redemarre le serveur.
  # Un credential = mode workspace pay-as-you-go = quota free epuise.
  if [ -f "$AUTH_DB" ]; then
    AUTH_N=$(python3 -c "
import sqlite3
try:
    c = sqlite3.connect('$AUTH_DB')
    print(list(c.execute('select count(*) from credential'))[0][0])
except Exception:
    print(0)
" 2>/dev/null || echo 0)
    if [ "${AUTH_N:-0}" -gt 0 ]; then
      log "credential opencode detecte -> purge + redemarrage en mode ANONYME"
      python3 -c "
import sqlite3
c = sqlite3.connect('$AUTH_DB')
c.execute('delete from credential')
c.commit()
" 2>/dev/null || true
      if [ -f "$SECRETS/opencode.pid" ]; then
        kill -9 "$(cat "$SECRETS/opencode.pid")" 2>/dev/null || true
      fi
      sleep 3
      start_opencode
      sleep 12
    fi
  fi
  # Le pont Tor est demarre AVANT opencode : en TOR_MODE=1, le serveur
  # opencode a besoin du proxy des son lancement (sinon il tente en IP
  # directe et tombe en quota).
  if [ "$TOR_MODE" = "1" ] && ! tcp_ok "$BRIDGE_PORT"; then
    log "pont Tor KO -> relance"
    start_bridge
    sleep 6
  fi
  if ! tcp_ok "$OC_PORT"; then
    log "opencode KO -> relance"
    if [ -f "$SECRETS/opencode.pid" ]; then
      kill -9 "$(cat "$SECRETS/opencode.pid")" 2>/dev/null || true
    fi
    # On ne touche PAS au service opencode PAR DEFAUT (port 49374) : il est
    # relance par l'image Codespace et ne nous gene pas (notre serveur est
    # sur 49375 et c'est lui qui applique OPENCODE_CONFIG).
    start_opencode
    sleep 12
  fi
  if ! tcp_ok "$ADAPTER_PORT"; then
    log "adaptateur KO -> relance"
    if [ -f "$SECRETS/adapter.pid" ]; then
      kill -9 "$(cat "$SECRETS/adapter.pid")" 2>/dev/null || true
    fi
    start_adapter
    sleep 4
  fi
  sleep 12
done