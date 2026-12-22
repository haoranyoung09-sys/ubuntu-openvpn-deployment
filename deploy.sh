#!/usr/bin/env bash
set -euo pipefail

# Ubuntu 22.04 / 24.04 / 26.04 LTS OpenVPN Server Deployment Script
# Automates apt update/install, Easy-RSA batch PKI, server.conf,
# IPv4 forwarding + persistent NAT/firewall, systemd boot auto-start,
# and <SERVER_IP>.ovpn client profile export.

VERSION="1.1.0"

# Overridable system paths (defaults match standard Ubuntu installations)
OS_RELEASE_FILE="${OS_RELEASE_FILE:-/etc/os-release}"
OPENVPN_SERVER_DIR="${OPENVPN_SERVER_DIR:-/etc/openvpn/server}"
OPENVPN_LOG_DIR="${OPENVPN_LOG_DIR:-/var/log/openvpn}"
SYSCTL_CONF="${SYSCTL_CONF:-/etc/sysctl.d/99-openvpn.conf}"
UFW_BEFORE_RULES="${UFW_BEFORE_RULES:-/etc/ufw/before.rules}"
UFW_DEFAULT_FILE="${UFW_DEFAULT_FILE:-/etc/default/ufw}"
NAT_SERVICE_FILE="${NAT_SERVICE_FILE:-/etc/systemd/system/openvpn-nat.service}"
NAT_HELPER_SCRIPT="${NAT_HELPER_SCRIPT:-/usr/local/sbin/openvpn-nat.sh}"
SKIP_ROOT_CHECK="${SKIP_ROOT_CHECK:-0}"

# Configurable defaults
PORT="1194"
PORT_SET=0
PROTO="udp"
PROTO_SET=0
CLIENT_NAME="client1"
PUBLIC_IP=""
OUTBOUND_IFACE=""
CA_DIR=""
OUTPUT_PATH=""
ADD_CLIENT=""
FORCE=0
SKIP_UPDATE=0

VPN_SUBNET="10.8.0.0"
VPN_NETMASK="255.255.255.0"
VPN_CIDR="10.8.0.0/24"
DNS_PRIMARY="8.8.8.8"
DNS_SECONDARY="1.1.1.1"

TARGET_USER=""
TARGET_GROUP=""
TARGET_HOME=""

log() {
  printf '[INFO] %s\n' "$*"
}

warn() {
  printf '[WARN] %s\n' "$*" >&2
}

