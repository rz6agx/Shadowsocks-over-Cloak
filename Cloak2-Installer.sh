#!/usr/bin/env bash
#
# Cloak2-Installer.sh
#
# Installs Shadowsocks (shadowsocks-libev) behind Cloak on Debian/Ubuntu.
# Cloak listens on 443/tcp, Shadowsocks listens on 127.0.0.1:8388 only.
#
# Usage: sudo bash Cloak2-Installer.sh [options]
# Run with --help for the full list of options.

set -Eeuo pipefail
umask 077

# ---------------------------------------------------------------------------
# Defaults / configuration
# ---------------------------------------------------------------------------

SNI="${SNI:-microsoft.com}"
PORT="${PORT:-443}"
SS_PORT="${SS_PORT:-8388}"
METHOD="${METHOD:-aes-128-gcm}"
CLOAK_VERSION="${CLOAK_VERSION:-}"
SERVER_IP="${SERVER_IP:-}"
SS_PASSWORD="${SS_PASSWORD:-}"

PUBLIC_KEY=""
PRIVATE_KEY=""
ADMIN_UID=""
CLIENT_UID=""
CLIENT_LINK=""
OLD_DB_PATH=""

CLOAK_FALLBACK_VERSION="2.12.0"

FORCE=0
UPDATE_CLOAK=0
UNINSTALL=0
PURGE=0
DO_UPGRADE=0
SKIP_SNI_CHECK=0
ASSUME_YES=0
FORCE_UNSUPPORTED=0

ARCH=""
TMP_DIR=""
TMP_BIN=""
BACKUP_DIR=""
HAD_INSTALL=0
SS_WAS_ACTIVE=0

CLOAK_CONFIG_DIR="/etc/cloak"
CLOAK_CONFIG="${CLOAK_CONFIG_DIR}/config.json"
CLOAK_DB_DIR="/var/lib/cloak"
CLOAK_DB="${CLOAK_DB_DIR}/userinfo.db"
CLOAK_BIN="/usr/local/bin/ck-server"
CLOAK_UNIT="/etc/systemd/system/cloak.service"
CLIENT_INFO="${CLOAK_CONFIG_DIR}/client-info.txt"

SS_CONFIG_DIR="/etc/shadowsocks-libev"
SS_CONFIG="${SS_CONFIG_DIR}/config.json"

BACKUP_ROOT="/var/backups/shadowsocks-cloak"

# ---------------------------------------------------------------------------
# Logging / helpers
# ---------------------------------------------------------------------------

log() {
  printf '[+] %s\n' "$*"
}

warn() {
  printf '[!] %s\n' "$*" >&2
}

die() {
  printf '[x] %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [[ -n "${TMP_DIR}" && -d "${TMP_DIR}" ]]; then
    rm -rf -- "${TMP_DIR}"
  fi
}

trap cleanup EXIT

usage() {
  cat <<'EOF'
Usage: sudo bash Cloak2-Installer.sh [options]

Options:
  --force                Reinstall and rotate keys/passwords/UIDs.
                         Existing configuration and database are backed up.
  --update-cloak         Update only the Cloak binary, keeping keys and config.
  --uninstall            Stop services and remove Cloak files.
  --purge                With --uninstall: also purge the shadowsocks-libev package.
  --upgrade              Run "apt-get upgrade" before installation.
  --skip-sni-check       Skip the RedirAddr/SNI reachability check.
  --cloak-version VER    Use a specific Cloak version (for example 2.12.0).
  --force-unsupported    Continue on an OS/version that is not in the tested list.
  --yes                  Do not ask for confirmation (useful for --uninstall).
  -h, --help             Show this help.

Environment variables:
  SNI           Domain used as RedirAddr/ServerName (default: microsoft.com)
  PORT          Public Cloak port (default: 443)
  SS_PORT       Local Shadowsocks port (default: 8388, loopback only)
  METHOD        Shadowsocks method (default: aes-128-gcm)
  CLOAK_VERSION Cloak version override (same as --cloak-version)
  SS_PASSWORD   Shadowsocks password override (default: random hex)
  SERVER_IP     Public IPv4 address override (default: auto-detect)

Examples:
  sudo bash Cloak2-Installer.sh
  sudo bash Cloak2-Installer.sh --force
  sudo bash Cloak2-Installer.sh --update-cloak
  sudo bash Cloak2-Installer.sh --uninstall --yes
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      --force)
        FORCE=1
        shift
        ;;
      --update-cloak)
        UPDATE_CLOAK=1
        shift
        ;;
      --uninstall)
        UNINSTALL=1
        shift
        ;;
      --purge)
        PURGE=1
        shift
        ;;
      --upgrade)
        DO_UPGRADE=1
        shift
        ;;
      --skip-sni-check)
        SKIP_SNI_CHECK=1
        shift
        ;;
      --cloak-version)
        (($# >= 2)) || die "--cloak-version requires a version argument"
        CLOAK_VERSION="${2#v}"
        shift 2
        ;;
      --cloak-version=*)
        CLOAK_VERSION="${1#*=}"
        CLOAK_VERSION="${CLOAK_VERSION#v}"
        shift
        ;;
      --force-unsupported)
        FORCE_UNSUPPORTED=1
        shift
        ;;
      --yes)
        ASSUME_YES=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help)"
        ;;
    esac
  done

  if ((FORCE == 1 && UPDATE_CLOAK == 1)); then
    die "--force and --update-cloak are mutually exclusive"
  fi
  if ((UNINSTALL == 1 && (FORCE == 1 || UPDATE_CLOAK == 1))); then
    die "--uninstall cannot be combined with --force or --update-cloak"
  fi
  if ((PURGE == 1 && UNINSTALL == 0)); then
    die "--purge must be used together with --uninstall"
  fi
}

