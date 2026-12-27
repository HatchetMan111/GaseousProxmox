#!/usr/bin/env bash
# =============================================================================
#  🧪 GaseousProxmox – Mock-Harness
#  Testet install/gaseous.sh (Host) gegen gemockte PVE-Umgebung und ruft
#  harness/inner_test.sh für das In-Container-Setup auf.
#  Aufruf: bash harness/run.sh
# =============================================================================
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/gaseous.sh"
INNER="$ROOT/install/gaseous-inner.sh"
[[ -f "$SCRIPT" && -f "$INNER" ]] || { echo "Installer-Dateien fehlen" >&2; exit 1; }

TMP=$(mktemp -d /tmp/gaseous-lxc-harness.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; STATE="$TMP/state"
mkdir -p "$BIN" "$STATE" "$TMP/repo/install"
cp "$INNER" "$TMP/repo/install/gaseous-inner.sh"
sed 's/^require_root() {$/require_root() { return 0  # MOCK/' "$SCRIPT" > "$TMP/repo/install/gaseous.sh"
chmod +x "$TMP/repo/install/gaseous.sh"
UNDER_TEST="$TMP/repo/install/gaseous.sh"
bash -n "$UNDER_TEST" || { echo "Syntaxfehler" >&2; exit 1; }

PASSED=0; FAILED=0
OUT=""; RC=0
begin() { echo; echo "── $*"; }
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $1"; }
ck_exit() { if [ "$2" = "$1" ]; then pass "Exit $2"; else fail "Exit $2 (erwartet $1)"; if [ "${HARNESS_DEBUG:-0}" = "1" ]; then printf '%s\n' "$OUT" | tail -25 | sed 's/^/      | /'; fi; fi; }
ck_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then pass "Ausgabe enthält: $1"; else fail "Ausgabe fehlt: $1"; if [ "${HARNESS_DEBUG:-0}" = "1" ]; then printf '%s\n' "$OUT" | tail -15 | sed 's/^/      | /'; fi; fi; }
ck_no_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then fail "Ausgabe enthält unerwartet: $1"; else pass "Ausgabe ohne: $1"; fi; }
ck_file() { if [ -f "$1" ]; then pass "${2:-Datei vorhanden}"; else fail "${2:-Datei fehlt} ($1)"; fi; }
ck_no_file() { if [ -f "$1" ]; then fail "${2:-Datei unerwartet} ($1)"; else pass "${2:-Datei nicht vorhanden}"; fi; }
ck_var() { if printf '%s' "$1" | grep -Fq -- "$2"; then pass "$3"; else fail "$3 (fehlt: $2)"; fi; }
ck_no_var() { if printf '%s' "$1" | grep -Fq -- "$2"; then fail "$3 (unerwartet: $2)"; else pass "$3"; fi; }