die() {
  printf '[ERROR] %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: sudo bash deploy.sh [OPTIONS]

Deploy an OpenVPN server on Ubuntu 22.04 / 24.04 / 26.04 LTS with
automated Easy-RSA PKI, IPv4 forwarding, persistent NAT/firewall,
boot auto-start, and an inline <SERVER_IP>.ovpn client profile.

Options:
  --ip <ADDR>            Public IPv4 or hostname for client remote & .ovpn filename
                         (default: auto-detected public IPv4)
  --port <PORT>          OpenVPN listen port (default: 1194)
  --proto <udp|tcp>      Transport protocol (default: udp)
  --client <NAME>        Initial client certificate name (default: client1)
  --add-client <NAME>    Issue an extra client cert on an existing server and export
                         <SERVER_IP>-<NAME>.ovpn without reconfiguring the server
  --iface <IFACE>        Outbound network interface for NAT (default: auto-detected)
  --ca-dir <PATH>        Easy-RSA CA directory (default: ~/openvpn-ca)
  --output <PATH>        Custom output path for the generated .ovpn file
  --skip-update          Skip 'apt-get update' during package installation
  --force                Overwrite existing CA directory or client certificate
  -h, --help             Show this help message and exit
  -v, --version          Show script version and exit
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --ip)
        [[ $# -ge 2 ]] || die "--ip requires a value"
        PUBLIC_IP="$2"
        shift 2
        ;;
      --port)
        [[ $# -ge 2 ]] || die "--port requires a value"
        PORT="$2"
        PORT_SET=1
        shift 2
        ;;
      --proto)
        [[ $# -ge 2 ]] || die "--proto requires a value"
        PROTO="$2"
        PROTO_SET=1
        shift 2
        ;;
      --client)
        [[ $# -ge 2 ]] || die "--client requires a value"
        CLIENT_NAME="$2"
        shift 2
        ;;
      --add-client)
        [[ $# -ge 2 ]] || die "--add-client requires a value"
        ADD_CLIENT="$2"
        shift 2
        ;;
      --iface)
        [[ $# -ge 2 ]] || die "--iface requires a value"
        OUTBOUND_IFACE="$2"
        shift 2
        ;;
      --ca-dir)
        [[ $# -ge 2 ]] || die "--ca-dir requires a value"
        CA_DIR="$2"
        shift 2
        ;;
      --output)
        [[ $# -ge 2 ]] || die "--output requires a value"
        OUTPUT_PATH="$2"
        shift 2
        ;;
      --skip-update)
        SKIP_UPDATE=1
        shift
        ;;
      --force)
        FORCE=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      -v|--version)
        printf 'ubuntu-openvpn-deployment %s\n' "$VERSION"
        exit 0
        ;;
      *)
        die "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done
}

validate_port() {
  local port="$1"
  [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )) || \
    die "Invalid port '$port' (expected 1-65535)"
}

validate_proto() {
  local proto="$1"
  case "$proto" in
    udp|tcp) ;;
    *) die "Invalid protocol '$proto' (expected udp or tcp)" ;;
  esac
}

validate_client_name() {
  local name="$1"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || \
    die "Invalid client name '$name' (must start with alphanumeric; allowed: letters, digits, ., _, -)"
  case "$name" in
    server|ca)
      die "Client name '$name' is reserved; choose a different name"
      ;;
  esac
}

validate_remote_host() {
  local host="$1"
  [[ -n "$host" && "$host" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || \
    die "Invalid server address '$host'"
}

is_valid_ipv4() {
  local ip="$1"
  local IFS='.'
  local -a octets=()
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  read -r -a octets <<< "$ip"
  for octet in "${octets[@]}"; do
    (( 10#$octet >= 0 && 10#$octet <= 255 )) || return 1
  done
  return 0
}

is_private_ipv4() {
  local ip="$1"
  case "$ip" in
    10.*|127.*|192.168.*|169.254.*) return 0 ;;
    172.1[6-9].*|172.2[0-9].*|172.3[0-1].*) return 0 ;;
    100.6[4-9].*|100.[7-9][0-9].*|100.1[0-1][0-9].*|100.12[0-7].*) return 0 ;;
    *) return 1 ;;
  esac
}

sanitize_filename_token() {
  printf '%s' "$1" | tr ':/' '__'
}

require_root() {
  if [[ "$SKIP_ROOT_CHECK" == "1" ]]; then
    return 0
  fi
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "Please run this script with sudo or as root: sudo bash deploy.sh"
  fi
}

resolve_target_user() {
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    TARGET_USER="$SUDO_USER"
  else
    TARGET_USER="${USER:-$(id -un 2>/dev/null || printf 'root')}"
  fi

  if command -v id >/dev/null 2>&1 && id -gn "$TARGET_USER" >/dev/null 2>&1; then
    TARGET_GROUP="$(id -gn "$TARGET_USER")"
  else
    TARGET_GROUP="$TARGET_USER"
  fi

  if [[ -n "${TARGET_HOME_OVERRIDE:-}" ]]; then
    TARGET_HOME="$TARGET_HOME_OVERRIDE"
  elif command -v getent >/dev/null 2>&1; then
    TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
  fi

  if [[ -z "$TARGET_HOME" ]]; then
    if [[ "$TARGET_USER" == "root" ]]; then
      TARGET_HOME="${HOME:-/root}"
    else
      TARGET_HOME="${HOME:-/home/$TARGET_USER}"
    fi
  fi

  if [[ -z "$CA_DIR" ]]; then
    CA_DIR="${TARGET_HOME}/openvpn-ca"
  fi
}

safe_chown() {
  local owner="$1"
  local path="$2"
  if [[ "$SKIP_ROOT_CHECK" == "1" ]]; then
    return 0
  fi
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    chown "$owner" "$path"
  fi
}

