#!/usr/bin/env bash
# =============================================================================
#  Gaseous – In-Container-Setup (läuft im LXC, nicht auf dem Proxmox-Host)
#  GASEOUS-PROXMOX-INNER-VERSION 1
#
#  Deployt das offizielle Docker-Setup von Gaseous
#  (github.com/gaseous-project/gaseous-server):
#    gaseousgames/gaseousserver:<version>  +  mariadb:11.4
#  mit persistenter Konfiguration/Bibliothek und MariaDB-Datenbank,
#  erzeugt starke Secrets und richtet die systemd-Unit (Docker Compose) ein.
#
#  Wird vom Host-Installer (gaseous.sh) per pct push/exec gestartet.
# =============================================================================
set -Eeuo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
export LANG="${LANG:-C.UTF-8}"
export LC_ALL="${LC_ALL:-C.UTF-8}"

# ── Pfade (für den Mock-Harness per env überschreibbar) ─────────────────────
APP_DIR="${APP_DIR:-/opt/gaseous}"
DATA_DIR="${DATA_DIR:-${APP_DIR}/data}"
CONFIG_DIR="${CONFIG_DIR:-${DATA_DIR}/config}"
DB_DIR="${DB_DIR:-${DATA_DIR}/db}"
COMPOSE_FILE="${COMPOSE_FILE:-${APP_DIR}/docker-compose.yml}"
ENV_FILE="${ENV_FILE:-${APP_DIR}/.env}"
COMPOSE_PROJECT="${COMPOSE_PROJECT:-gaseous}"
SERVICE_NAME="${SERVICE_NAME:-gaseous}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
DOCKER_CONFIG_DIR="${DOCKER_CONFIG_DIR:-/etc/docker}"
APT_KEYRINGS_DIR="${APT_KEYRINGS_DIR:-/etc/apt/keyrings}"
APT_SOURCES_DIR="${APT_SOURCES_DIR:-/etc/apt/sources.list.d}"
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"

# ── Parameter vom Host-Installer ────────────────────────────────────────────
GASEOUS_PORT="${APP_PORT:-${GASEOUS_PORT:-5198}}"
TZ_VALUE="${TZ_VALUE:-Europe/Berlin}"
TARGET_VERSION="${GASEOUS_VERSION:-}"
IGDB_CLIENT_ID="${IGDB_CLIENT_ID:-}"
IGDB_CLIENT_SECRET="${IGDB_CLIENT_SECRET:-}"
UPDATE="${UPDATE:-0}"
INSTALLER_VERSION="${INSTALLER_VERSION:-1.0.0}"
HEALTH_TRIES="${HEALTH_TRIES:-200}"   # 200 × 3 s = 10 min (erster Start: Image-Entrypoint + DB-Migrationen)
HEALTH_SLEEP="${HEALTH_SLEEP:-3}"
UPSTREAM_OWNER="gaseous-project"
UPSTREAM_REPO="gaseous-server"
UPSTREAM_RELEASE_API="https://api.github.com/repos/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/releases/latest"
IMAGE_REPO="gaseousgames/gaseousserver"
DB_IMAGE="mariadb:11.4"
DEFAULT_VERSION="v2.0.1"
HEALTH_PATH="/api/v1.1/HealthCheck"

info() { echo "[INFO] $*"; }
ok()   { echo "[ OK ] $*"; }
warn() { echo "[WARN] $*" >&2; }
die()  { echo "[FAIL] $*" >&2; exit 1; }