require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "This script must be run as root (use sudo)"
}

require_systemd() {
  [[ -d /run/systemd/system ]] || die "systemd is required, but /run/systemd/system is missing"
}

detect_os() {
  [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release"
  # shellcheck disable=SC1091
  . /etc/os-release

  local os_id="${ID:-}"
  local os_version="${VERSION_ID:-}"

  case "${os_id}" in
    debian|ubuntu) ;;
    *)
      if ((FORCE_UNSUPPORTED == 1)); then
        warn "Unsupported OS '${os_id}'; continuing because --force-unsupported is set"
      else
        die "Unsupported OS '${os_id}'. Supported: Debian 12/13, Ubuntu 24.04/26.04"
      fi
      ;;
  esac

  case "${os_id}:${os_version}" in
    debian:12|debian:13|ubuntu:24.04|ubuntu:26.04) ;;
    *)
      if ((FORCE_UNSUPPORTED == 1)); then
        warn "Unsupported OS version '${os_id} ${os_version}'; continuing anyway"
      else
        die "Unsupported OS version '${os_id} ${os_version}'. Use --force-unsupported to override"
      fi
      ;;
  esac

  log "Detected ${PRETTY_NAME:-${os_id} ${os_version}}"
}

detect_arch() {
  case "$(uname -m)" in
    x86_64|amd64)
      ARCH="amd64"
      ;;
    aarch64|arm64)
      ARCH="arm64"
      ;;
    armv7l|armv6l|arm)
      ARCH="arm"
      ;;
    i386|i686|x86)
      ARCH="386"
      ;;
    *)
      die "Unsupported architecture: $(uname -m)"
      ;;
  esac

  log "Detected architecture: $(uname -m) (Cloak build: ${ARCH})"
}

validate_settings() {
  [[ ${SNI} =~ ^[A-Za-z0-9.-]+$ ]] || die "Invalid SNI/RedirAddr: ${SNI}"
  [[ ${SNI} != .* && ${SNI} != *. && ${SNI} != *..* ]] || die "Invalid SNI/RedirAddr: ${SNI}"

  [[ ${METHOD} =~ ^[a-z0-9-]+$ ]] || die "Invalid Shadowsocks method: ${METHOD}"

  [[ ${PORT} =~ ^[0-9]+$ ]] || die "PORT must be numeric"
  [[ ${SS_PORT} =~ ^[0-9]+$ ]] || die "SS_PORT must be numeric"

  if ((PORT < 1 || PORT > 65535)); then
    die "PORT must be between 1 and 65535"
  fi
  if ((SS_PORT < 1 || SS_PORT > 65535)); then
    die "SS_PORT must be between 1 and 65535"
  fi
  if ((PORT == SS_PORT)); then
    die "PORT and SS_PORT must be different"
  fi

  if [[ -n "${SS_PASSWORD}" ]]; then
    [[ ${SS_PASSWORD} =~ ^[[:graph:]]+$ ]] || die "SS_PASSWORD must be printable and contain no spaces"
  fi
}

apt_get() {
  DEBIAN_FRONTEND=noninteractive \
  NEEDRESTART_MODE=a \
  APT_LISTCHANGES_FRONTEND=none \
    apt-get -o DPkg::Lock::Timeout=120 -o Dpkg::Options::=--force-confold "$@"
}