safe_chown_recursive() {
  local owner="$1"
  local path="$2"
  if [[ "$SKIP_ROOT_CHECK" == "1" ]]; then
    return 0
  fi
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    chown -R "$owner" "$path"
  fi
}

detect_outbound_iface() {
  if [[ -n "$OUTBOUND_IFACE" ]]; then
    return 0
  fi

  if command -v ip >/dev/null 2>&1; then
    OUTBOUND_IFACE="$(ip -4 route show default 2>/dev/null | awk '
      /default/ {
        for (i = 1; i <= NF; i++) {
          if ($i == "dev" && (i + 1) <= NF) {
            print $(i + 1)
            exit
          }
        }
      }
    ')"
  fi

  [[ -n "$OUTBOUND_IFACE" ]] || \
    die "Could not detect default outbound network interface; specify it with --iface <IFACE>"
}

detect_public_ip() {
  if [[ -n "$PUBLIC_IP" ]]; then
    validate_remote_host "$PUBLIC_IP"
    return 0
  fi

  local candidate=""
  local endpoint=""
  if command -v curl >/dev/null 2>&1; then
    for endpoint in \
      "https://api.ipify.org" \
      "https://ifconfig.me/ip" \
      "https://icanhazip.com"
    do
      candidate="$(curl -4 -fsS --max-time 5 "$endpoint" 2>/dev/null | tr -d '[:space:]' || true)"
      if is_valid_ipv4 "$candidate"; then
        PUBLIC_IP="$candidate"
        log "Detected public IPv4: $PUBLIC_IP"
        return 0
      fi
    done
  fi

  if command -v ip >/dev/null 2>&1; then
    if [[ -n "$OUTBOUND_IFACE" ]]; then
      candidate="$(ip -4 -o addr show dev "$OUTBOUND_IFACE" scope global 2>/dev/null | awk '{split($4, a, "/"); print a[1]; exit}' || true)"
    else
      candidate="$(ip -4 -o addr show scope global 2>/dev/null | awk '{split($4, a, "/"); print a[1]; exit}' || true)"
    fi
    if is_valid_ipv4 "$candidate"; then
      PUBLIC_IP="$candidate"
      if is_private_ipv4 "$PUBLIC_IP"; then
        warn "Public IP lookup failed; fell back to private interface IP $PUBLIC_IP. Pass --ip <PUBLIC_IP> if clients connect over the internet."
      else
        log "Detected interface IPv4: $PUBLIC_IP"
      fi
      return 0
    fi
  fi

  die "Could not auto-detect server IPv4; please pass --ip <SERVER_PUBLIC_IP>"
}

check_ubuntu_release() {
  if [[ ! -r "$OS_RELEASE_FILE" ]]; then
    warn "Cannot read ${OS_RELEASE_FILE}; continuing without OS version check"
    return 0
  fi

  local os_id=""
  local version_id=""
  local pretty_name=""
  os_id="$(awk -F= '$1 == "ID" { gsub(/"/, "", $2); print $2; exit }' "$OS_RELEASE_FILE")"
  version_id="$(awk -F= '$1 == "VERSION_ID" { gsub(/"/, "", $2); print $2; exit }' "$OS_RELEASE_FILE")"
  pretty_name="$(awk -F= '$1 == "PRETTY_NAME" { gsub(/"/, "", $2); print $2; exit }' "$OS_RELEASE_FILE")"

  if [[ "$os_id" == "ubuntu" ]]; then
    case "$version_id" in
      22.04|24.04|26.04)
        log "Detected supported OS: ${pretty_name:-Ubuntu $version_id}"
        ;;
      *)
        warn "Detected ${pretty_name:-Ubuntu $version_id}; this script targets Ubuntu 22.04 / 24.04 / 26.04 LTS (continuing)"
        ;;
    esac
  else
    warn "Detected ${pretty_name:-${os_id:-unknown OS}}; this script targets Ubuntu 22.04 / 24.04 / 26.04 LTS (continuing)"
  fi
}