# ── PVE-Mocks ───────────────────────────────────────────────────────────────
cat > "$BIN/pct" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
echo "pct $*" >> "$STATE/calls.log"
cmd="${1:-}"; shift || true
ct_ip() { cat "$STATE/ip" 2>/dev/null || echo "10.120.1.99"; }
svc_active() { [ -f "$STATE/service-active" ] && [ ! -f "$STATE/service-inactive" ]; }
case "$cmd" in
  list)
    echo "VMID       Status     Lock         Name"
    for f in "$STATE"/ct-*.hostname; do
      [ -e "$f" ] || continue
      id="${f##*/ct-}"; id="${id%.hostname}"
      st="running"; [ -f "$STATE/ct-$id.stopped" ] && st="stopped"
      printf '%s        %s                 %s\n' "$id" "$st" "$(cat "$f")"
    done ;;
  status)
    id="${1:-}"
    if [ -f "$STATE/ct-$id.hostname" ]; then
      if [ -f "$STATE/ct-$id.stopped" ]; then echo "status: stopped"; else echo "status: running"; fi
      exit 0
    fi
    echo "Configuration file does not exist" >&2; exit 1 ;;
  config)
    id="${1:-}"
    [ -f "$STATE/ct-$id.hostname" ] || exit 1
    echo "hostname: $(cat "$STATE/ct-$id.hostname")"
    echo "cores: $(cat "$STATE/ct-$id.cores" 2>/dev/null || echo 2)"
    echo "memory: $(cat "$STATE/ct-$id.memory" 2>/dev/null || echo 4096)"
    echo "rootfs: $(cat "$STATE/ct-$id.rootfs" 2>/dev/null || echo local:20),size=$(cat "$STATE/ct-$id.disk" 2>/dev/null || echo 20)G"
    echo "onboot: $(cat "$STATE/ct-$id.onboot" 2>/dev/null || echo 1)"
    echo "unprivileged: 1"
    exit 0 ;;
  create)
    id="$1"; shift || true
    printf '%s\n' "$*" > "$STATE/ct-$id.create.log"
    hostname="gaseous"; cores="2"; memory="4096"; rootfs="local:20"; disk="20"; onboot="0"; net=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --hostname) hostname="$2"; shift 2 ;;
        --cores) cores="$2"; shift 2 ;;
        --memory) memory="$2"; shift 2 ;;
        --rootfs) rootfs="$2"; disk="${rootfs##*:}"; shift 2 ;;
        --onboot) onboot="$2"; shift 2 ;;
        --net0) net="$2"; shift 2 ;;
        --features|--description|--tags|--swap|--password) shift 2 ;;
        *) shift ;;
      esac
    done
    echo "$hostname" > "$STATE/ct-$id.hostname"
    echo "$cores" > "$STATE/ct-$id.cores"
    echo "$memory" > "$STATE/ct-$id.memory"
    echo "$rootfs" > "$STATE/ct-$id.rootfs"
    echo "$disk" > "$STATE/ct-$id.disk"
    echo "$onboot" > "$STATE/ct-$id.onboot"
    rm -f "$STATE/ct-$id.stopped"
    if [ -z "$net" ] || [ "$net" = "ip=dhcp" ] || [[ "$net" == *",ip=dhcp"* ]]; then
      echo "10.120.1.99" > "$STATE/ip"
    else
      lip="${net#*ip=}"; lip="${lip%%,*}"; lip="${lip%%/*}"
      echo "$lip" > "$STATE/ip"
    fi
    exit 0 ;;
  set)
    id="$1"; shift || true
    echo "set $*" >> "$STATE/set.log"
    if [[ "$*" == *"--onboot 1"* ]]; then echo 1 > "$STATE/ct-$id.onboot"; fi
    if [[ "$*" == *"--onboot 0"* ]]; then echo 0 > "$STATE/ct-$id.onboot"; fi
    exit 0 ;;
  start)
    id="${1:-}"; rm -f "$STATE/ct-$id.stopped"; exit 0 ;;
  stop)
    id="${1:-}"; touch "$STATE/ct-$id.stopped"; exit 0 ;;
  destroy)
    id="${1:-}"; echo "destroy $*" >> "$STATE/destroy.log"
    rm -f "$STATE/ct-$id.hostname" "$STATE/ct-$id.cores" "$STATE/ct-$id.memory" "$STATE/ct-$id.rootfs" \
          "$STATE/ct-$id.disk" "$STATE/ct-$id.onboot" "$STATE/ct-$id.stopped" "$STATE/ct-$id.create.log"
    rm -f "$STATE/app.env"
    exit 0 ;;
  push)
    echo "push $*" >> "$STATE/push.log"; exit 0 ;;
  exec)
    id="${1:-}"; shift || true
    [ "${1:-}" = "--" ] && shift
    [ -f "$STATE/ct-$id.hostname" ] || { echo "mock: CT $id unbekannt" >&2; exit 255; }
    [ -f "$STATE/ct-$id.stopped" ] && { echo "mock: CT $id gestoppt" >&2; exit 255; }
    spec="$*"
    # Inner-Setup-Lauf?
    if [[ "$spec" == *"gaseous-inner.sh"* ]]; then
      declare -A E=()
      while [ $# -gt 0 ]; do
        case "$1" in
          env) shift; while [ $# -gt 0 ] && [[ "$1" == *=* ]]; do E["${1%%=*}"]="${1#*=}"; shift; done ;;
          *) break ;;
        esac
      done
      printf '%s\n' "APP_PORT=${E[APP_PORT]:-}" "TZ_VALUE=${E[TZ_VALUE]:-}" \
        "GASEOUS_VERSION=${E[GASEOUS_VERSION]:-}" "IGDB_CLIENT_ID=${E[IGDB_CLIENT_ID]:-}" \
        "IGDB_CLIENT_SECRET=${E[IGDB_CLIENT_SECRET]:-}" "UPDATE=${E[UPDATE]:-0}" \
        "INSTALLER_VERSION=${E[INSTALLER_VERSION]:-}" > "$STATE/inner-env.log"
      if [ -f "$STATE/inner-fail" ]; then
        echo "[FAIL] mock: Inner-Setup fehlgeschlagen"
        exit 1
      fi
      update="${E[UPDATE]:-0}"
      if [ "$update" = "1" ] && [ -f "$STATE/app.env" ]; then
        if [ -n "${E[GASEOUS_VERSION]:-}" ]; then
          awk -v v="${E[GASEOUS_VERSION]}" 'index($0,"GASEOUS_VERSION=")==1{print "GASEOUS_VERSION=" v; next}{print}' \
            "$STATE/app.env" > "$STATE/app.env.tmp" && mv "$STATE/app.env.tmp" "$STATE/app.env"
        fi
        if [ -n "${E[IGDB_CLIENT_ID]:-}" ]; then
          awk -v v="${E[IGDB_CLIENT_ID]}" 'index($0,"IGDB_CLIENT_ID=")==1{print "IGDB_CLIENT_ID=" v; next}{print}' \
            "$STATE/app.env" > "$STATE/app.env.tmp" && mv "$STATE/app.env.tmp" "$STATE/app.env"
        fi
        if [ -n "${E[IGDB_CLIENT_SECRET]:-}" ]; then
          awk -v v="${E[IGDB_CLIENT_SECRET]}" 'index($0,"IGDB_CLIENT_SECRET=")==1{print "IGDB_CLIENT_SECRET=" v; next}{print}' \
            "$STATE/app.env" > "$STATE/app.env.tmp" && mv "$STATE/app.env.tmp" "$STATE/app.env"
        fi
      else
        cat > "$STATE/app.env" <<ENVF
