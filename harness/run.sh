#!/usr/bin/env bash
# =============================================================================
#  🧪 FoodCoopShopServer – Mock-Harness
#  Testet install/foodcoopshop.sh (Host) gegen gemockte PVE-Umgebung und ruft
#  harness/inner_test.sh für das In-Container-Setup auf.
#  Aufruf: bash harness/run.sh
# =============================================================================
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/foodcoopshop.sh"
INNER="$ROOT/install/foodcoopshop-inner.sh"
[[ -f "$SCRIPT" && -f "$INNER" ]] || { echo "Installer-Dateien fehlen" >&2; exit 1; }

TMP=$(mktemp -d /tmp/fcs-harness.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; STATE="$TMP/state"
mkdir -p "$BIN" "$STATE"

PASSED=0; FAILED=0
OUT=""; RC=0
begin() { echo; echo "── $*"; }
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $1"; }
ck_exit() { if [ "$2" = "$1" ]; then pass "Exit $2"; else fail "Exit $2 (erwartet $1)"; fi; }
ck_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then pass "Ausgabe enthält: $1"; else fail "Ausgabe fehlt: $1"; fi; }
ck_no_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then fail "Ausgabe enthält unerwartet: $1"; else pass "Ausgabe ohne: $1"; fi; }
ck_var() { # TEXT NEEDLE MSG
  if printf '%s' "$1" | grep -Fq -- "$2"; then pass "$3"; else fail "$3"; fi; }
ck_file() { if [ -f "$1" ]; then pass "${2:-Datei vorhanden}"; else fail "${2:-Datei fehlt} ($1)"; fi; }
ck_no_file() { if [ -f "$1" ]; then fail "${2:-Datei unerwartet} ($1)"; else pass "${2:-Datei nicht vorhanden}"; fi; }
ck_has() { if [ -f "$2" ] && grep -Fq -- "$1" "$2"; then pass "$3"; else fail "$3 (nicht in ${2##*/})"; fi; }
ck_lacks() { if [ -f "$2" ] && grep -Fq -- "$1" "$2"; then fail "$3 (doch in ${2##*/})"; else pass "$3"; fi; }
ck_re() { if [ -f "$2" ] && grep -Eq -- "$1" "$2"; then pass "$3"; else fail "$3 (nicht in ${2##*/})"; fi; }
run() { OUT=$(timeout 30 "$@" 2>&1); RC=$?; }

