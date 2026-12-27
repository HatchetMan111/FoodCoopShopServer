#!/usr/bin/env bash
# =============================================================================
#  FoodCoopShop – In-Container-Setup (läuft im LXC, nicht auf dem Proxmox-Host)
#  FOODCOOPSHOP-INNER-VERSION 1
#
#  Deployt das offizielle Production-Docker-Setup
#  (github.com/foodcoopshop/foodcoopshop-docker) als Hofladen:
#    nginx + app (PHP 8.5, FoodCoopShop-Release) + MySQL 8.4 + Cron + Backup
#  Plus Hofladen-Konfiguration: de_DE, deutsche Steuern, Selbstbedienungsmodus
#  (Code39-Barcode), Abholtag-Wahl, Guthaben/Überweisung, optionaler
#  PayPal.me-Link und SMTP.
# =============================================================================
set -Eeuo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export DEBIAN_FRONTEND=noninteractive
export LANG="${LANG:-C.UTF-8}"
export LC_ALL="${LC_ALL:-C.UTF-8}"

APP_DIR="${APP_DIR:-/opt/foodcoopshop}"
DOCKER_DIR="${APP_DIR}/docker"
COMPOSE_PROJECT="${COMPOSE_PROJECT:-foodcoopshop}"
SERVICE_NAME="${SERVICE_NAME:-foodcoopshop}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
DOCKER_CONFIG_DIR="${DOCKER_CONFIG_DIR:-/etc/docker}"
FCS_PORT="${APP_PORT:-${FCS_PORT:-8080}}"
PUBLIC_URL="${PUBLIC_URL:-}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@hofladen.local}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"
PAYPAL_ME="${PAYPAL_ME:-}"
PAYMENT_METHODS="${PAYMENT_METHODS:-cashless}"
SMTP_HOST="${SMTP_HOST:-}"
SMTP_PORT="${SMTP_PORT:-}"
SMTP_USER="${SMTP_USER:-}"
SMTP_PASS="${SMTP_PASS:-}"
SMTP_FROM="${SMTP_FROM:-}"
TZ_VALUE="${TZ_VALUE:-Europe/Berlin}"
UPDATE="${UPDATE:-0}"
BACKUP_DIR="${BACKUP_DIR:-/var/backups/foodcoopshop-backup}"
DEFAULT_FCS_VERSION="4.3.1"
HEALTH_TRIES="${HEALTH_TRIES:-120}"
HEALTH_SLEEP="${HEALTH_SLEEP:-2}"
UPSTREAM_DOCKER_REPO="${UPSTREAM_DOCKER_REPO:-https://github.com/foodcoopshop/foodcoopshop-docker.git}"
UPSTREAM_RELEASE_API="${UPSTREAM_RELEASE_API:-https://api.github.com/repos/foodcoopshop/foodcoopshop/releases/latest}"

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
  [[ "$FCS_PORT" =~ ^[0-9]+$ ]] && (( FCS_PORT >= 1024 && FCS_PORT <= 65535 )) \
    || die "Ungültiger Port: $FCS_PORT (1024–65535)"
  [[ -n "$PUBLIC_URL" ]] || die "PUBLIC_URL fehlt"
  [[ "$PUBLIC_URL" =~ ^https?://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] \
    || die "Ungültige PUBLIC_URL: $PUBLIC_URL (erwartet z. B. http://10.0.0.5:8080)"
  [[ "$ADMIN_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] \
    || die "Ungültige ADMIN_EMAIL: $ADMIN_EMAIL"
  case "$PAYMENT_METHODS" in
    cashless|cash|both) ;;
    *) die "PAYMENT_METHODS muss cashless, cash oder both sein (ist: $PAYMENT_METHODS)" ;;
  esac
  if [[ -n "$PAYPAL_ME" ]]; then
    [[ "$PAYPAL_ME" =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die "Ungültiger PayPal.me-Name: $PAYPAL_ME"
  fi
  if [[ -n "$SMTP_HOST" ]]; then
    [[ "$SMTP_HOST" =~ ^(ssl://|tls://)?[A-Za-z0-9.-]+$ ]] || die "Ungültiger SMTP_HOST: $SMTP_HOST"
  fi
  if [[ -n "$SMTP_PORT" ]]; then
    [[ "$SMTP_PORT" =~ ^[0-9]+$ ]] && (( SMTP_PORT >= 1 && SMTP_PORT <= 65535 )) \
      || die "Ungültiger SMTP_PORT: $SMTP_PORT"
  fi
  SMTP_FROM="${SMTP_FROM:-hofladen@hofladen.invalid}"
  [[ "$SMTP_FROM" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "Ungültige SMTP_FROM-Adresse: $SMTP_FROM"
  if [[ -n "$SMTP_USER" ]]; then
    [[ "$SMTP_USER" =~ ^[A-Za-z0-9._%+@-]+$ ]] || die "Ungültiger SMTP_USER: $SMTP_USER"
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
  mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d
  curl -fsSL --retry 3 --retry-delay 2 -o /etc/apt/keyrings/docker.asc \
    https://download.docker.com/linux/debian/gpg \
    || die "Docker-GPG-Key nicht ladbar"
  chmod a+r /etc/apt/keyrings/docker.asc
  local codename arch
  codename="$(awk -F= '/^VERSION_CODENAME=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release 2>/dev/null || true)"
  codename="${codename:-trixie}"
  arch="$(dpkg --print-architecture 2>/dev/null || echo amd64)"
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian %s stable\n' \
    "$arch" "$codename" > /etc/apt/sources.list.d/docker.list
  apt_install docker-ce docker-ce-cli containerd.io docker-compose-plugin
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
  # Log-Rotation, damit kleine CT-Platten nicht volllaufen (nur wenn keine daemon.json existiert).
  if [ ! -f "${DOCKER_CONFIG_DIR}/daemon.json" ]; then
    mkdir -p "${DOCKER_CONFIG_DIR}"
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
  ( cd "$DOCKER_DIR" && docker compose -p "$COMPOSE_PROJECT" \
      -f docker-compose.yml -f docker-compose.override.yml "$@" )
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

fetch_latest_version() {
  local tag=""
  tag=$(curl -fsSL --retry 3 --retry-delay 2 --max-time 20 "$UPSTREAM_RELEASE_API" 2>/dev/null \
    | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([0-9][0-9.]*\)".*/\1/p' | head -n1 || true)
  if [[ "$tag" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    printf '%s\n' "$tag"
  else
    return 1
  fi
}

save_runtime_files() { # ZIELVERZEICHNIS
  local tmp="$1" f
  mkdir -p "$tmp/config" "$tmp/secrets"
  for f in config/custom_config.php config/credentials.php .env docker-compose.override.yml install.env admin.credentials; do
    [ -f "$DOCKER_DIR/$f" ] && cp -p "$DOCKER_DIR/$f" "$tmp/$f"
  done
  # admin.credentials liegt außerhalb des Docker-Repos
  [ -f "$APP_DIR/admin.credentials" ] && cp -p "$APP_DIR/admin.credentials" "$tmp/admin.credentials"
  if [ -d "$DOCKER_DIR/secrets" ]; then
    cp -p "$DOCKER_DIR"/secrets/*.txt "$tmp/secrets/" 2>/dev/null || true
  fi
  return 0
}

restore_runtime_files() { # QUELLE
  local tmp="$1" f
  for f in config/custom_config.php config/credentials.php .env docker-compose.override.yml install.env; do
    [ -f "$tmp/$f" ] && cp -p "$tmp/$f" "$DOCKER_DIR/$f"
  done
  [ -f "$tmp/admin.credentials" ] && cp -p "$tmp/admin.credentials" "$APP_DIR/admin.credentials"
  if [ -d "$tmp/secrets" ]; then
    cp -p "$tmp"/secrets/*.txt "$DOCKER_DIR/secrets/" 2>/dev/null || true
  fi
  return 0
}

ensure_repo() {
  local attempt tmp
  if [ -d "$DOCKER_DIR/.git" ]; then
    tmp="$(mktemp -d)"
    save_runtime_files "$tmp"
    for attempt in 1 2 3; do
      if git -C "$DOCKER_DIR" fetch --depth 1 origin main; then
        break
      fi
      [ "$attempt" -lt 3 ] && sleep 4
    done
    git -C "$DOCKER_DIR" reset --hard FETCH_HEAD || die "git reset im Docker-Repo fehlgeschlagen"
    restore_runtime_files "$tmp"
    rm -rf "$tmp"
    ok "Upstream-Docker-Repo aktualisiert"
  else
    mkdir -p "$APP_DIR"
    for attempt in 1 2 3; do
      if git clone --depth 1 --branch main "$UPSTREAM_DOCKER_REPO" "$DOCKER_DIR"; then
        break
      fi
      warn "git clone fehlgeschlagen (Versuch ${attempt}/3)"
      rm -rf "$DOCKER_DIR"
      [ "$attempt" -lt 3 ] && sleep 4
    done
    [ -d "$DOCKER_DIR/.git" ] || die "Konnte foodcoopshop-docker nicht klonen"
    ok "Upstream-Docker-Repo geklont"
  fi

  mkdir -p "$DOCKER_DIR/secrets" "$DOCKER_DIR/fcs_data/webroot_files" "$DOCKER_DIR/fcs_data/files_private" "$BACKUP_DIR"
  chmod +x "$DOCKER_DIR/entrypoints/foodcoopshop-cron.sh" 2>/dev/null || true

  # DB-Platzhalter im Compose-File ersetzen (Reihenfolge: längster Platzhalter zuerst).
  sed -i \
    -e 's/YOURDBUSER/foodcoopshop/g' \
    -e 's/YOURDBHOST/foodcoopshop-db/g' \
    -e 's/YOURDB/foodcoopshop/g' \
    "$DOCKER_DIR/docker-compose.yml"
  if grep -n 'YOURDB' "$DOCKER_DIR/docker-compose.yml" >/dev/null; then
    die "DB-Platzhalter in docker-compose.yml nicht vollständig ersetzt"
  fi
  grep -F 'foodcoopshop' "$DOCKER_DIR/docker-compose.yml" >/dev/null \
    || die "docker-compose.yml sieht nicht wie das FoodCoopShop-Docker-Repo aus"

  # Projekt-Port veröffentlichen (Upstream hat keinen Port-Mapping; Reverse-Proxy gedacht).
  cat > "$DOCKER_DIR/docker-compose.override.yml" <<EOF
# Von FoodCoopShopServer erzeugt: Web-Port im LAN veröffentlichen.
services:
  foodcoopshop-nginx:
    ports:
      - "${FCS_PORT}:80"
EOF
  chmod 644 "$DOCKER_DIR/docker-compose.override.yml"

  # .env: Versionen + Port pflegen, übrige Zeilen erhalten.
  if [ ! -f "$DOCKER_DIR/.env" ]; then
    cp "$DOCKER_DIR/.env.example" "$DOCKER_DIR/.env"
  fi
  set_env_value "$DOCKER_DIR/.env" "FCS_PORT" "$FCS_PORT"
  if [ -f "$DOCKER_DIR/.env.example" ]; then
    local ex_backup
    ex_backup="$( get_env_value "$DOCKER_DIR/.env.example" "BACKUP_VERSION" )"
    [ -n "$ex_backup" ] && set_env_value "$DOCKER_DIR/.env" "BACKUP_VERSION" "$ex_backup"
  fi
  ok "Compose-Datei, Override und .env vorbereitet"
}

ensure_secrets() {
  local f val
  for f in mysql_rootpass mysql_fcsdbpass cakephp_salt cakephp_cookiekey email_pass; do
    local path="$DOCKER_DIR/secrets/${f}.txt"
    val=""
    if [ -f "$path" ]; then val="$(cat "$path" 2>/dev/null || true)"; fi
    if [ -z "$(printf '%s' "$val" | tr -d '[:space:]')" ] || printf '%s\n' "$val" | grep -Eq '^YOUR[A-Z]*$'; then
      case "$f" in
        mysql_rootpass|mysql_fcsdbpass) val="$(openssl rand -hex 24)" ;;
        cakephp_salt|cakephp_cookiekey) val="$(openssl rand -hex 32)" ;;
        email_pass)
          if [ -n "$SMTP_PASS" ]; then val="$SMTP_PASS"; else val="$(openssl rand -hex 16)"; fi ;;
      esac
      printf '%s\n' "$val" > "$path"
      chmod 644 "$path"
      ok "Secret ${f} erzeugt"
    fi
  done
  # docker compose secrets: lesbar für PHP-FPM (uid 1000) und MySQL-Entrypoint
  chmod 644 "$DOCKER_DIR"/secrets/*.txt 2>/dev/null || true
}

write_custom_config() {
  local cfg="$DOCKER_DIR/config/custom_config.php"
  # Bei Update bestehende Konfiguration erhalten; bei Erstinstallation auch das
  # mitgelieferte Upstream-Template überschreiben.
  if [ "$UPDATE" = "1" ] && [ -f "$cfg" ]; then
    return 0
  fi
  local payment_php
  case "$PAYMENT_METHODS" in
    cashless) payment_php="'cashless'" ;;
    cash)     payment_php="'cash'" ;;
    both)     payment_php="'cashless', 'cash'" ;;
  esac

  local smtp_host_cfg smtp_port_cfg smtp_user_cfg smtp_from_cfg smtp_tls
  if [ -n "$SMTP_HOST" ]; then
    smtp_host_cfg="$SMTP_HOST"
    smtp_port_cfg="${SMTP_PORT:-465}"
    case "$SMTP_HOST" in
      ssl://*|tls://*) smtp_tls="false" ;;
      *) if [ "$smtp_port_cfg" = "465" ]; then smtp_host_cfg="ssl://${SMTP_HOST}"; smtp_tls="false"; else smtp_tls="true"; fi ;;
    esac
    smtp_user_cfg="${SMTP_USER:-}"
    smtp_from_cfg="${SMTP_FROM}"
  else
    # Kein SMTP konfiguriert: unschädlicher Platzhalter (Mails schlagen fehl, App läuft).
    smtp_host_cfg="ssl://smtp.invalid"
    smtp_port_cfg="465"
    smtp_user_cfg=""
    smtp_from_cfg="$SMTP_FROM"
    smtp_tls="false"
  fi

  cat > "$cfg" <<EOF
<?php
declare(strict_types=1);

/**
 * FoodCoopShop – Hofladen-Konfiguration
 * Erzeugt vom FoodCoopShopServer-Installer. Bei "--update" erhalten.
 * SMTP-, Bank- und PayPal-Daten hier anpassen und danach:
 *   docker compose -p foodcoopshop restart foodcoopshop-app foodcoopshop-cron
 */
return [
    'debug' => false,
    'EmailTransport' => [
        'default' => [
            'className' => 'Smtp',
            'host' => '${smtp_host_cfg}',
            'port' => ${smtp_port_cfg},
            'timeout' => 30,
            'username' => '${smtp_user_cfg}',
            'password' => trim(file_get_contents('/run/secrets/email_pass')),
            'tls' => ${smtp_tls},
        ],
    ],
    'Email' => [
        'default' => [
            'transport' => 'default',
            'from' => ['${smtp_from_cfg}' => 'Hofladen'],
            'charset' => 'utf-8',
            'headerCharset' => 'utf-8',
        ],
        'debug' => [
            'transport' => 'debug',
            'from' => ['${smtp_from_cfg}' => 'Hofladen'],
            'charset' => 'utf-8',
            'headerCharset' => 'utf-8',
        ],
    ],
    'Datasources' => [
        'default' => [
            'host' => 'foodcoopshop-db',
            'username' => 'foodcoopshop',
            'password' => trim(file_get_contents('/run/secrets/mysql_fcsdbpass')),
            'database' => 'foodcoopshop',
        ],
    ],
    'Security' => [
        'salt' => trim(file_get_contents('/run/secrets/cakephp_salt')),
        'cookieKey' => trim(file_get_contents('/run/secrets/cakephp_cookiekey')),
    ],
    'Cache' => [
        'default' => [
            'path' => '/tmp',
            'prefix' => 'hofladen_default_',
        ],
        'short' => [
            'path' => '/tmp',
            'prefix' => 'hofladen_short_',
        ],
        '_cake_translations_' => [
            'path' => '/tmp/persistent/',
            'prefix' => 'hofladen_translations_',
        ],
        '_cake_model_' => [
            'path' => '/tmp/models/',
            'prefix' => 'hofladen_model_',
        ],
    ],
    'App' => [
        'fullBaseUrl' => '${PUBLIC_URL}',
    ],
    'app' => [
        'discourseSsoEnabled' => false,
        'discourseSsoSecret' => '',
        'emailOrderReminderEnabled' => false,
        'paymentMethods' => [${payment_php}],
        'paypalMeUsername' => '${PAYPAL_ME}',
    ],
];
EOF
  chmod 644 "$cfg"
  ok "config/custom_config.php erzeugt"
}

write_credentials_config() {
  local cfg="$DOCKER_DIR/config/credentials.php"
  if [ "$UPDATE" = "1" ] && [ -f "$cfg" ]; then
    return 0
  fi
  local smtp_host_cfg smtp_port_cfg smtp_user_cfg smtp_tls
  if [ -n "$SMTP_HOST" ]; then
    smtp_host_cfg="$SMTP_HOST"
    smtp_port_cfg="${SMTP_PORT:-465}"
    case "$SMTP_HOST" in
      ssl://*|tls://*) smtp_tls="false" ;;
      *) if [ "$smtp_port_cfg" = "465" ]; then smtp_host_cfg="ssl://${SMTP_HOST}"; smtp_tls="false"; else smtp_tls="true"; fi ;;
    esac
    smtp_user_cfg="${SMTP_USER:-}"
  else
    smtp_host_cfg="ssl://smtp.invalid"
    smtp_port_cfg="465"
    smtp_user_cfg=""
    smtp_tls="false"
  fi
  cat > "$cfg" <<EOF
<?php
declare(strict_types=1);

/**
 * FoodCoopShop – Credentials (vom FoodCoopShopServer-Installer erzeugt)
 */
return [
    'app' => [
        'emailErrorLoggingEnabled' => false,
        'debugEmail' => '${ADMIN_EMAIL}',
        'hostingEmail' => '${ADMIN_EMAIL}',
    ],
    'EmailTransport' => [
        'debug' => [
            'className' => 'Smtp',
            'host' => '${smtp_host_cfg}',
            'port' => ${smtp_port_cfg},
            'timeout' => 30,
            'username' => '${smtp_user_cfg}',
            'password' => trim(file_get_contents('/run/secrets/email_pass')),
            'tls' => ${smtp_tls},
        ],
    ],
    'Email' => [
        'debug' => [
            'transport' => 'debug',
            'from' => ['${SMTP_FROM}' => 'Hofladen'],
            'charset' => 'utf-8',
            'headerCharset' => 'utf-8',
        ],
    ],
];
EOF
  chmod 644 "$cfg"
  ok "config/credentials.php erzeugt"
}

write_install_env() {
  local envf="$DOCKER_DIR/install.env" auto="$1"
  if [ "$UPDATE" = "1" ] && [ -f "$envf" ]; then
    # Nur die Auto-URL-Markierung aktualisieren; übrige Werte erhalten.
    set_env_value "$envf" "FCS_PUBLIC_URL_AUTO" "$auto"
    return 0
  fi
  cat > "$envf" <<EOF
FCS_PUBLIC_URL=${PUBLIC_URL}
FCS_PUBLIC_URL_AUTO=${auto}
FCS_PORT=${FCS_PORT}
FCS_ADMIN_EMAIL=${ADMIN_EMAIL}
FCS_PAYMENT_METHODS=${PAYMENT_METHODS}
FCS_PAYPAL_ME=${PAYPAL_ME}
EOF
  chmod 600 "$envf"
}

maybe_update_auto_url() { # AUTO_FLAG (nur bei Update: fullBaseUrl auf übergebene URL setzen)
  local auto="$1" cfg="$DOCKER_DIR/config/custom_config.php"
  [ "$UPDATE" = "1" ] || return 0
  [ -f "$cfg" ] || return 0
  sed -i -E "s|^([[:space:]]*)'fullBaseUrl' => '[^']*',|\1'fullBaseUrl' => '${PUBLIC_URL}',|" "$cfg"
  grep -F "'fullBaseUrl' => '${PUBLIC_URL}'" "$cfg" >/dev/null || warn "fullBaseUrl konnte nicht aktualisiert werden"
}

db_query() { # SQL
  printf '%s\n' "$1" | compose exec -T foodcoopshop-db sh -c \
    'MYSQL_PWD="$(cat /run/secrets/mysql_rootpass)" exec mysql -uroot -N -B foodcoopshop'
}

wait_db() {
  local i
  for ((i = 1; i <= 120; i++)); do
    if db_query "SELECT 1" >/dev/null 2>&1; then
      return 0
    fi
    sleep 2
  done
  return 1
}

wait_app_code() { # [ERWARTETE_VERSION]
  local want="${1:-}" i ver
  for ((i = 1; i <= 90; i++)); do
    ver=$(compose exec -T foodcoopshop-app cat /app/.fcs_version 2>/dev/null | tr -d '\r\n' || true)
    if [ -n "$ver" ] && { [ -z "$want" ] || [ "$ver" = "$want" ]; }; then
      return 0
    fi
    sleep 2
  done
  return 1
}

create_admin() {
  local credf="$APP_DIR/admin.credentials"
  if [ "$UPDATE" = "1" ] && [ -f "$credf" ]; then
    info "Bestehende Admin-Zugangsdaten werden beibehalten ($credf)"
    return 0
  fi
  local admins email_count hash sql
  admins=$(db_query "SELECT COUNT(*) FROM fcs_customer WHERE id_default_group = 5;" | tr -d '[:space:]' || true)
  if [ "${admins:-0}" != "0" ] && [ "$UPDATE" = "1" ]; then
    info "Superadmin existiert bereits – keine Änderung"
    return 0
  fi

  [ -n "$ADMIN_PASSWORD" ] || ADMIN_PASSWORD="$(openssl rand -hex 8)"
  hash=$(printf '%s' "$ADMIN_PASSWORD" | compose exec -T foodcoopshop-app php -r \
    'echo password_hash(stream_get_contents(STDIN), PASSWORD_BCRYPT);' 2>/dev/null | tr -d '\r\n' || true)
  [[ "$hash" =~ ^\$2[aby]\$ ]] || die "Passwort-Hash konnte nicht erzeugt werden (PHP im App-Container)"

  email_count=$(db_query "SELECT COUNT(*) FROM fcs_customer WHERE email = '${ADMIN_EMAIL}';" | tr -d '[:space:]' || true)
  if [ "${email_count:-0}" != "0" ]; then
    sql="UPDATE fcs_customer SET id_default_group = 5, active = 1, passwd = '${hash}' WHERE email = '${ADMIN_EMAIL}';"
  else
    sql="INSERT INTO fcs_customer (id_default_group, firstname, lastname, email, passwd, active, terms_of_use_accepted_date) VALUES (5, 'Hofladen', 'Admin', '${ADMIN_EMAIL}', '${hash}', 1, CURDATE());"
  fi
  db_query "$sql" || die "Superadmin konnte nicht angelegt werden"

  cat > "$credf" <<EOF
ADMIN_EMAIL=${ADMIN_EMAIL}
ADMIN_PASSWORD=${ADMIN_PASSWORD}
EOF
  chmod 600 "$credf"
  ok "Superadmin angelegt: ${ADMIN_EMAIL}"
}

patch_upstream_seed() {
  # Workaround für Upstream-Bug in FoodCoopShop v4.3.1: In config/Seeds/InitDataSeed.php
  # steht am Ende des INSERT ein überzähliges Komma ("...3500),\n\";") → SQL-Syntaxfehler 1064.
  # Der Seed bricht ab, alle FCS_*-Konfigurationen fehlen und die Startseite liefert HTTP 500.
  # Der Patch ist idempotent und greift nur, wenn exakt dieses Muster vorhanden ist.
  local result
  result=$(compose exec -T foodcoopshop-app php -r '
    $f = "config/Seeds/InitDataSeed.php";
    if (!is_file($f)) { echo "missing"; exit(0); }
    $s = file_get_contents($f);
    if ($s === false) { echo "unreadable"; exit(0); }
    $n = preg_replace("/\\),(\s*\";)/", ");\$1", $s);
    if ($n === null) { echo "regex-error"; exit(0); }
    if ($n === $s) { echo "unchanged"; exit(0); }
    if (file_put_contents($f, $n) === false) { echo "write-failed"; exit(0); }
    echo "patched";
  ' 2>/dev/null | tr -d '[:space:]' || true)
  case "$result" in
    patched) info "Upstream-Seed-Fix angewendet (InitDataSeed.php, Release 4.3.1)" ;;
    unchanged|missing) ;;
    *) warn "Upstream-Seed-Fix nicht angewendet (${result:-keine Antwort}) – versuche es trotzdem" ;;
  esac
}

init_database_if_needed() { # FRESH_VERSION
  local fresh_version="$1" tables config_count
  tables=$(db_query "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='foodcoopshop' AND table_name='fcs_customer';" | tr -d '[:space:]' || true)
  if [ "${tables:-0}" = "0" ]; then
    info "Initialisiere Datenbank (de_DE, Migrationen, Seeds) – dauert 1–2 Minuten"
    patch_upstream_seed
    # --no-lock: Release-Code in /app gehört root; ohne das Flag scheitert der optionale
    # Schema-Dump-Lock (Permission denied) und die Migration bricht mit Exit 1 ab.
    compose exec -T -u application foodcoopshop-app bash bin/cake migrations migrate -p Queue --no-lock \
      || die "Queue-Migrationen fehlgeschlagen (Logs: docker compose logs foodcoopshop-app)"
    compose exec -T -u application foodcoopshop-app bash bin/cake migrations migrate --no-lock \
      || die "Datenbank-Migrationen fehlgeschlagen (Logs: docker compose logs foodcoopshop-app)"
    compose exec -T -u application foodcoopshop-app bash bin/cake seeds run InitDataSeed \
      || die "InitDataSeed fehlgeschlagen (Logs: docker compose logs foodcoopshop-app)"
    config_count=$(db_query "SELECT COUNT(*) FROM fcs_configuration;" | tr -d '[:space:]' || true)
    if [ "${config_count:-0}" -lt 40 ]; then
      compose exec -T foodcoopshop-app sh -c 'tail -n 40 /app/logs/cli-error.log' >&2 2>/dev/null || true
      die "InitDataSeed unvollständig (${config_count:-0} Konfigurationen) – Startseite würde mit HTTP 500 fehlschlagen"
    fi
    info "Importiere deutsche Steuersätze"
    compose exec -T -u application foodcoopshop-app bash bin/cake seeds run AddTaxesGermanySeed \
      || die "AddTaxesGermanySeed fehlgeschlagen"

    # Hofladen-Defaults (nur bei Erstinstallation; Admin kann alles in der UI ändern)
    info "Setze Hofladen-Defaults (Selbstbedienung, Abholtag-Wahl, APP-Name, Bankdaten leeren)"
    db_query "UPDATE fcs_configuration SET value = 'Hofladen' WHERE name = 'FCS_APP_NAME';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '${ADMIN_EMAIL}' WHERE name = 'FCS_APP_EMAIL';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '' WHERE name = 'FCS_APP_ADDRESS';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '1' WHERE name = 'FCS_SELF_SERVICE_MODE_FOR_STOCK_PRODUCTS_ENABLED';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '0' WHERE name = 'FCS_SELF_SERVICE_MODE_TEST_MODE_ENABLED';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '1' WHERE name = 'FCS_CUSTOMER_CAN_SELECT_PICKUP_DAY';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '0' WHERE name = 'FCS_FOODCOOPS_MAP_ENABLED';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '0' WHERE name = 'FCS_SHOW_FOODCOOPSHOP_BACKLINK';" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '' WHERE name IN ('FCS_BANK_ACCOUNT_IBAN', 'FCS_BANK_ACCOUNT_BIC', 'FCS_BANK_ACCOUNT_HOLDER', 'FCS_BANK_ACCOUNT_DATA');" >/dev/null || true
    # Foodcoop-spezifische Seed-Texte leeren (Hofladen-Betreiber setzt eigene Texte in der UI).
    db_query "UPDATE fcs_configuration SET value = '' WHERE name IN ('FCS_REGISTRATION_INFO_TEXT', 'FCS_RIGHT_INFO_BOX_HTML', 'FCS_DELIVERY_DETAILS_FOR_MANUFACTURERS');" >/dev/null || true
    db_query "UPDATE fcs_configuration SET value = '19,00' WHERE name = 'FCS_DEPOSIT_TAX_RATE';" >/dev/null || true
    ok "Datenbank initialisiert (FoodCoopShop ${fresh_version:-aktuell})"
  else
    info "Datenbank bereits vorhanden – überspringe Initialisierung"
  fi
  # Admin nur anlegen, wenn noch keiner existiert (oder unser Credential-File fehlt).
  create_admin
}

wait_http() { # PFAD REGEX
  local path="$1" pattern="$2" code="" i
  for ((i = 1; i <= HEALTH_TRIES; i++)); do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "http://127.0.0.1:${FCS_PORT}${path}" 2>/dev/null || true)
    if [[ "$code" =~ $pattern ]]; then
      echo "$code"
      return 0
    fi
    sleep "$HEALTH_SLEEP"
  done
  echo "${code:-000}"
  return 1
}

write_unit() {
  mkdir -p "$SYSTEMD_DIR"
  cat > "${SYSTEMD_DIR}/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=FoodCoopShop Hofladen (Docker Compose)
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=${DOCKER_DIR}
TimeoutStartSec=300
ExecStart=/usr/bin/docker compose -p ${COMPOSE_PROJECT} -f docker-compose.yml -f docker-compose.override.yml up -d --remove-orphans
ExecReload=/usr/bin/docker compose -p ${COMPOSE_PROJECT} -f docker-compose.yml -f docker-compose.override.yml up -d --remove-orphans
ExecStop=/usr/bin/docker compose -p ${COMPOSE_PROJECT} -f docker-compose.yml -f docker-compose.override.yml stop

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable "$SERVICE_NAME" >/dev/null 2>&1 || true
  ok "systemd-Unit ${SERVICE_NAME}.service geschrieben und aktiviert"
}

build_images() {
  local attempt
  info "Baue App-Image (FoodCoopShop ${FCS_VERSION}) – lädt Release-ZIP und PHP-8.5-Basis"
  for attempt in 1 2 3; do
    if compose build --pull foodcoopshop-app; then break; fi
    warn "App-Image-Build fehlgeschlagen (Versuch ${attempt}/3)"
    [ "$attempt" -lt 3 ] && sleep 4
  done
  compose config -q >/dev/null 2>&1 || die "docker compose config meldet Fehler"
  info "Baue Backup-Image"
  for attempt in 1 2 3; do
    if compose build foodcoopshop-backup; then break; fi
    warn "Backup-Image-Build fehlgeschlagen (Versuch ${attempt}/3)"
    [ "$attempt" -lt 3 ] && sleep 4
  done
  docker image inspect "foodcoopshop:${FCS_VERSION}" >/dev/null 2>&1 \
    || die "App-Image foodcoopshop:${FCS_VERSION} fehlt nach Build"
  ok "Images gebaut"
}

fresh_install() {
  info "Erstinstallation FoodCoopShop ${FCS_VERSION}"
  docker network inspect proxy >/dev/null 2>&1 || docker network create proxy >/dev/null
  build_images

  info "Starte MySQL"
  compose up -d foodcoopshop-db
  wait_db || { compose logs --tail 80 foodcoopshop-db >&2 || true; die "MySQL wurde nicht rechtzeitig bereit"; }
  ok "MySQL bereit"

  info "Starte App-Container"
  compose up -d foodcoopshop-app
  wait_app_code "$FCS_VERSION" || { compose logs --tail 80 foodcoopshop-app >&2 || true; die "App-Code wurde nicht bereit"; }
  ok "App-Container läuft"

  init_database_if_needed "$FCS_VERSION"

  compose up -d foodcoopshop-cron foodcoopshop-backup foodcoopshop-nginx
  ok "Cron, Backup und nginx gestartet"
}

update_install() {
  info "Update FoodCoopShop auf ${FCS_VERSION} (Daten, Konfiguration und Secrets bleiben erhalten)"
  docker network inspect proxy >/dev/null 2>&1 || docker network create proxy >/dev/null
  # Sicherheitsbackup, falls der Backup-Container läuft (Fehler blockieren das Update nicht).
  if [ -n "$(compose ps --status running -q foodcoopshop-backup 2>/dev/null || true)" ]; then
    info "Erstelle manuelles Backup vor dem Update"
    compose exec -T foodcoopshop-backup sh /backup-script.sh >/dev/null 2>&1 || warn "Manuelles Backup fehlgeschlagen – mache weiter"
  fi
  build_images
  compose stop foodcoopshop-cron >/dev/null 2>&1 || true
  compose up -d foodcoopshop-app
  wait_app_code "$FCS_VERSION" || { compose logs --tail 80 foodcoopshop-app >&2 || true; die "Neuer App-Code wurde nicht bereit"; }
  info "Führe Datenbank-Migrationen aus"
  compose exec -T -u application foodcoopshop-app bash bin/cake migrations migrate --no-lock \
    || die "Migrationen fehlgeschlagen"
  compose exec -T -u application foodcoopshop-app bash bin/cake migrations migrate -p Queue --no-lock \
    || die "Queue-Migrationen fehlgeschlagen"
  compose exec -T -u application foodcoopshop-app bash bin/cake schema_cache clear >/dev/null 2>&1 || true
  compose exec -T -u application foodcoopshop-app bash bin/cake cache clear_all >/dev/null 2>&1 || true
  compose up -d foodcoopshop-cron foodcoopshop-backup foodcoopshop-nginx
  # Falls die DB (wider Erwarten) leer ist, initialisieren.
  init_database_if_needed "$FCS_VERSION"
  ok "Update abgeschlossen"
}

main() {
  local auto="0" latest="" saved_version=""
  validate_inputs
  if [ -n "${PUBLIC_URL_AUTO:-}" ]; then
    auto="$PUBLIC_URL_AUTO"
  else
    auto="1"
  fi
  info "FoodCoopShop-Setup startet (Update=${UPDATE}, Port=${FCS_PORT}, URL=${PUBLIC_URL})"
  if command -v timedatectl >/dev/null 2>&1; then
    timedatectl set-timezone "$TZ_VALUE" >/dev/null 2>&1 || true
  fi
  apt_install ca-certificates curl gnupg openssl git jq
  install_docker
  start_docker
  configure_docker_logging

  if [ "$UPDATE" = "1" ] && [ -f "$DOCKER_DIR/.env" ]; then
    saved_version=$(get_env_value "$DOCKER_DIR/.env" "FCS_VERSION")
  fi
  latest=$(fetch_latest_version || true)
  if [ -n "$latest" ]; then
    FCS_VERSION="$latest"
  elif [ -n "$saved_version" ]; then
    FCS_VERSION="$saved_version"
  else
    FCS_VERSION="$DEFAULT_FCS_VERSION"
  fi
  info "Zielversion: FoodCoopShop ${FCS_VERSION}"

  ensure_repo
  set_env_value "$DOCKER_DIR/.env" "FCS_VERSION" "$FCS_VERSION"
  ensure_secrets
  write_custom_config
  write_credentials_config
  maybe_update_auto_url "$auto"
  write_install_env "$auto"

  if [ "$UPDATE" = "1" ]; then
    update_install
  else
    fresh_install
  fi

  write_unit
  systemctl restart "$SERVICE_NAME" || die "systemd-Unit ${SERVICE_NAME} ließ sich nicht starten"
  # Nach Restart: Stack und HTTP prüfen
  compose up -d >/dev/null 2>&1 || true
  local code
  code=$(wait_http "/healthcheck" '^200$') || { compose ps -a >&2 || true; compose logs --tail 60 >&2 || true; die "Healthcheck antwortet nicht (HTTP ${code})"; }
  code=$(wait_http "/" '^(200|301|302|303|307|308)$') || { compose ps -a >&2 || true; die "Startseite antwortet nicht (HTTP ${code})"; }
  ok "Web-UI erreichbar unter ${PUBLIC_URL}/ (HTTP ${code})"
  echo
  ok "Setup abgeschlossen: FoodCoopShop ${FCS_VERSION} läuft (Port ${FCS_PORT})"
}

main "$@"