install_deps() {
  log "Updating package lists"
  apt_get update

  if ! apt-cache show shadowsocks-libev >/dev/null 2>&1; then
    die "Package shadowsocks-libev is not available. Enable the 'universe' repository and retry."
  fi

  if ((DO_UPGRADE == 1)); then
    log "Upgrading installed packages"
    apt_get upgrade -y
  fi

  log "Installing dependencies"
  apt_get install -y --no-install-recommends \
    ca-certificates curl jq iproute2 openssl shadowsocks-libev

  local cmd
  for cmd in curl jq ss openssl ss-server getent timeout base64; do
    command -v "${cmd}" >/dev/null 2>&1 || die "Required command not found: ${cmd}"
  done
}

port_in_use() {
  local port="$1"
  [[ -n "$(ss -H -ltn "sport = :${port}" 2>/dev/null || true)" ]]
}

wait_for_listener() {
  local port="$1" tries="${2:-15}" i

  for ((i = 0; i < tries; i++)); do
    if port_in_use "${port}"; then
      return 0
    fi
    sleep 1
  done

  return 1
}

check_ports_free() {
  local port
  local busy=0

  for port in "${PORT}" "${SS_PORT}"; do
    if port_in_use "${port}"; then
      warn "TCP port ${port} is already in use:"
      ss -ltnp "sport = :${port}" 2>/dev/null || true
      busy=1
    fi
  done

  return "${busy}"
}

restore_previous_services() {
  if ((SS_WAS_ACTIVE == 1)); then
    systemctl start shadowsocks-libev.service >/dev/null 2>&1 || true
  fi
  if ((HAD_INSTALL == 1)); then
    systemctl start cloak.service >/dev/null 2>&1 || true
  fi
}