# ── PVE-Mocks ───────────────────────────────────────────────────────────────
cat > "$BIN/pct" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
cmd="${1:-}"; shift || true
echo "pct ${cmd} $*" >> "$STATE/pct.log"
case "$cmd" in
  list)
    echo "VMID       Status     Lock         Name"
    for f in "$STATE"/ct-*; do
      id="${f##*/ct-existing-}"
      [[ "$f" =~ /ct-existing-([0-9]+)$ ]] || continue
      [[ "$id" =~ ^[0-9]+$ ]] || continue
      st="running"; [ -f "$STATE/ct-$id-stopped" ] && st="stopped"
      host="foodcoopshop"; [ -f "$STATE/ct-$id-hostname" ] && host="$(cat "$STATE/ct-$id-hostname")"
      printf '%s %s %s\n' "$id" "$st" "$host"
    done ;;
  status)
    id="${1:-}"
    if [ -f "$STATE/ct-existing-$id" ]; then
      if [ -f "$STATE/ct-$id-stopped" ]; then echo "status: stopped"; else echo "status: running"; fi
      exit 0
    fi
    echo "Configuration file does not exist" >&2; exit 1 ;;
  create)
    id="$1"; shift
    [ "${MOCK_FAIL_CREATE:-0}" = "1" ] && { echo "mock: pct create fehlgeschlagen" >&2; exit 1; }
    printf '%s\n' "$*" > "$STATE/ct-$id-create.log"
    host="foodcoopshop"; prev=""
    for w in "$@"; do
      [ "$prev" = "--hostname" ] && host="$w"
      prev="$w"
    done
    printf '%s' "$host" > "$STATE/ct-$id-hostname"
    touch "$STATE/ct-existing-$id"
    rm -f "$STATE/ct-$id-stopped"
    exit 0 ;;
  set)
    id="${1:-}"; shift || true
    echo "${id} $*" >> "$STATE/set.log"
    exit 0 ;;
  config)
    id="${1:-}"
    [ -f "$STATE/ct-existing-$id" ] || { echo "Configuration file does not exist" >&2; exit 1; }
    host="foodcoopshop"; [ -f "$STATE/ct-$id-hostname" ] && host="$(cat "$STATE/ct-$id-hostname")"
    cores="2"; mem="2048"; rootfs="${MOCK_ROOTFS_STORAGE:-local}:vm-${id}-disk-0.raw,size=${MOCK_CT_DISK:-12}G"
    if [ -f "$STATE/ct-$id-create.log" ]; then
      prev=""
      for w in $(cat "$STATE/ct-$id-create.log"); do
        case "$prev" in
          --cores) cores="$w" ;;
          --memory) mem="$w" ;;
          --rootfs) rootfs="$w" ;;
        esac
        prev="$w"
      done
    fi
    echo "hostname: $host"
    echo "onboot: 1"
    echo "unprivileged: 1"
    echo "cores: $cores"
    echo "memory: $mem"
    echo "rootfs: $rootfs"
    exit 0 ;;
  start)
    id="${1:-}"; rm -f "$STATE/ct-$id-stopped"; echo "start $*" >> "$STATE/start.log"; exit 0 ;;
  stop)
    if [[ "$*" == *"--timeout"* ]]; then
      echo "pct stop <vmid> [OPTIONS]" >&2; exit 255
    fi
    id="${1:-}"; touch "$STATE/ct-$id-stopped"; echo "stop $*" >> "$STATE/stop.log"; exit 0 ;;
  destroy)
    id="${1:-}"; echo "$*" >> "$STATE/destroy.log"
    rm -f "$STATE/ct-existing-$id" "$STATE/ct-$id-stopped" "$STATE/ct-$id-hostname" "$STATE/ct-$id-create.log"
    exit 0 ;;
  push)
    echo "$*" >> "$STATE/push.log"
    src="${2:-}"
    if [ -n "$src" ] && [ -f "$src" ]; then cp "$src" "$STATE/pushed-inner.sh"; fi
    exit 0 ;;
  exec)
    id="${1:-}"; shift || true
    [ "${1:-}" = "--" ] && shift
    echo "$*" >> "$STATE/exec.log"
    case "$*" in
      *"ip -4 -o addr show dev eth0"*)
        echo "2: eth0    inet ${MOCK_CT_IP:-10.120.1.150}/24 scope global eth0"; exit 0 ;;
      *"hostname -I"*)
        echo "${MOCK_CT_IP:-10.120.1.150}"; exit 0 ;;
      *"systemctl is-active"*)
        if [ "${MOCK_SVC_INACTIVE:-0}" = "1" ]; then echo inactive; exit 3; fi
        echo active; exit 0 ;;
      *"foodcoopshop-inner.sh"*)
        # env-Assignments aus dem pct-exec-Aufruf extrahieren und protokollieren
        in_env=0; kv=""; cmdstr=""
        for a in "$@"; do
          if [ "$a" = "env" ]; then in_env=1; continue; fi
          if [ "$in_env" = "1" ]; then
            case "$a" in
              *"="*)
                printf '%s\n' "$a" >> "$STATE/inner-env.log"
                case "$a" in
                  ADMIN_EMAIL=*) [ -n "${a#ADMIN_EMAIL=}" ] && printf '%s' "${a#ADMIN_EMAIL=}" > "$STATE/ct-admin-email" ;;
                  ADMIN_PASSWORD=*) [ -n "${a#ADMIN_PASSWORD=}" ] && printf '%s' "${a#ADMIN_PASSWORD=}" > "$STATE/ct-admin-password" ;;
                  PUBLIC_URL=*) printf '%s' "${a#PUBLIC_URL=}" > "$STATE/ct-public-url" ;;
                  PUBLIC_URL_AUTO=*) printf '%s' "${a#PUBLIC_URL_AUTO=}" > "$STATE/ct-public-auto" ;;
                  APP_PORT=*) printf '%s' "${a#APP_PORT=}" > "$STATE/ct-port" ;;
                  PAYPAL_ME=*) printf '%s' "${a#PAYPAL_ME=}" > "$STATE/ct-paypal" ;;
                  PAYMENT_METHODS=*) printf '%s' "${a#PAYMENT_METHODS=}" > "$STATE/ct-payment" ;;
                  SMTP_HOST=*) printf '%s' "${a#SMTP_HOST=}" > "$STATE/ct-smtp-host" ;;
                  SMTP_PASS=*) printf '%s' "${a#SMTP_PASS=}" > "$STATE/ct-smtp-pass" ;;
                  UPDATE=*) printf '%s' "${a#UPDATE=}" > "$STATE/ct-update" ;;
                esac
                continue ;;
              *) in_env=0 ;;
            esac
          fi
          cmdstr+=" $a"
        done
        # Zustandsdateien für spätere Summary-/Status-Abfragen nachbilden
        if [ -f "$STATE/ct-admin-email" ] && [ -f "$STATE/ct-admin-password" ]; then
          printf 'ADMIN_EMAIL=%s\nADMIN_PASSWORD=%s\n' "$(cat "$STATE/ct-admin-email")" "$(cat "$STATE/ct-admin-password")" > "$STATE/ct-admin.credentials"
        fi
        up="$(cat "$STATE/ct-update" 2>/dev/null || echo 0)"
        if [ "$up" = "1" ] && [ -f "$STATE/ct-install.env" ]; then
          sed -i "s|^FCS_PUBLIC_URL=.*|FCS_PUBLIC_URL=$(cat "$STATE/ct-public-url" 2>/dev/null || true)|" "$STATE/ct-install.env"
          [ -f "$STATE/ct-public-auto" ] && sed -i "s|^FCS_PUBLIC_URL_AUTO=.*|FCS_PUBLIC_URL_AUTO=$(cat "$STATE/ct-public-auto")|" "$STATE/ct-install.env"
          [ -f "$STATE/ct-port" ] && sed -i "s|^FCS_PORT=.*|FCS_PORT=$(cat "$STATE/ct-port")|" "$STATE/ct-install.env"
        else
          printf 'FCS_PUBLIC_URL=%s\nFCS_PUBLIC_URL_AUTO=%s\nFCS_PORT=%s\nFCS_ADMIN_EMAIL=%s\n' \
            "$(cat "$STATE/ct-public-url" 2>/dev/null || true)" \
            "$(cat "$STATE/ct-public-auto" 2>/dev/null || true)" \
            "$(cat "$STATE/ct-port" 2>/dev/null || true)" \
            "$(cat "$STATE/ct-admin-email" 2>/dev/null || true)" > "$STATE/ct-install.env"
        fi
        if [ "${MOCK_INNER_FAIL:-0}" = "1" ]; then
          echo "inneres Setup fehlgeschlagen (Mock)"; exit 1
        fi
        echo "inneres Setup ok (Mock)"; exit 0 ;;
    esac
    if [[ "$*" == *"sed -n"* && ( "$*" == *"admin.credentials"* || "$*" == *"install.env"* ) ]]; then
      f="$STATE/ct-install.env"; [[ "$*" == *"admin.credentials"* ]] && f="$STATE/ct-admin.credentials"
      for key in ADMIN_EMAIL ADMIN_PASSWORD FCS_PUBLIC_URL FCS_PUBLIC_URL_AUTO FCS_PORT; do
        if [[ "$*" == *"^${key}="* ]]; then
          [ -f "$f" ] && sed -n "s/^${key}=//p" "$f" | head -n1
          exit 0
        fi
      done
      exit 0
    fi
    if [[ "$*" == *"docker compose"* && "$*" == *" ps "* ]]; then
      echo "foodcoopshop-app running"; echo "foodcoopshop-nginx running"; echo "foodcoopshop-db running"
      exit 0
    fi
    exit 0 ;;
  *) exit 0 ;;
