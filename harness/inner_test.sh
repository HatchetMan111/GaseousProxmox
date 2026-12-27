#!/usr/bin/env bash
# =============================================================================
#  GaseousProxmox – Inner-Script-Tests (ohne Docker/LXC, gemockte Umgebung)
#  Testet install/gaseous-inner.sh: Frischinstall, Secrets, Compose-Datei,
#  systemd-Unit, Update-Erhalt, Versions-Fallback, Healthcheck, Fehlerfälle.
# =============================================================================
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
INNER="$ROOT/install/gaseous-inner.sh"
[[ -f "$INNER" ]] || { echo "Inner-Script fehlt: $INNER" >&2; exit 1; }

TMP=$(mktemp -d /tmp/gaseous-lxc-inner.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
MOCKS="$TMP/mocks"; mkdir -p "$MOCKS"

PASSED=0; FAILED=0
OUT=""; RC=0
begin() { echo; echo "── $*"; }
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $1"; }
ck_exit() { if [ "$2" = "$1" ]; then pass "Exit $2"; else fail "Exit $2 (erwartet $1)"; if [ "${HARNESS_DEBUG:-0}" = "1" ]; then printf '%s\n' "$OUT" | tail -20 | sed 's/^/      | /'; fi; fi; }
ck_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then pass "Ausgabe enthält: $1"; else fail "Ausgabe fehlt: $1"; if [ "${HARNESS_DEBUG:-0}" = "1" ]; then printf '%s\n' "$OUT" | tail -15 | sed 's/^/      | /'; fi; fi; }
ck_no_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then fail "Ausgabe enthält unerwartet: $1"; else pass "Ausgabe ohne: $1"; fi; }
ck_file() { if [ -f "$1" ]; then pass "${2:-Datei vorhanden}"; else fail "${2:-Datei fehlt} ($1)"; fi; }
ck_no_file() { if [ -f "$1" ]; then fail "${2:-Datei unerwartet} ($1)"; else pass "${2:-Datei nicht vorhanden}"; fi; }
ck_has() { if [ -f "$1" ] && grep -Fq -- "$2" "$1"; then pass "$3"; else fail "$3 (nicht in ${1##*/})"; fi; }
ck_lacks() { if [ -f "$1" ] && grep -Fq -- "$2" "$1"; then fail "$3 (doch in ${1##*/})"; else pass "$3"; fi; }
ck_mode() { local m; m=$(stat -c '%a' "$1" 2>/dev/null || true); if [ "$m" = "$2" ]; then pass "Rechte ${1##*/} = $2"; else fail "Rechte ${1##*/} = ${m:-?} (erwartet $2)"; fi; }
ck_re() { if [ -f "$1" ] && grep -Eq -- "$2" "$1"; then pass "$3"; else fail "$3 (nicht in ${1##*/})"; fi; }
ck_hex48() { if printf '%s' "$1" | grep -Eq '^[0-9a-f]{48}$'; then pass "$2"; else fail "$2 (Wert: ${1:0:12}…)"; fi; }

# ── Mocks ───────────────────────────────────────────────────────────────────
cat > "$MOCKS/apt-get" <<'MOCK'
#!/usr/bin/env bash
echo "apt-get $*" >> "${MOCK_STATE:?}/apt.log"
if [[ "$*" == *docker-ce* ]]; then
  ln -sf "${MOCK_DOCKER_SRC:?}" "$(dirname "$0")/docker"
  touch "${MOCK_STATE:?}/docker-installed"
fi
exit 0
MOCK

