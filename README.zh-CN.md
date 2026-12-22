# ubuntu-openvpn-deployment

[English](README.md) | **简体中文**

[![Ubuntu 22.04 | 24.04 | 26.04](https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04%20%7C%2026.04-E95420?logo=ubuntu&logoColor=white)](deploy.sh)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-orange)](LICENSE)

> [!NOTE]
> 面向 **Ubuntu 22.04 / 24.04 / 26.04 LTS** 远端服务器的 OpenVPN 服务端一键部署脚本：自动完成 `apt update` 与依赖安装、Easy-RSA 全自动证书签发（`EASYRSA_BATCH=1` + `--batch`）、适配 OpenVPN 2.5/2.6/2.7 的配置、IPv4 转发与重启生效的 NAT 防火墙、`openvpn-server@server` 开机自启，并导出以服务器公网 IP 命名的内联 `~/<服务器IP>.ovpn`。

## 快速开始

SSH 连上远端 Ubuntu 服务器后，克隆仓库并执行：

```bash
git clone https://github.com/haoranyoung09-sys/ubuntu-openvpn-deployment.git
cd ubuntu-openvpn-deployment
sudo bash deploy.sh
```

> [!IMPORTANT]
> 如果云服务器控制台开启了安全组或防火墙（如 AWS、DigitalOcean、阿里云、腾讯云等），请同步放行 **UDP 1194**（或自定义 `--port`）入站流量。

## 导出 `.ovpn` 到本地

配置文件默认按服务器公网 IP 命名（例如 `162.243.2.132.ovpn`），多台不同地区服务器拉回本地不会重名。脚本结束时会直接打印带真实路径的命令，也可按系统参考：

**Windows（PowerShell）**
```powershell
scp <用户名>@<服务器IP>:<远端文件路径> "$HOME\Downloads\<服务器IP>.ovpn"
```

**Windows（CMD）**
```cmd
scp <用户名>@<服务器IP>:<远端文件路径> "%USERPROFILE%\Downloads\<服务器IP>.ovpn"
```

**macOS（终端）**
```bash
scp <用户名>@<服务器IP>:<远端文件路径> ~/Downloads/<服务器IP>.ovpn
```

**Linux（终端）**
```bash
scp <用户名>@<服务器IP>:<远端文件路径> ./<服务器IP>.ovpn
```

> [!TIP]
> 若使用非默认 SSH 端口或私钥登录，在 `scp` 后加上 `-P <SSH端口>` 和/或 `-i <私钥路径>` 即可。

## 常用参数

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `--ip <地址>` | 自动探测公网 IPv4 | 手动指定服务器地址与 `.ovpn` 文件名 |
| `--port <端口>` | `1194` | OpenVPN 监听端口（`1-65535`） |
| `--proto <udp\|tcp>` | `udp` | 传输协议 |
| `--client <名称>` | `client1` | 初始客户端证书名 |
| `--add-client <名称>` | — | 为已有服务端追加客户端并导出 `~/<服务器IP>-<名称>.ovpn` |
| `--force` | 关闭 | 强制覆盖重建已有 `~/openvpn-ca` 或重签同名客户端 |

## 脚本自动完成的内容

- 更新软件源并安装 `openvpn`、`easy-rsa`、`openssl`、`curl`、`iptables`。
- 以非交互批处理模式运行 Easy-RSA（自动跳过默认回车与 `yes` 确认），生成 CA、`server`、`client1`、`dh.pem` 与 `ta.key`。
- 写入 `/etc/openvpn/server/server.conf`（`topology subnet`、适配 OpenVPN 2.5/2.6/2.7 的 AEAD `data-ciphers`、`10.8.0.0/24`、DNS `8.8.8.8` / `1.1.1.1`）。
- 开启 `net.ipv4.ip_forward=1` 并配置持久化 NAT（启用 UFW 时写入 UFW 规则且不动 SSH；否则注册 `openvpn-nat.service`）。
- 配置并启动 `openvpn-server@server` 开机自启，最后以 `600` 权限生成 `<服务器IP>.ovpn`。

> [!WARNING]
> `.ovpn` 文件与 `~/openvpn-ca/` 目录包含客户端私钥和 TLS 密钥，请妥善保管、切勿提交到公开仓库。

## 开源协议

本项目基于 [MIT + No Claude License (MITNC-1.0)](LICENSE) 协议开源。