esac
MOCK

cat > "$BIN/pvesm" <<'MOCK'
#!/usr/bin/env bash
mode="${MOCK_PVESM:-default}"
case "$mode" in
  thin)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active        71126168        43867428        23599988   61.68%"
    echo "local-lvm     lvmthin     active       165195776        20000000       145195776   12.00%" ;;
  full)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active        71126168        70000000         1126168   98.42%"
    echo "local-lvm     lvmthin     active       165195776       164000000         1195776   99.28%" ;;
  bytes)
    echo "Name             Type     Status     Total (bytes)    Used (bytes) Available (bytes)        %"
    echo "local             dir    active      75000000000      50000000000      25000000000   66.00%"
    echo "local-lvm     lvmthin    active     161061273600      32212254720     128849018880   20.00%" ;;
  inactive)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active        71126168        50000000        21126168   70.00%"
    echo "local-lvm     lvmthin   inactive       165195776        20000000       145195776   12.00%" ;;
  smallthin)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active        71126168        45000000        26126168   63.00%"
    echo "local-lvm     lvmthin     active        52428800        41943040        10485760   80.00%" ;;
  *)
    echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
    echo "local             dir     active        71126168        44065556        23401860   61.95%"
    echo "local-lvm     lvmthin     active       165195776       130934172        34261603   79.26%" ;;
esac
MOCK