cat > "$MOCKS/docker" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
echo "docker $*" >> "$STATE/docker.log"
if [ "${1:-}" = "compose" ]; then
  shift
  sub=""
  while [ $# -gt 0 ]; do
    case "$1" in
      -p|--env-file|-f|--project-name|--file) shift 2 ;;
      -*) shift ;;
      *) sub="$1"; break ;;
    esac
  done
  case "$sub" in
    version) echo "Docker Compose version v2.30.0"; exit 0 ;;
    config)
      if [ -f "${MOCK_COMPOSE_FILE:-/nonexistent}" ]; then exit 0; fi
      echo "compose file missing" >&2; exit 1 ;;
    pull)
      if [ -f "$STATE/pull-fail" ]; then echo "pull failed" >&2; exit 1; fi
      touch "$STATE/pulled"; echo "Pulled"; exit 0 ;;
    up)
      touch "$STATE/up"
      if [ ! -f "${MOCK_CONFIG_DIR:?}/config.json" ]; then
        printf '{\n  "database": "mock"\n}\n' > "${MOCK_CONFIG_DIR}/config.json"
      fi
      echo "Started"; exit 0 ;;
    ps) echo "gaseous-server running"; echo "gsdb running"; exit 0 ;;
    logs) echo "mock-log: gaseous-server started"; exit 0 ;;
  esac
  exit 0
fi
case "${1:-}" in
  --version) echo "Docker version 27.0.0, build mock"; exit 0 ;;
  info) exit 0 ;;
  image)
    if [ "${2:-}" = "inspect" ]; then
      if [ -f "$STATE/pulled" ]; then exit 0; else echo "no such image" >&2; exit 1; fi
    fi
    exit 0 ;;
esac
exit 0
MOCK

cat > "$MOCKS/systemctl" <<'MOCK'
#!/usr/bin/env bash
echo "systemctl $*" >> "${MOCK_STATE:?}/systemctl.log"
exit 0
MOCK

cat > "$MOCKS/timedatectl" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

cat > "$MOCKS/dpkg" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "--print-architecture" ]; then echo amd64; exit 0; fi
exit 0
MOCK

cat > "$MOCKS/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

cat > "$MOCKS/curl" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
echo "curl $*" >> "$STATE/curl.log"
out=""; prev=""; url=""; has_w=0
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  [ "$a" = "-w" ] && has_w=1
  case "$a" in http://*|https://*) url="$a" ;; esac
  prev="$a"
done
case "$url" in
  *api.github.com*)
    if [ -f "$STATE/api-fail" ]; then exit 22; fi
    printf '{"tag_name":"%s"}\n' "${MOCK_LATEST_TAG:-v2.0.1}"
    exit 0 ;;
  *download.docker.com*)
    [ -n "$out" ] && : > "$out"
    exit 0 ;;
  http://127.0.0.1:*|http://localhost:*)
    if [[ "$url" == *"/api/v1.1/HealthCheck"* ]]; then code="${MOCK_HEALTH_CODE:-200}"; else code="${MOCK_ROOT_CODE:-200}"; fi
    [ "$has_w" = "1" ] && printf '%s' "$code"
    exit 0 ;;
