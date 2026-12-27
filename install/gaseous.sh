#!/usr/bin/env bash
# =============================================================================
#  Gaseous – Proxmox VE One-Liner Installer (LXC, Docker Compose)
#  Repo:   https://github.com/HatchetMan111/GaseousProxmox
#
#  Installiert Gaseous (AGPL-3.0, github.com/gaseous-project/gaseous-server)
#  in einem unprivilegierten Debian-13-LXC (Fallback 12):
#    gaseousgames/gaseousserver + mariadb:11.4 (offizielles Docker-Compose-Setup)
#  Zugriff danach: http://<CT-IP>:5198/ – beim ersten Öffnen Admin-Konto anlegen.
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget --no-cache --no-cookies -qLO - https://raw.githubusercontent.com/HatchetMan111/GaseousProxmox/main/install/gaseous.sh)"
#
#  Update / Status / Deinstall / Debug:
#    ... " --update | --status | --uninstall | --debug
# =============================================================================
set -Eeuo pipefail

# ── Konstanten ───────────────────────────────────────────────────────────────
APP_NAME="Gaseous"
APP_SLUG="gaseous"
CT_HOSTNAME="gaseous"
REPO_OWNER="HatchetMan111"
REPO_NAME="GaseousProxmox"
REPO_BRANCH="main"
REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}"
RAW_URL="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/install/gaseous.sh"
ONE_LINER="bash -c \"\$(wget --no-cache --no-cookies -qLO - ${RAW_URL})\""
INSTALLER_VERSION="1.0.0"
APP_DIR="/opt/gaseous"
ENV_FILE="${APP_DIR}/.env"
SERVICE_NAME="gaseous"
DEFAULT_CPU=2
DEFAULT_RAM=4096
DEFAULT_SWAP=2048
DEFAULT_DISK=20
MIN_RAM=2048
MIN_DISK=12
DEFAULT_BRIDGE="vmbr0"
DEFAULT_OS="debian"
DEFAULT_OS_VERSION="13"
DEFAULT_TZ="Europe/Berlin"
DEFAULT_PORT=5198
HEALTH_PATH="/api/v1.1/HealthCheck"