cat > "$BIN/pveam" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
case "${1:-}" in
  update) exit 0 ;;
  available)
    echo "system          debian-12-standard_12.12-1_amd64.tar.zst"
    echo "system          debian-12-standard_12.12-1_arm64.tar.zst"
    if [ "${MOCK_PVEAM_ONLY12:-0}" != "1" ]; then
      echo "system          debian-13-standard_13.6-1_amd64.tar.zst"
      echo "system          debian-13-standard_13.6-1_arm64.tar.zst"
    fi ;;
  list)
    storage="${2:-local}"
    echo "NAME                                                         SIZE"
    if [ "${MOCK_PVEAM_HAVE:-1}" = "1" ]; then
      echo "${storage}:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst    118.00MB"
      echo "${storage}:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst    123.93MB"
    fi
    if [ -f "$STATE/pveam-downloaded" ]; then
      echo "${storage}:vztmpl/$(cat "$STATE/pveam-downloaded")    123.93MB"
    fi ;;
  download)
    echo "${3:-}" > "$STATE/pveam-downloaded"
    echo "download ${2:-} ${3:-}" >> "$STATE/pveam.log" ;;
  *) exit 0 ;;
esac
MOCK

cat > "$BIN/pvesh" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-} ${2:-}" = "get /cluster/nextid" ]; then echo "\"${MOCK_NEXTID:-119}\""; fi
exit 0
MOCK

cat > "$BIN/qm" <<'MOCK'
#!/usr/bin/env bash
id="${2:-}"
if [ -n "${MOCK_VM_OCCUPIED:-}" ] && [ "$id" = "$MOCK_VM_OCCUPIED" ]; then
  echo "status: running"; exit 0
fi
exit 1
MOCK

cat > "$BIN/curl" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:-/tmp}"
echo "curl $*" >> "$STATE/curl.log" 2>/dev/null || true
if [[ "$*" == *"%{http_code}"* ]]; then
  case "$*" in
    *"/healthcheck"*) echo "${MOCK_HEALTH_CODE:-200}" ;;
    *)                echo "${MOCK_ROOT_CODE:-200}" ;;
  esac
  exit 0
fi
exit 0
MOCK

cat > "$BIN/wget" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:-/tmp}"
echo "wget $*" >> "$STATE/wget.log" 2>/dev/null || true
prev=""; dest=""; url=""
for a in "$@"; do
  if [ "$prev" = "-qLO" ] || [ "$prev" = "-qO" ]; then dest="$a"; fi
  prev="$a"; url="$a"
done
case "$url" in
  *install/foodcoopshop-inner.sh)
    [ -n "$dest" ] || exit 1
    cp "${MOCK_REPO_DIR:?}/install/foodcoopshop-inner.sh" "$dest" || exit 1
    exit 0 ;;
  *) exit 1 ;;
esac
MOCK

cat > "$BIN/dpkg" <<'MOCK'
#!/usr/bin/env bash
if [ "${1:-}" = "--print-architecture" ]; then echo "${MOCK_ARCH:-amd64}"; fi
exit 0
MOCK