GASEOUS_PORT=${E[APP_PORT]:-5198}
GASEOUS_VERSION=${E[GASEOUS_VERSION]:-v2.0.1}
TZ=${E[TZ_VALUE]:-Europe/Berlin}
DB_ROOT_PASSWORD=deadbeefroot
DB_PASSWORD=deadbeefapp
IGDB_CLIENT_ID=${E[IGDB_CLIENT_ID]:-}
IGDB_CLIENT_SECRET=${E[IGDB_CLIENT_SECRET]:-}
ENVF
      fi
      touch "$STATE/inner-ran" "$STATE/service-active"
      echo "[ OK ] mock: Gaseous-Setup abgeschlossen (Update=${update}, Version=${E[GASEOUS_VERSION]:-v2.0.1})"
      echo "[ OK ] Setup abgeschlossen: Gaseous ${E[GASEOUS_VERSION]:-v2.0.1} läuft (Port ${E[APP_PORT]:-5198})"
      exit 0
    fi
    if [[ "$spec" == *"systemctl is-active"* ]]; then
      if svc_active; then echo "active"; exit 0; else echo "inactive"; exit 3; fi
    fi
    if [[ "$spec" == *"sed -n"* && "$spec" == *".env"* ]]; then
      key=$(printf '%s' "$spec" | sed -n "s/.*s\/\^\([A-Za-z0-9_]*\)=\/\/p.*/\1/p")
      if [ -n "$key" ] && [ -f "$STATE/app.env" ]; then
        sed -n "s/^${key}=//p" "$STATE/app.env" | head -n1
      fi
      exit 0
    fi
    if [[ "$spec" == *"hostname -I"* ]]; then ct_ip; exit 0; fi
    if [[ "$spec" == *"ip -4 -o addr"* ]]; then echo "2: eth0    inet $(ct_ip)/24 scope global eth0"; exit 0; fi
    if [[ "$spec" == *"docker compose"* && "$spec" == *" ps"* ]]; then
      if [ -f "$STATE/inner-ran" ]; then
        printf 'gaseous-server running\n'
      fi
      exit 0
    fi
    if [[ "$spec" == *"tail -n 50"* || "$spec" == *"docker compose"*"logs"* ]]; then
      echo "mock-diagnose: keine Details"
      exit 0
    fi
    exit 0 ;;
  *) exit 0 ;;
