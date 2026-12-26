# ubuntu-openvpn-deployment

[English](README.md) | **简体中文**

[![Ubuntu 22.04 | 24.04 | 26.04](https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04%20%7C%2026.04-E95420?logo=ubuntu&logoColor=white)](deploy.sh)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-orange)](LICENSE)

> [!NOTE]
> 面向 **Ubuntu 22.04 / 24.04 / 26.04 LTS** 的 OpenVPN 服务端一键部署脚本：自动安装依赖、非交互签发 Easy-RSA 证书、开启 IPv4 转发与持久化 NAT、配置 `openvpn-server@server` 开机自启，并导出 `~/<服务器IP>.ovpn`。

## 详细使用步骤

### 1. SSH 连接服务器

```bash
ssh <用户名>@<服务器IP>
```

### 2. 克隆仓库并运行

```bash
git clone https://github.com/haoranyoung09-sys/ubuntu-openvpn-deployment.git
cd ubuntu-openvpn-deployment
sudo bash deploy.sh
```

自定义端口与协议示例（TCP 443）：

```bash
sudo bash deploy.sh --port 443 --proto tcp --ip <服务器IP>
```

### 3. 放行云平台安全组 / 防火墙

> [!IMPORTANT]
> 请在云厂商控制台（AWS、DigitalOcean、阿里云、腾讯云等）放行 **UDP 1194**（或自定义 `--port` / `--proto`）入站。服务器本地的 UFW / iptables 规则脚本已自动配置。

### 4. 下载 `.ovpn` 到本地

**在本地电脑终端**运行脚本结尾打印的命令（已自动填入用户名与路径）：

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
> 若使用非默认 SSH 端口或私钥登录，在 `scp` 后加上 `-P <SSH端口>` 和/或 `-i <私钥路径>`。

### 5. 导入并连接

- **Windows / macOS / iOS / Android**：安装 [OpenVPN Connect](https://openvpn.net/client/)，导入 `<服务器IP>.ovpn` 即可连接。
- **Linux**：
  ```bash
  sudo openvpn --config ./<服务器IP>.ovpn
  ```

### 6. 追加其他客户端（可选）

```bash
sudo bash deploy.sh --add-client laptop
```

不会改动现有服务端配置，直接导出 `~/<服务器IP>-laptop.ovpn`。

### 7. 常用服务管理命令

```bash
sudo systemctl status openvpn-server@server    # 查看状态
sudo systemctl restart openvpn-server@server   # 重启服务
sudo journalctl -u openvpn-server@server -n 50 # 查看日志
```

## 参数说明

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `--ip <地址>` | 自动探测公网 IPv4 | 指定服务器地址与 `.ovpn` 文件名 |
| `--port <端口>` | `1194` | 监听端口（`1-65535`） |
| `--proto <udp\|tcp>` | `udp` | 传输协议 |
| `--client <名称>` | `client1` | 初始客户端证书名 |
| `--add-client <名称>` | — | 追加客户端（`<服务器IP>-<名称>.ovpn`） |
| `--iface <网卡>` | 自动探测 | NAT 出口网卡 |
| `--ca-dir <路径>` | `~/openvpn-ca` | Easy-RSA CA 目录 |
| `--output <路径>` | `~/<IP>.ovpn` | 自定义 `.ovpn` 输出路径 |
| `--skip-update` | 关闭 | 跳过 `apt-get update` |
| `--force` | 关闭 | 覆盖重建已有 CA 或重签同名客户端 |

> [!WARNING]
> `.ovpn` 文件与 `~/openvpn-ca/` 包含 TLS 密钥和私钥，请妥善保管，勿上传到公开仓库。

## 开源协议

[MITNC-1.0](LICENSE)