on_error() {
  local code=$1 line=$2 cmd=$3
  trap - ERR
  {
    echo
    echo "==================== FEHLER (In-Container-Setup) ===================="
    echo "Exit-Code : $code"
    echo "Zeile     : $line"
    echo "Befehl    : $cmd"
    echo "Update    : $UPDATE"
    echo "App-Dir   : $APP_DIR"
    echo "====================================================================="
  } >&2
  exit "$code"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

validate_inputs() {
  [[ "$GASEOUS_PORT" =~ ^[0-9]+$ ]] && (( GASEOUS_PORT >= 1024 && GASEOUS_PORT <= 65535 )) \
    || die "Ungültiger Port: $GASEOUS_PORT (1024–65535)"
  [[ "$TZ_VALUE" =~ ^[A-Za-z0-9_+./-]+$ ]] || die "Ungültige Zeitzone: $TZ_VALUE"
  [[ "$UPDATE" == "0" || "$UPDATE" == "1" ]] || die "UPDATE muss 0 oder 1 sein"
  if [ -n "$TARGET_VERSION" ]; then
    [[ "$TARGET_VERSION" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || die "Ungültige Gaseous-Version: $TARGET_VERSION (z. B. 2.0.1)"
  fi
  if [ -n "$IGDB_CLIENT_ID" ]; then
    [[ "$IGDB_CLIENT_ID" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || die "Ungültige IGDB_CLIENT_ID"
  fi
  if [ -n "$IGDB_CLIENT_SECRET" ]; then
    [[ "$IGDB_CLIENT_SECRET" =~ ^[A-Za-z0-9._-]{1,256}$ ]] || die "Ungültige IGDB_CLIENT_SECRET"
  fi
}

apt_install() {
  local attempt ok=0
  for attempt in 1 2 3 4 5; do
    if apt-get update -qq -o Acquire::Retries=3 \
       && apt-get install -y -qq "$@"; then
      ok=1
      break
    fi
    warn "apt-Versuch ${attempt} fehlgeschlagen (evtl. Lock) – warte 10 s"
    sleep 10
  done
  [ "$ok" -eq 1 ] || die "apt-Installation fehlgeschlagen: $*"
  apt-get check >/dev/null || die "apt-get check fehlgeschlagen"
}

install_docker() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    info "Docker bereits vorhanden: $(docker --version 2>/dev/null | head -1)"
    return 0
  fi
  info "Installiere Docker CE (offizielles Debian-Repo)"
  mkdir -p "$APT_KEYRINGS_DIR" "$APT_SOURCES_DIR"
  curl -fsSL --retry 3 --retry-delay 2 -o "${APT_KEYRINGS_DIR}/docker.asc" \
    https://download.docker.com/linux/debian/gpg \
    || die "Docker-GPG-Key nicht ladbar"
  chmod a+r "${APT_KEYRINGS_DIR}/docker.asc"
  local codename arch
  codename="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2; exit}' "$OS_RELEASE_FILE" 2>/dev/null || true)"
  codename="${codename:-trixie}"
  arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
  printf 'deb [arch=%s signed-by=%s/docker.asc] https://download.docker.com/linux/debian %s stable\n' \
    "$arch" "$APT_KEYRINGS_DIR" "$codename" > "${APT_SOURCES_DIR}/docker.list"
  apt_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  command -v docker >/dev/null 2>&1 || die "docker fehlt nach Installation"
  docker compose version >/dev/null 2>&1 || die "docker compose (v2-Plugin) fehlt"
  ok "Docker CE installiert: $(docker --version 2>/dev/null | head -1)"
}

start_docker() {
  systemctl enable docker >/dev/null 2>&1 || true
  if ! docker info >/dev/null 2>&1; then
    systemctl start docker >/dev/null 2>&1 || true
    local i
    for ((i = 1; i <= 45; i++)); do
      docker info >/dev/null 2>&1 && break
      sleep 1
    done
  fi
  docker info >/dev/null 2>&1 || die "Docker-Daemon startet nicht (systemctl status docker / journalctl -u docker)"
  ok "Docker-Daemon bereit"
}

configure_docker_logging() {
  if [ ! -f "${DOCKER_CONFIG_DIR}/daemon.json" ]; then
    mkdir -p "$DOCKER_CONFIG_DIR"
    cat > "${DOCKER_CONFIG_DIR}/daemon.json" <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF
    systemctl restart docker >/dev/null 2>&1 || true
    local i
    for ((i = 1; i <= 30; i++)); do
      docker info >/dev/null 2>&1 && break
      sleep 1
    done
  fi
}

compose() {
  ( cd "$APP_DIR" && docker compose -p "$COMPOSE_PROJECT" --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "$@" )
}

set_env_value() { # FILE KEY VALUE
  local file="$1" key="$2" value="$3" tmp
  tmp="$(mktemp "${file}.XXXXXX")"
  awk -v k="$key" -v v="$value" '
    BEGIN { done = 0 }
    index($0, k "=") == 1 { if (!done) { print k "=" v; done = 1 } next }
    { print }
    END { if (!done) print k "=" v }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
  chmod 600 "$file"
}

get_env_value() { # FILE KEY
  local file="$1" key="$2"
  [ -f "$file" ] || return 0
  sed -n "s/^${key}=//p" "$file" | head -n1 | tr -d '\r'
}

normalize_version() { # <version> -> vX.Y.Z
  local v="$1"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && v="v${v}"
  printf '%s\n' "$v"
}

fetch_latest_version() {
  local tag=""
  tag=$(curl -fsSL --retry 3 --retry-delay 2 --max-time 20 "$UPSTREAM_RELEASE_API" 2>/dev/null \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true)
  if [[ "$tag" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    normalize_version "$tag"
  else
    return 1
  fi
}

ensure_dirs() {
  mkdir -p "$APP_DIR" "$CONFIG_DIR" "$DB_DIR"
  chmod 755 "$APP_DIR" "$DATA_DIR"
  ok "Verzeichnisse vorbereitet: ${APP_DIR} (Daten: ${DATA_DIR})"
}

ensure_env() {
  if [ ! -f "$ENV_FILE" ]; then
    mkdir -p "$(dirname "$ENV_FILE")"
    : > "$ENV_FILE"
    chmod 600 "$ENV_FILE"
  fi

  # Port: bei Erstinstallation aus Parameter, bei Update erhalten (sofern gesetzt).
  local cur_port
  cur_port="$(get_env_value "$ENV_FILE" "GASEOUS_PORT")"
  if [ "$UPDATE" = "1" ] && [ -n "$cur_port" ]; then
    ok "Port bleibt erhalten: ${cur_port}"
  else
    set_env_value "$ENV_FILE" "GASEOUS_PORT" "$GASEOUS_PORT"
  fi
  set_env_value "$ENV_FILE" "GASEOUS_VERSION" "$TARGET_VERSION"
  set_env_value "$ENV_FILE" "TZ" "$TZ_VALUE"

  # Secrets nur erzeugen, wenn leer/fehlend → Update überschreibt nie.
  local root_pw db_pw
  root_pw="$(get_env_value "$ENV_FILE" "DB_ROOT_PASSWORD")"
  if [ -z "$root_pw" ] || [[ "$root_pw" == YOUR* ]]; then
    root_pw="$(openssl rand -hex 24)"
    set_env_value "$ENV_FILE" "DB_ROOT_PASSWORD" "$root_pw"
    ok "MariaDB-Root-Passwort erzeugt"
  fi
  db_pw="$(get_env_value "$ENV_FILE" "DB_PASSWORD")"
  if [ -z "$db_pw" ] || [[ "$db_pw" == YOUR* ]] || [ "$db_pw" = "gaseous" ]; then
    db_pw="$(openssl rand -hex 24)"
    set_env_value "$ENV_FILE" "DB_PASSWORD" "$db_pw"
    ok "MariaDB-App-Passwort erzeugt"
  fi

  # IGDB nur setzen, wenn mitgegeben; sonst vorhandenen Wert erhalten.
  if [ -n "$IGDB_CLIENT_ID" ]; then
    set_env_value "$ENV_FILE" "IGDB_CLIENT_ID" "$IGDB_CLIENT_ID"
  elif [ -z "$(get_env_value "$ENV_FILE" "IGDB_CLIENT_ID")" ] && ! grep -F "IGDB_CLIENT_ID=" "$ENV_FILE" >/dev/null; then
    set_env_value "$ENV_FILE" "IGDB_CLIENT_ID" ""
  fi
  if [ -n "$IGDB_CLIENT_SECRET" ]; then
    set_env_value "$ENV_FILE" "IGDB_CLIENT_SECRET" "$IGDB_CLIENT_SECRET"
  elif [ -z "$(get_env_value "$ENV_FILE" "IGDB_CLIENT_SECRET")" ] && ! grep -F "IGDB_CLIENT_SECRET=" "$ENV_FILE" >/dev/null; then
    set_env_value "$ENV_FILE" "IGDB_CLIENT_SECRET" ""
  fi
  chmod 600 "$ENV_FILE"
  ok "Konfiguration vorbereitet: ${ENV_FILE} (Rechte 600)"
}

write_compose() {
  cat > "$COMPOSE_FILE" <<'YAML'
# Von GaseousProxmox erzeugt – Änderungen an Werten in .env vornehmen.
# Offizielles Gaseous-Setup (gaseousgames/gaseousserver + MariaDB).
services:
  gaseous-server:
    container_name: gaseous-server
    image: gaseousgames/gaseousserver:${GASEOUS_VERSION}
    restart: unless-stopped
    depends_on:
      gsdb:
        condition: service_healthy
    ports:
      - "${GASEOUS_PORT}:80"
    volumes:
      - @CONFIG_DIR@:/home/gaseous/.gaseous-server
    environment:
      - TZ=${TZ}
      - dbhost=gsdb
      - dbuser=gaseous
      - dbpass=${DB_PASSWORD}
      - dbname=gaseous
      - dbport=3306
      - metadatasource=IGDB
      - signaturesource=LocalOnly
      - hasheoushost=https://hasheous.org/
      - igdbclientid=${IGDB_CLIENT_ID}
      - igdbclientsecret=${IGDB_CLIENT_SECRET}
    networks:
      - gaseous

  gsdb:
    container_name: gsdb
    image: mariadb:11.4
    restart: unless-stopped
    command:
      - "--character-set-server=utf8mb4"
      - "--collation-server=utf8mb4_unicode_ci"
    volumes:
      - @DB_DIR@:/var/lib/mysql
    environment:
      - TZ=${TZ}
      - MARIADB_ROOT_PASSWORD=${DB_ROOT_PASSWORD}
      - MARIADB_DATABASE=gaseous
      - MARIADB_USER=gaseous
      - MARIADB_PASSWORD=${DB_PASSWORD}
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 10s
      timeout: 5s
      retries: 12
      start_period: 30s
    networks:
      - gaseous

networks:
  gaseous:
    driver: bridge
YAML
  sed -i "s|@CONFIG_DIR@|${CONFIG_DIR}|g; s|@DB_DIR@|${DB_DIR}|g" "$COMPOSE_FILE"
  chmod 644 "$COMPOSE_FILE"
  ok "docker-compose.yml geschrieben: ${COMPOSE_FILE}"
}

pull_images() {
  local attempt ok=0
  info "Lade Docker-Images (gaseousgames/gaseousserver:${TARGET_VERSION} + mariadb:11.4)"
  for attempt in 1 2 3; do
    if compose pull; then ok=1; break; fi
    warn "docker compose pull fehlgeschlagen (Versuch ${attempt}/3)"
    [ "$attempt" -lt 3 ] && sleep 5
  done
  [ "$ok" -eq 1 ] || die "Docker-Images konnten nicht geladen werden (Netzwerk/Registry prüfen)"
  compose config -q >/dev/null 2>&1 || die "docker compose config meldet Fehler"
  docker image inspect "${IMAGE_REPO}:${TARGET_VERSION}" >/dev/null 2>&1 \
    || die "Image ${IMAGE_REPO}:${TARGET_VERSION} fehlt nach Pull"
  docker image inspect "$DB_IMAGE" >/dev/null 2>&1 \
    || die "Image ${DB_IMAGE} fehlt nach Pull"
  ok "Images vorhanden"
}

write_unit() {
  mkdir -p "$SYSTEMD_DIR"
  cat > "${SYSTEMD_DIR}/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=Gaseous game ROM manager (Docker Compose)
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=${APP_DIR}
TimeoutStartSec=300
ExecStart=/usr/bin/docker compose -p ${COMPOSE_PROJECT} --env-file ${ENV_FILE} -f ${COMPOSE_FILE} up -d --remove-orphans
ExecReload=/usr/bin/docker compose -p ${COMPOSE_PROJECT} --env-file ${ENV_FILE} -f ${COMPOSE_FILE} up -d --remove-orphans
ExecStop=/usr/bin/docker compose -p ${COMPOSE_PROJECT} --env-file ${ENV_FILE} -f ${COMPOSE_FILE} stop

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
  ok "systemd-Unit ${SERVICE_NAME}.service geschrieben und aktiviert"
}

wait_http() { # PFAD REGEX
  local path="$1" pattern="$2" code="" i
  for ((i = 1; i <= HEALTH_TRIES; i++)); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:${GASEOUS_PORT}${path}" 2>/dev/null || true)
    if [[ "$code" =~ $pattern ]]; then
      echo "$code"
      return 0
    fi
    if (( i % 20 == 0 )); then
      warn "Warte auf http://127.0.0.1:${GASEOUS_PORT}${path} … (${i}/${HEALTH_TRIES}, HTTP ${code:-000})"
    fi
    sleep "$HEALTH_SLEEP"
  done
  echo "${code:-000}"
  return 1
}

main() {
  local latest="" saved_version="" had_config=0 code=""
  validate_inputs
  info "Gaseous-Setup startet (Update=${UPDATE}, Port=${GASEOUS_PORT}, TZ=${TZ_VALUE}, Version=${TARGET_VERSION:-auto}, Installer=${INSTALLER_VERSION})"
  if command -v timedatectl >/dev/null 2>&1; then
    timedatectl set-timezone "$TZ_VALUE" >/dev/null 2>&1 || true
  fi
  apt_install ca-certificates curl gnupg openssl
  install_docker
  start_docker
  configure_docker_logging

  if [ -f "$ENV_FILE" ]; then
    saved_version="$(get_env_value "$ENV_FILE" "GASEOUS_VERSION")"
  fi
  if [ -n "$TARGET_VERSION" ]; then
    TARGET_VERSION="$(normalize_version "$TARGET_VERSION")"
    info "Zielversion (vorgegeben): Gaseous ${TARGET_VERSION}"
  else
    latest=$(fetch_latest_version || true)
    if [ -n "$latest" ]; then
      TARGET_VERSION="$latest"
      info "Zielversion (GitHub-Release): Gaseous ${TARGET_VERSION}"
    elif [ -n "$saved_version" ]; then
      TARGET_VERSION="$saved_version"
      info "GitHub-Release-API nicht erreichbar – behalte Gaseous ${TARGET_VERSION}"
    else
      TARGET_VERSION="$DEFAULT_VERSION"
      info "GitHub-Release-API nicht erreichbar – Fallback Gaseous ${TARGET_VERSION}"
    fi
  fi
  TARGET_VERSION="$(normalize_version "$TARGET_VERSION")"
  [[ "$TARGET_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Ungültige Zielversion: $TARGET_VERSION"
  # Für docker compose exportieren, damit eine leere Aufrufer-Umgebung .env nicht überschreibt.
  export GASEOUS_VERSION="$TARGET_VERSION"

  ensure_dirs
  if [ -f "$CONFIG_DIR/config.json" ]; then had_config=1; fi
  ensure_env
  write_compose
  pull_images

  info "Starte Gaseous-Stack (Docker Compose)"
  compose up -d --remove-orphans
  write_unit
  systemctl restart "$SERVICE_NAME" || die "systemd-Unit ${SERVICE_NAME} ließ sich nicht starten"
  compose up -d --remove-orphans >/dev/null 2>&1 || true

  info "Warte auf Gaseous-Start (erster Start: Image-Entrypoint + DB-Migrationen, kann mehrere Minuten dauern)"
  code=$(wait_http "$HEALTH_PATH" '^200$') || {
    compose ps -a >&2 || true
    compose logs --tail 80 >&2 || true
    die "Healthcheck antwortet nicht (HTTP ${code})"
  }
  code=$(wait_http "/" '^(200|301|302|303|307|308)$') || {
    compose ps -a >&2 || true
    die "Startseite antwortet nicht (HTTP ${code})"
  }
  if [ "$UPDATE" = "1" ] && [ "$had_config" = "1" ]; then
    [ -f "$CONFIG_DIR/config.json" ] || die "config.json nach Update verschwunden (${CONFIG_DIR})"
    ok "Bestehende Konfiguration/Daten erhalten (${CONFIG_DIR}/config.json)"
  fi
  ok "Web-UI erreichbar unter http://<CT-IP>:${GASEOUS_PORT}/ (HTTP ${code})"
  echo
  ok "Setup abgeschlossen: Gaseous ${TARGET_VERSION} läuft (Port ${GASEOUS_PORT})"
}

main "$@"
