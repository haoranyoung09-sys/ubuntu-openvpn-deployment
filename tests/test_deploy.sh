#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEPLOY_SCRIPT="${REPO_ROOT}/deploy.sh"

PASS_COUNT=0
FAIL_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '  [PASS] %s\n' "$*"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '  [FAIL] %s\n' "$*" >&2
}

assert_file_exists() {
  local path="$1"
  local label="$2"
  if [[ -f "$path" ]]; then
    pass "$label"
  else
    fail "$label (missing: $path)"
  fi
}

assert_contains() {
  local path="$1"
  local needle="$2"
  local label="$3"
  if grep -Fq -- "$needle" "$path"; then
    pass "$label"
  else
    fail "$label (expected '$needle' in $path)"
  fi
}

assert_not_contains() {
  local path="$1"
  local needle="$2"
  local label="$3"
  if ! grep -Fq -- "$needle" "$path"; then
    pass "$label"
  else
    fail "$label (did not expect '$needle' in $path)"
  fi
}

assert_str_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if grep -Fq -- "$needle" <<< "$haystack"; then
    pass "$label"
  else
    fail "$label (missing '$needle')"
  fi
}

write_os_release() {
  local path="$1"
  local version_id="$2"
  local pretty="$3"
  cat > "$path" <<EOF
ID=ubuntu
VERSION_ID="${version_id}"
PRETTY_NAME="${pretty}"
EOF
}

create_mock_bin() {
  local bin_dir="$1"
  local log_file="$2"
  local ovpn_version="$3"
  local ufw_active="$4"
  local detected_ip="$5"

  mkdir -p "$bin_dir"

  cat > "$bin_dir/apt-get" <<EOF
#!/usr/bin/env bash
printf 'apt-get FRONTEND=%s NEEDRESTART=%s %s\n' "\${DEBIAN_FRONTEND:-}" "\${NEEDRESTART_MODE:-}" "\$*" >> "$log_file"
EOF

  cat > "$bin_dir/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "$detected_ip"
EOF

  cat > "$bin_dir/ip" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"route show default"* ]]; then
  printf 'default via 198.51.100.1 dev eth0 proto static\n'
elif [[ "$*" == *"addr show"* ]]; then
  printf '2: eth0    inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0\n'
fi
EOF

  cat > "$bin_dir/make-cadir" <<EOF
#!/usr/bin/env bash
set -euo pipefail
dest="\$1"
mkdir -p "\$dest"
cat > "\$dest/easyrsa" <<'EASYRSA_EOF'
#!/usr/bin/env bash
set -euo pipefail
printf 'easyrsa BATCH=%s CN=%s %s\n' "\${EASYRSA_BATCH:-}" "\${EASYRSA_REQ_CN:-}" "\$*" >> "$log_file"
[[ "\${EASYRSA_BATCH:-}" == "1" ]] || { echo "EASYRSA_BATCH must be 1" >&2; exit 1; }
if [[ "\${1:-}" == "--batch" ]]; then
  shift
fi
cmd="\${1:-}"
case "\$cmd" in
  init-pki)
    mkdir -p pki/issued pki/private pki/reqs
    ;;
  build-ca)
    printf -- '-----BEGIN CERTIFICATE-----\nMOCK-CA-CERT\n-----END CERTIFICATE-----\n' > pki/ca.crt
    ;;
  gen-req)
    name="\$2"
    printf -- '-----BEGIN PRIVATE KEY-----\nMOCK-KEY-%s\n-----END PRIVATE KEY-----\n' "\$name" > "pki/private/\${name}.key"
    printf 'MOCK-REQ-%s\n' "\$name" > "pki/reqs/\${name}.req"
    ;;
  sign-req)
    role="\$2"
    name="\$3"
    printf 'Certificate:\n    Subject: CN=%s (%s)\n-----BEGIN CERTIFICATE-----\nMOCK-CERT-%s\n-----END CERTIFICATE-----\n' "\$name" "\$role" "\$name" > "pki/issued/\${name}.crt"
    ;;
  gen-dh)
    printf -- '-----BEGIN DH PARAMETERS-----\nMOCK-DH\n-----END DH PARAMETERS-----\n' > pki/dh.pem
    ;;
  revoke)
    ;;
  *)
    echo "Unexpected easyrsa command: \$*" >&2
    exit 1
    ;;