# ── Zustand (per Umgebungsvariable überschreibbar) ─────────────────────────
CTID="${CTID:-${CT_ID:-}}"
CPU="${CPU:-${CORES:-$DEFAULT_CPU}}"
RAM="${RAM:-$DEFAULT_RAM}"
SWAP="${SWAP:-$DEFAULT_SWAP}"
DISK="${DISK:-${ROOTFS:-$DEFAULT_DISK}}"
UNPRIV="${UNPRIV:-1}"
BRIDGE="${BRIDGE:-$DEFAULT_BRIDGE}"
STATIC_IP="${STATIC_IP:-}"
GATEWAY="${GATEWAY:-}"
CT_PASSWORD="${CT_PASSWORD:-}"
STORAGE="${STORAGE:-}"
TEMPLATE_STORAGE="${TEMPLATE_STORAGE:-local}"
TZ_NAME="${TZ:-$DEFAULT_TZ}"
APP_PORT="${APP_PORT:-${PORT:-$DEFAULT_PORT}}"
PORT_FLAG_SET=0
GASEOUS_VERSION="${GASEOUS_VERSION:-${VERSION:-}}"
IGDB_CLIENT_ID="${IGDB_CLIENT_ID:-}"
IGDB_CLIENT_SECRET="${IGDB_CLIENT_SECRET:-}"
NON_INTERACTIVE=0
ASSUME_YES=0
FORCE=0
DEBUG=0
ACTION="install"
CURRENT_STAGE="Initialisierung"
CT_IP=""
TEMPLATE_VOLID=""
STAGE_DIR=""
USE_LOCAL=0
LOCAL_ROOT=""

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'; BD=$'\033[1m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""; BD=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*" >&2; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

show_container_diag() {
  local id="${CTID:-}"
  [ -n "$id" ] || return 0
  pct status "$id" &>/dev/null || return 0
  msg_info "---- Diagnose Container ${id} ----"
  pct exec "$id" -- bash -c 'tail -n 50 /var/log/gaseous-setup.log 2>/dev/null || true' 2>/dev/null | sed 's/^/    /' >&2 || true
  pct exec "$id" -- bash -c "cd '${APP_DIR}' && docker compose -p gaseous ps -a" 2>/dev/null | sed 's/^/    /' >&2 || true
  pct exec "$id" -- bash -c "cd '${APP_DIR}' && docker compose -p gaseous logs --tail 50" 2>/dev/null | sed 's/^/    /' >&2 || true
  pct exec "$id" -- systemctl status "$SERVICE_NAME" --no-pager -l 2>/dev/null | sed 's/^/    /' >&2 || true
}

on_error() {
  local exit_code=$1 line=$2 cmd=$3
  trap - ERR
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$exit_code"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CTID:-<noch nicht gesetzt>}"
    printf 'Setup-Log : /var/log/gaseous-setup.log (im Container)\n'
    printf '================================================\n'
  } >&2
  show_container_diag || true
  msg_info "Für den vollen Trace erneut mit --debug starten:"
  msg_info "${ONE_LINER} -- --debug"
  exit "$exit_code"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR
cleanup() { [ -n "${STAGE_DIR:-}" ] && [ -d "$STAGE_DIR" ] && rm -rf "$STAGE_DIR"; return 0; }
trap cleanup EXIT

usage() {
  cat <<EOF
${APP_NAME} – Proxmox VE One-Liner Installer

Installiert Gaseous (ROM-Manager mit Browser-Emulator; offizielles Docker-Setup:
gaseousgames/gaseousserver + mariadb:11.4) in einem unprivilegierten
Debian-13-LXC mit Docker CE.
Zugriff danach: http://<CT-IP>:<PORT>/ – beim ersten Öffnen Admin-Konto anlegen.

Aufruf (auf dem Proxmox-Host als root):
  ${ONE_LINER}

Mit Optionen (direkt hinter dem schließenden Anführungszeichen):
  ${ONE_LINER} -- --id 150 --ip 10.120.1.50/24 --gateway 10.120.1.1

Optionen:
  --id <ctid>               Container-ID (Standard: nächste freie)
  --cores <n>               CPU-Kerne (Standard: ${DEFAULT_CPU})
  --memory <mb>             RAM in MB, mind. ${MIN_RAM} (Standard: ${DEFAULT_RAM})
  --swap <mb>               Swap in MB (Standard: ${DEFAULT_SWAP})
  --rootfs <gb>             Disk in GB, mind. ${MIN_DISK} (Standard: ${DEFAULT_DISK})
  --storage <name>          Storage für Rootfs (Standard: automatisch, Thin-Pool mit Reserve)
  --template-storage <name> Storage für LXC-Template (Standard: local)
  --bridge <name>           Netzwerk-Bridge (Standard: ${DEFAULT_BRIDGE})
  --ip <ip/cidr|dhcp>       Statische IP statt DHCP (z. B. 10.120.1.50/24)
  --gateway <ip>            Gateway (nötig bei statischer IP)
  --port <port>             HTTP-Port im Container (Standard: ${DEFAULT_PORT})
  --tz <zone>               Zeitzone (Standard: ${DEFAULT_TZ})
  --version <x.y.z>         Gaseous-Version pinnen (Standard: neuestes GitHub-Release,
                            z. B. 2.0.1 oder v2.0.1)
  --igdb-client-id <id>     IGDB/Twitch-Client-ID (optional – auch im Web-Wizard setzbar)
  --igdb-client-secret <s>  IGDB/Twitch-Client-Secret (optional)
  --update                  Auf neueste Gaseous-Version aktualisieren (Daten/Config bleiben)
  --status                  Container-, Service-, HTTP- und Stack-Status anzeigen
  --uninstall               Container inkl. Daten entfernen (fragt nach; --yes ohne Frage)
  --yes, -y                 Rückfragen automatisch mit ja beantworten
  --force                   Bestehenden Container gleichen Namens löschen und neu installieren
                            (ACHTUNG: Datenverlust; braucht Bestätigung oder --yes)
  --debug, -x               Bash-Trace (set -x) für Fehlersuche
  --non-interactive         Keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  -h, --help                Diese Hilfe

Umgebungsvariablen: CTID CPU RAM SWAP DISK BRIDGE STATIC_IP GATEWAY STORAGE
                    TEMPLATE_STORAGE CT_PASSWORD TZ APP_PORT GASEOUS_VERSION
                    IGDB_CLIENT_ID IGDB_CLIENT_SECRET

Hinweis: IGDB_CLIENT_SECRET und CT_PASSWORD nur per Umgebungsvariable setzen
(nicht als Argument in die Shell-History). Der Web-Wizard fragt IGDB-Zugang ab,
alternativ genügt der Hasheous-Proxy (Standard im Wizard).
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
# `bash -c "$(wget …)" --id 150` setzt $0 auf "--id" (und $1 auf "150") –
# `bash -c "$(wget …)" -- --update` setzt $0 auf "--" und $1 auf "--update".
# Copy-Paste kann ein überzähliges Anführungszeichen hinterlassen.
parse_args() {
  local -a args=("$@")
  if [[ "$0" == -* && "$0" != "--" ]]; then
    args=("$0" "${args[@]}")
  fi
  local i=0 arg n
  set_action() {
    local new="$1"
    if [ "$ACTION" != "install" ] && [ "$ACTION" != "$new" ]; then
      die "Aktionen schließen sich gegenseitig aus (--update, --status, --uninstall)."
    fi
    ACTION="$new"
  }
  while (( i < ${#args[@]} )); do
    arg="${args[$i]}"
    n=$((i + 1))
    case "$arg" in
      ""|"--"|"\""|"'")       i=$((i + 1)) ;;
      --update)               set_action "update"; i=$((i + 1)) ;;
      --status)               set_action "status"; i=$((i + 1)) ;;
      --uninstall)            set_action "uninstall"; i=$((i + 1)) ;;
      --yes|-y)               ASSUME_YES=1; i=$((i + 1)) ;;
      --debug|-x)             DEBUG=1; i=$((i + 1)) ;;
      --non-interactive)      NON_INTERACTIVE=1; i=$((i + 1)) ;;
      --force)                FORCE=1; i=$((i + 1)) ;;
      --id|--ctid)            CTID="${args[$n]:-}"; i=$((i + 2)) ;;
      --cores|--cpu)          CPU="${args[$n]:-}"; i=$((i + 2)) ;;
      --memory|--ram)         RAM="${args[$n]:-}"; i=$((i + 2)) ;;
      --swap)                 SWAP="${args[$n]:-}"; i=$((i + 2)) ;;
      --rootfs|--disk)        DISK="${args[$n]:-}"; i=$((i + 2)) ;;
      --storage)              STORAGE="${args[$n]:-}"; i=$((i + 2)) ;;
      --template-storage)     TEMPLATE_STORAGE="${args[$n]:-}"; i=$((i + 2)) ;;
      --bridge)               BRIDGE="${args[$n]:-}"; i=$((i + 2)) ;;
      --ip)                   STATIC_IP="${args[$n]:-}"; i=$((i + 2)) ;;
      --gateway)              GATEWAY="${args[$n]:-}"; i=$((i + 2)) ;;
      --port)                 APP_PORT="${args[$n]:-}"; PORT_FLAG_SET=1; i=$((i + 2)) ;;
      --tz)                   TZ_NAME="${args[$n]:-}"; i=$((i + 2)) ;;
      --version|--gaseous-version) GASEOUS_VERSION="${args[$n]:-}"; i=$((i + 2)) ;;
      --igdb-client-id)       IGDB_CLIENT_ID="${args[$n]:-}"; i=$((i + 2)) ;;
      --igdb-client-secret)   IGDB_CLIENT_SECRET="${args[$n]:-}"; i=$((i + 2)) ;;
      --password|--ct-password) CT_PASSWORD="${args[$n]:-}"; i=$((i + 2)) ;;
      -h|--help)              usage; exit 0 ;;
      *)                      msg_err "Unbekannte Option: $arg"; usage; exit 1 ;;
    esac
  done
}