esac
exit 0
MOCK
chmod +x "$MOCKS"/*
export MOCK_DOCKER_SRC="$MOCKS/docker"

# Gemeinsame Mock-Bin; das Inner-Script setzt seinen PATH selbst → die
# PATH-Zeile wird in einer Testkopie auf die Mock-Bin umgebogen (wie FCS).
IBIN="$TMP/bin"; mkdir -p "$IBIN"
for m in apt-get systemctl timedatectl dpkg sleep curl; do
  ln -sf "$MOCKS/$m" "$IBIN/$m"
done
INNER_UNDER_TEST="$TMP/inner-under-test.sh"
sed "s|^export PATH=.*|export PATH=\"${IBIN}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\"|" \
  "$INNER" > "$INNER_UNDER_TEST"
chmod +x "$INNER_UNDER_TEST"

CASE_N=0
new_case() { # legt frische Verzeichnisse an und exportiert die Pfade
  CASE_N=$((CASE_N + 1))
  CASE="$TMP/case-$CASE_N"
  mkdir -p "$CASE/state" "$CASE/systemd" "$CASE/docker" \
           "$CASE/apt/keyrings" "$CASE/apt/sources.list.d" "$CASE/app"
  rm -f "$IBIN/docker"   # Docker muss pro Fall frisch "installiert" werden
  printf 'ID=debian\nVERSION_CODENAME=trixie\n' > "$CASE/os-release"
  export MOCK_STATE="$CASE/state"
  export APP_DIR="$CASE/app"
  export DATA_DIR="$CASE/app/data"
  export CONFIG_DIR="$CASE/app/data/config"
  export DB_DIR="$CASE/app/data/db"
  export COMPOSE_FILE="$CASE/app/docker-compose.yml"
  export ENV_FILE="$CASE/app/.env"
  export SYSTEMD_DIR="$CASE/systemd"
  export DOCKER_CONFIG_DIR="$CASE/docker"
  export APT_KEYRINGS_DIR="$CASE/apt/keyrings"
  export APT_SOURCES_DIR="$CASE/apt/sources.list.d"
  export OS_RELEASE_FILE="$CASE/os-release"
  export MOCK_CONFIG_DIR="$CONFIG_DIR"
  export MOCK_COMPOSE_FILE="$COMPOSE_FILE"
}

run_case() { # erwarteter Exit in EXPECT
  local out
  set +e
  out=$("$@" 2>&1); RC=$?
  set -e
  OUT="$out"
  if [ "$RC" = "$EXPECT" ]; then pass "Exit $RC"; else fail "Exit $RC (erwartet $EXPECT)"; if [ "${HARNESS_DEBUG:-0}" = "1" ]; then printf '%s\n' "$OUT" | tail -25 | sed 's/^/      | /'; fi; fi
}

# ── A) Frischinstallation ───────────────────────────────────────────────────
begin "Frischinstallation (Port 5198, Docker-Installationspfad)"
new_case
EXPECT=0
run_case bash "$INNER_UNDER_TEST"
ck_out "Setup abgeschlossen: Gaseous v2.0.1 läuft (Port 5198)"
ck_out "Docker CE installiert"
ck_out "MariaDB-Root-Passwort erzeugt"
ck_out "MariaDB-App-Passwort erzeugt"
ck_out "systemd-Unit gaseous.service geschrieben"
ck_file "$COMPOSE_FILE" "docker-compose.yml erstellt"
ck_file "$ENV_FILE" ".env erstellt"
ck_file "$CONFIG_DIR/config.json" "config.json vom App-Start erzeugt"
ck_mode "$ENV_FILE" 600
ck_file "$CASE/apt/sources.list.d/docker.list" "Docker-APT-Repo geschrieben"
ck_has "$CASE/apt/sources.list.d/docker.list" "download.docker.com/linux/debian trixie stable" "APT-Repo trixie"
ck_file "$CASE/apt/keyrings/docker.asc" "Docker-GPG-Key-Datei angelegt"
ck_has "$CASE/state/apt.log" "docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin" "Docker-CE-Pakete installiert"

# Compose-Datei
ck_has "$COMPOSE_FILE" "gaseousgames/gaseousserver:\${GASEOUS_VERSION}" "Compose nutzt offizielles Gaseous-Image"
ck_has "$COMPOSE_FILE" "mariadb:11.4" "Compose nutzt MariaDB 11.4"
ck_has "$COMPOSE_FILE" "\${GASEOUS_PORT}:80" "Compose Port-Mapping"
ck_has "$COMPOSE_FILE" "dbhost=gsdb" "Compose dbhost"
ck_has "$COMPOSE_FILE" "dbuser=gaseous" "Compose dbuser gaseous"
ck_has "$COMPOSE_FILE" "dbname=gaseous" "Compose dbname"
ck_has "$COMPOSE_FILE" "condition: service_healthy" "depends_on healthy"
ck_has "$COMPOSE_FILE" "healthcheck.sh" "MariaDB-Healthcheck"
ck_has "$COMPOSE_FILE" "MARIADB_DATABASE=gaseous" "MariaDB-Datenbank"
ck_has "$COMPOSE_FILE" "MARIADB_USER=gaseous" "MariaDB-User"
ck_lacks "$COMPOSE_FILE" "@CONFIG_DIR@" "Bind-Pfad CONFIG_DIR ersetzt"
ck_lacks "$COMPOSE_FILE" "@DB_DIR@" "Bind-Pfad DB_DIR ersetzt"
ck_has "$COMPOSE_FILE" "${CONFIG_DIR}:/home/gaseous/.gaseous-server" "Config-Bind-Mount"
ck_has "$COMPOSE_FILE" "${DB_DIR}:/var/lib/mysql" "DB-Bind-Mount"
ck_has "$COMPOSE_FILE" "signaturesource=LocalOnly" "Signaturquelle LocalOnly"
ck_has "$COMPOSE_FILE" "hasheoushost=https://hasheous.org/" "Hasheous-Host"

# .env
ck_has "$ENV_FILE" "GASEOUS_PORT=5198" ".env Port"
ck_has "$ENV_FILE" "GASEOUS_VERSION=v2.0.1" ".env Version"
ck_has "$ENV_FILE" "TZ=Europe/Berlin" ".env TZ"
ck_has "$ENV_FILE" "IGDB_CLIENT_ID=" ".env IGDB-ID leer"
ck_has "$ENV_FILE" "IGDB_CLIENT_SECRET=" ".env IGDB-Secret leer"
root_pw=$(sed -n 's/^DB_ROOT_PASSWORD=//p' "$ENV_FILE" | head -n1)
app_pw=$(sed -n 's/^DB_PASSWORD=//p' "$ENV_FILE" | head -n1)
ck_hex48 "$root_pw" "DB_ROOT_PASSWORD ist 48-stelliger Hex"
ck_hex48 "$app_pw" "DB_PASSWORD ist 48-stelliger Hex"
if [ "$root_pw" != "$app_pw" ]; then pass "DB-Passwörter unterschiedlich"; else fail "DB-Passwörter identisch"; fi
ck_lacks "$ENV_FILE" "DB_PASSWORD=gaseous" "kein Default-Passwort gaseous"

# systemd-Unit
UNIT="$SYSTEMD_DIR/gaseous.service"
ck_file "$UNIT" "gaseous.service erstellt"
ck_has "$UNIT" "Type=oneshot" "Unit Type=oneshot"
ck_has "$UNIT" "RemainAfterExit=yes" "Unit RemainAfterExit"
ck_has "$UNIT" "Requires=docker.service" "Unit Requires docker"
ck_has "$UNIT" "After=docker.service network-online.target" "Unit After"
ck_has "$UNIT" "ExecStart=/usr/bin/docker compose -p gaseous --env-file ${ENV_FILE} -f ${COMPOSE_FILE} up -d --remove-orphans" "Unit ExecStart"
ck_has "$UNIT" "ExecStop=/usr/bin/docker compose -p gaseous" "Unit ExecStop"
ck_has "$UNIT" "WantedBy=multi-user.target" "Unit Install"
ck_has "$CASE/state/systemctl.log" "daemon-reload" "systemctl daemon-reload"
ck_has "$CASE/state/systemctl.log" "enable gaseous" "systemctl enable gaseous"
ck_has "$CASE/state/systemctl.log" "restart gaseous" "systemctl restart gaseous"

# Docker-Aufrufe
ck_has "$CASE/state/docker.log" "compose -p gaseous --env-file ${ENV_FILE} -f ${COMPOSE_FILE} pull" "docker compose pull"
ck_has "$CASE/state/docker.log" "up -d --remove-orphans" "docker compose up -d"
ck_has "$CASE/state/curl.log" "http://127.0.0.1:5198/api/v1.1/HealthCheck" "Healthcheck abgefragt"
ck_has "$CASE/state/curl.log" "http://127.0.0.1:5198/" "Startseite abgefragt"

# ── B) Idempotenter Zweitlauf (Secrets/Config bleiben) ──────────────────────
begin "Zweiter Lauf auf bestehender Installation (Secrets bleiben)"
before_env=$(cat "$ENV_FILE")
EXPECT=0
run_case bash "$INNER_UNDER_TEST"
after_env=$(cat "$ENV_FILE")
if [ "$before_env" = "$after_env" ]; then pass ".env unverändert (Secrets erhalten)"; else fail ".env verändert"; fi
ck_no_out "MariaDB-Root-Passwort erzeugt"
ck_file "$CONFIG_DIR/config.json" "config.json erhalten"

# ── C) Update: Version neu, Port/Secrets/Config bleiben ─────────────────────
begin "Update (neue Version, Port/Secrets/Config bleiben)"
printf 'rom-marker\n' > "$CONFIG_DIR/roms.marker"
old_root=$(sed -n 's/^DB_ROOT_PASSWORD=//p' "$ENV_FILE" | head -n1)
old_app=$(sed -n 's/^DB_PASSWORD=//p' "$ENV_FILE" | head -n1)
EXPECT=0
run_case env UPDATE=1 APP_PORT=9999 MOCK_LATEST_TAG=v2.1.0 bash "$INNER_UNDER_TEST"
ck_out "Zielversion (GitHub-Release): Gaseous v2.1.0"
ck_out "Port bleibt erhalten: 5198"
ck_out "Bestehende Konfiguration/Daten erhalten"
ck_has "$ENV_FILE" "GASEOUS_VERSION=v2.1.0" ".env auf v2.1.0 aktualisiert"
ck_has "$ENV_FILE" "GASEOUS_PORT=5198" "Port in .env erhalten (nicht 9999)"
ck_lacks "$ENV_FILE" "GASEOUS_PORT=9999" "APP_PORT=9999 überschreibt Port nicht"
[ "$(sed -n 's/^DB_ROOT_PASSWORD=//p' "$ENV_FILE" | head -n1)" = "$old_root" ] && pass "DB_ROOT_PASSWORD erhalten" || fail "DB_ROOT_PASSWORD geändert"
[ "$(sed -n 's/^DB_PASSWORD=//p' "$ENV_FILE" | head -n1)" = "$old_app" ] && pass "DB_PASSWORD erhalten" || fail "DB_PASSWORD geändert"
ck_file "$CONFIG_DIR/roms.marker" "ROM-Marker erhalten"
ck_has "$CASE/state/docker.log" "gaseousgames/gaseousserver:v2.1.0" "Image v2.1.0 gepullt"
ck_out "Setup abgeschlossen: Gaseous v2.1.0"

# ── D) Versions-Pinning ────────────────────────────────────────────────────
begin "Version pinnen (2.0.0 → v2.0.0)"
new_case
EXPECT=0
run_case env GASEOUS_VERSION=2.0.0 bash "$INNER_UNDER_TEST"
ck_out "Zielversion (vorgegeben): Gaseous v2.0.0"
ck_has "$ENV_FILE" "GASEOUS_VERSION=v2.0.0" ".env Version v2.0.0"
ck_has "$CASE/state/docker.log" "gaseousgames/gaseousserver:v2.0.0" "Image v2.0.0 gepullt"
ck_lacks "$CASE/state/curl.log" "api.github.com" "keine GitHub-API-Abfrage bei gepinnter Version"

# ── E) API nicht erreichbar: Fallback / gespeicherte Version ────────────────
begin "GitHub-API nicht erreichbar → Fallback v2.0.1"
new_case
touch "$CASE/state/api-fail"
EXPECT=0
run_case bash "$INNER_UNDER_TEST"
ck_out "GitHub-Release-API nicht erreichbar – Fallback Gaseous v2.0.1"
ck_has "$ENV_FILE" "GASEOUS_VERSION=v2.0.1" ".env Fallback-Version"

begin "GitHub-API nicht erreichbar beim Update → gespeicherte Version bleibt"
sed -i 's/^GASEOUS_VERSION=.*/GASEOUS_VERSION=v2.0.7/' "$ENV_FILE"
EXPECT=0
run_case env UPDATE=1 bash "$INNER_UNDER_TEST"
ck_out "GitHub-Release-API nicht erreichbar – behalte Gaseous v2.0.7"
ck_has "$ENV_FILE" "GASEOUS_VERSION=v2.0.7" "gespeicherte Version beibehalten"