# Endlosschleifen in Tests beschleunigen
cat > "$BIN/sleep" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
chmod +x "$BIN"/*

export PATH="$BIN:$PATH"
export MOCK_STATE="$STATE"
export MOCK_REPO_DIR="$ROOT"

# Root-Check im Test überspringen (Harness läuft nicht als root).
sed 's/^require_root() {$/require_root() { return 0  # MOCK/' "$SCRIPT" > "$TMP/install-under-test.sh"
UT="$TMP/install-under-test.sh"
bash -n "$UT" || { echo "Syntaxfehler im Installer" >&2; exit 1; }

reset_host() {
  rm -f "$STATE"/* 2>/dev/null || true
  unset MOCK_PVESM MOCK_PVEAM_HAVE MOCK_PVEAM_ONLY12 MOCK_ARCH MOCK_NEXTID MOCK_VM_OCCUPIED \
        MOCK_CT_IP MOCK_HEALTH_CODE MOCK_ROOT_CODE MOCK_SVC_INACTIVE MOCK_INNER_FAIL MOCK_FAIL_CREATE \
        MOCK_ROOTFS_STORAGE MOCK_CT_DISK 2>/dev/null || true
  unset CTID CPU RAM SWAP DISK UNPRIV BRIDGE STATIC_IP GATEWAY STORAGE TEMPLATE_STORAGE \
        APP_PORT PUBLIC_URL ADMIN_EMAIL ADMIN_PASSWORD PAYPAL_ME PAYMENT_METHODS SMTP_HOST SMTP_PORT \
        SMTP_USER SMTP_PASS SMTP_FROM TZ 2>/dev/null || true
  # bestehende Test-Installation (für Update-/Status-Tests) vorbereiten
  if [ "${MOCK_SEED_CT:-0}" = "1" ]; then
    touch "$STATE/ct-existing-125"; printf 'foodcoopshop' > "$STATE/ct-125-hostname"
    printf 'FCS_PUBLIC_URL=http://10.120.1.150:8080\nFCS_PUBLIC_URL_AUTO=1\nFCS_PORT=8080\nFCS_ADMIN_EMAIL=admin@hofladen.local\n' > "$STATE/ct-install.env"
    printf 'ADMIN_EMAIL=admin@hofladen.local\nADMIN_PASSWORD=ExistingPass123\n' > "$STATE/ct-admin.credentials"
  fi
  unset MOCK_SEED_CT
}

# =============================================================================
echo "═══ HOST-INSTALLER ═══"

begin "Host: --help"
reset_host
run bash "$UT" --help
ck_exit 0 "$RC"
ck_out "--non-interactive"
ck_out "--paypal-me"
ck_out "--public-url"

begin "Host: frischer Install – Host-Storage (Thin-Reserve greift → local), DHCP"
reset_host
run env CTID=130 CT_PASSWORD=testpass bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_out "local (22.3 GB frei)"
ck_out "http://10.120.1.150:8080/"
ck_out "Admin-Login   : admin@hofladen.local / "
ck_has "--unprivileged 1" "$STATE/ct-130-create.log" "pct create unprivileged"
ck_has "--hostname foodcoopshop" "$STATE/ct-130-create.log" "pct create hostname"
ck_has "--rootfs local:12" "$STATE/ct-130-create.log" "pct create rootfs local:12"
ck_has "--cores 2" "$STATE/ct-130-create.log" "pct create 2 Kerne"
ck_has "--memory 2048" "$STATE/ct-130-create.log" "pct create 2048 MB RAM"
ck_has "--features nesting=1,keyctl=1" "$STATE/ct-130-create.log" "Docker-Features"
ck_has "--onboot 1" "$STATE/ct-130-create.log" "onboot bei create"
ck_has "--onboot 1" "$STATE/set.log" "onboot explizit gesetzt"
ck_has "--tags foodcoopshop,hofladen" "$STATE/ct-130-create.log" "Tags"
ck_has "http://10.120.1.150:8080/healthcheck" "$STATE/curl.log" "Healthcheck-URL aufgerufen"
ck_has "PUBLIC_URL=http://10.120.1.150:8080" "$STATE/inner-env.log" "Inner bekommt PUBLIC_URL"
ck_has "PUBLIC_URL_AUTO=1" "$STATE/inner-env.log" "Auto-URL-Flag"
ck_has "UPDATE=0" "$STATE/inner-env.log" "UPDATE=0"
ck_has "PAYMENT_METHODS=cashless" "$STATE/inner-env.log" "paymentMethods cashless"
ck_has "ADMIN_EMAIL=admin@hofladen.local" "$STATE/inner-env.log" "Admin-E-Mail an Inner"
if grep -Eq '^ADMIN_PASSWORD=[0-9a-f]{16}$' "$STATE/inner-env.log"; then pass "generiertes Admin-Passwort (16 Hex)"; else fail "Admin-Passwort fehlt/falsch"; fi
ck_file "$STATE/pushed-inner.sh" "Inner-Skript per pct push übertragen"
ck_has "foodcoopshop-inner.sh" "$STATE/push.log" "Push-Log"
ck_out "Update        : CTID=130 bash -c"
ck_out "raw.githubusercontent.com/HatchetMan111/FoodCoopShopServer/main/install/foodcoopshop.sh"
ck_out "Entfernen     : CTID=130"

begin "Host: Thin-Pool frei → local-lvm"
reset_host
run env CTID=131 CT_PASSWORD=testpass MOCK_PVESM=thin bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_out "local-lvm (Thin-Pool"
ck_has "--rootfs local-lvm:12" "$STATE/ct-131-create.log" "rootfs local-lvm"

begin "Host: pvesm mit Bytes-Format → local-lvm"
reset_host
run env CTID=132 CT_PASSWORD=testpass MOCK_PVESM=bytes bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_out "local-lvm (Thin-Pool"
ck_has "--rootfs local-lvm:12" "$STATE/ct-132-create.log" "Bytes-Storage korrekt geparst"

begin "Host: alles voll → Abbruch vor pct create"
reset_host
run env CTID=133 CT_PASSWORD=testpass MOCK_PVESM=full bash "$UT" --non-interactive
ck_exit 1 "$RC"
ck_out "Kein Storage hat genug freien Platz"
ck_no_file "$STATE/ct-133-create.log" "kein pct create"

begin "Host: inaktiver Thin-Pool wird ignoriert, kleiner Thin-Pool fällt auf dir zurück"
reset_host
run env CTID=134 CT_PASSWORD=testpass MOCK_PVESM=inactive bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_has "--rootfs local:12" "$STATE/ct-134-create.log" "inaktiver Pool ignoriert"
reset_host
run env CTID=135 CT_PASSWORD=testpass MOCK_PVESM=smallthin bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_out "local (24.9 GB frei)"
ck_has "--rootfs local:12" "$STATE/ct-135-create.log" "kleiner Thin-Pool → local"

begin "Host: expliziter Storage"
reset_host
run env CTID=136 CT_PASSWORD=testpass MOCK_PVESM=default bash "$UT" --non-interactive --storage local-lvm
ck_exit 0 "$RC"
ck_out "explizit vorgegeben"
ck_has "--rootfs local-lvm:12" "$STATE/ct-136-create.log" "expliziter Storage genutzt"

begin "Host: Template-Auswahl amd64, arm64, Fallback Debian 12, Download"
reset_host
run env CTID=137 CT_PASSWORD=testpass bash "$UT" --non-interactive
ck_has "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst" "$STATE/ct-137-create.log" "amd64 → Debian 13"
reset_host
run env CTID=138 CT_PASSWORD=testpass MOCK_ARCH=arm64 bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_has "local:vztmpl/debian-13-standard_13.6-1_arm64.tar.zst" "$STATE/ct-138-create.log" "arm64 → Debian 13 arm64"
reset_host
run env CTID=139 CT_PASSWORD=testpass MOCK_PVEAM_ONLY12=1 bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_has "local:vztmpl/debian-12-standard_12.12-1_amd64.tar.zst" "$STATE/ct-139-create.log" "Fallback Debian 12"
reset_host
run env CTID=140 CT_PASSWORD=testpass MOCK_PVEAM_HAVE=0 bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_has "download local debian-13-standard_13.6-1_amd64.tar.zst" "$STATE/pveam.log" "pveam download"
ck_has "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst" "$STATE/ct-140-create.log" "Vol-ID nach Download"

begin "Host: ID-Kollision mit VM + next_free_id überspringt CT und VM"
reset_host
run env CTID=102 MOCK_VM_OCCUPIED=102 MOCK_NEXTID=119 bash "$UT" --non-interactive
ck_exit 1 "$RC"
ck_out "VM 102 existiert bereits"
ck_no_file "$STATE/ct-102-create.log" "kein pct create bei VM-Kollision"
reset_host
touch "$STATE/ct-existing-119"; printf 'woocommerce' > "$STATE/ct-119-hostname"
run env MOCK_NEXTID=119 MOCK_VM_OCCUPIED=120 MOCK_VM_NAME=120 CT_PASSWORD=testpass bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_file "$STATE/ct-121-create.log" "next_free_id wählt 121"

begin "Host: One-Liner-Formen (mit --, ohne --, Quote-Token) + Download-Pfad"
reset_host
code=$(cat "$UT")
run env CTID=141 CT_PASSWORD=testpass bash -c "$code" -- --non-interactive
ck_exit 0 "$RC"
ck_has "install/foodcoopshop-inner.sh" "$STATE/wget.log" "Inner vom Raw-URL geladen"
ck_no_out "Nutze lokale Projektdateien"
reset_host
run env CTID=142 CT_PASSWORD=testpass bash -c "$code" --non-interactive
ck_exit 0 "$RC"
reset_host
run env CTID=143 CT_PASSWORD=testpass bash -c "$code" -- --non-interactive '"'
ck_exit 0 "$RC"
ck_file "$STATE/ct-143-create.log" "CT trotz Copy-Paste-Quote angelegt"

begin "Host: Custom-Flags (Port, PayPal, payment both, Public-URL, SMTP, Admin)"
reset_host
run env CTID=144 CT_PASSWORD=testpass SMTP_PASS=mailpw bash "$UT" --non-interactive \
  --port 9000 --public-url https://shop.example.de --admin-email chef@hofladen.de \
  --admin-password MeinPasswort99 --paypal-me meinladen --payment-methods both \
  --smtp-host smtp.example.de --smtp-port 587 --smtp-user u@example.de --smtp-from u@example.de
ck_exit 0 "$RC"
ck_out "https://shop.example.de/"
ck_out "chef@hofladen.de / MeinPasswort99"
ck_out "Port 9000"
ck_has "PUBLIC_URL=https://shop.example.de" "$STATE/inner-env.log" "Public-URL durchgereicht"
ck_has "PUBLIC_URL_AUTO=0" "$STATE/inner-env.log" "Auto=0 bei --public-url"
ck_has "APP_PORT=9000" "$STATE/inner-env.log" "Port an Inner"
ck_has "PAYPAL_ME=meinladen" "$STATE/inner-env.log" "PayPal.me an Inner"
ck_has "PAYMENT_METHODS=both" "$STATE/inner-env.log" "paymentMethods both"
ck_has "SMTP_HOST=smtp.example.de" "$STATE/inner-env.log" "SMTP Host an Inner"
ck_has "SMTP_PORT=587" "$STATE/inner-env.log" "SMTP Port an Inner"
ck_has "SMTP_PASS=mailpw" "$STATE/inner-env.log" "SMTP Pass an Inner"
ck_has "SMTP_FROM=u@example.de" "$STATE/inner-env.log" "SMTP From an Inner"

begin "Host: statische IP + Gateway"
reset_host
run env CTID=145 CT_PASSWORD=testpass MOCK_CT_IP=10.120.1.151 bash "$UT" --non-interactive --ip 10.120.1.151/24 --gateway 10.120.1.1 --port 8081
ck_exit 0 "$RC"
ck_has "ip=10.120.1.151/24,gw=10.120.1.1" "$STATE/ct-145-create.log" "statische IP im net0"
ck_out "http://10.120.1.151:8081/"
ck_has "PUBLIC_URL=http://10.120.1.151:8081" "$STATE/inner-env.log" "URL mit statischer IP"

begin "Host: Validierungsfehler"
reset_host
run env CTID=146 RAM=1024 bash "$UT" --non-interactive
ck_exit 1 "$RC"; ck_out "RAM muss zwischen"
run env CTID=146 bash "$UT" --non-interactive --ip 10.120.1.151/24
ck_exit 1 "$RC"; ck_out "--gateway nötig"
run env CTID=146 bash "$UT" --non-interactive --port 80
ck_exit 1 "$RC"; ck_out "Ungültiger Port"
run env CTID=146 bash "$UT" --non-interactive --admin-email kaputt
ck_exit 1 "$RC"; ck_out "Ungültige --admin-email"
run env CTID=146 bash "$UT" --non-interactive --payment-methods bitcoin
ck_exit 1 "$RC"; ck_out "--payment-methods"
run env CTID=146 bash "$UT" --non-interactive --paypal-me 'bad name'
ck_exit 1 "$RC"; ck_out "--paypal-me"
run env CTID=146 bash "$UT" --non-interactive --public-url https://x.de/
ck_exit 1 "$RC"; ck_out "--public-url"
run env CTID=146 bash "$UT" --non-interactive --smtp-port 99999
ck_exit 1 "$RC"; ck_out "--smtp-port"
run env CTID=146 bash "$UT" --non-interactive --admin-password kurz
ck_exit 1 "$RC"; ck_out "mindestens 8 Zeichen"
run env CTID=146 bash "$UT" --gibtsnicht
ck_exit 1 "$RC"; ck_out "Unbekannte Option"

begin "Host: bestehender CT (Hostname) → automatischer Update-Modus"
reset_host
MOCK_SEED_CT=1 reset_host
run env bash "$UT" --non-interactive
ck_exit 0 "$RC"
ck_out "Update-Modus"
ck_out "Aktualisiere FoodCoopShop-Stack"
ck_has "UPDATE=1" "$STATE/inner-env.log" "UPDATE=1 an Inner"
ck_has "PUBLIC_URL=http://10.120.1.150:8080" "$STATE/inner-env.log" "bestehende URL gelesen"
ck_has "PUBLIC_URL_AUTO=1" "$STATE/inner-env.log" "bestehendes Auto-Flag"
ck_no_file "$STATE/ct-125-create.log" "kein neuer CT"
ck_out "admin@hofladen.local / ExistingPass123"

begin "Host: --update mit neuer --public-url (Auto=0)"
reset_host
MOCK_SEED_CT=1 reset_host
run env CTID=125 bash "$UT" --update --public-url https://neu.example.de --non-interactive
ck_exit 0 "$RC"
ck_has "PUBLIC_URL=https://neu.example.de" "$STATE/inner-env.log" "neue Public-URL"
ck_has "PUBLIC_URL_AUTO=0" "$STATE/inner-env.log" "Auto=0"
ck_out "https://neu.example.de/"

begin "Host: Update eines gestoppten CT startet ihn"
reset_host
MOCK_SEED_CT=1 reset_host
touch "$STATE/ct-125-stopped"
run env CTID=125 bash "$UT" --update --non-interactive
ck_exit 0 "$RC"
ck_has "start 125" "$STATE/start.log" "gestoppter CT gestartet"
ck_has "UPDATE=1" "$STATE/inner-env.log" "Update lief"

begin "Host: --status (gesund, gestoppt, Hostname-Suche)"
reset_host
MOCK_SEED_CT=1 reset_host
run env CTID=125 bash "$UT" --status
ck_exit 0 "$RC"
ck_out "Service   : active (foodcoopshop)"
ck_out "http://10.120.1.150:8080 (Health HTTP 200, Startseite HTTP 200)"
ck_out "foodcoopshop-app running"
touch "$STATE/ct-125-stopped"
run env CTID=125 bash "$UT" --status
ck_exit 1 "$RC"
ck_out "Zustand   : stopped"
reset_host
run env bash "$UT" --status --non-interactive
ck_exit 1 "$RC"
ck_out "Kein Container mit Hostname"

begin "Host: Status unbekannter CT"
reset_host
run env CTID=999 bash "$UT" --status
ck_exit 1 "$RC"
ck_out "existiert nicht"

begin "Host: --uninstall Schutz + --yes (ohne --timeout!)"
reset_host
MOCK_SEED_CT=1 reset_host
run env CTID=125 bash "$UT" --uninstall --non-interactive
ck_exit 1 "$RC"
ck_out "benötigt --yes"
ck_no_file "$STATE/destroy.log" "kein destroy ohne --yes"
run env CTID=125 bash "$UT" --uninstall --non-interactive --yes
ck_exit 0 "$RC"
ck_has "125 --purge" "$STATE/destroy.log" "pct destroy --purge"
ck_has "stop 125" "$STATE/stop.log" "pct stop"
ck_lacks "--timeout" "$STATE/stop.log" "kein pct stop --timeout (PVE-9.1-Falle)"

begin "Host: --force (Schutz, Neubau) und fremde ID"
reset_host
MOCK_SEED_CT=1 reset_host
run env CTID=125 bash "$UT" --force --non-interactive
ck_exit 1 "$RC"
ck_out "benötigt --yes"
run env CTID=125 CT_PASSWORD=testpass bash "$UT" --force --non-interactive --yes
ck_exit 0 "$RC"
ck_has "125 --purge" "$STATE/destroy.log" "alter CT gelöscht"
ck_file "$STATE/ct-125-create.log" "neuer CT erstellt"
reset_host
touch "$STATE/ct-existing-126"; printf 'anderercontainer' > "$STATE/ct-126-hostname"
run env CTID=126 bash "$UT" --non-interactive
ck_exit 1 "$RC"
ck_out "andere --id wählen"

begin "Host: inneres Setup schlägt fehl → Fehlerkette"
reset_host
run env CTID=147 MOCK_INNER_FAIL=1 bash "$UT" --non-interactive
ck_exit 1 "$RC"
ck_out "FEHLER"
ck_out "Exit-Code : 1"
ck_out "Zeile     :"
ck_out "Befehl    :"
ck_out "Phase     :"
ck_out "CTID      : 147"
ck_out "inneres Setup fehlgeschlagen (Mock)"

begin "Host: Verifikation scheitert (Healthcheck 503) → Fehlerkette"
reset_host
run env CTID=148 MOCK_HEALTH_CODE=503 bash "$UT" --non-interactive
ck_exit 1 "$RC"
ck_out "Healthcheck antwortet nicht korrekt"
ck_out "Verifikation fehlgeschlagen"
ck_out "Installation unvollständig"
ck_no_out "erfolgreich installiert"

begin "Host: pct create schlägt fehl → Fehlerkette"
reset_host
run env CTID=149 MOCK_FAIL_CREATE=1 bash "$UT" --non-interactive
ck_exit 1 "$RC"
ck_out "pct create fehlgeschlagen"
ck_out "Phase     : Container-Erstellung"

# =============================================================================
echo
echo "Host-Tests: ${PASSED} bestanden, ${FAILED} fehlgeschlagen"
HOST_FAILED=$FAILED

echo
echo "═══ INNER-INSTALLER (eigenes Testskript) ═══"
bash "$HERE/inner_test.sh"
INNER_RC=$?

echo
if [ "$HOST_FAILED" -eq 0 ] && [ "$INNER_RC" -eq 0 ]; then
  echo "GESAMT: alle Tests bestanden"
  exit 0
fi
echo "GESAMT: Fehler (Host ${HOST_FAILED}, Inner-Test Exit ${INNER_RC})"
exit 1
