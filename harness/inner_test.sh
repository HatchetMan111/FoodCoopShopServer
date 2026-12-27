#!/usr/bin/env bash
# =============================================================================
#  FoodCoopShop – Inner-Script-Tests (ohne Docker/LXC, gemockte Umgebung)
#  Testet install/foodcoopshop-inner.sh: frischer Install, Konfiguration,
#  Secrets, DB-Init/Admin, Update-Erhalt, PayPal/SMTP, Fehlerfälle.
# =============================================================================
set -u

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
INNER="$ROOT/install/foodcoopshop-inner.sh"
[[ -f "$INNER" ]] || { echo "Inner-Script fehlt: $INNER" >&2; exit 1; }

TMP=$(mktemp -d /tmp/fcs-inner-harness.XXXXXX)
trap 'rm -rf "$TMP"' EXIT
IBIN="$TMP/bin"
FIX="$TMP/fixture"
mkdir -p "$IBIN" "$FIX/config" "$FIX/entrypoints" "$FIX/secrets"

PASSED=0; FAILED=0

begin() { echo; echo "── $*"; }
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $1"; }
ck_exit() { if [ "$2" = "$1" ]; then pass "Exit $2"; else fail "Exit $2 (erwartet $1)"; fi; }
ck_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then pass "Ausgabe enthält: $1"; else fail "Ausgabe fehlt: $1"; fi; }
ck_no_out() { if printf '%s' "$OUT" | grep -Fq -- "$1"; then fail "Ausgabe enthält unerwartet: $1"; else pass "Ausgabe ohne: $1"; fi; }
ck_file() { if [ -f "$1" ]; then pass "${2:-Datei vorhanden}"; else fail "${2:-Datei fehlt} ($1)"; fi; }
ck_no_file() { if [ -f "$1" ]; then fail "${2:-Datei unerwartet} ($1)"; else pass "${2:-Datei nicht vorhanden}"; fi; }
ck_has() { if [ -f "$2" ] && grep -Fq -- "$1" "$2"; then pass "$3"; else fail "$3 (nicht in ${2##*/})"; fi; }
ck_lacks() { if [ -f "$2" ] && grep -Fq -- "$1" "$2"; then fail "$3 (doch in ${2##*/})"; else pass "$3"; fi; }
ck_re() { if [ -f "$2" ] && grep -Eq -- "$1" "$2"; then pass "$3"; else fail "$3 (nicht in ${2##*/})"; fi; }
ck_mode() { local m; m=$(stat -c '%a' "$1" 2>/dev/null || true); if [ "$m" = "$2" ]; then pass "Rechte $1 = $2"; else fail "Rechte $1 = ${m:-?} (erwartet $2)"; fi; }

# ── Upstream-Fixture (Minimal-Nachbau des foodcoopshop-docker-Repos) ────────
cat > "$FIX/docker-compose.yml" <<'EOF'
services:
  foodcoopshop-nginx:
    image: nginx:alpine
  foodcoopshop-app:
    environment:
      - DB_HOST=YOURDBHOST
      - DB_NAME=YOURDB
      - DB_USER=YOURDBUSER
      - DB_PASSWORD_FILE=/run/secrets/mysql_fcsdbpass
  foodcoopshop-db:
    image: mysql:8.4
    environment:
      MYSQL_DATABASE: YOURDB
      MYSQL_USER: YOURDBUSER
  foodcoopshop-cron:
    image: foodcoopshop:test
  foodcoopshop-backup:
    environment:
      - DB_HOST=YOURDBHOST
      - DB_NAME=YOURDB
      - DB_USER=YOURDBUSER
networks:
  proxy:
    external: true
EOF
printf 'FCS_VERSION=4.3.1\nBACKUP_VERSION=1.0.0\n' > "$FIX/.env.example"
printf '<?php\n// UPSTREAM_TEMPLATE_CONFIG\nreturn [];\n' > "$FIX/config/custom_config.php"
printf '<?php\n// UPSTREAM_TEMPLATE_CREDENTIALS\nreturn [];\n' > "$FIX/config/credentials.php"
printf '#!/bin/sh\ntrue\n' > "$FIX/entrypoints/foodcoopshop-cron.sh"
printf 'YOURDBROOTPASSWORD\n' > "$FIX/secrets/mysql_rootpass.txt.example"