install_packages() {
  command -v apt-get >/dev/null 2>&1 || \
    die "apt-get not found; this script targets Ubuntu 22.04 / 24.04 / 26.04 LTS"

  export DEBIAN_FRONTEND=noninteractive
  export NEEDRESTART_MODE=a
  if [[ "$SKIP_UPDATE" -eq 0 ]]; then
    log "Updating apt package index..."
    apt-get update -y
  else
    log "Skipping apt-get update (--skip-update)"
  fi

  log "Installing OpenVPN, Easy-RSA, and required utilities..."
  apt-get install -y openvpn easy-rsa openssl curl ca-certificates iptables iproute2
}

generate_ta_key() {
  local key_path="$1"
  openvpn --genkey secret "$key_path"
}

setup_pki() {
  if [[ -d "$CA_DIR" ]]; then
    if [[ "$FORCE" -eq 1 ]]; then
      warn "Removing existing CA directory (--force): $CA_DIR"
      rm -rf "$CA_DIR"
    else
      die "CA directory already exists: $CA_DIR (use --add-client <NAME> to add a user, or --force to rebuild)"
    fi
  fi

  command -v make-cadir >/dev/null 2>&1 || \
    die "make-cadir not found; ensure easy-rsa is installed"

  log "Creating Easy-RSA CA directory at $CA_DIR..."
  mkdir -p "$(dirname "$CA_DIR")"
  make-cadir "$CA_DIR"

  (
    cd "$CA_DIR"
    export EASYRSA_BATCH=1

    log "Initializing PKI and building CA..."
    ./easyrsa --batch init-pki
    EASYRSA_REQ_CN="OpenVPN-CA" ./easyrsa --batch build-ca nopass

    log "Generating and signing server certificate..."
    EASYRSA_REQ_CN="server" ./easyrsa --batch gen-req server nopass
    ./easyrsa --batch sign-req server server

    log "Generating Diffie-Hellman parameters (this may take 15-60 seconds)..."
    ./easyrsa --batch gen-dh

    log "Generating TLS authentication key (ta.key)..."
    generate_ta_key "ta.key"

    log "Generating and signing client certificate: $CLIENT_NAME..."
    EASYRSA_REQ_CN="$CLIENT_NAME" ./easyrsa --batch gen-req "$CLIENT_NAME" nopass
    ./easyrsa --batch sign-req client "$CLIENT_NAME"
  )

  chmod 700 "$CA_DIR"
  chmod 600 "$CA_DIR/ta.key"
  safe_chown_recursive "${TARGET_USER}:${TARGET_GROUP}" "$CA_DIR"
}

detect_openvpn_group() {
  if command -v getent >/dev/null 2>&1 && getent group nogroup >/dev/null 2>&1; then
    printf 'nogroup'
  else
    printf 'nobody'
  fi
}

install_file() {
  local mode="$1"
  local src="$2"
  local dest="$3"
  (
    umask 077
    cp "$src" "$dest"
    chmod "$mode" "$dest"
  )
}

configure_server() {
  local ovpn_group
  ovpn_group="$(detect_openvpn_group)"

  log "Installing certificates and writing ${OPENVPN_SERVER_DIR}/server.conf..."
  mkdir -p "$OPENVPN_SERVER_DIR" "$OPENVPN_LOG_DIR"
  chmod 755 "$OPENVPN_SERVER_DIR"
  chmod 750 "$OPENVPN_LOG_DIR"
  safe_chown "nobody:${ovpn_group}" "$OPENVPN_LOG_DIR"

  install_file 644 "$CA_DIR/pki/ca.crt" "$OPENVPN_SERVER_DIR/ca.crt"
  install_file 644 "$CA_DIR/pki/issued/server.crt" "$OPENVPN_SERVER_DIR/server.crt"
  install_file 600 "$CA_DIR/pki/private/server.key" "$OPENVPN_SERVER_DIR/server.key"
  install_file 644 "$CA_DIR/pki/dh.pem" "$OPENVPN_SERVER_DIR/dh.pem"
  install_file 600 "$CA_DIR/ta.key" "$OPENVPN_SERVER_DIR/ta.key"

  cat > "$OPENVPN_SERVER_DIR/server.conf" <<EOF
port ${PORT}
proto ${PROTO}
dev tun
topology subnet
ca ca.crt
cert server.crt
key server.key
dh dh.pem
tls-auth ta.key 0
server ${VPN_SUBNET} ${VPN_NETMASK}
ifconfig-pool-persist ${OPENVPN_LOG_DIR}/ipp.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS ${DNS_PRIMARY}"
push "dhcp-option DNS ${DNS_SECONDARY}"
keepalive 10 120
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
data-ciphers-fallback AES-256-GCM
user nobody
group ${ovpn_group}
persist-key
persist-tun
status ${OPENVPN_LOG_DIR}/openvpn-status.log
verb 3
EOF

  if [[ "$PROTO" == "udp" ]]; then
    printf 'explicit-exit-notify 1\n' >> "$OPENVPN_SERVER_DIR/server.conf"
  fi

  chmod 644 "$OPENVPN_SERVER_DIR/server.conf"
}

