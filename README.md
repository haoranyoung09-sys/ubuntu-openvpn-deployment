# ubuntu-openvpn-deployment

**English** | [简体中文](README.zh-CN.md)

[![Ubuntu 22.04 | 24.04 | 26.04](https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04%20%7C%2026.04-E95420?logo=ubuntu&logoColor=white)](deploy.sh)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-orange)](LICENSE)

> [!NOTE]
> One-command OpenVPN server deployment for **Ubuntu 22.04 / 24.04 / 26.04 LTS**: installs packages, runs Easy-RSA non-interactively, configures IPv4 forwarding and persistent NAT, enables `openvpn-server@server` on boot, and exports `~/<SERVER_IP>.ovpn`.

## Step-by-Step Guide

### 1. Connect to the server

```bash
ssh <USER>@<SERVER_IP>
```

### 2. Clone and run

```bash
git clone https://github.com/haoranyoung09-sys/ubuntu-openvpn-deployment.git
cd ubuntu-openvpn-deployment
sudo bash deploy.sh
```

Custom example (port 443 over TCP):

```bash
sudo bash deploy.sh --port 443 --proto tcp --ip <SERVER_IP>
```

### 3. Allow the port in your cloud firewall

> [!IMPORTANT]
> Open **UDP 1194** (or your custom `--port` / `--proto`) inbound in your cloud provider's Security Group or Firewall (AWS, DigitalOcean, Aliyun, Tencent Cloud, etc.). Local UFW / iptables rules are already configured by the script.

### 4. Download `<SERVER_IP>.ovpn`

Run the command printed at the end of `deploy.sh` **on your local machine**:

**Windows (PowerShell)**
```powershell
scp <USER>@<SERVER_IP>:<REMOTE_PATH> "$HOME\Downloads\<SERVER_IP>.ovpn"
```

**Windows (CMD)**
```cmd
scp <USER>@<SERVER_IP>:<REMOTE_PATH> "%USERPROFILE%\Downloads\<SERVER_IP>.ovpn"
```

**macOS (Terminal)**
```bash
scp <USER>@<SERVER_IP>:<REMOTE_PATH> ~/Downloads/<SERVER_IP>.ovpn
```

**Linux (Terminal)**
```bash
scp <USER>@<SERVER_IP>:<REMOTE_PATH> ./<SERVER_IP>.ovpn
```

> [!TIP]
> Custom SSH port or key? Add `-P <SSH_PORT>` and/or `-i <KEY_PATH>` right after `scp`.

### 5. Import and connect

- **Windows / macOS / iOS / Android**: Open [OpenVPN Connect](https://openvpn.net/client/), import `<SERVER_IP>.ovpn`, and connect.
- **Linux**:
  ```bash
  sudo openvpn --config ./<SERVER_IP>.ovpn
  ```

### 6. Add another client (optional)

```bash
sudo bash deploy.sh --add-client laptop
```

Exports `~/<SERVER_IP>-laptop.ovpn` without changing the running server.

### 7. Manage the service

```bash
sudo systemctl status openvpn-server@server    # check status
sudo systemctl restart openvpn-server@server   # restart
sudo journalctl -u openvpn-server@server -n 50 # view logs
```

## Options

| Option | Default | Description |
| --- | --- | --- |
| `--ip <ADDR>` | Auto-detected IPv4 | Override remote address and `.ovpn` filename |
| `--port <PORT>` | `1194` | Listen port (`1-65535`) |
| `--proto <udp\|tcp>` | `udp` | Transport protocol |
| `--client <NAME>` | `client1` | Initial client certificate name |
| `--add-client <NAME>` | — | Issue an extra client (`<SERVER_IP>-<NAME>.ovpn`) |
| `--iface <IFACE>` | Auto-detected | Outbound interface for NAT |
| `--ca-dir <PATH>` | `~/openvpn-ca` | Easy-RSA CA directory |
| `--output <PATH>` | `~/<IP>.ovpn` | Custom `.ovpn` output path |
| `--skip-update` | Off | Skip `apt-get update` |
| `--force` | Off | Overwrite existing CA or reissue an existing client |

> [!WARNING]
> Keep `.ovpn` files and `~/openvpn-ca/` private — they contain your TLS key and private keys.

## License

[MITNC-1.0](LICENSE)