esac
MOCK

cat > "$BIN/pvesh" <<'MOCK'
#!/usr/bin/env bash
echo "pvesh $*" >> "${MOCK_STATE:?}/calls.log"
[[ "${1:-} ${2:-}" == "get /cluster/nextid" ]] && echo "\"${MOCK_NEXTID:-125}\""
exit 0
MOCK

cat > "$BIN/pvesm" <<'MOCK'
#!/usr/bin/env bash
echo "pvesm $*" >> "${MOCK_STATE:?}/calls.log"
printf 'Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %%\n'
case "${MOCK_PVESM:-host}" in
  thin)
    printf 'local             dir     active        71126168        43867428        23599988   61.68%%\n'
    printf 'local-lvm     lvmthin     active       165195776        20000000       145195776   12.00%%\n' ;;
  full)
    printf 'local             dir     active        71126168        60000000        10000000   84.37%%\n'
    printf 'local-lvm     lvmthin     active       165195776        160195776         5000000   97.30%%\n' ;;
  *)
    printf 'local             dir     active        71126168        43867428        23599988   61.68%%\n'
    printf 'local-lvm     lvmthin     active       165195776       152508740        12687035   92.32%%\n' ;;
esac
exit 0
MOCK

cat > "$BIN/pveam" <<'MOCK'
#!/usr/bin/env bash
echo "pveam $*" >> "${MOCK_STATE:?}/calls.log"
case "${1:-}" in
  available)
    if [ ! -f "${MOCK_STATE:?}/no13" ]; then
      printf 'system          debian-13-standard_13.6-1_amd64.tar.zst\n'
    fi
    printf 'system          debian-12-standard_12.12-1_amd64.tar.zst\n'
    printf 'system          debian-13-standard_13.6-1_arm64.tar.zst\n' ;;
  list)
    echo "NAME                                                         SIZE"
    if grep -Fq 'debian-13-standard_13.6-1_amd64.tar.zst' "${MOCK_STATE:?}/template" 2>/dev/null; then
      echo 'local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst    118.00MB'
    fi
    if grep -Fq 'debian-13-standard_13.6-1_arm64.tar.zst' "${MOCK_STATE:?}/template" 2>/dev/null; then
      echo 'local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst    118.00MB'
    fi
    if grep -Fq 'debian-12-standard_12.12-1_amd64.tar.zst' "${MOCK_STATE:?}/template" 2>/dev/null; then
      echo 'local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst    118.00MB'
    fi ;;
  download)
    echo "${3:-}" > "${MOCK_STATE:?}/template" ;;
  update) exit 0 ;;
esac
exit 0
MOCK

cat > "$BIN/qm" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
id="${2:-}"; [ "${1:-}" = "status" ] || id="${1:-}"
if [ -f "$STATE/vm-$id" ]; then echo "status: running"; exit 0; fi
exit 1
MOCK

cat > "$BIN/curl" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
echo "curl $*" >> "$STATE/calls.log"
out=""; prev=""; url=""; has_w=0
for a in "$@"; do
  [ "$prev" = "-o" ] && out="$a"
  [ "$a" = "-w" ] && has_w=1
  case "$a" in http://*|https://*) url="$a" ;; esac
  prev="$a"
done
if [[ "$url" == *"gaseous-inner.sh"* ]]; then
  if [ -f "$STATE/curl-download-fail" ]; then exit 22; fi
  [ -n "$out" ] && cp "${MOCK_INNER_SRC:?}" "$out"
  exit 0
fi
if [ -n "${MOCK_HOST_CURL_FAIL:-}" ]; then
  [ "$has_w" = "1" ] && printf '000'
  exit 7