enable_ip_forwarding() {
  log "Enabling IPv4 forwarding in ${SYSCTL_CONF}..."
  mkdir -p "$(dirname "$SYSCTL_CONF")"
  printf 'net.ipv4.ip_forward = 1\n' > "$SYSCTL_CONF"
  if command -v sysctl >/dev/null 2>&1; then
    sysctl -p "$SYSCTL_CONF" >/dev/null 2>&1 || sysctl -w net.ipv4.ip_forward=1 >/dev/null
  fi
}

ufw_is_active() {
  command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi '^Status: active'
}

configure_ufw_nat() {
  log "Configuring UFW NAT masquerade on ${OUTBOUND_IFACE} and allowing ${PORT}/${PROTO}..."
  mkdir -p "$(dirname "$UFW_BEFORE_RULES")" "$(dirname "$UFW_DEFAULT_FILE")"

  local tmp_file
  tmp_file="$(mktemp)"

  cat > "$tmp_file" <<EOF
# START OPENVPN-DEPLOYMENT RULES
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s ${VPN_CIDR} -o ${OUTBOUND_IFACE} -j MASQUERADE
COMMIT
# END OPENVPN-DEPLOYMENT RULES
EOF

  if [[ -f "$UFW_BEFORE_RULES" ]]; then
    awk '
      /^# START OPENVPN-DEPLOYMENT RULES$/ { skip = 1; next }
      /^# END OPENVPN-DEPLOYMENT RULES$/ { skip = 0; next }
      !skip { print }
    ' "$UFW_BEFORE_RULES" >> "$tmp_file"
  fi

  mv "$tmp_file" "$UFW_BEFORE_RULES"
  chmod 640 "$UFW_BEFORE_RULES"

  if [[ -f "$UFW_DEFAULT_FILE" ]]; then
    if grep -q '^DEFAULT_FORWARD_POLICY=' "$UFW_DEFAULT_FILE"; then
      sed -i 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="ACCEPT"/' "$UFW_DEFAULT_FILE"
    else
      printf '\nDEFAULT_FORWARD_POLICY="ACCEPT"\n' >> "$UFW_DEFAULT_FILE"
    fi
  else
    printf 'DEFAULT_FORWARD_POLICY="ACCEPT"\n' > "$UFW_DEFAULT_FILE"
  fi

  ufw allow "${PORT}/${PROTO}" >/dev/null
  ufw reload >/dev/null
}