esac
EASYRSA_EOF
chmod +x "\$dest/easyrsa"
EOF

  cat > "$bin_dir/openvpn" <<EOF
#!/usr/bin/env bash
set -euo pipefail
printf 'openvpn %s\n' "\$*" >> "$log_file"
if [[ "\${1:-}" == "--version" ]]; then
  printf 'OpenVPN %s x86_64-pc-linux-gnu\n' "$ovpn_version"
  exit 0
fi
if [[ "\${1:-}" == "--genkey" && "\${2:-}" == "secret" ]]; then
  printf -- '-----BEGIN OpenVPN Static key V1-----\nMOCK-TA-KEY\n-----END OpenVPN Static key V1-----\n' > "\$3"
  exit 0
fi
exit 1
EOF

  cat > "$bin_dir/openssl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "x509" && "${2:-}" == "-in" ]]; then
  awk '/-----BEGIN CERTIFICATE-----/,/-----END CERTIFICATE-----/' "$3"
  exit 0
fi
exit 1
EOF

  cat > "$bin_dir/sysctl" <<EOF
#!/usr/bin/env bash
printf 'sysctl %s\n' "\$*" >> "$log_file"
EOF

  cat > "$bin_dir/systemctl" <<EOF
#!/usr/bin/env bash
printf 'systemctl %s\n' "\$*" >> "$log_file"
exit 0
EOF

  cat > "$bin_dir/ufw" <<EOF
#!/usr/bin/env bash
printf 'ufw %s\n' "\$*" >> "$log_file"
if [[ "\${1:-}" == "status" ]]; then
  if [[ "$ufw_active" == "1" ]]; then
    printf 'Status: active\n'
  else
    printf 'Status: inactive\n'
  fi
fi
EOF

  cat > "$bin_dir/iptables" <<EOF