fi
if [ "$has_w" = "1" ]; then
  case "$url" in
    *"/api/v1.1/HealthCheck") printf '%s' "${MOCK_HOST_HEALTH_CODE:-200}" ;;
    *) printf '%s' "${MOCK_HOST_ROOT_CODE:-200}" ;;
  esac
fi
exit 0
MOCK

cat > "$BIN/wget" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
echo "wget $*" >> "$STATE/calls.log"
if [ -f "$STATE/wget-fail" ]; then echo "wget: 500" >&2; exit 1; fi
if [ -f "$STATE/wget-raw-only-fail" ] && [[ "$*" == *"raw.githubusercontent.com"* ]]; then
  echo "wget: 404" >&2; exit 1
fi
dest=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[$i]}" in
    -qLO|-qO|-O) dest="${args[$((i + 1))]:-}" ;;
  esac
done
if [[ "$*" == *"gaseous-inner.sh"* ]]; then
  [ -n "$dest" ] || exit 1
  cp "${MOCK_INNER_SRC:?}" "$dest"
  exit 0
fi
[ -n "$dest" ] && : > "$dest"
exit 1
MOCK

cat > "$BIN/dpkg" <<'MOCK'
#!/usr/bin/env bash
[[ "${1:-}" == "--print-architecture" ]] && echo "${MOCK_ARCH:-amd64}"
exit 0
MOCK

cat > "$BIN/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