configure_iptables_nat() {
  log "Configuring persistent iptables NAT service (${NAT_SERVICE_FILE}) on ${OUTBOUND_IFACE}..."
  mkdir -p "$(dirname "$NAT_HELPER_SCRIPT")" "$(dirname "$NAT_SERVICE_FILE")"

  cat > "$NAT_HELPER_SCRIPT" <<EOF
#!/usr/bin/env bash
set -euo pipefail

iptables -t nat -C POSTROUTING -s ${VPN_CIDR} -o ${OUTBOUND_IFACE} -j MASQUERADE 2>/dev/null || \
  iptables -t nat -A POSTROUTING -s ${VPN_CIDR} -o ${OUTBOUND_IFACE} -j MASQUERADE

iptables -C FORWARD -i tun0 -o ${OUTBOUND_IFACE} -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -i tun0 -o ${OUTBOUND_IFACE} -j ACCEPT

iptables -C FORWARD -i ${OUTBOUND_IFACE} -o tun0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
  iptables -A FORWARD -i ${OUTBOUND_IFACE} -o tun0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT

iptables -C INPUT -p ${PROTO} --dport ${PORT} -j ACCEPT 2>/dev/null || \
  iptables -A INPUT -p ${PROTO} --dport ${PORT} -j ACCEPT
EOF
  chmod 755 "$NAT_HELPER_SCRIPT"

  cat > "$NAT_SERVICE_FILE" <<EOF
[Unit]
Description=OpenVPN NAT and Firewall Rules
After=network-online.target
Wants=network-online.target
Before=openvpn-server@server.service

[Service]
Type=oneshot
ExecStart=${NAT_HELPER_SCRIPT}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$NAT_SERVICE_FILE"

  systemctl daemon-reload
  systemctl enable openvpn-nat.service
  systemctl restart openvpn-nat.service
}

configure_nat_and_firewall() {
  enable_ip_forwarding
  if ufw_is_active; then
    configure_ufw_nat
  else
    configure_iptables_nat
  fi
}

render_client_ovpn() {
  local client="$1"
  local out_file="$2"
  local ca_crt="$CA_DIR/pki/ca.crt"
  local client_crt="$CA_DIR/pki/issued/${client}.crt"
  local client_key="$CA_DIR/pki/private/${client}.key"
  local ta_key="$CA_DIR/ta.key"

  [[ -f "$ca_crt" ]] || die "Missing CA certificate: $ca_crt"
  [[ -f "$client_crt" ]] || die "Missing client certificate: $client_crt"
  [[ -f "$client_key" ]] || die "Missing client private key: $client_key"
  [[ -f "$ta_key" ]] || die "Missing TLS auth key: $ta_key"

  local cert_pem
  cert_pem="$(openssl x509 -in "$client_crt")"

  mkdir -p "$(dirname "$out_file")"
  cat > "$out_file" <<EOF
client
dev tun
proto ${PROTO}
remote ${PUBLIC_IP} ${PORT}
resolv-retry infinite
nobind
persist-key
persist-tun
remote-cert-tls server
data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305
key-direction 1
verb 3
<ca>
$(cat "$ca_crt")
</ca>
<cert>
${cert_pem}
</cert>
<key>
$(cat "$client_key")
</key>
<tls-auth>
$(cat "$ta_key")
</tls-auth>
EOF

  chmod 600 "$out_file"
  safe_chown "${TARGET_USER}:${TARGET_GROUP}" "$out_file"
  log "Generated client profile: $out_file"
}

start_openvpn_service() {
  log "Enabling and starting openvpn-server@server on boot..."
  systemctl daemon-reload
  systemctl enable openvpn-server@server
  systemctl restart openvpn-server@server

  if ! systemctl is-active --quiet openvpn-server@server; then
    warn "openvpn-server@server failed to stay active. Recent logs:"
    if command -v journalctl >/dev/null 2>&1; then
      journalctl -u openvpn-server@server -n 30 --no-pager >&2 || true
    fi
    die "OpenVPN service is not active"
  fi
}

print_summary() {
  local out_file="$1"
  local basename_file
  basename_file="$(basename "$out_file")"

  cat <<EOF

============================================================
OpenVPN setup complete
============================================================
  Server Address : ${PUBLIC_IP}
  Listen Port    : ${PORT}/${PROTO}
  Service Status : openvpn-server@server (enabled on boot)
  Profile Path   : ${out_file}

Download ${basename_file} to your local machine:

  Windows (PowerShell):
    scp ${TARGET_USER}@${PUBLIC_IP}:${out_file} "\$HOME\\Downloads\\${basename_file}"

  Windows (CMD):
    scp ${TARGET_USER}@${PUBLIC_IP}:${out_file} "%USERPROFILE%\\Downloads\\${basename_file}"

  macOS (Terminal):
    scp ${TARGET_USER}@${PUBLIC_IP}:${out_file} ~/Downloads/${basename_file}

  Linux (Terminal):
    scp ${TARGET_USER}@${PUBLIC_IP}:${out_file} ./${basename_file}

Reminder:
  - If your cloud provider has a Security Group / Firewall, allow ${PORT}/${PROTO} inbound.
  - If you use a custom SSH port or key, add '-P <SSH_PORT>' and/or '-i <KEY_FILE>' to scp.
============================================================
EOF
}