#!/usr/bin/env bash
printf 'iptables %s\n' "\$*" >> "$log_file"
EOF

  chmod +x "$bin_dir"/*
}

printf '=== 1. Syntax and LF line-ending checks ===\n'
if bash -n "$DEPLOY_SCRIPT"; then
  pass "bash -n deploy.sh passes"
else
  fail "bash -n deploy.sh failed"
fi

if ! grep -q $'\r' "$DEPLOY_SCRIPT"; then
  pass "deploy.sh uses pure LF line endings"
else
  fail "deploy.sh contains CRLF characters"
fi

printf '\n=== 2. CLI help, version, and input validation ===\n'
help_out="$(bash "$DEPLOY_SCRIPT" --help)"
assert_str_contains "$help_out" "Ubuntu 22.04 / 24.04 / 26.04 LTS" "--help states Ubuntu 22.04/24.04/26.04 target"
assert_str_contains "$help_out" "--add-client" "--help documents --add-client"
assert_str_contains "$help_out" "--ip <ADDR>" "--help documents --ip"

ver_out="$(bash "$DEPLOY_SCRIPT" --version)"
assert_str_contains "$ver_out" "ubuntu-openvpn-deployment" "--version prints script name"

if ! SKIP_ROOT_CHECK=1 bash "$DEPLOY_SCRIPT" --port 99999 >/dev/null 2>&1; then
  pass "rejects invalid port 99999"
else
  fail "should reject invalid port 99999"
fi

if ! SKIP_ROOT_CHECK=1 bash "$DEPLOY_SCRIPT" --proto icmp >/dev/null 2>&1; then
  pass "rejects invalid protocol icmp"
else
  fail "should reject invalid protocol icmp"
fi

if ! SKIP_ROOT_CHECK=1 bash "$DEPLOY_SCRIPT" --client server >/dev/null 2>&1; then
  pass "rejects reserved client name 'server'"
else
  fail "should reject reserved client name 'server'"
fi

if ! SKIP_ROOT_CHECK=1 bash "$DEPLOY_SCRIPT" --client ../evil >/dev/null 2>&1; then
  pass "rejects path traversal client name"
else
  fail "should reject path traversal client name"
fi

if ! SKIP_ROOT_CHECK=1 bash "$DEPLOY_SCRIPT" --ip ../bad >/dev/null 2>&1; then
  pass "rejects invalid --ip value"
else
  fail "should reject invalid --ip value"
fi

printf '\n=== 3. Ubuntu 22.04 LTS (OpenVPN 2.5.5, UFW inactive -> systemd NAT, auto IP) ===\n'
WORK1="$(mktemp -d)"
WORK2="$(mktemp -d)"
WORK3="$(mktemp -d)"
trap 'rm -rf "$WORK1" "$WORK2" "$WORK3"' EXIT

MOCK1="$WORK1/mock-bin"
LOG1="$WORK1/calls.log"
HOME1="$WORK1/home/ubuntu"
mkdir -p "$HOME1" "$WORK1/etc"
write_os_release "$WORK1/etc/os-release" "22.04" "Ubuntu 22.04.5 LTS"
create_mock_bin "$MOCK1" "$LOG1" "2.5.5" "0" "198.51.100.42"

out1="$(
  PATH="$MOCK1:$PATH" \
  SKIP_ROOT_CHECK=1 \
  SUDO_USER="ubuntu" \
  TARGET_HOME_OVERRIDE="$HOME1" \
  OS_RELEASE_FILE="$WORK1/etc/os-release" \
  OPENVPN_SERVER_DIR="$WORK1/etc/openvpn/server" \
  OPENVPN_LOG_DIR="$WORK1/var/log/openvpn" \
  SYSCTL_CONF="$WORK1/etc/sysctl.d/99-openvpn.conf" \
  UFW_BEFORE_RULES="$WORK1/etc/ufw/before.rules" \
  UFW_DEFAULT_FILE="$WORK1/etc/default/ufw" \
  NAT_SERVICE_FILE="$WORK1/etc/systemd/system/openvpn-nat.service" \
  NAT_HELPER_SCRIPT="$WORK1/usr/local/sbin/openvpn-nat.sh" \
  bash "$DEPLOY_SCRIPT"
)"

assert_str_contains "$out1" "Detected supported OS: Ubuntu 22.04.5 LTS" "detects Ubuntu 22.04 LTS"
assert_file_exists "$HOME1/198.51.100.42.ovpn" "exports <PUBLIC_IP>.ovpn in target home"
assert_file_exists "$WORK1/etc/openvpn/server/server.conf" "writes server.conf"
assert_file_exists "$WORK1/etc/openvpn/server/ca.crt" "installs ca.crt"
assert_file_exists "$WORK1/etc/openvpn/server/server.crt" "installs server.crt"
assert_file_exists "$WORK1/etc/openvpn/server/server.key" "installs server.key"
assert_file_exists "$WORK1/etc/openvpn/server/dh.pem" "installs dh.pem"
assert_file_exists "$WORK1/etc/openvpn/server/ta.key" "installs ta.key"
assert_file_exists "$WORK1/etc/sysctl.d/99-openvpn.conf" "writes IPv4 forwarding sysctl drop-in"
assert_file_exists "$WORK1/usr/local/sbin/openvpn-nat.sh" "writes iptables NAT helper script"
assert_file_exists "$WORK1/etc/systemd/system/openvpn-nat.service" "writes openvpn-nat.service unit"

assert_contains "$WORK1/etc/openvpn/server/server.conf" "port 1194" "server.conf sets port 1194"
assert_contains "$WORK1/etc/openvpn/server/server.conf" "proto udp" "server.conf sets proto udp"
assert_contains "$WORK1/etc/openvpn/server/server.conf" "topology subnet" "server.conf sets topology subnet"
assert_contains "$WORK1/etc/openvpn/server/server.conf" "data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305" "server.conf uses modern AEAD data-ciphers"
assert_contains "$WORK1/etc/openvpn/server/server.conf" "explicit-exit-notify 1" "server.conf includes explicit-exit-notify for UDP"
assert_contains "$WORK1/etc/sysctl.d/99-openvpn.conf" "net.ipv4.ip_forward = 1" "enables net.ipv4.ip_forward"

assert_contains "$HOME1/198.51.100.42.ovpn" "remote 198.51.100.42 1194" ".ovpn uses detected public IP and port"
assert_contains "$HOME1/198.51.100.42.ovpn" "data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305" ".ovpn uses modern data-ciphers"
assert_not_contains "$HOME1/198.51.100.42.ovpn" "cipher AES-256-GCM" ".ovpn avoids deprecated standalone cipher directive"
assert_contains "$HOME1/198.51.100.42.ovpn" "key-direction 1" ".ovpn sets key-direction 1"
assert_contains "$HOME1/198.51.100.42.ovpn" "MOCK-CA-CERT" ".ovpn embeds ca.crt"
assert_contains "$HOME1/198.51.100.42.ovpn" "MOCK-CERT-client1" ".ovpn embeds clean PEM client cert"
assert_not_contains "$HOME1/198.51.100.42.ovpn" "Subject: CN=client1" ".ovpn strips verbose text header via openssl x509"
assert_contains "$HOME1/198.51.100.42.ovpn" "MOCK-KEY-client1" ".ovpn embeds client private key"
assert_contains "$HOME1/198.51.100.42.ovpn" "MOCK-TA-KEY" ".ovpn embeds ta.key"

assert_contains "$LOG1" "apt-get FRONTEND=noninteractive NEEDRESTART=a update -y" "runs non-interactive apt-get update with NEEDRESTART_MODE=a"
assert_contains "$LOG1" "apt-get FRONTEND=noninteractive NEEDRESTART=a install -y openvpn easy-rsa" "installs openvpn and easy-rsa non-interactively"
assert_contains "$LOG1" "easyrsa BATCH=1 CN=OpenVPN-CA --batch build-ca nopass" "automates build-ca with EASYRSA_BATCH=1 and --batch"
assert_contains "$LOG1" "easyrsa BATCH=1 CN= --batch sign-req server server" "automates sign-req server with EASYRSA_BATCH=1 and --batch"
assert_contains "$LOG1" "easyrsa BATCH=1 CN= --batch sign-req client client1" "automates sign-req client with EASYRSA_BATCH=1 and --batch"
assert_contains "$LOG1" "systemctl enable openvpn-nat.service" "enables openvpn-nat.service on boot"
assert_contains "$LOG1" "systemctl enable openvpn-server@server" "enables openvpn-server@server on boot"
assert_contains "$LOG1" "systemctl restart openvpn-server@server" "restarts openvpn-server@server"

assert_str_contains "$out1" 'Windows (PowerShell):' "prints Windows PowerShell scp hint"
assert_str_contains "$out1" 'scp ubuntu@198.51.100.42:' "uses invoking user in scp command"
assert_str_contains "$out1" '$HOME\Downloads\198.51.100.42.ovpn"' "PowerShell scp uses safe full destination path"
assert_str_contains "$out1" '%USERPROFILE%\Downloads\198.51.100.42.ovpn"' "CMD scp uses safe full destination path"
assert_str_contains "$out1" '~/Downloads/198.51.100.42.ovpn' "macOS scp targets ~/Downloads"
assert_str_contains "$out1" './198.51.100.42.ovpn' "Linux scp targets current directory"

printf '\n=== 4. Ubuntu 24.04 LTS + Existing CA protection and --add-client ===\n'
if ! PATH="$MOCK1:$PATH" \
  SKIP_ROOT_CHECK=1 \
  SUDO_USER="ubuntu" \
  TARGET_HOME_OVERRIDE="$HOME1" \
  OS_RELEASE_FILE="$WORK1/etc/os-release" \
  OPENVPN_SERVER_DIR="$WORK1/etc/openvpn/server" \
  bash "$DEPLOY_SCRIPT" >/dev/null 2>&1; then
  pass "refuses to overwrite existing CA without --force"
else
  fail "should refuse to overwrite existing CA without --force"
fi

add_out="$(
  PATH="$MOCK1:$PATH" \
  SKIP_ROOT_CHECK=1 \
  SUDO_USER="ubuntu" \
  TARGET_HOME_OVERRIDE="$HOME1" \
  OPENVPN_SERVER_DIR="$WORK1/etc/openvpn/server" \
  bash "$DEPLOY_SCRIPT" --add-client laptop
)"

assert_file_exists "$HOME1/198.51.100.42-laptop.ovpn" "--add-client exports <IP>-<NAME>.ovpn"
assert_contains "$HOME1/198.51.100.42-laptop.ovpn" "MOCK-CERT-laptop" "--add-client embeds new client cert"
assert_str_contains "$add_out" "198.51.100.42-laptop.ovpn" "--add-client prints new filename in scp hints"

if ! PATH="$MOCK1:$PATH" \
  SKIP_ROOT_CHECK=1 \
  SUDO_USER="ubuntu" \
  TARGET_HOME_OVERRIDE="$HOME1" \
  OPENVPN_SERVER_DIR="$WORK1/etc/openvpn/server" \
  bash "$DEPLOY_SCRIPT" --add-client laptop >/dev/null 2>&1; then
  pass "--add-client refuses duplicate client without --force"
else
  fail "--add-client should refuse duplicate client without --force"
fi

PATH="$MOCK1:$PATH" \
SKIP_ROOT_CHECK=1 \
SUDO_USER="ubuntu" \
TARGET_HOME_OVERRIDE="$HOME1" \
OPENVPN_SERVER_DIR="$WORK1/etc/openvpn/server" \
bash "$DEPLOY_SCRIPT" --add-client laptop --force >/dev/null
pass "--add-client --force reissues existing client cleanly"

MOCK2="$WORK2/mock-bin"
LOG2="$WORK2/calls.log"
HOME2="$WORK2/root"
mkdir -p "$HOME2" "$WORK2/etc"
write_os_release "$WORK2/etc/os-release" "24.04" "Ubuntu 24.04.3 LTS"
create_mock_bin "$MOCK2" "$LOG2" "2.6.12" "0" "203.0.113.24"

out2="$(
  PATH="$MOCK2:$PATH" \
  SKIP_ROOT_CHECK=1 \
  SUDO_USER="" \
  USER="root" \
  TARGET_HOME_OVERRIDE="$HOME2" \
  OS_RELEASE_FILE="$WORK2/etc/os-release" \
  OPENVPN_SERVER_DIR="$WORK2/etc/openvpn/server" \
  OPENVPN_LOG_DIR="$WORK2/var/log/openvpn" \
  SYSCTL_CONF="$WORK2/etc/sysctl.d/99-openvpn.conf" \
  UFW_BEFORE_RULES="$WORK2/etc/ufw/before.rules" \
  UFW_DEFAULT_FILE="$WORK2/etc/default/ufw" \
  NAT_SERVICE_FILE="$WORK2/etc/systemd/system/openvpn-nat.service" \
  NAT_HELPER_SCRIPT="$WORK2/usr/local/sbin/openvpn-nat.sh" \
  bash "$DEPLOY_SCRIPT"
)"
assert_str_contains "$out2" "Detected supported OS: Ubuntu 24.04.3 LTS" "detects Ubuntu 24.04 LTS"
assert_file_exists "$HOME2/203.0.113.24.ovpn" "Ubuntu 24.04 exports <IP>.ovpn"

printf '\n=== 5. Ubuntu 26.04 LTS (OpenVPN 2.7.0) + UFW active + custom IP/port/TCP ===\n'
MOCK3="$WORK3/mock-bin"
LOG3="$WORK3/calls.log"
HOME3="$WORK3/root"
mkdir -p "$HOME3" "$WORK3/etc/ufw" "$WORK3/etc/default"
write_os_release "$WORK3/etc/os-release" "26.04" "Ubuntu 26.04 LTS"
printf '# Existing UFW rules\n*filter\nCOMMIT\n' > "$WORK3/etc/ufw/before.rules"
printf 'DEFAULT_FORWARD_POLICY="DROP"\n' > "$WORK3/etc/default/ufw"
create_mock_bin "$MOCK3" "$LOG3" "2.7.0" "1" "198.51.100.99"

out3=""
for run in 1 2; do
  extra_flags=()
  [[ "$run" -eq 2 ]] && extra_flags=(--force --skip-update)
  out3="$(
    PATH="$MOCK3:$PATH" \
    SKIP_ROOT_CHECK=1 \
    SUDO_USER="" \
    USER="root" \
    TARGET_HOME_OVERRIDE="$HOME3" \
    OS_RELEASE_FILE="$WORK3/etc/os-release" \
    OPENVPN_SERVER_DIR="$WORK3/etc/openvpn/server" \
    OPENVPN_LOG_DIR="$WORK3/var/log/openvpn" \
    SYSCTL_CONF="$WORK3/etc/sysctl.d/99-openvpn.conf" \
    UFW_BEFORE_RULES="$WORK3/etc/ufw/before.rules" \
    UFW_DEFAULT_FILE="$WORK3/etc/default/ufw" \
    NAT_SERVICE_FILE="$WORK3/etc/systemd/system/openvpn-nat.service" \
    NAT_HELPER_SCRIPT="$WORK3/usr/local/sbin/openvpn-nat.sh" \
    bash "$DEPLOY_SCRIPT" --ip 203.0.113.9 --port 443 --proto tcp "${extra_flags[@]}"
  )"
done

assert_str_contains "$out3" "Detected supported OS: Ubuntu 26.04 LTS" "detects Ubuntu 26.04 LTS"
assert_file_exists "$HOME3/203.0.113.9.ovpn" "uses --ip for <IP>.ovpn filename"
assert_contains "$HOME3/203.0.113.9.ovpn" "proto tcp" ".ovpn uses custom tcp protocol"
assert_contains "$HOME3/203.0.113.9.ovpn" "remote 203.0.113.9 443" ".ovpn uses custom IP and port 443"
assert_contains "$HOME3/203.0.113.9.ovpn" "data-ciphers AES-256-GCM:AES-128-GCM:CHACHA20-POLY1305" "Ubuntu 26.04 .ovpn uses data-ciphers"
assert_contains "$WORK3/etc/openvpn/server/server.conf" "topology subnet" "Ubuntu 26.04 server.conf sets topology subnet"
assert_not_contains "$WORK3/etc/openvpn/server/server.conf" "explicit-exit-notify" "omits explicit-exit-notify for TCP"
assert_contains "$WORK3/etc/default/ufw" 'DEFAULT_FORWARD_POLICY="ACCEPT"' "updates UFW DEFAULT_FORWARD_POLICY to ACCEPT"
assert_contains "$LOG3" "ufw allow 443/tcp" "allows custom port/proto in UFW"
assert_contains "$LOG3" "ufw reload" "reloads UFW"

nat_blocks="$(grep -c '^# START OPENVPN-DEPLOYMENT RULES$' "$WORK3/etc/ufw/before.rules")"
if [[ "$nat_blocks" -eq 1 ]]; then
  pass "UFW before.rules NAT block stays idempotent across re-runs"
else
  fail "UFW before.rules NAT block duplicated (count=$nat_blocks)"
fi

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[[ "$FAIL_COUNT" -eq 0 ]]