resolve_cloak_version() {
  if [[ -n "${CLOAK_VERSION}" ]]; then
    CLOAK_VERSION="${CLOAK_VERSION#v}"
  else
    local detected=""
    detected="$(
      curl -fsS --max-time 10 --retry 2 \
        "https://api.github.com/repos/cbeuw/Cloak/releases/latest" 2>/dev/null \
        | jq -er '.tag_name // empty' 2>/dev/null \
        | sed 's/^v//' || true
    )"

    if [[ -n "${detected}" ]]; then
      CLOAK_VERSION="${detected}"
    else
      warn "Could not detect the latest Cloak version; using ${CLOAK_FALLBACK_VERSION}"
      CLOAK_VERSION="${CLOAK_FALLBACK_VERSION}"
    fi
  fi

  [[ ${CLOAK_VERSION} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || die "Invalid Cloak version: ${CLOAK_VERSION}"
}

fetch_cloak() {
  local url version_output

  url="https://github.com/cbeuw/Cloak/releases/download/v${CLOAK_VERSION}/ck-server-linux-${ARCH}-v${CLOAK_VERSION}"
  TMP_BIN="${TMP_DIR}/ck-server"

  log "Downloading Cloak ${CLOAK_VERSION} (${ARCH})"
  if ! curl -fL --retry 3 --connect-timeout 10 --max-time 120 -o "${TMP_BIN}" "${url}"; then
    die "Failed to download ${url}"
  fi

  [[ -s "${TMP_BIN}" ]] || die "Downloaded Cloak binary is empty"
  [[ "$(od -An -tx1 -N4 "${TMP_BIN}" | tr -d ' \n')" == "7f454c46" ]] \
    || die "Downloaded file is not an ELF binary"
  chmod 0755 "${TMP_BIN}"

  version_output="$("${TMP_BIN}" -v 2>&1 || true)"
  [[ ${version_output} == *"${CLOAK_VERSION}"* ]] \
    || die "Downloaded ck-server reports '${version_output}', expected ${CLOAK_VERSION}"

  log "Cloak binary verified: ${version_output}"
}

install_cloak_binary() {
  [[ -n "${TMP_BIN}" && -f "${TMP_BIN}" ]] || die "Cloak binary was not downloaded"
  install -m 0755 "${TMP_BIN}" "${CLOAK_BIN}"
  log "Installed ${CLOAK_BIN}"
}

generate_secrets() {
  local key_output

  key_output="$("${TMP_BIN}" -k)" || die "ck-server -k failed"
  PUBLIC_KEY="${key_output%%,*}"
  PRIVATE_KEY="${key_output#*,}"

  [[ -n "${PUBLIC_KEY}" && -n "${PRIVATE_KEY}" ]] || die "Failed to generate Cloak keys"
  [[ ${PUBLIC_KEY} != "${PRIVATE_KEY}" ]] || die "Failed to parse Cloak keys"

  ADMIN_UID="$("${TMP_BIN}" -u)" || die "ck-server -u failed"
  [[ -n "${ADMIN_UID}" ]] || die "Failed to generate AdminUID"

  CLIENT_UID=""
  for _ in 1 2 3; do
    CLIENT_UID="$("${TMP_BIN}" -u)" || die "ck-server -u failed"
    if [[ -n "${CLIENT_UID}" && ${CLIENT_UID} != "${ADMIN_UID}" ]]; then
      break
    fi
  done
  [[ -n "${CLIENT_UID}" && ${CLIENT_UID} != "${ADMIN_UID}" ]] \
    || die "Failed to generate a distinct client UID"

  if [[ -z "${SS_PASSWORD}" ]]; then
    SS_PASSWORD="$(openssl rand -hex 16)" || die "openssl rand failed"
  fi
  [[ ${SS_PASSWORD} =~ ^[[:graph:]]+$ ]] \
    || die "SS_PASSWORD must be printable and contain no spaces"

  log "Generated keys, AdminUID, client UID, and Shadowsocks password"
}

backup_path() {
  local src="$1" dest

  [[ -e "${src}" ]] || return 0

  if [[ -z "${BACKUP_DIR}" ]]; then
    BACKUP_DIR="${BACKUP_ROOT}/$(date +%Y%m%d-%H%M%S)-$$"
    install -d -m 0700 "${BACKUP_DIR}"
  fi

  dest="${BACKUP_DIR}/${src#/}"
  dest="${dest//\//_}"
  if [[ -e "${dest}" ]]; then
    return 0
  fi

  cp -a -- "${src}" "${dest}"
  log "Backed up ${src} -> ${dest}"
}

write_cloak_config() {
  backup_path "${CLOAK_CONFIG}"
  install -d -m 0700 "${CLOAK_CONFIG_DIR}"
  install -d -m 0700 "${CLOAK_DB_DIR}"

  jq -n \
    --arg proxy "127.0.0.1:${SS_PORT}" \
    --arg bind ":${PORT}" \
    --arg client_uid "${CLIENT_UID}" \
    --arg sni "${SNI}" \
    --arg private_key "${PRIVATE_KEY}" \
    --arg admin_uid "${ADMIN_UID}" \
    --arg db "${CLOAK_DB}" \
    '{
      ProxyBook: { shadowsocks: ["tcp", $proxy] },
      BindAddr: [$bind],
      BypassUID: [$client_uid],
      RedirAddr: $sni,
      PrivateKey: $private_key,
      AdminUID: $admin_uid,
      DatabasePath: $db
    }' > "${CLOAK_CONFIG}"

  chmod 0600 "${CLOAK_CONFIG}"
  chown root:root "${CLOAK_CONFIG}"
  jq -e . "${CLOAK_CONFIG}" >/dev/null || die "Generated Cloak configuration is invalid"
  log "Wrote ${CLOAK_CONFIG}"
}

write_ss_config() {
  backup_path "${SS_CONFIG}"
  install -d -m 0755 "${SS_CONFIG_DIR}"

  jq -n \
    --arg server "127.0.0.1" \
    --argjson port "${SS_PORT}" \
    --arg password "${SS_PASSWORD}" \
    --arg method "${METHOD}" \
    '{
      server: $server,
      server_port: $port,
      password: $password,
      method: $method,
      timeout: 300,
      fast_open: false,
      mode: "tcp_only"
    }' > "${SS_CONFIG}"

  # shadowsocks-libev uses DynamicUser=true by default, so the config must be
  # readable by the dynamically allocated user. Shadowsocks only listens on
  # loopback, and Cloak's own config with the private key remains 0600.
  chmod 0644 "${SS_CONFIG}"
  chown root:root "${SS_CONFIG}"
  jq -e . "${SS_CONFIG}" >/dev/null || die "Generated Shadowsocks configuration is invalid"
  log "Wrote ${SS_CONFIG}"
}

write_cloak_unit() {
  backup_path "${CLOAK_UNIT}"

  cat > "${CLOAK_UNIT}" <<'EOF'
[Unit]
Description=Cloak Server
After=network-online.target shadowsocks-libev.service
Wants=network-online.target shadowsocks-libev.service

[Service]
Type=simple
ExecStart=/usr/local/bin/ck-server -c /etc/cloak/config.json
Restart=on-failure
RestartSec=3
LimitNOFILE=65535
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
StateDirectory=cloak
StateDirectoryMode=0700
ReadWritePaths=/var/lib/cloak

[Install]
WantedBy=multi-user.target
EOF

  chmod 0644 "${CLOAK_UNIT}"
  chown root:root "${CLOAK_UNIT}"
  log "Wrote ${CLOAK_UNIT}"
}