chmod +x "$BIN"/*
export PATH="$BIN:$PATH"
export MOCK_STATE="$STATE"
export MOCK_INNER_SRC="$TMP/repo/install/gaseous-inner.sh"

run_case() { # <befehl...>  (erwarteter Exit in EXPECT)
  local out
  set +e
  out=$("$@" 2>&1); RC=$?
  set -e
  OUT="$out"
  if [ "$RC" = "$EXPECT" ]; then pass "Exit $RC"; else fail "Exit $RC (erwartet $EXPECT)"; if [ "${HARNESS_DEBUG:-0}" = "1" ]; then printf '%s\n' "$OUT" | tail -25 | sed 's/^/      | /'; fi; fi
}
reset_state() { rm -f "$STATE"/*; }

# ── 1) --help ───────────────────────────────────────────────────────────────
begin "--help"
EXPECT=0
run_case bash "$UNDER_TEST" --help
ck_out "--non-interactive"; ck_out "--version"; ck_out "--igdb-client-id"; ck_out "5198"

# ── 2) Erstinstallation: Thin-Pool voll → Fallback local ──────────────────
begin "Install (thin fast voll → local)"
reset_state
export MOCK_CT_NAME="gaseous" MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local
EXPECT=0
run_case env CTID=125 CT_PASSWORD=testpass bash "$UNDER_TEST" --non-interactive
ck_out "Storage automatisch gewählt: local"
ck_out "22.5 GB frei"
ck_out "http://10.120.1.99:5198/"
ck_out "gaseous.sh"
create_args=$(cat "$STATE/ct-125.create.log" 2>/dev/null || true)
ck_var "$create_args" "--hostname gaseous" "pct create hostname"
ck_var "$create_args" "--unprivileged 1" "pct create unprivileged"
ck_var "$create_args" "--features nesting=1,keyctl=1" "pct create features"
ck_var "$create_args" "--rootfs local:20" "pct create rootfs auf local:20"
ck_var "$create_args" "--memory 4096" "pct create 4096 MB RAM"
ck_var "$create_args" "--cores 2" "pct create 2 vCPU"
ck_var "$create_args" "--swap 2048" "pct create 2048 MB Swap"
ck_var "$create_args" "--password testpass" "pct create Passwort"
ck_var "$(cat "$STATE/set.log" 2>/dev/null || true)" "--onboot 1" "onboot explizit gesetzt"
ck_out "systemd-Unit gaseous ist aktiv"
ck_out "Healthcheck antwortet (HTTP 200 auf /api/v1.1/HealthCheck)"
ck_out "Web-UI antwortet (HTTP 200 auf /)"
ck_out "First-Run-Wizard"
ck_out "Root-PW (CT)  : testpass"
ck_out "2 vCPU, 4096 MB RAM, 20G Disk (local)"
inner_env=$(cat "$STATE/inner-env.log" 2>/dev/null || true)
ck_var "$inner_env" "APP_PORT=5198" "inner APP_PORT=5198"
ck_var "$inner_env" "TZ_VALUE=Europe/Berlin" "inner TZ"
ck_var "$inner_env" "UPDATE=0" "inner UPDATE=0"
ck_var "$inner_env" "INSTALLER_VERSION=1.0.0" "inner Installer-Version"
app_env=$(cat "$STATE/app.env" 2>/dev/null || true)
ck_var "$app_env" "GASEOUS_PORT=5198" "app.env Port"
ck_var "$app_env" "GASEOUS_VERSION=v2.0.1" "app.env Version"
ck_no_var "$app_env" "DB_PASSWORD=gaseous" "kein Default-Passwort in app.env"
ck_file "$STATE/push.log" "inner per pct push übertragen"

# ── 3) Gesunder Thin-Pool → local-lvm ─────────────────────────────────────
begin "Install (thin frei → local-lvm)"
reset_state
EXPECT=0
run_case env CTID=125 CT_PASSWORD=testpass MOCK_PVESM=thin MOCK_ROOTFS_STORAGE=local-lvm bash "$UNDER_TEST" --non-interactive
ck_out "local-lvm (Thin-Pool"
ck_out "Storage automatisch gewählt: local-lvm"
ck_var "$(cat "$STATE/ct-125.create.log" 2>/dev/null || true)" "--rootfs local-lvm:20" "rootfs auf local-lvm:20"

# ── 4) Alles voll → Abbruch vor pct create ────────────────────────────────
begin "Install (alles voll → Abbruch)"
reset_state
EXPECT=1
run_case env CTID=125 CT_PASSWORD=testpass MOCK_PVESM=full bash "$UNDER_TEST" --non-interactive
ck_out "Kein Storage hat genug freien Platz"
ck_no_file "$STATE/ct-125.create.log" "kein pct create bei vollem Storage"

# ── 5) Einmalige Optionen: Port, Version, TZ, IGDB ────────────────────────
begin "Install mit --port/--version/--tz/--igdb-*"
reset_state
export MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local
EXPECT=0
run_case env CTID=126 CT_PASSWORD=testpass bash "$UNDER_TEST" --non-interactive --port 5200 --version 2.0.1 --tz Europe/Vienna --igdb-client-id abc123 --igdb-client-secret def456
ck_out "http://10.120.1.99:5200/"
inner_env=$(cat "$STATE/inner-env.log" 2>/dev/null || true)
ck_var "$inner_env" "APP_PORT=5200" "inner APP_PORT=5200"
ck_var "$inner_env" "GASEOUS_VERSION=v2.0.1" "inner Version normalisiert"
ck_var "$inner_env" "TZ_VALUE=Europe/Vienna" "inner TZ Europe/Vienna"
ck_var "$inner_env" "IGDB_CLIENT_ID=abc123" "inner IGDB Client-ID"
ck_var "$inner_env" "IGDB_CLIENT_SECRET=def456" "inner IGDB Secret"
app_env=$(cat "$STATE/app.env" 2>/dev/null || true)
ck_var "$app_env" "GASEOUS_PORT=5200" "app.env Port 5200"
ck_var "$app_env" "IGDB_CLIENT_ID=abc123" "app.env IGDB ID"
ck_var "$app_env" "IGDB_CLIENT_SECRET=def456" "app.env IGDB Secret"

# ── 6) One-Liner-Formen ───────────────────────────────────────────────────
begin "One-Liner mit --"
reset_state
code=$(cat "$UNDER_TEST")
EXPECT=0
run_case env CTID=127 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash -c "$code" -- --non-interactive --port 5198
ck_out "http://10.120.1.99:5198/"

begin "One-Liner ohne Trenner (\$0=--non-interactive)"
reset_state
EXPECT=0
run_case env CTID=127 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash -c "$code" --non-interactive
ck_out "http://10.120.1.99:5198/"

begin "One-Liner mit überzähligem Anführungszeichen"
reset_state
EXPECT=0
run_case env CTID=127 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash -c "$code" -- --non-interactive --port 5198 '"'
ck_out "http://10.120.1.99:5198/"

# ── 7) Update ─────────────────────────────────────────────────────────────
begin "Update über One-Liner (Port/Secrets erhalten)"
EXPECT=0
run_case env CTID=127 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash -c "$code" -- --update
ck_out "Aktualisiere Gaseous-Stack"
ck_out "Setup abgeschlossen: Gaseous"
ck_out "http://10.120.1.99:5198/"
inner_env=$(cat "$STATE/inner-env.log" 2>/dev/null || true)
ck_var "$inner_env" "UPDATE=1" "inner UPDATE=1"
ck_var "$inner_env" "APP_PORT=5198" "Update Port erhalten"
ck_no_out "Root-PW (CT)"
app_env=$(cat "$STATE/app.env" 2>/dev/null || true)
ck_var "$app_env" "DB_ROOT_PASSWORD=deadbeefroot" "Update lässt DB-Root-Passwort unverändert"
ck_var "$app_env" "DB_PASSWORD=deadbeefapp" "Update lässt DB-Passwort unverändert"

begin "Update mit --port wird abgelehnt"
EXPECT=1
run_case env CTID=127 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --update --port 5300
ck_out "--port wird bei --update nicht unterstützt"

# ── 8) Status ─────────────────────────────────────────────────────────────
begin "Status (aktiv)"
EXPECT=0
run_case env CTID=127 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --status
ck_out "Service   : active (gaseous)"
ck_out "Health HTTP 200, Startseite HTTP 200"
ck_out "gaseous-server running"

begin "Status (Service inaktiv → Exit 1)"
touch "$STATE/service-inactive"
EXPECT=1
run_case env CTID=127 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --status
ck_out "inactive"
rm -f "$STATE/service-inactive"

begin "Status findet Container über Hostname (ohne CTID)"
EXPECT=0
run_case env MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --status
ck_out "automatisch gefunden"

# ── 9) Uninstall ──────────────────────────────────────────────────────────
begin "Uninstall non-interactive ohne --yes → Schutz"
EXPECT=1
run_case env CTID=127 bash "$UNDER_TEST" --uninstall --non-interactive
ck_out "benötigt --yes"

begin "Uninstall mit --yes"
EXPECT=0
run_case env CTID=127 bash "$UNDER_TEST" --uninstall --yes
ck_out "entfernt"
ck_var "$(cat "$STATE/destroy.log" 2>/dev/null || true)" "destroy 127 --purge" "destroy --purge aufgerufen"
ck_no_file "$STATE/ct-127.hostname" "CT nach Uninstall entfernt"

# ── 10) Idempotenz / bestehender Container ────────────────────────────────
begin "Install auf bestehendem CT → Update-Modus (ohne CTID, per Hostname)"
reset_state
EXPECT=0
run_case env CTID=128 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive
EXPECT=0
run_case env MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive
ck_out "Container 'gaseous' existiert bereits (128) – Update-Modus"
ck_var "$(cat "$STATE/inner-env.log" 2>/dev/null || true)" "UPDATE=1" "zweiter Lauf startet Update"

begin "CT-ID mit fremdem Hostname → Abbruch"
echo "andereapp" > "$STATE/ct-130.hostname"
EXPECT=1
run_case env CTID=130 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive
ck_out "andere --id wählen"

begin "VM-ID-Kollision → Abbruch"
touch "$STATE/vm-140"
EXPECT=1
run_case env CTID=140 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive
ck_out "VM 140 existiert bereits"

begin "--force ohne --yes (non-interactive) → Abbruch"
EXPECT=1
run_case env CTID=128 MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive --force
ck_out "--force im non-interactive Modus benötigt --yes"

begin "--force --yes → löscht und installiert neu"
EXPECT=0
run_case env CTID=128 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive --force --yes
ck_out "Lösche bestehenden Container 128 (--force)"
ck_out "erfolgreich installiert"

# ── 11) Download / Fetch-Fallback ─────────────────────────────────────────
begin "Download via wget (ohne lokalen Checkout)"
reset_state
EXPECT=0
run_case env CTID=129 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local GASEOUS_FORCE_DOWNLOAD=1 bash "$UNDER_TEST" --non-interactive
ck_out "erfolgreich installiert"
ck_no_out "Nutze lokale Projektdateien"

begin "Download: wget raw failt → curl jsDelivr übernimmt"
reset_state
touch "$STATE/wget-raw-only-fail"
EXPECT=0
run_case env CTID=129 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local GASEOUS_FORCE_DOWNLOAD=1 bash "$UNDER_TEST" --non-interactive
ck_out "erfolgreich installiert"

begin "Download scheitert komplett → Abbruch vor pct create"
reset_state
touch "$STATE/wget-fail" "$STATE/curl-download-fail"
EXPECT=1
run_case env CTID=129 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local GASEOUS_FORCE_DOWNLOAD=1 bash "$UNDER_TEST" --non-interactive
ck_out "nicht von GitHub laden"
ck_no_file "$STATE/ct-129.create.log" "kein pct create bei Download-Fehler"

# ── 12) Template-Fallback 13→12 & Arch-Filter ─────────────────────────────
begin "Template-Fallback Debian 12 (kein 13 verfügbar)"
reset_state
touch "$STATE/no13"
EXPECT=0
run_case env CTID=131 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive
ck_out "debian-12-standard_12.12-1_amd64.tar.zst"
ck_no_out "arm64"
rm -f "$STATE/no13"

begin "Statische IP → pct create net0"
reset_state
EXPECT=0
run_case env CTID=132 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive --ip 10.120.1.50/24 --gateway 10.120.1.1
ck_out "http://10.120.1.50:5198/"
ck_var "$(cat "$STATE/ct-132.create.log" 2>/dev/null || true)" "ip=10.120.1.50/24,gw=10.120.1.1" "net0 mit statischer IP/Gateway"

# ── 13) Fehlerkette ───────────────────────────────────────────────────────
begin "Inner-Setup schlägt fehl → Fehlerkette"
reset_state
touch "$STATE/inner-fail"
EXPECT=1
run_case env CTID=133 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local bash "$UNDER_TEST" --non-interactive
ck_out "Inneres Skript fehlgeschlagen"
ck_out "FEHLER"
ck_out "Phase     :"
ck_out "CTID      : 133"

begin "Healthcheck rot → Verifikation schlägt fehl"
reset_state
EXPECT=1
run_case env CTID=134 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local MOCK_HOST_HEALTH_CODE=500 bash "$UNDER_TEST" --non-interactive
ck_out "Healthcheck antwortet nicht korrekt (HTTP 500"
ck_out "Verifikation fehlgeschlagen"

begin "Startseite rot → Verifikation schlägt fehl"
reset_state
EXPECT=1
run_case env CTID=135 CT_PASSWORD=testpass MOCK_PVESM=host MOCK_ROOTFS_STORAGE=local MOCK_HOST_ROOT_CODE=500 bash "$UNDER_TEST" --non-interactive
ck_out "Web-UI antwortet nicht korrekt (HTTP 500"

# ── 14) Validierung ───────────────────────────────────────────────────────
begin "Validierungsfehler"
for t in "--port 80:Ungültiger Port" "--version banana:Ungültige --version" "--memory 1024:RAM muss zwischen" \
         "--ip 10.0.0.5:Statische IP bitte mit Präfix" "--ip 10.0.0.5/24:--gateway nötig" \
         "--update --status:Aktionen schließen sich" "--gibtwirklichnicht:Unbekannte Option"; do
  args="${t%%:*}"; needle="${t#*:}"
  EXPECT=1
  # shellcheck disable=SC2086
  run_case bash "$UNDER_TEST" $args
  ck_out "$needle"
done

# ── 15) Inner-Script-Tests ────────────────────────────────────────────────
begin "Inner-Script-Tests"
if bash "$HERE/inner_test.sh"; then
  pass "inner_test.sh grün"
else
  fail "inner_test.sh rot"
fi

echo
echo "──────── Ergebnis: $PASSED PASS, $FAILED FAIL ────────"
[ "$FAILED" -eq 0 ] || exit 1