# ── F) IGDB-Zugang ─────────────────────────────────────────────────────────
begin "IGDB-Zugang setzen und beim Update erhalten"
new_case
EXPECT=0
run_case env IGDB_CLIENT_ID=abc123 IGDB_CLIENT_SECRET=def456 bash "$INNER_UNDER_TEST"
ck_has "$ENV_FILE" "IGDB_CLIENT_ID=abc123" ".env IGDB Client-ID"
ck_has "$ENV_FILE" "IGDB_CLIENT_SECRET=def456" ".env IGDB Secret"
ck_has "$COMPOSE_FILE" 'igdbclientid=${IGDB_CLIENT_ID}' "Compose nutzt IGDB-ID aus .env"
EXPECT=0
run_case env UPDATE=1 bash "$INNER_UNDER_TEST"
ck_has "$ENV_FILE" "IGDB_CLIENT_ID=abc123" "IGDB-ID beim Update erhalten"
ck_has "$ENV_FILE" "IGDB_CLIENT_SECRET=def456" "IGDB-Secret beim Update erhalten"
EXPECT=0
run_case env UPDATE=1 IGDB_CLIENT_ID=newid IGDB_CLIENT_SECRET=newsecret bash "$INNER_UNDER_TEST"
ck_has "$ENV_FILE" "IGDB_CLIENT_ID=newid" "IGDB-ID aktualisiert"
ck_has "$ENV_FILE" "IGDB_CLIENT_SECRET=newsecret" "IGDB-Secret aktualisiert"