# ── Validierung ─────────────────────────────────────────────────────────────
validate_ipv4() { # <ip> <bezeichnung>
  local ip=$1 label=${2:-IP} oct o
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { msg_err "Ungültige ${label}: $ip"; return 1; }
  IFS='.' read -r -a oct <<< "$ip"
  for o in "${oct[@]}"; do
    if ! [[ "$o" =~ ^(0|[1-9][0-9]{0,2})$ ]] || (( 10#$o > 255 )); then
      msg_err "Ungültige ${label}: $ip (Oktett ungültig)"
      return 1
    fi
  done
  return 0
}

normalize_version() { # <version> -> vX.Y.Z
  local v="$1"
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && v="v${v}"
  printf '%s\n' "$v"
}

validate_args() {
  if [ -n "$CTID" ]; then
    [[ "$CTID" =~ ^[0-9]+$ ]] || die "Ungültige CT-ID: $CTID"
    (( CTID >= 100 && CTID <= 999999999 )) || die "CTID muss zwischen 100 und 999999999 liegen."
  fi
  [[ "$CPU" =~ ^[0-9]+$ ]] || die "Ungültige CPU-Anzahl: $CPU"
  (( CPU >= 1 && CPU <= 64 )) || die "CPU-Kerne müssen zwischen 1 und 64 liegen."
  [[ "$RAM" =~ ^[0-9]+$ ]] || die "Ungültiger RAM-Wert: $RAM"
  (( RAM >= MIN_RAM && RAM <= 1048576 )) || die "RAM muss zwischen ${MIN_RAM} und 1048576 MB liegen (Gaseous/MariaDB brauchen mind. 2 GB)."
  [[ "$SWAP" =~ ^[0-9]+$ ]] || die "Ungültiger Swap-Wert: $SWAP"
  (( SWAP <= 1048576 )) || die "Swap-Wert zu groß: $SWAP"
  [[ "$DISK" =~ ^[0-9]+$ ]] || die "Ungültiger Disk-Wert: $DISK"
  (( DISK >= MIN_DISK && DISK <= 4096 )) || die "Disk muss zwischen ${MIN_DISK} und 4096 GB liegen."
  [[ "$APP_PORT" =~ ^[0-9]+$ ]] && (( APP_PORT >= 1024 && APP_PORT <= 65535 )) \
    || die "Ungültiger Port: $APP_PORT (1024–65535)"
  [[ "$BRIDGE" =~ ^[A-Za-z0-9._-]+$ ]] || die "Ungültige Bridge: $BRIDGE"
  if [ -n "$STATIC_IP" ] && [ "$STATIC_IP" != "dhcp" ]; then
    [[ "$STATIC_IP" == */* ]] || die "Statische IP bitte mit Präfix angeben, z. B. 10.120.1.50/24 (oder 'dhcp')."
    validate_ipv4 "${STATIC_IP%%/*}" "IP" || exit 1
    local prefix="${STATIC_IP#*/}"
    [[ "$prefix" =~ ^(0|[1-9][0-9]?)$ ]] && (( 10#$prefix >= 1 && 10#$prefix <= 32 )) \
      || die "Ungültiges IP-Präfix: $STATIC_IP (1–32)"
    if [ -n "$GATEWAY" ]; then
      validate_ipv4 "$GATEWAY" "Gateway" || exit 1
    else
      die "Bei statischer IP ist --gateway nötig (z. B. --gateway 10.120.1.1)."
    fi
  fi
  [[ "$TZ_NAME" =~ ^[A-Za-z0-9_+./-]+$ ]] || die "Ungültige Zeitzone: $TZ_NAME"
  if [ -n "$GASEOUS_VERSION" ]; then
    GASEOUS_VERSION="$(normalize_version "$GASEOUS_VERSION")"
    [[ "$GASEOUS_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] \
      || die "Ungültige --version: $GASEOUS_VERSION (erwartet x.y.z, z. B. 2.0.1)"
  fi
  if [ -n "$IGDB_CLIENT_ID" ]; then
    [[ "$IGDB_CLIENT_ID" =~ ^[A-Za-z0-9._-]{1,128}$ ]] || die "Ungültige --igdb-client-id (nur Buchstaben, Zahlen, . _ -)"
  fi
  if [ -n "$IGDB_CLIENT_SECRET" ]; then
    [[ "$IGDB_CLIENT_SECRET" =~ ^[A-Za-z0-9._-]{1,256}$ ]] || die "Ungültige --igdb-client-secret (nur Buchstaben, Zahlen, . _ -)"
  fi
  if [ -n "$CT_PASSWORD" ]; then
    [[ "$CT_PASSWORD" != *$'\n'* ]] || die "CT-Passwort darf keinen Zeilenumbruch enthalten."
  fi
}

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root auf dem Proxmox-Host ausführen (Proxmox-Shell oder sudo -i)."
  local tool missing=()
  for tool in pct pvesm pveam pvesh qm; do
    command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
  done
  (( ${#missing[@]} == 0 )) || die "Fehlende Proxmox-Werkzeuge: ${missing[*]} – dieser Installer läuft nur auf einem Proxmox-VE-Host."
}

# ── Interaktion ─────────────────────────────────────────────────────────────
ask() { # <prompt> <default> <zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if (( NON_INTERACTIVE )) || [ ! -t 0 ]; then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer || answer=""
  else
    read -erp "${prompt}: " answer || answer=""
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default y|n>
  local prompt=$1 default=${2:-n} answer="" hint="[j/N]"
  if (( NON_INTERACTIVE )) || [ ! -t 0 ]; then
    [ "$default" = "y" ]
    return
  fi
  [ "$default" = "y" ] && hint="[J/n]"
  read -r -p "${prompt} ${hint}: " answer || answer=""
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

gen_password() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 16
  else
    od -An -N16 -tx1 /dev/urandom | tr -d ' \n'
  fi
}

# ── Container-Helfer ────────────────────────────────────────────────────────
next_free_id() {
  local id
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  [[ "$id" =~ ^[0-9]+$ ]] || id=100
  while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
    id=$((id + 1))
  done
  printf '%s\n' "$id"
}

validate_ctid() {
  local id=$1
  [[ "$id" =~ ^[0-9]+$ ]] || { msg_err "CTID muss numerisch sein."; return 1; }
  (( id >= 100 && id <= 999999999 )) || { msg_err "CTID muss zwischen 100 und 999999999 liegen."; return 1; }
  if pct status "$id" &>/dev/null; then
    msg_err "CT ${id} existiert bereits."
    return 1
  fi
  if qm status "$id" &>/dev/null; then
    msg_err "VM ${id} existiert bereits (ID belegt)."
    return 1
  fi
  return 0
}

container_running() {
  local st
  st=$(pct status "$CTID" 2>/dev/null) || return 1
  [[ "$st" == *running* ]]
}

find_ct_by_hostname() {
  local ids id host found=""
  ids=$(pct list 2>/dev/null | LC_ALL=C awk 'NR > 1 {print $1}' | sort -n) || true
  for id in $ids; do
    host=$(pct config "$id" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname:/ {print $2; exit}') || true
    if [ "$host" = "$CT_HOSTNAME" ]; then
      found="$id"
    fi
  done
  printf '%s\n' "$found"
}

resolve_existing_ctid() {
  if [ -n "$CTID" ]; then
    pct status "$CTID" &>/dev/null || die "Container ${CTID} existiert nicht."
    return 0
  fi
  local id
  id=$(find_ct_by_hostname)
  if [ -n "$id" ]; then
    CTID="$id"
    msg_info "Container ${CTID} (${CT_HOSTNAME}) automatisch gefunden"
    return 0
  fi
  if (( NON_INTERACTIVE )); then
    die "Kein Container mit Hostname '${CT_HOSTNAME}' gefunden – CTID=<id> setzen oder zuerst installieren."
  fi
  ask "Container-ID der bestehenden Installation" "" CTID
  [ -n "$CTID" ] || die "Keine Container-ID angegeben."
  pct status "$CTID" &>/dev/null || die "Container ${CTID} existiert nicht."
}

ensure_ct_running() {
  if ! container_running; then
    msg_info "Container ${CTID} ist gestoppt – starte ihn"
    pct start "$CTID" >/dev/null 2>&1 || true
  fi
}

# ── Storage: Thin-Pools zuerst, aber nur mit Reserve ────────────────────────
select_storage() {
  if [[ -n "$STORAGE" ]]; then
    local ok
    ok=$(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk -v s="$STORAGE" 'NR > 1 && $1 == s {print $1; exit}') || true
    [[ -n "$ok" ]] || { msg_err "Storage '${STORAGE}' existiert nicht oder unterstützt kein rootdir."; exit 1; }
    msg_warn "Storage '${STORAGE}' explizit vorgegeben – Platz/Reserve selbst geprüft?"
    return
  fi

  # pvesm status: Name Type Status Total Used Available %. PVE 9 druckt KiB
  # (Header enthält "KiB"), ältere Versionen Bytes – der Header verrät die Einheit.
  local -a rows=()
  mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
    NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
    $3 != "active" { next }
    {
      total = $4
      avail = $(NF-1)
      div = kib ? 1048576 : 1073741824
      printf "%s %s %.1f %.1f\n", $1, $2, total / div, avail / div
    }')

  local thin_pick="" thin_pick_avail="" other_pick="" other_pick_avail=""
  local row name type total_gb avail_gb reserve_gb fits
  for row in "${rows[@]}"; do
    read -r name type total_gb avail_gb <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        reserve_gb=$(LC_ALL=C awk -v t="$total_gb" 'BEGIN { r = t + 0; r = r * 0.25; if (r < 5) r = 5; printf "%.1f", r }')
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$DISK" -v r="$reserve_gb" \
          'BEGIN { a += 0; d += 0; r += 0; print (a - d >= r) ? "1" : "0" }')
        (( fits )) && [[ -z "$thin_pick" ]] && { thin_pick="$name"; thin_pick_avail="$avail_gb"; }
        ;;
      dir|lvm)
        fits=$(LC_ALL=C awk -v a="$avail_gb" -v d="$DISK" 'BEGIN { a += 0; d += 0; print (a >= d) ? 1 : 0 }')
        (( fits )) && [[ -z "$other_pick" ]] && { other_pick="$name"; other_pick_avail="$avail_gb"; }
        ;;
    esac
  done

  if [[ -n "$thin_pick" ]]; then
    STORAGE="$thin_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${thin_pick_avail} GB frei)"
  elif [[ -n "$other_pick" ]]; then
    STORAGE="$other_pick"
    msg_info "Storage automatisch gewählt: ${STORAGE} (${other_pick_avail} GB frei)"
    msg_info "Hinweis: Thin-Pool hatte nicht genug Platz/Reserve – daher ${STORAGE}."
  else
    msg_err "Kein Storage hat genug freien Platz für ${DISK} GB (Thin-Pool zusätzlich mit 25 %/min. 5 GB Reserve)."
    msg_info "pvesm status prüfen, aufräumen, kleineres --rootfs wählen oder STORAGE explizit setzen."
    exit 1
  fi
}

# ── Template ────────────────────────────────────────────────────────────────
select_template() {
  CURRENT_STAGE="Template"
  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Liste"

  local arch avail tpl ver tpl_storage volid
  arch=$(dpkg --print-architecture 2>/dev/null || echo amd64)
  avail=$(pveam available --section system 2>/dev/null || true)
  tpl=""
  for ver in "$DEFAULT_OS_VERSION" 12; do
    tpl=$(printf '%s\n' "$avail" | LC_ALL=C awk -v p="^${DEFAULT_OS}-${ver}-standard_" -v a="_${arch}.tar" \
        '$2 ~ p && index($2, a) {print $2}' | sort -V | tail -n1)
    [ -n "$tpl" ] && break
  done
  [[ -n "$tpl" ]] || { msg_err "Kein Template ${DEFAULT_OS}-${DEFAULT_OS_VERSION}/12-standard (${arch}) verfügbar."; exit 1; }

  tpl_storage="${TEMPLATE_STORAGE:-local}"
  volid=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
    {
      line = $0
      sub(/^.*\//, "", line)
      sub(/[[:space:]].*$/, "", line)
      if (line == b) { print $1; exit }
    }') || true
  if [[ -z "$volid" ]]; then
    msg_info "Lade Template ${tpl} nach ${tpl_storage}"
    pveam download "$tpl_storage" "$tpl" >/dev/null 2>&1 || true
    volid=$(pveam list "$tpl_storage" 2>/dev/null | LC_ALL=C awk -v b="$tpl" '
      {
        line = $0
        sub(/^.*\//, "", line)
        sub(/[[:space:]].*$/, "", line)
        if (line == b) { print $1; exit }
      }') || true
  fi
  [[ -n "$volid" ]] || { msg_err "Template ${tpl} wurde nicht in '${tpl_storage}' gefunden (pveam list ${tpl_storage})."; exit 1; }
  TEMPLATE_VOLID="$volid"
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

# ── Container erstellen ─────────────────────────────────────────────────────
create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE},ip=dhcp,firewall=0"
  if [[ -n "$STATIC_IP" && "$STATIC_IP" != "dhcp" ]]; then
    net="name=eth0,bridge=${BRIDGE},ip=${STATIC_IP},gw=${GATEWAY},firewall=0"
  fi

  local -a args=(
    "$CTID" "$TEMPLATE_VOLID"
    --hostname "$CT_HOSTNAME"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$SWAP"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --description "${APP_SLUG} - ${REPO_URL}"
    --tags "gaseous,lxc"
  )
  [[ -n "$CT_PASSWORD" ]] && args+=(--password "$CT_PASSWORD")

  msg_info "Erstelle Container ${CTID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, ${STORAGE}"
  pct create "${args[@]}"
  # PVE 9 setzt onboot nicht zuverlässig aus --onboot → explizit setzen und prüfen.
  pct set "$CTID" --onboot 1 >/dev/null
  local onboot
  onboot=$(pct config "$CTID" 2>/dev/null | LC_ALL=C awk -F': ' '/^onboot:/ {print $2; exit}') || true
  [[ "$onboot" == "1" ]] || die "onboot wurde nicht auf 1 gesetzt (pct config ${CTID})."
  msg_ok "Container ${CTID} erstellt und gestartet"
}

wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i
  for ((i = 1; i <= 60; i++)); do
    container_running && break
    sleep 1
  done
  container_running || die "Container ${CTID} läuft nach 60 s nicht."

  CT_IP=""
  for ((i = 1; i <= 90; i++)); do
    CT_IP=$(pct exec "$CTID" -- ip -4 -o addr show dev eth0 2>/dev/null \
      | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)
    [[ -n "$CT_IP" ]] && break
    sleep 1
  done
  [[ -n "$CT_IP" ]] || die "Container ${CTID} hat keine IPv4-Adresse erhalten (DHCP/Bridge prüfen)."
  msg_ok "Container-IP: ${CT_IP}"
}

# ── Repo-Dateien holen (lokal aus Checkout oder von GitHub/CDN) ─────────────
detect_local_checkout() {
  USE_LOCAL=0
  LOCAL_ROOT=""
  if [ "${GASEOUS_FORCE_DOWNLOAD:-0}" != "1" ] && [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    local dir root
    dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    root="$(cd "${dir}/.." && pwd)"
    if [ -f "${root}/install/gaseous-inner.sh" ]; then
      USE_LOCAL=1
      LOCAL_ROOT="$root"
    fi
  fi
}

fetch_repo_files() { # ZIELVERZEICHNIS
  local stage="$1" ok base
  if [ "$USE_LOCAL" -eq 1 ]; then
    cp "${LOCAL_ROOT}/install/gaseous-inner.sh" "${stage}/inner.sh"
    msg_info "Nutze lokale Projektdateien (${LOCAL_ROOT})"
  else
    ok=0
    for base in "https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}" \
                "https://cdn.jsdelivr.net/gh/${REPO_OWNER}/${REPO_NAME}@${REPO_BRANCH}"; do
      if command -v wget >/dev/null 2>&1 && wget --no-cache --no-cookies -qLO "${stage}/inner.sh" "${base}/install/gaseous-inner.sh" 2>/dev/null; then
        ok=1; break
      fi
      if command -v curl >/dev/null 2>&1 && curl -fsSL --retry 2 --max-time 30 -o "${stage}/inner.sh" "${base}/install/gaseous-inner.sh" 2>/dev/null; then
        ok=1; break
      fi
    done
    [ "$ok" -eq 1 ] || die "Konnte install/gaseous-inner.sh nicht von GitHub laden."
  fi
  grep -F "GASEOUS-PROXMOX-INNER-VERSION" "${stage}/inner.sh" >/dev/null \
    || die "Inner-Skript ohne Versions-Marker – CDN-Lag? Bitte erneut versuchen."
}

ct_read_file_value() { # CTID FILE KEY
  local id="$1" file="$2" key="$3"
  pct exec "$id" -- sh -c "sed -n 's/^${key}=//p' '${file}' 2>/dev/null | head -n1" 2>/dev/null \
    | tr -d '\r' || true
}

push_and_run_inner() { # CTID UPDATE_FLAG
  local ctid="$1" update_flag="${2:-0}"
  if [ -z "${STAGE_DIR:-}" ] || [ ! -d "${STAGE_DIR:-}" ]; then
    STAGE_DIR="$(mktemp -d)"
    fetch_repo_files "$STAGE_DIR"
  fi

  msg_info "Übertrage Setup-Skript in Container ${ctid}"
  pct push "$ctid" "${STAGE_DIR}/inner.sh" /root/gaseous-inner.sh --perms 0700 >/dev/null

  local -a envs=(
    "APP_DIR=${APP_DIR}"
    "APP_PORT=${APP_PORT}"
    "TZ_VALUE=${TZ_NAME}"
    "GASEOUS_VERSION=${GASEOUS_VERSION}"
    "IGDB_CLIENT_ID=${IGDB_CLIENT_ID}"
    "IGDB_CLIENT_SECRET=${IGDB_CLIENT_SECRET}"
    "UPDATE=${update_flag}"
    "INSTALLER_VERSION=${INSTALLER_VERSION}"
  )

  msg_info "Führe Installation im Container aus (Docker + Gaseous, erster Lauf 2–10 Minuten)"
  if ! pct exec "$ctid" -- env "${envs[@]}" \
      bash -c "set -o pipefail; bash /root/gaseous-inner.sh 2>&1 | tee /var/log/gaseous-setup.log" </dev/null
  then
    msg_err "Inneres Skript fehlgeschlagen – Details siehe oben."
    (( DEBUG )) || msg_err "Erneut mit --debug starten für bash -x."
    return 1
  fi
  rm -rf "$STAGE_DIR"
  STAGE_DIR=""
}

http_code_from_host() { # URL
  local url="$1" code=""
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$url" 2>/dev/null || true)
  printf '%s' "${code:-000}"
}

verify_installation() { # CTID
  local id="$1" code="" i svc="inactive" active=0
  CURRENT_STAGE="Verifikation"

  for ((i = 1; i <= 45; i++)); do
    svc=$(pct exec "$id" -- systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)
    if [ "$svc" = "active" ]; then active=1; break; fi
    sleep 2
  done
  if (( active )); then
    msg_ok "systemd-Unit ${SERVICE_NAME} ist aktiv"
  else
    msg_err "systemd-Unit ${SERVICE_NAME} ist NICHT aktiv (Status: ${svc:-unbekannt})"
  fi

  local health="000" root="000"
  for ((i = 1; i <= 180; i++)); do
    health=$(http_code_from_host "http://${CT_IP}:${APP_PORT}${HEALTH_PATH}")
    [[ "$health" == "200" ]] && break
    sleep 2
  done
  for ((i = 1; i <= 30; i++)); do
    root=$(http_code_from_host "http://${CT_IP}:${APP_PORT}/")
    [[ "$root" =~ ^(200|301|302|303|307|308)$ ]] && break
    sleep 2
  done

  if [[ "$health" == "200" ]]; then
    msg_ok "Healthcheck antwortet (HTTP 200 auf ${HEALTH_PATH})"
  else
    msg_err "Healthcheck antwortet nicht korrekt (HTTP ${health:-000} auf ${HEALTH_PATH})"
  fi
  if [[ "$root" =~ ^(200|301|302|303|307|308)$ ]]; then
    msg_ok "Web-UI antwortet (HTTP ${root} auf /)"
  else
    msg_err "Web-UI antwortet nicht korrekt (HTTP ${root:-000} auf /)"
  fi

  if (( ! active )) || [[ "$health" != "200" ]] || ! [[ "$root" =~ ^(200|301|302|303|307|308)$ ]]; then
    show_container_diag || true
    die "Verifikation fehlgeschlagen – Installation unvollständig (siehe Diagnose oben)."
  fi
}

print_summary() { # CTID IP [PORT]
  local ctid="$1" ip="$2" port_override="${3:-}"
  local cfg cores_c mem_m rootfs storage_info disk_info port
  cfg=$(pct config "$ctid" 2>/dev/null || true)
  cores_c=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^cores:/ {print $2; exit}')
  mem_m=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^memory:/ {print $2; exit}')
  rootfs=$(printf '%s\n' "$cfg" | LC_ALL=C awk -F': ' '/^rootfs:/ {print $2; exit}')
  storage_info="${STORAGE:-}"
  [ -z "$storage_info" ] && [ -n "$rootfs" ] && storage_info="${rootfs%%:*}"
  disk_info=$(printf '%s\n' "$rootfs" | sed -n 's/.*size=\([^,]*\).*/\1/p')
  [ -n "$disk_info" ] || disk_info="${DISK}G"
  [ -n "$cores_c" ] || cores_c="$CPU"
  [ -n "$mem_m" ] || mem_m="$RAM"
  port="$port_override"
  [ -n "$port" ] || port=$(ct_read_file_value "$ctid" "${ENV_FILE}" "GASEOUS_PORT")
  [ -n "$port" ] || port="$APP_PORT"

  printf '\n'
  msg_ok "${APP_NAME} wurde erfolgreich installiert."
  printf '  URL           : %shttp://%s:%s/%s\n' "$BD" "$ip" "$port" "$CL"
  printf '  Erster Start  : URL öffnen → First-Run-Wizard (Admin-Konto anlegen, Metadaten-Quelle wählen)\n'
  printf '  Container     : %s (%s), %s vCPU, %s MB RAM, %s Disk' "$ctid" "$CT_HOSTNAME" "$cores_c" "$mem_m" "$disk_info"
  [ -n "$storage_info" ] && printf ' (%s)' "$storage_info"
  printf '\n'
  printf '  IP            : %s · Port %s (HTTP, kein HTTPS)\n' "$ip" "$port"
  if [ -n "$CT_PASSWORD" ]; then
    printf '  Root-PW (CT)  : %s (wird angezeigt – danach ändern)\n' "$CT_PASSWORD"
  fi
  printf '  Daten         : /opt/gaseous/data/config (Config/ROM-Bibliothek) · /opt/gaseous/data/db (MariaDB)\n'
  printf '  Setup-Log     : /var/log/gaseous-setup.log (im Container)\n'
  printf '  Logs          : pct exec %s -- bash -c "cd /opt/gaseous && docker compose logs -f"\n' "$ctid"
  printf '  Update        : CTID=%s %s -- --update\n' "$ctid" "$ONE_LINER"
  printf '  Status        : CTID=%s %s -- --status\n' "$ctid" "$ONE_LINER"
  printf '  Entfernen     : CTID=%s %s -- --uninstall --yes\n' "$ctid" "$ONE_LINER"
  printf '  Konsole       : pct enter %s\n' "$ctid"
  printf '\n'
  printf '  Erste Schritte:\n'
  printf '    1) %shttp://%s:%s/%s öffnen und den First-Run-Wizard abschließen.\n' "$BD" "$ip" "$port" "$CL"
  printf '       (Der erste Nutzer, der den Wizard abschließt, wird Admin.)\n'
  printf '    2) Signature-/Metadaten-Quelle wählen: Hasheous-Proxy (ohne eigenen Key) oder\n'
  printf '       eigenes IGDB/Twitch-API-Konto (Client-ID + Secret unter „Advanced“).\n'
  printf '    3) ROMs hochladen oder Custom Library auf ein Verzeichnis im Container zeigen lassen.\n'
  printf '\n'
  msg_warn "Nicht vor Abschluss des Wizards und ohne HTTPS/Reverse-Proxy ins Internet stellen."
  msg_warn "ROM-Bibliothek wächst mit der Bibliothek – ggf. Disk vergrößern (pct resize %s rootfs +10G)." "$ctid"
}

# ── Update ──────────────────────────────────────────────────────────────────
do_update() {
  local id existing_port
  CURRENT_STAGE="Update"
  resolve_existing_ctid
  id="$CTID"
  if (( PORT_FLAG_SET )); then
    die "--port wird bei --update nicht unterstützt (der Port bleibt erhalten)."
  fi
  ensure_ct_running
  wait_for_container

  existing_port=$(ct_read_file_value "$id" "${ENV_FILE}" "GASEOUS_PORT")
  [ -n "$existing_port" ] || existing_port="$APP_PORT"
  APP_PORT="$existing_port"

  msg_info "Aktualisiere Gaseous-Stack in Container ${id} (Daten, Konfiguration und Secrets bleiben erhalten)"
  push_and_run_inner "$id" 1
  verify_installation "$id"
  print_summary "$id" "$CT_IP" "$APP_PORT"
}

# ── Status ──────────────────────────────────────────────────────────────────
status_script() {
  CURRENT_STAGE="Status"
  resolve_existing_ctid
  local id="$CTID" state="stopped" ip="" svc="inactive" hcode="000" rcode="000" ps_out="" port=""
  state=$(pct status "$id" 2>/dev/null | LC_ALL=C awk '{print $2}') || true
  if [ "$state" = "running" ]; then
    ip=$(pct exec "$id" -- hostname -I 2>/dev/null | tr ' ' '\n' | sed -n '1p') || true
    svc=$(pct exec "$id" -- systemctl is-active "$SERVICE_NAME" 2>/dev/null || true)
    port=$(ct_read_file_value "$id" "${ENV_FILE}" "GASEOUS_PORT")
    [ -n "$port" ] || port="$APP_PORT"
    if [ -n "$ip" ]; then
      hcode=$(http_code_from_host "http://${ip}:${port}${HEALTH_PATH}")
      rcode=$(http_code_from_host "http://${ip}:${port}/")
    fi
    ps_out=$(pct exec "$id" -- bash -c "cd '${APP_DIR}' && docker compose -p gaseous ps --format '{{.Service}} {{.State}}'" 2>/dev/null || true)
  fi
  printf '  Container : %s (%s)\n' "$id" "$CT_HOSTNAME"
  printf '  Zustand   : %s\n' "$state"
  printf '  Service   : %s (%s)\n' "${svc:-unbekannt}" "$SERVICE_NAME"
  printf '  IP        : %s\n' "${ip:-<keine>}"
  printf '  URL       : http://%s:%s (Health HTTP %s, Startseite HTTP %s)\n' "${ip:-<ip>}" "${port:-$APP_PORT}" "${hcode:-000}" "${rcode:-000}"
  if [ -n "$ps_out" ]; then
    printf '  Dienste:\n'
    printf '%s\n' "$ps_out" | sed 's/^/    /'
  fi
  if [ "$state" = "running" ] && [ "$svc" = "active" ] && [ "$hcode" = "200" ] \
     && [[ "$rcode" =~ ^(200|301|302|303|307|308)$ ]]; then
    return 0
  fi
  return 1
}

# ── Uninstall ───────────────────────────────────────────────────────────────
uninstall_script() {
  CURRENT_STAGE="Uninstall"
  resolve_existing_ctid
  local id="$CTID"
  if (( ! ASSUME_YES )); then
    if (( NON_INTERACTIVE )); then
      die "Uninstall im non-interactive Modus benötigt --yes."
    fi
    if ! ask_yes_no "Container ${id} (${APP_NAME}) inkl. aller Daten wirklich löschen?" n; then
      msg_info "Abgebrochen."
      return 0
    fi
  fi
  if container_running; then
    pct stop "$id" >/dev/null 2>&1 || true
  fi
  pct destroy "$id" --purge || die "Container ${id} konnte nicht gelöscht werden."
  msg_ok "Container ${id} (${APP_NAME}) entfernt (inkl. Daten/Volumes im Container)."
}

confirm_force_destroy() { # CTID
  local id="$1"
  if (( ! ASSUME_YES )); then
    if (( NON_INTERACTIVE )); then
      die "--force im non-interactive Modus benötigt --yes (löscht Container ${id} samt Daten)."
    fi
    if ! ask_yes_no "ACHTUNG: --force löscht bestehenden Container ${id} (${APP_NAME}) inkl. Daten. Wirklich?" n; then
      msg_info "Abgebrochen."
      exit 0
    fi
  fi
  msg_warn "Lösche bestehenden Container ${id} (--force)"
  pct stop "$id" >/dev/null 2>&1 || true
  pct destroy "$id" --purge || die "Container ${id} konnte nicht gelöscht werden."
}

# ── Install ─────────────────────────────────────────────────────────────────
do_install() {
  local existing existing_host

  # Bestehenden Container finden → Update anbieten (oder --force).
  if [ -n "$CTID" ]; then
    if pct status "$CTID" &>/dev/null; then
      existing_host=$(pct config "$CTID" 2>/dev/null | LC_ALL=C awk -F': ' '/^hostname:/ {print $2; exit}') || true
      if [ "$existing_host" = "$CT_HOSTNAME" ] || [ "$existing_host" = "$APP_SLUG" ]; then
        if (( FORCE )); then
          confirm_force_destroy "$CTID"
        else
          msg_info "Container '${CT_HOSTNAME}' existiert bereits (${CTID}) – Update-Modus"
          do_update
          return 0
        fi
      else
        die "CT ${CTID} existiert bereits (Hostname: '${existing_host:-unbekannt}') – andere --id wählen."
      fi
    fi
  else
    existing=$(find_ct_by_hostname)
    if [ -n "$existing" ]; then
      if (( FORCE )); then
        confirm_force_destroy "$existing"
        CTID="$existing"
      else
        msg_info "Container '${CT_HOSTNAME}' existiert bereits (${existing}) – Update-Modus"
        CTID="$existing"
        do_update
        return 0
      fi
    fi
  fi

  if [ -z "$CTID" ]; then
    CTID=$(next_free_id)
  fi

  # Interaktive Abfragen (Defaults in Klammern).
  if (( ! NON_INTERACTIVE )); then
    local input
    ask "Container-ID" "$CTID" input
    while ! validate_ctid "$input"; do
      ask "Container-ID" "$CTID" input
    done
    CTID="$input"

    ask "CPU-Kerne" "$CPU" CPU
    ask "RAM in MB" "$RAM" RAM
    ask "Swap in MB" "$SWAP" SWAP
    ask "Disk in GB" "$DISK" DISK

    ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
    if [[ -n "$STATIC_IP" && "$STATIC_IP" != "dhcp" ]]; then
      ask "Gateway" "$GATEWAY" GATEWAY
    fi
    ask "HTTP-Port" "$APP_PORT" APP_PORT
    ask "Zeitzone" "$TZ_NAME" TZ_NAME
    ask "Gaseous-Version (z. B. 2.0.1, leer = neuestes Release)" "$GASEOUS_VERSION" GASEOUS_VERSION
    ask "IGDB Client-ID (optional, leer = im Web-Wizard)" "$IGDB_CLIENT_ID" IGDB_CLIENT_ID
    ask "IGDB Client-Secret (optional, leer = im Web-Wizard)" "$IGDB_CLIENT_SECRET" IGDB_CLIENT_SECRET
    ask "Root-Passwort für den Container (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
    [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(gen_password)
  fi

  validate_args

  # Inner-Skript früh laden: Download-Fehler sollen keinen Container hinterlassen.
  STAGE_DIR="$(mktemp -d)"
  fetch_repo_files "$STAGE_DIR"

  select_storage
  select_template
  validate_ctid "$CTID" || exit 1
  create_container
  wait_for_container
  push_and_run_inner "$CTID" 0
  verify_installation "$CTID"
  print_summary "$CTID" "$CT_IP" "$APP_PORT"
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  parse_args "$@"
  if (( DEBUG )); then set -x; fi
  validate_args
  require_root
  detect_local_checkout

  local rc=0
  case "$ACTION" in
    update)
      do_update
      exit 0
      ;;
    status)
      status_script || rc=$?
      exit "$rc"
      ;;
    uninstall)
      uninstall_script
      exit 0
      ;;
  esac

  do_install
}

main "$@"
