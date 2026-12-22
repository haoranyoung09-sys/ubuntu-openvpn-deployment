# ubuntu-openvpn-deployment

**English** | [简体中文](README.zh-CN.md)

[![Ubuntu 22.04 | 24.04 | 26.04](https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04%20%7C%2026.04-E95420?logo=ubuntu&logoColor=white)](deploy.sh)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-orange)](LICENSE)

> [!NOTE]
> One-command OpenVPN server deployment for **Ubuntu 22.04 / 24.04 / 26.04 LTS** servers: runs `apt update` + package installation, automates Easy-RSA PKI (`EASYRSA_BATCH=1` + `--batch`), writes modern `data-ciphers` / `topology subnet` config, sets up IPv4 forwarding and persistent NAT, enables `openvpn-server@server` on boot, and exports an inline `~/<SERVER_IP>.ovpn` profile.

## Quick Start

SSH into your Ubuntu server, clone this repo, and run:

```bash
git clone https://github.com/haoranyoung09-sys/ubuntu-openvpn-deployment.git
cd ubuntu-openvpn-deployment
sudo bash deploy.sh
```

> [!IMPORTANT]
> If your cloud provider uses a Security Group or Cloud Firewall (AWS, DigitalOcean, Aliyun, etc.), allow **UDP 1194** (or your custom `--port`) inbound.

## Download `.ovpn` Profile

The generated profile is named after the server's public IP (for example `162.243.2.132.ovpn`) so profiles from multiple regions never collide. Replace `<USER>`, `<SERVER_IP>`, and `<REMOTE_PATH>` with the values printed at the end of `deploy.sh`:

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
> Using a custom SSH port or private key? Add `-P <SSH_PORT>` and/or `-i <KEY_PATH>` right after `scp`.

## Common Options

| Option | Default | Description |
| --- | --- | --- |
| `--ip <ADDR>` | Auto-detected IPv4 | Override server remote address and `.ovpn` filename |
| `--port <PORT>` | `1194` | Listen port (`1-65535`) |
| `--proto <udp\|tcp>` | `udp` | Transport protocol |
| `--client <NAME>` | `client1` | Initial Easy-RSA client certificate name |
| `--add-client <NAME>` | — | Issue an extra client and export `~/<SERVER_IP>-<NAME>.ovpn` |
| `--force` | Off | Rebuild an existing `~/openvpn-ca` or reissue an existing client |

## What `deploy.sh` Automates

- Updates `apt` and installs `openvpn`, `easy-rsa`, `openssl`, `curl`, and `iptables`.
- Runs Easy-RSA in non-interactive batch mode (`init-pki`, `build-ca`, `server` / `client1` certs, `dh.pem`, `ta.key`).
- Writes `/etc/openvpn/server/server.conf` (`topology subnet`, AEAD `data-ciphers` for OpenVPN 2.5/2.6/2.7, `10.8.0.0/24`, DNS `8.8.8.8` / `1.1.1.1`).
- Enables `net.ipv4.ip_forward=1` and persistent NAT (UFW rules if active, otherwise `openvpn-nat.service`).
- Enables and starts `openvpn-server@server` on boot, then outputs `<SERVER_IP>.ovpn` with `chmod 600`.

> [!WARNING]
> Keep `.ovpn` files and `~/openvpn-ca/` private — they embed your TLS key and client private key.

## License

Licensed under [MIT + No Claude License (MITNC-1.0)](LICENSE).