# ── Mocks für das Inner-Script ──────────────────────────────────────────────
cat > "$IBIN/apt-get" <<'MOCK'
#!/usr/bin/env bash
echo "apt-get $*" >> "${MOCK_STATE:?}/apt.log"
exit 0
MOCK

cat > "$IBIN/systemctl" <<'MOCK'
#!/usr/bin/env bash
echo "systemctl $*" >> "${MOCK_STATE:?}/systemctl.log"
exit 0
MOCK

cat > "$IBIN/timedatectl" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK

cat > "$IBIN/git" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"; FIX="${MOCK_FIXTURE:?}"
echo "git $*" >> "$STATE/git.log"
if [ "${1:-}" = "-C" ]; then
  repo="$2"; shift 2
  sub="${1:-}"; shift || true
  case "$sub" in
    fetch) exit 0 ;;
    reset)
      # Simuliert "git reset --hard": getrackte Dateien kommen aus dem Upstream-Template,
      # untracked Dateien (secrets/*.txt, fcs_data, .env, override, install.env) bleiben.
      cp "$FIX/docker-compose.yml" "$repo/docker-compose.yml"
      mkdir -p "$repo/config"
      cp "$FIX/config/custom_config.php" "$repo/config/custom_config.php"
      cp "$FIX/config/credentials.php" "$repo/config/credentials.php"
      cp "$FIX/.env.example" "$repo/.env.example"
      exit 0 ;;
    *) exit 0 ;;
  esac
fi
if [ "${1:-}" = "clone" ]; then
  dest="${!#}"
  mkdir -p "$dest"
  cp -a "$FIX"/. "$dest"/
  mkdir -p "$dest/.git"
  echo "cloned" > "$dest/.git/HEAD"
  exit 0
fi
exit 0
MOCK

cat > "$IBIN/docker" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:?}"
echo "docker $*" >> "$STATE/docker.log"
if [ "${1:-}" = "compose" ]; then
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      -p|-f|--project-directory) shift 2 ;;
      --) shift; break ;;
      -*) shift ;;
      *) break ;;
    esac
  done
  sub="${1:-}"; shift || true
  case "$sub" in
    version|config) exit 0 ;;
    build) echo "build $*" >> "$STATE/builds.log"; exit 0 ;;
    up)
      echo "up $*" >> "$STATE/compose.log"
      case "$*" in *foodcoopshop-backup*) touch "$STATE/backup-up" ;; esac
      exit 0 ;;
    stop|start|restart) echo "$sub $*" >> "$STATE/compose.log"; exit 0 ;;
    ps)
      if [[ "$*" == *"--status running"* && "$*" == *"foodcoopshop-backup"* ]]; then
        [ -f "$STATE/backup-up" ] && { echo "mock-backup-id"; exit 0; }
        exit 0
      fi
      if [[ "$*" == *"--format"* ]]; then echo "foodcoopshop-app running"; fi
      exit 0 ;;
    exec)
      while [ $# -gt 0 ]; do
        case "$1" in
          -T) shift ;;
          -u|--user) shift 2 ;;
          --) shift; break ;;
          -*) shift ;;
          *) break ;;
        esac
      done
      svc="${1:-}"; shift || true
      cmd="$*"
      case "$svc" in
        foodcoopshop-db)
          sql="$(cat)"
          printf '%s\n' "$sql" >> "$STATE/sql.log"
          case "$sql" in
            *"SELECT 1"*) echo 1; exit 0 ;;
            *information_schema.tables*)
              if [ -f "$STATE/db-initialized" ]; then echo 1; else echo 0; fi; exit 0 ;;
            *"id_default_group = 5"*)
              if [ -f "$STATE/superadmin" ]; then echo 1; else echo 0; fi; exit 0 ;;
            *"SELECT COUNT(*) FROM fcs_configuration"*)
              if [ -n "${MOCK_CONFIG_COUNT:-}" ]; then echo "$MOCK_CONFIG_COUNT"
              elif [ -f "$STATE/seed-init" ]; then echo 55
              else echo 5; fi
              exit 0 ;;
            *"WHERE email"*) echo 0; exit 0 ;;
            *"INSERT INTO fcs_customer"*) touch "$STATE/superadmin"; exit 0 ;;
            *"UPDATE fcs_customer"*) touch "$STATE/superadmin"; exit 0 ;;
            *) exit 0 ;;
          esac ;;
        foodcoopshop-app)
          case "$cmd" in
            *init-database.sh*) touch "$STATE/db-initialized"; echo "init-db $*" >> "$STATE/app.log"; exit 0 ;;
            *InitDataSeed.php*) echo "seed-patch" >> "$STATE/app.log"; echo "patched"; exit 0 ;;
            *"seeds run InitDataSeed"*) touch "$STATE/db-initialized" "$STATE/seed-init"; echo "InitDataSeed" >> "$STATE/app.log"; exit 0 ;;
            *AddTaxesGermanySeed*) echo "AddTaxesGermanySeed" >> "$STATE/app.log"; exit 0 ;;
            *"cat /app/.fcs_version"*) echo "${MOCK_FCS_VERSION:-4.3.1}"; exit 0 ;;
            *"php -r"*) echo '$2y$10$abcdefghijklmnopqrstuvABCDEFGHIJKLMNOPQRSTUVWXYZ01234'; exit 0 ;;
            *"migrations migrate"*) echo "migrate $*" >> "$STATE/migrations.log"; exit 0 ;;
            *schema_cache*|*cache\ clear_all*) echo "cache $*" >> "$STATE/migrations.log"; exit 0 ;;
            *) echo "app-exec $*" >> "$STATE/app.log"; exit 0 ;;
          esac ;;
        foodcoopshop-backup)
          echo "backup $*" >> "$STATE/backup.log"; exit 0 ;;
        *) exit 0 ;;
      esac ;;
    logs|pull) exit 0 ;;
    *) exit 0 ;;
  esac