wait_active() {
  local unit="$1" i

  for ((i = 0; i < 15; i++)); do
    if systemctl is-active --quiet "${unit}"; then
      return 0
    fi
    sleep 1
  done

  warn "Service ${unit} did not become active"
  systemctl status --no-pager -l "${unit}" || true
  journalctl -u "${unit}" -n 50 --no-pager || true
  return 1
}

restart_unit() {
  local unit="$1"

  if ! systemctl restart "${unit}"; then
    warn "Failed to restart ${unit}"
    systemctl status --no-pager -l "${unit}" || true
    journalctl -u "${unit}" -n 50 --no-pager || true
    return 1
  fi

  wait_active "${unit}"
}

enable_unit() {
  local unit="$1"

  if ! systemctl enable "${unit}" >/dev/null 2>&1; then
    warn "Failed to enable ${unit}"
    return 1
  fi
}

start_services() {
  systemctl daemon-reload

  enable_unit shadowsocks-libev.service || die "Could not enable shadowsocks-libev"
  restart_unit shadowsocks-libev.service || die "Could not start shadowsocks-libev"

  enable_unit cloak.service || die "Could not enable cloak"
  restart_unit cloak.service || die "Could not start cloak"

  log "Services started"
}

verify_services() {
  local strict_ss="${1:-1}"
  local i db_path db_mode bind_addr bind_port ss_port ss_listen

  db_path="$(jq -r '.DatabasePath // empty' "${CLOAK_CONFIG}" 2>/dev/null || true)"
  [[ -n "${db_path}" ]] || db_path="${CLOAK_DB}"

  if [[ -n "${db_path}" ]]; then
    for ((i = 0; i < 10; i++)); do
      if [[ -f "${db_path}" ]]; then
        break
      fi
      sleep 1
    done

    if [[ -f "${db_path}" ]]; then
      db_mode="$(stat -c '%a' "${db_path}")"
      log "Cloak database: ${db_path} (mode ${db_mode}, owner $(stat -c '%U:%G' "${db_path}"))"
      if [[ ${db_mode} != "600" ]]; then
        warn "Unexpected database permissions: ${db_mode} (expected 600)"
      fi
    else
      warn "Cloak did not create ${db_path}"
      journalctl -u cloak.service -n 50 --no-pager || true
      if ((strict_ss == 1)); then
        die "Database was not created; check permissions and journalctl -u cloak"
      fi
    fi
  else
    log "No DatabasePath configured; skipping database check"
  fi

  bind_addr="$(jq -r '.BindAddr[0] // empty' "${CLOAK_CONFIG}" 2>/dev/null || true)"
  bind_port="${bind_addr##*:}"
  [[ ${bind_port} =~ ^[0-9]+$ ]] || bind_port="${PORT}"
  if ! wait_for_listener "${bind_port}"; then
    journalctl -u cloak.service -n 50 --no-pager || true
    die "Cloak is not listening on TCP port ${bind_port}"
  fi

  ss_port="$(jq -r '.server_port // empty' "${SS_CONFIG}" 2>/dev/null || true)"
  [[ ${ss_port} =~ ^[0-9]+$ ]] || ss_port="${SS_PORT}"
  ss_listen=""
  for ((i = 0; i < 10; i++)); do
    ss_listen="$(ss -H -ltn "sport = :${ss_port}" | awk 'NR == 1 { print $4 }')"
    if [[ -n ${ss_listen} ]]; then
      break
    fi
    sleep 1
  done

  if [[ ${ss_listen} == 127.0.0.1:* ]]; then
    log "Port check: Cloak is listening on ${bind_port}/tcp; Shadowsocks on ${ss_listen} only"
  else
    if ((strict_ss == 1)); then
      die "Shadowsocks is not bound to loopback (found '${ss_listen:-nothing}')"
    fi
    warn "Shadowsocks is not bound to loopback (found '${ss_listen:-nothing}'); consider reinstalling with --force"
  fi
}