# ── G) Healthcheck-/Startseiten-Fehler ─────────────────────────────────────
begin "Healthcheck 500 → Exit 1 + Diagnose"
new_case
EXPECT=1
run_case env MOCK_HEALTH_CODE=500 bash "$INNER_UNDER_TEST"
ck_out "Healthcheck antwortet nicht (HTTP 500)"
ck_has "$CASE/state/docker.log" "ps -a" "compose ps in Diagnose"
ck_has "$CASE/state/docker.log" "logs --tail 80" "compose logs in Diagnose"

begin "Startseite 500 → Exit 1"
new_case
EXPECT=1
run_case env MOCK_HEALTH_CODE=200 MOCK_ROOT_CODE=500 bash "$INNER_UNDER_TEST"
ck_out "Startseite antwortet nicht (HTTP 500)"

begin "Image-Pull scheitert (3 Versuche) → Exit 1"
new_case
touch "$CASE/state/pull-fail"
EXPECT=1
run_case bash "$INNER_UNDER_TEST"
ck_out "Docker-Images konnten nicht geladen werden"

# ── H) Update ohne bestehende config.json → kein falscher Erhalt-Check ─────
begin "Update auf leerer Installation (kein config.json) → ok"
new_case
EXPECT=0
run_case env UPDATE=1 bash "$INNER_UNDER_TEST"
ck_no_out "Bestehende Konfiguration/Daten erhalten"
ck_file "$CONFIG_DIR/config.json" "config.json nach Update erzeugt"