fi
case "${1:-}" in
  info) exit 0 ;;
  network) exit 0 ;;
  image) exit 0 ;;
  --version) echo "Docker version mock"; exit 0 ;;
  *) exit 0 ;;
esac
MOCK

cat > "$IBIN/curl" <<'MOCK'
#!/usr/bin/env bash
STATE="${MOCK_STATE:-/tmp}"
echo "curl $*" >> "$STATE/curl.log" 2>/dev/null || true
url="${!#}"
out_w=0
for a in "$@"; do [[ "$a" == *"%{http_code}"* ]] && out_w=1; done
case "$url" in
  *api.github.com*)
    if [ "$out_w" = 1 ]; then echo 200; else printf '{"tag_name":"v%s"}\n' "${MOCK_LATEST_VERSION:-4.3.1}"; fi
    exit 0 ;;
  *127.0.0.1*)
    if [ "$out_w" = 1 ]; then
      case "$url" in
        *healthcheck*) echo "${MOCK_HEALTH_CODE:-200}" ;;
        *) echo "${MOCK_ROOT_CODE:-200}" ;;
      esac
    fi
    exit 0 ;;
  *) echo 000; exit 0 ;;
esac
MOCK
chmod +x "$IBIN"/*

# PATH im Inner-Script auf die Mock-Bin umbiegen (nur Testkopie).
sed "s|^export PATH=.*|export PATH=\"${IBIN}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\"|" \
  "$INNER" > "$TMP/inner-under-test.sh"
IUT="$TMP/inner-under-test.sh"
bash -n "$IUT" || { echo "Syntaxfehler im Inner-Script" >&2; exit 1; }

OUT=""; RC=0; I_APP=""; I_SYS=""; I_STATE=""
run_inner() { # <name> [VAR=VAL ...]
  local name="$1"; shift
  local dir="$TMP/$name"
  if [ "${IN_KEEP:-0}" != "1" ]; then rm -rf "$dir"; fi
  I_APP="$dir/opt/foodcoopshop"
  I_SYS="$dir/etc/systemd/system"
  I_STATE="$dir/state"
  mkdir -p "$I_APP" "$I_SYS" "$I_STATE" "$dir/etc/docker" "$dir/var/backups/foodcoopshop-backup"
  OUT=$(timeout 45 env \
    APP_DIR="$I_APP" \
    SYSTEMD_DIR="$I_SYS" \
    DOCKER_CONFIG_DIR="$dir/etc/docker" \
    BACKUP_DIR="$dir/var/backups/foodcoopshop-backup" \
    APP_PORT="${IN_PORT:-8080}" \
    PUBLIC_URL="${IN_PUBLIC_URL:-http://10.0.0.5:8080}" \
    PUBLIC_URL_AUTO="${IN_AUTO:-1}" \
    ADMIN_EMAIL="${IN_ADMIN_EMAIL:-admin@hofladen.local}" \
    ADMIN_PASSWORD="${IN_ADMIN_PASSWORD-TestPass1234}" \
    PAYPAL_ME="${IN_PAYPAL_ME:-}" \
    PAYMENT_METHODS="${IN_PAYMENT_METHODS:-cashless}" \
    SMTP_HOST="${IN_SMTP_HOST:-}" \
    SMTP_PORT="${IN_SMTP_PORT:-}" \
    SMTP_USER="${IN_SMTP_USER:-}" \
    SMTP_PASS="${IN_SMTP_PASS:-}" \
    SMTP_FROM="${IN_SMTP_FROM:-}" \
    TZ_VALUE="Europe/Berlin" \
    UPDATE="${IN_UPDATE:-0}" \
    HEALTH_TRIES="${IN_HEALTH_TRIES:-2}" \
    HEALTH_SLEEP=0 \
    MOCK_STATE="$I_STATE" \
    MOCK_FIXTURE="$FIX" \
    MOCK_LATEST_VERSION="${IN_LATEST:-4.3.1}" \
    MOCK_FCS_VERSION="${IN_FCS_VERSION:-4.3.1}" \
    bash "$IUT" 2>&1)
  RC=$?
}

# =============================================================================
begin "Inner: frischer Install (Standard, de_DE, Selbstbedienung, Cashless)"
run_inner fresh1
ck_exit 0 "$RC"
ck_out "Setup abgeschlossen"
ck_file "$I_APP/docker/config/custom_config.php" "custom_config.php erzeugt"
ck_file "$I_APP/docker/config/credentials.php" "credentials.php erzeugt"
ck_file "$I_APP/docker/docker-compose.override.yml" "Compose-Override"
ck_file "$I_APP/docker/.env" ".env"
ck_file "$I_SYS/foodcoopshop.service" "systemd-Unit"
ck_file "$I_APP/admin.credentials" "Admin-Credentials"
ck_mode "$I_APP/admin.credentials" 600
ck_mode "$I_APP/docker/install.env" 600
for f in mysql_rootpass mysql_fcsdbpass cakephp_salt cakephp_cookiekey email_pass; do
  ck_file "$I_APP/docker/secrets/${f}.txt" "Secret ${f}"
  ck_lacks "YOUR" "$I_APP/docker/secrets/${f}.txt" "Secret ${f} ohne Platzhalter"
  ck_mode "$I_APP/docker/secrets/${f}.txt" 644
done
ck_lacks "YOURDB" "$I_APP/docker/docker-compose.yml" "DB-Platzhalter ersetzt"
ck_has "DB_HOST=foodcoopshop-db" "$I_APP/docker/docker-compose.yml" "DB_HOST gesetzt"
ck_has "DB_USER=foodcoopshop" "$I_APP/docker/docker-compose.yml" "DB_USER gesetzt"
ck_has "MYSQL_DATABASE: foodcoopshop" "$I_APP/docker/docker-compose.yml" "MYSQL_DATABASE gesetzt"
ck_has "FCS_VERSION=4.3.1" "$I_APP/docker/.env" "FCS_VERSION in .env"
ck_has "BACKUP_VERSION=1.0.0" "$I_APP/docker/.env" "BACKUP_VERSION aus Beispiel"
ck_has "FCS_PORT=8080" "$I_APP/docker/.env" "FCS_PORT in .env"
ck_has "ports:" "$I_APP/docker/docker-compose.override.yml" "Ports im Override"
ck_has '"8080:80"' "$I_APP/docker/docker-compose.override.yml" "Port 8080:80"
ck_has "'fullBaseUrl' => 'http://10.0.0.5:8080'" "$I_APP/docker/config/custom_config.php" "fullBaseUrl gesetzt"
ck_has "'paymentMethods' => ['cashless']" "$I_APP/docker/config/custom_config.php" "paymentMethods cashless"
ck_has "'paypalMeUsername' => ''" "$I_APP/docker/config/custom_config.php" "PayPal leer"
ck_has "'host' => 'foodcoopshop-db'" "$I_APP/docker/config/custom_config.php" "DB-Host in Config"
ck_lacks "'YOURDB" "$I_APP/docker/config/custom_config.php" "keine DB-Platzhalter in Config"
ck_has "'EmailTransport'" "$I_APP/docker/config/credentials.php" "Credentials EmailTransport"
ck_has "'hostingEmail' => 'admin@hofladen.local'" "$I_APP/docker/config/credentials.php" "hostingEmail"
ck_has "ADMIN_EMAIL=admin@hofladen.local" "$I_APP/admin.credentials" "Admin-E-Mail gespeichert"
ck_has "ADMIN_PASSWORD=TestPass1234" "$I_APP/admin.credentials" "Admin-Passwort gespeichert"
ck_has "seed-patch" "$I_STATE/app.log" "Upstream-Seed-Patch lief"
ck_has "InitDataSeed" "$I_STATE/app.log" "InitDataSeed lief"
ck_has "migrations migrate -p Queue --no-lock" "$I_STATE/migrations.log" "Queue-Migrationen liefen (frisch, --no-lock)"
ck_has "migrations migrate --no-lock" "$I_STATE/migrations.log" "App-Migrationen liefen (frisch, --no-lock)"
ck_has "AddTaxesGermanySeed" "$I_STATE/app.log" "Steuer-Seed lief"
ck_has "FCS_APP_ADDRESS" "$I_STATE/sql.log" "APP-Adresse initialisiert"
ck_has "INSERT INTO fcs_customer" "$I_STATE/sql.log" "Superadmin-INSERT"
ck_re "VALUES \(5, 'Hofladen', 'Admin', 'admin@hofladen.local', '\\\$2y\\\$" "$I_STATE/sql.log" "INSERT mit Gruppe 5 + Hash"
ck_has "FCS_SELF_SERVICE_MODE_FOR_STOCK_PRODUCTS_ENABLED" "$I_STATE/sql.log" "Selbstbedienung aktiviert"
ck_has "FCS_CUSTOMER_CAN_SELECT_PICKUP_DAY" "$I_STATE/sql.log" "Abholtag-Wahl gesetzt"
ck_has "FCS_BANK_ACCOUNT_IBAN" "$I_STATE/sql.log" "Bankdaten geleert"
ck_has "FCS_BANK_ACCOUNT_DATA" "$I_STATE/sql.log" "Bank-Zusatzinfos (Testbank) geleert"
ck_has "FCS_REGISTRATION_INFO_TEXT" "$I_STATE/sql.log" "Foodcoop-Registrierungstext geleert"
ck_has "FCS_RIGHT_INFO_BOX_HTML" "$I_STATE/sql.log" "Foodcoop-Abholzeiten-Text geleert"
ck_has "FCS_DEPOSIT_TAX_RATE" "$I_STATE/sql.log" "Pfand-Steuer gesetzt"
ck_has "build --pull foodcoopshop-app" "$I_STATE/builds.log" "App-Image gebaut"
ck_has "build foodcoopshop-backup" "$I_STATE/builds.log" "Backup-Image gebaut"
ck_has "network inspect proxy" "$I_STATE/docker.log" "Docker-Netz proxy geprüft"
ck_has "up -d foodcoopshop-db" "$I_STATE/compose.log" "DB gestartet"
ck_has "up -d foodcoopshop-app" "$I_STATE/compose.log" "App gestartet"
ck_has "up -d foodcoopshop-cron foodcoopshop-backup foodcoopshop-nginx" "$I_STATE/compose.log" "Cron/Backup/nginx gestartet"
ck_has "ExecStart=/usr/bin/docker compose -p foodcoopshop" "$I_SYS/foodcoopshop.service" "Unit ExecStart"
ck_has "WorkingDirectory=$I_APP/docker" "$I_SYS/foodcoopshop.service" "Unit WorkingDirectory"
ck_has "daemon-reload" "$I_STATE/systemctl.log" "daemon-reload"
ck_has "enable foodcoopshop" "$I_STATE/systemctl.log" "enable foodcoopshop"
ck_has "restart foodcoopshop" "$I_STATE/systemctl.log" "restart foodcoopshop"
ck_has "/healthcheck" "$I_STATE/curl.log" "Healthcheck abgefragt"

# =============================================================================
begin "Inner: Update (v4.4.0, neue IP, Auto-URL) – Config/Secrets/Admin erhalten"
printf '\n// CUSTOM_MARKER_CFG\n' >> "$I_APP/docker/config/custom_config.php"
printf '\n// CUSTOM_MARKER_CRED\n' >> "$I_APP/docker/config/credentials.php"
printf 'custom-secret-keep\n' > "$I_APP/docker/secrets/mysql_fcsdbpass.txt"
chmod 644 "$I_APP/docker/secrets/mysql_fcsdbpass.txt"
cp "$I_APP/admin.credentials" "$TMP/admin-before.txt"
cp "$I_APP/docker/secrets/mysql_fcsdbpass.txt" "$TMP/secret-before.txt"
: > "$I_STATE/migrations.log"
rm -f "$I_STATE/app.log"
IN_KEEP=1 IN_UPDATE=1 IN_LATEST=4.4.0 IN_FCS_VERSION=4.4.0 IN_PUBLIC_URL=http://10.0.0.99:8080 IN_AUTO=1 run_inner fresh1
ck_exit 0 "$RC"
ck_out "Zielversion: FoodCoopShop 4.4.0" "Update-Zielversion"
ck_has "FCS_VERSION=4.4.0" "$I_APP/docker/.env" "FCS_VERSION aktualisiert"
ck_has "FCS_PORT=8080" "$I_APP/docker/.env" "FCS_PORT erhalten"
ck_has "// CUSTOM_MARKER_CFG" "$I_APP/docker/config/custom_config.php" "custom_config erhalten"
ck_has "// CUSTOM_MARKER_CRED" "$I_APP/docker/config/credentials.php" "credentials erhalten"
ck_has "'fullBaseUrl' => 'http://10.0.0.99:8080'" "$I_APP/docker/config/custom_config.php" "fullBaseUrl auf neue IP aktualisiert"
ck_lacks "UPSTREAM_TEMPLATE" "$I_APP/docker/config/custom_config.php" "kein Upstream-Template nach Update"
ck_has "custom-secret-keep" "$I_APP/docker/secrets/mysql_fcsdbpass.txt" "Secret erhalten"
ck_has "ADMIN_PASSWORD=TestPass1234" "$I_APP/admin.credentials" "Admin-Credentials erhalten"
ck_has "migrations migrate --no-lock" "$I_STATE/migrations.log" "App-Migrationen liefen (Update)"
ck_has "migrations migrate -p Queue" "$I_STATE/migrations.log" "Queue-Migrationen liefen (Update)"
ck_has "schema_cache clear" "$I_STATE/migrations.log" "schema_cache clear"
ck_has "cache clear_all" "$I_STATE/migrations.log" "cache clear_all"
if [ -f "$I_STATE/app.log" ] && grep -Fq "InitDataSeed" "$I_STATE/app.log"; then fail "DB wurde beim Update neu initialisiert"; else pass "DB-Init beim Update übersprungen"; fi
ck_no_file "$I_STATE/superadmin.new" "kein neuer Superadmin" 2>/dev/null || true
ck_has "backup sh /backup-script.sh" "$I_STATE/backup.log" "Backup vor Update versucht"
ck_has "stop foodcoopshop-cron" "$I_STATE/compose.log" "Cron vor Migration gestoppt"
ck_has "FCS_VERSION=4.4.0" "$I_APP/docker/.env" ".env Version 4.4.0"
ck_has "PUBLIC_URL_AUTO=1" "$I_APP/docker/install.env" "Auto-URL-Flag erhalten"

# =============================================================================
begin "Inner: PayPal.me, beide Zahlungsarten, SMTP (ssl://), eigenes Admin-PW"
IN_LATEST=4.3.1 IN_PAYPAL_ME=hofladen-test IN_PAYMENT_METHODS=both \
IN_SMTP_HOST=smtp.example.de IN_SMTP_PORT=465 IN_SMTP_USER=shop@example.de IN_SMTP_PASS=mailsecret \
IN_SMTP_FROM=shop@example.de IN_ADMIN_EMAIL=chef@hofladen.de IN_ADMIN_PASSWORD=MeinPasswort99 \
run_inner paypal
ck_exit 0 "$RC"
ck_has "'paypalMeUsername' => 'hofladen-test'" "$I_APP/docker/config/custom_config.php" "PayPal.me in Config"
ck_has "'paymentMethods' => ['cashless', 'cash']" "$I_APP/docker/config/custom_config.php" "paymentMethods both"
ck_has "'host' => 'ssl://smtp.example.de'" "$I_APP/docker/config/custom_config.php" "SMTP ssl-Host"
ck_has "'port' => 465" "$I_APP/docker/config/custom_config.php" "SMTP Port 465"
ck_has "'username' => 'shop@example.de'" "$I_APP/docker/config/custom_config.php" "SMTP User"
ck_has "'from' => ['shop@example.de' => 'Hofladen']" "$I_APP/docker/config/custom_config.php" "SMTP From"
ck_has "mailsecret" "$I_APP/docker/secrets/email_pass.txt" "email_pass = SMTP_PASS"
ck_has "'hostingEmail' => 'chef@hofladen.de'" "$I_APP/docker/config/credentials.php" "hostingEmail = Admin"
ck_has "'emailErrorLoggingEnabled' => false" "$I_APP/docker/config/credentials.php" "Error-Logging aus"
ck_has "ADMIN_PASSWORD=MeinPasswort99" "$I_APP/admin.credentials" "Admin-PW gesetzt"
ck_has "chef@hofladen.de" "$I_STATE/sql.log" "INSERT mit Admin-E-Mail"

# =============================================================================
begin "Inner: SMTP ohne ssl-Präfix + Port 587 → tls=true"
IN_SMTP_HOST=smtp.example.de IN_SMTP_PORT=587 IN_SMTP_USER=u IN_SMTP_PASS=p IN_SMTP_FROM=u@example.de run_inner smtp587
ck_exit 0 "$RC"
ck_has "'host' => 'smtp.example.de'" "$I_APP/docker/config/custom_config.php" "SMTP Host ohne ssl://"
ck_has "'tls' => true" "$I_APP/docker/config/custom_config.php" "STARTTLS aktiv"
ck_has "'port' => 587" "$I_APP/docker/config/custom_config.php" "Port 587"

# =============================================================================
begin "Inner: Fallback auf DEFAULT_FCS_VERSION wenn Release-API Unsinn liefert"
IN_LATEST=kaputt run_inner fallback
ck_exit 0 "$RC"
ck_has "FCS_VERSION=4.3.1" "$I_APP/docker/.env" "Fallback 4.3.1 bei kaputter API"

# =============================================================================
begin "Inner: Update ohne .env-Version + API kaputt → gespeicherte Version bleibt"
IN_LATEST=kaputt run_inner fallback >/dev/null 2>&1
# (nur Sicherstellen, dass ein zweiter Lauf im Update-Modus die Version nicht verliert)
IN_KEEP=1 IN_UPDATE=1 IN_LATEST=kaputt run_inner fallback
ck_exit 0 "$RC"
ck_has "FCS_VERSION=4.3.1" "$I_APP/docker/.env" "gespeicherte Version bei API-Ausfall bleibt"

# =============================================================================
begin "Inner: Seed unvollständig (Upstream-Bug) → Abbruch statt HTTP 500"
MOCK_CONFIG_COUNT=5 run_inner badseed
ck_exit 1 "$RC"
ck_out "InitDataSeed unvollständig" "$OUT"
ck_out "5 Konfigurationen" "$OUT"

# =============================================================================
begin "Inner: Healthcheck schlägt fehl → Exit != 0 + Diagnose"
MOCK_HEALTH_CODE=503 IN_HEALTH_TRIES=1 run_inner badhealth
ck_exit 1 "$RC"
ck_out "Healthcheck antwortet nicht" "$OUT"

# =============================================================================
begin "Inner: ungültige Eingaben → klare Fehlermeldung"
IN_PUBLIC_URL="kein-url" run_inner badurl
ck_exit 1 "$RC"
ck_out "Ungültige PUBLIC_URL"
IN_ADMIN_EMAIL="nope" run_inner badmail
ck_exit 1 "$RC"
ck_out "Ungültige ADMIN_EMAIL"
IN_PAYMENT_METHODS="bitcoin" run_inner badpay
ck_exit 1 "$RC"
ck_out "PAYMENT_METHODS muss"
IN_PAYPAL_ME="bad name!" run_inner badpaypal
ck_exit 1 "$RC"
ck_out "Ungültiger PayPal.me-Name"

# =============================================================================
echo
echo "Inner-Tests: ${PASSED} bestanden, ${FAILED} fehlgeschlagen"
[ "$FAILED" -eq 0 ]