is_ipv4() {
  [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1

  local IFS='.' octet
  for octet in $1; do
    ((octet >= 0 && octet <= 255)) || return 1
  done
  return 0
}

detect_server_ip() {
  if [[ -n "${SERVER_IP}" ]]; then
    SERVER_IP="${SERVER_IP//[[:space:]]/}"
    is_ipv4 "${SERVER_IP}" || die "SERVER_IP must be a valid IPv4 address"
  else
    local url ip
    for url in \
      "https://api.ipify.org" \
      "https://ifconfig.me/ip" \
      "https://icanhazip.com"; do
      ip="$(curl -4fsS --max-time 10 "${url}" 2>/dev/null || true)"
      ip="${ip//[[:space:]]/}"
      if is_ipv4 "${ip}"; then
        SERVER_IP="${ip}"
        break
      fi
    done
  fi

  if [[ -z "${SERVER_IP}" ]]; then
    warn "Could not detect the external IPv4 address automatically"
    if [[ -r /dev/tty ]]; then
      read -r -p "Enter the external IPv4 address of this server: " SERVER_IP < /dev/tty || true
      SERVER_IP="${SERVER_IP//[[:space:]]/}"
    fi
  fi

  is_ipv4 "${SERVER_IP:-}" || die "A valid external IPv4 address is required (set SERVER_IP)"

  if [[ ${SERVER_IP} =~ ^10\. || ${SERVER_IP} =~ ^127\. || ${SERVER_IP} =~ ^169\.254\. || \
        ${SERVER_IP} =~ ^192\.168\. || ${SERVER_IP} =~ ^172\.(1[6-9]|2[0-9]|3[0-1])\. ]]; then
    warn "Detected address ${SERVER_IP} looks private; the client link may not work"
  fi

  log "External IPv4 address: ${SERVER_IP}"
}

preflight_sni() {
  log "Checking RedirAddr/SNI: ${SNI}"

  if ! getent ahostsv4 "${SNI}" >/dev/null 2>&1; then
    if ((SKIP_SNI_CHECK == 1)); then
      warn "Cannot resolve ${SNI}; continuing because --skip-sni-check is set"
      return 0
    fi
    die "Cannot resolve ${SNI}. Choose another SNI or use --skip-sni-check"
  fi

  if ! timeout 5 bash -c "</dev/tcp/${SNI}/443" 2>/dev/null; then
    if ((SKIP_SNI_CHECK == 1)); then
      warn "Cannot connect to ${SNI}:443; continuing because --skip-sni-check is set"
      return 0
    fi
    die "Cannot connect to ${SNI}:443 from this server. Check outbound HTTPS or use --skip-sni-check"
  fi

  log "SNI ${SNI}:443 is reachable"
}

preflight_time() {
  local synchronized

  synchronized="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
  if [[ ${synchronized} != "yes" ]]; then
    warn "System time does not appear to be NTP-synchronized; Cloak is sensitive to clock skew"
  fi
}

build_client_link() {
  local userinfo plugin plugin_encoded host node

  userinfo="$(
    printf '%s' "${METHOD}:${SS_PASSWORD}" \
      | base64 \
      | tr -d '\n' \
      | tr '+/' '-_' \
      | tr -d '='
  )"

  plugin="ck-client;UID=${CLIENT_UID};ProxyMethod=shadowsocks;PublicKey=${PUBLIC_KEY};EncryptionMethod=plain;ServerName=${SNI}"
  plugin_encoded="$(printf '%s' "${plugin}" | jq -sRr @uri)"

  host="${SERVER_IP}"
  if [[ ${host} == *:* ]]; then
    host="[${host}]"
  fi

  node="$(uname -n | tr -cd 'A-Za-z0-9._-' || true)"
  [[ -n "${node}" ]] || node="server"

  CLIENT_LINK="ss://${userinfo}@${host}:${PORT}?plugin=${plugin_encoded}#Cloak-${node}"
}

save_client_info() {
  backup_path "${CLIENT_INFO}"
  install -d -m 0700 "${CLOAK_CONFIG_DIR}"

  cat > "${CLIENT_INFO}" <<EOF
GENERATED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
SERVER_IP=${SERVER_IP}
PORT=${PORT}
SNI=${SNI}
METHOD=${METHOD}
SS_PASSWORD=${SS_PASSWORD}
ADMIN_UID=${ADMIN_UID}
CLIENT_UID=${CLIENT_UID}
PUBLIC_KEY=${PUBLIC_KEY}
PRIVATE_KEY=${PRIVATE_KEY}
CLOAK_VERSION=${CLOAK_VERSION}
DATABASE_PATH=${CLOAK_DB}
CLIENT_LINK=${CLIENT_LINK}
EOF

  chmod 0600 "${CLIENT_INFO}"
  chown root:root "${CLIENT_INFO}"
  log "Client credentials saved to ${CLIENT_INFO}"
}