load_existing_server_settings() {
  local conf="$OPENVPN_SERVER_DIR/server.conf"
  [[ -f "$conf" ]] || return 0

  if [[ "$PORT_SET" -eq 0 ]]; then
    local parsed_port
    parsed_port="$(awk '$1 == "port" { print $2; exit }' "$conf" || true)"
    if [[ -n "$parsed_port" ]]; then
      PORT="$parsed_port"
    fi
  fi

  if [[ "$PROTO_SET" -eq 0 ]]; then
    local parsed_proto
    parsed_proto="$(awk '$1 == "proto" { print $2; exit }' "$conf" || true)"
    if [[ -n "$parsed_proto" ]]; then
      PROTO="$parsed_proto"
    fi
  fi
}

run_add_client() {
  validate_client_name "$ADD_CLIENT"
  [[ -d "$CA_DIR/pki" ]] || die "Existing PKI not found at $CA_DIR/pki; run initial deployment first"

  load_existing_server_settings
  validate_port "$PORT"
  validate_proto "$PROTO"
  detect_public_ip

  if [[ -f "$CA_DIR/pki/issued/${ADD_CLIENT}.crt" ]]; then
    if [[ "$FORCE" -eq 1 ]]; then
      (
        cd "$CA_DIR"
        export EASYRSA_BATCH=1
        ./easyrsa --batch revoke "$ADD_CLIENT" >/dev/null 2>&1 || true
      )
      rm -f \
        "$CA_DIR/pki/issued/${ADD_CLIENT}.crt" \
        "$CA_DIR/pki/private/${ADD_CLIENT}.key" \
        "$CA_DIR/pki/reqs/${ADD_CLIENT}.req"
    else
      die "Client certificate already exists: $ADD_CLIENT (pass --force to reissue)"
    fi
  fi

  (
    cd "$CA_DIR"
    export EASYRSA_BATCH=1
    log "Generating and signing client certificate: $ADD_CLIENT..."
    EASYRSA_REQ_CN="$ADD_CLIENT" ./easyrsa --batch gen-req "$ADD_CLIENT" nopass
    ./easyrsa --batch sign-req client "$ADD_CLIENT"
  )

  safe_chown_recursive "${TARGET_USER}:${TARGET_GROUP}" "$CA_DIR"

  local safe_ip
  safe_ip="$(sanitize_filename_token "$PUBLIC_IP")"
  local out_file="${OUTPUT_PATH:-${TARGET_HOME}/${safe_ip}-${ADD_CLIENT}.ovpn}"

  render_client_ovpn "$ADD_CLIENT" "$out_file"
  print_summary "$out_file"
}

main() {
  parse_args "$@"
  require_root
  resolve_target_user

  if [[ -n "$ADD_CLIENT" ]]; then
    run_add_client
    return 0
  fi

  validate_port "$PORT"
  validate_proto "$PROTO"
  validate_client_name "$CLIENT_NAME"

  check_ubuntu_release
  install_packages
  detect_outbound_iface
  detect_public_ip
  setup_pki
  configure_server
  configure_nat_and_firewall

  local safe_ip
  safe_ip="$(sanitize_filename_token "$PUBLIC_IP")"
  local out_file="${OUTPUT_PATH:-${TARGET_HOME}/${safe_ip}.ovpn}"

  render_client_ovpn "$CLIENT_NAME" "$out_file"
  start_openvpn_service
  print_summary "$out_file"
}

main "$@"