# ── I) Docker bereits vorhanden ────────────────────────────────────────────
begin "Docker bereits vorhanden → kein apt-Install"
new_case
ln -sf "$MOCKS/docker" "$IBIN/docker"
EXPECT=0
run_case bash "$INNER_UNDER_TEST"
ck_out "Docker bereits vorhanden"
ck_lacks "$CASE/state/apt.log" "docker-ce" "kein docker-ce-apt-Install"

# ── J) Eingabe-Validierung ─────────────────────────────────────────────────
begin "Ungültige Eingaben → Exit 1"
for t in "GASEOUS_PORT=80:Ungültiger Port" "GASEOUS_VERSION=banana:Ungültige Gaseous-Version" \
         "UPDATE=2:UPDATE muss 0 oder 1 sein" "TZ_VALUE=Europe/Berlin;rm:Ungültige Zeitzone" \
         "IGDB_CLIENT_ID=bad id:Ungültige IGDB_CLIENT_ID"; do
  key="${t%%:*}"; needle="${t#*:}"
  new_case
  EXPECT=1
  run_case env "$key" bash "$INNER_UNDER_TEST"
  ck_out "$needle"
done

echo
echo "──────── Inner-Ergebnis: $PASSED PASS, $FAILED FAIL ────────"
[ "$FAILED" -eq 0 ] || exit 1