print_saved_link() {
  if [[ ! -f "${CLIENT_INFO}" ]]; then
    return 1
  fi

  local link
  link="$(awk -F'=' '/^CLIENT_LINK=/{sub(/^CLIENT_LINK=/, ""); print; exit}' "${CLIENT_INFO}")"
  [[ -n "${link}" ]] || return 1
  printf '%s\n' "${link}"
}

firewall_instructions() {
  local ufw_status=""

  printf '\n'
  warn "Firewall: open only TCP port ${PORT} and keep TCP port ${SS_PORT} closed."

  if command -v ufw >/dev/null 2>&1; then
    ufw_status="$(ufw status 2>/dev/null || true)"
  fi

  if [[ ${ufw_status} == *"Status: active"* ]]; then
    if grep -Eq "(^|[[:space:]])${PORT}(/tcp)?([[:space:]]|$)" <<< "${ufw_status}"; then
      log "ufw: ${PORT}/tcp is already allowed"
    else
      warn "ufw is active. Recommended command:"
      printf '    ufw allow %s/tcp\n' "${PORT}"
    fi
  else
    warn "If you use ufw, run: ufw allow ${PORT}/tcp"
  fi

  warn "Cloud users: also allow ${PORT}/tcp in the provider's security group."
  warn "Do not open ${SS_PORT}/tcp: Shadowsocks listens on 127.0.0.1 only."
}

print_summary() {
  printf '\n'
  log "Installation completed"
  printf '\n'
  printf 'Server:              %s\n' "${SERVER_IP}"
  printf 'Cloak port:          %s/tcp\n' "${PORT}"
  printf 'SNI / RedirAddr:     %s\n' "${SNI}"
  printf 'Shadowsocks method:  %s\n' "${METHOD}"
  printf 'Shadowsocks port:    %s/tcp (127.0.0.1 only)\n' "${SS_PORT}"
  printf 'Cloak version:       %s\n' "${CLOAK_VERSION}"
  printf 'AdminUID:            %s\n' "${ADMIN_UID}"
  printf 'Client UID:          %s\n' "${CLIENT_UID}"
  printf 'PublicKey:           %s\n' "${PUBLIC_KEY}"
  printf 'PrivateKey:          %s\n' "${PRIVATE_KEY}"
  printf 'Shadowsocks password: %s\n' "${SS_PASSWORD}"
  printf '\n'
  printf 'Client link:\n%s\n' "${CLIENT_LINK}"
  printf '\n'
  warn "PrivateKey and UIDs are secrets. Keep ${CLIENT_INFO} private (mode 600)."

  if command -v qrencode >/dev/null 2>&1; then
    printf '\n'
    log "QR code for the client link:"
    printf '%s' "${CLIENT_LINK}" | qrencode -t ANSIUTF8 || true
  fi

  firewall_instructions

  if [[ -f /var/run/reboot-required ]]; then
    printf '\n'
    warn "A reboot is recommended (kernel or system libraries were upgraded)."
  fi
}

print_existing_install() {
  local link

  log "Existing installation detected (${CLOAK_CONFIG})"

  if link="$(print_saved_link)"; then
    printf '\n'
    log "Saved client link:"
    printf '%s\n' "${link}"
  else
    warn "Saved client link not found in ${CLIENT_INFO}"
  fi

  printf '\n'
  log "Use --force to reinstall and rotate credentials, or --update-cloak to update only Cloak."
}

do_update_cloak() {
  local current="" link

  if [[ -x "${CLOAK_BIN}" ]]; then
    current="$("${CLOAK_BIN}" -v 2>/dev/null | awk '{print $2}' | sed 's/^v//' || true)"
  fi

  resolve_cloak_version
  fetch_cloak

  if [[ ${current} == "${CLOAK_VERSION}" ]] && systemctl is-active --quiet cloak.service; then
    log "Cloak ${CLOAK_VERSION} is already installed and running"
    if link="$(print_saved_link)"; then
      printf '\n'
      log "Client link (unchanged):"
      printf '%s\n' "${link}"
    fi
    return 0
  fi

  log "Updating Cloak ${current:-unknown} -> ${CLOAK_VERSION}"

  systemctl stop cloak.service 2>/dev/null || true
  backup_path "${CLOAK_BIN}"
  install_cloak_binary

  systemctl daemon-reload
  restart_unit cloak.service || die "Failed to start cloak after update"
  verify_services 0
  log "Cloak updated successfully"

  if link="$(print_saved_link)"; then
    printf '\n'
    log "Client link (unchanged):"
    printf '%s\n' "${link}"
  fi
}

do_uninstall() {
  if ! confirm "Remove Cloak/Shadowsocks installation from this server?"; then
    log "Cancelled"
    return 0
  fi

  log "Stopping and disabling services"
  systemctl disable --now cloak.service 2>/dev/null || true
  systemctl disable --now shadowsocks-libev.service 2>/dev/null || true

  log "Removing Cloak files"
  rm -f -- "${CLOAK_UNIT}" "${CLOAK_BIN}"
  rm -rf -- "${CLOAK_CONFIG_DIR}" "${CLOAK_DB_DIR}"

  systemctl daemon-reload

  if ((PURGE == 1)); then
    log "Purging shadowsocks-libev"
    apt_get purge -y shadowsocks-libev || warn "Could not purge shadowsocks-libev"
  else
    log "Shadowsocks package and ${SS_CONFIG} were left in place (use --purge to remove the package)"
  fi

  log "Uninstall completed"
  log "Backups, if any, are in ${BACKUP_ROOT}"
}

confirm() {
  local prompt="$1" answer

  if ((ASSUME_YES == 1)); then
    return 0
  fi

  [[ -r /dev/tty ]] || die "No terminal available; use --yes for non-interactive mode"
  read -r -p "${prompt} [y/N] " answer < /dev/tty || true
  [[ ${answer} =~ ^[Yy]$ ]]
}

do_install() {
  log "Preflight: SNI and system time"
  preflight_sni
  preflight_time
  detect_server_ip

  resolve_cloak_version
  fetch_cloak
  generate_secrets

  if [[ -f "${CLOAK_CONFIG}" ]]; then
    OLD_DB_PATH="$(jq -r '.DatabasePath // empty' "${CLOAK_CONFIG}" 2>/dev/null || true)"
  fi

  if ((FORCE == 1 && HAD_INSTALL == 1)); then
    log "Stopping existing Cloak service"
    systemctl stop cloak.service 2>/dev/null || true
    backup_path "${CLOAK_CONFIG}"
    backup_path "${SS_CONFIG}"
    backup_path "${CLOAK_UNIT}"
    backup_path "${CLIENT_INFO}"
    backup_path "${CLOAK_DB_DIR}"
    backup_path "${CLOAK_BIN}"
    if [[ -n "${OLD_DB_PATH}" && ${OLD_DB_PATH} == /* ]]; then
      backup_path "${OLD_DB_PATH}"
    fi
  fi

  if systemctl is-active --quiet shadowsocks-libev.service; then
    SS_WAS_ACTIVE=1
    log "Stopping shadowsocks-libev before reconfiguration"
    systemctl stop shadowsocks-libev.service 2>/dev/null || true
  fi

  if ! check_ports_free; then
    warn "Refusing to continue while ports are busy"
    restore_previous_services
    die "Stop the process using the port or choose another PORT/SS_PORT"
  fi

  if [[ -n "${OLD_DB_PATH}" && ${OLD_DB_PATH} == /* && ${OLD_DB_PATH} != "${CLOAK_DB}" ]]; then
    backup_path "${OLD_DB_PATH}"
    rm -f -- "${OLD_DB_PATH}" "${OLD_DB_PATH}"-*
  fi

  if [[ -f "${CLOAK_DB}" ]]; then
    backup_path "${CLOAK_DB}"
    rm -f -- "${CLOAK_DB}" "${CLOAK_DB}"-*
  fi

  install_cloak_binary
  write_cloak_config
  write_ss_config
  write_cloak_unit
  start_services
  verify_services 1

  build_client_link
  save_client_info

  if ((FORCE == 1 && HAD_INSTALL == 1)); then
    warn "Credentials were rotated; any previously issued client links no longer work."
  fi

  print_summary
}

main() {
  parse_args "$@"

  if ((UNINSTALL == 1)); then
    require_root
    require_systemd
    do_uninstall
    return 0
  fi

  require_root
  require_systemd
  detect_os
  detect_arch
  validate_settings

  if [[ -f "${CLOAK_CONFIG}" || -f "${CLOAK_UNIT}" ]]; then
    HAD_INSTALL=1
  fi

  if ((UPDATE_CLOAK == 1)); then
    ((HAD_INSTALL == 1)) || die "Cloak is not installed; nothing to update"
    [[ -f "${CLOAK_CONFIG}" ]] || die "Cloak configuration not found: ${CLOAK_CONFIG}"
    TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cloak-installer.XXXXXX")"
    install_deps
    do_update_cloak
    return 0
  fi

  if ((HAD_INSTALL == 1 && FORCE == 0)); then
    print_existing_install
    return 0
  fi

  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/cloak-installer.XXXXXX")"
  install_deps
  do_install
}

main "$@"
