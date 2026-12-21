<div align="center">
  <img src="docs/nb-panel-logo.png" alt="NB-Panel" height="100">
  <h1>NB-Panel</h1>
  <p><strong>轻量级隧道管理面板 · 单二进制 · 开箱即用</strong></p>
  <p>
    <a href="https://github.com/lima-droid/NB-Panel/releases">
      <img src="https://img.shields.io/github/v/release/lima-droid/NB-Panel?style=flat-square&label=版本&color=2496ed" alt="Release">
    </a>
    <a href="https://github.com/lima-droid/NB-Panel">
      <img src="https://img.shields.io/github/stars/lima-droid/NB-Panel?style=flat-square&label=星标&color=ffc107" alt="Stars">
    </a>
    <a href="https://github.com/lima-droid/NB-Panel/blob/main/LICENSE">
      <img src="https://img.shields.io/github/license/lima-droid/NB-Panel?style=flat-square&label=许可&color=success" alt="License">
    </a>
    <a href="https://github.com/lima-droid/NB-Panel">
      <img src="https://img.shields.io/github/last-commit/lima-droid/NB-Panel?style=flat-square&label=更新&color=blueviolet" alt="Last Commit">
    </a>
    <a href="https://t.me/NBPanel">
      <img src="https://img.shields.io/badge/Telegram-NBPanel-26A5E4?style=flat-square&logo=telegram" alt="Telegram">
    </a>
  </p>
  <p>
    <b>简体中文</b>
  </p>
</div>

---

NB面板 是一个轻量级隧道管理面板，**Go 后端 + React 前端 + SQLite 存储**，单二进制文件部署，开箱即用。

## ✨ 功能一览

| 功能 | 说明 |
|------|------|
| 🎯 **端点管理** | 统一管理所有 NP主控端，支持批量操作、排序、搜索 |
| 🌉 **隧道管理** | 可视化创建和编辑隧道，支持多种协议和场景模板 |
| 📊 **实时监控** | SSE/WebSocket 推送隧道状态、流量、日志 |
| 📈 **流量图表** | 小时/日/周多维度流量趋势 |
| 🔐 **OAuth2 登录** | 支持 Cloudflare OAuth2，可关闭密码登录 |
| 🌍 **多语言** | 内置中英文界面 |
| 📱 **移动端友好** | 响应式布局，支持二维码导入移动端 App |
| 🛠️ **运维工具** | 日志查看器、网络调试、系统状态图表 |

> [完整更新日志 →](https://github.com/lima-droid/NB-Panel/releases)

---

## 🚀 快速开始

### Linux 一键安装

```bash
# 已安装 curl
sudo bash <(curl -fsSL https://raw.githubusercontent.com/lima-droid/NB-Panel/main/scripts/install.sh)

# 仅有 wget 时，先落盘再执行，避免下载失败被静默忽略
wget -qO /tmp/nbpanel-install.sh https://raw.githubusercontent.com/lima-droid/NB-Panel/main/scripts/install.sh \
  && sudo bash /tmp/nbpanel-install.sh
```

二进制（systemd）方式在运行时获取并拉取上游 **NodePassDash** 最新官方发布包（静态编译，自动匹配架构），Docker 方式使用本仓库镜像；下载的安装包会校验 SHA256。

### Docker

```bash
docker run -d --name nbpanel -p 4000:4000 ghcr.io/lima-droid/nb-panel:latest
```

持久化数据可挂载 `/app/db`、`/app/logs`、`/app/public`，例如：

```bash
docker run -d --name nbpanel --restart=always -p 4000:4000 \
  -v /opt/nbpanel-data/db:/app/db \
  -v /opt/nbpanel-data/logs:/app/logs \
  -v /opt/nbpanel-data/public:/app/public \
  ghcr.io/lima-droid/nb-panel:latest
```

### 安装脚本参数

| 参数 | 说明 |
|------|------|
| `-b, --binary` | 二进制安装（systemd） |
| `-d, --docker` | Docker 安装 |
| `-u, --upgrade` | 升级已安装的版本 |
| `-r, --remove` | 卸载二进制版 |
| `-R, --remove-docker` | 卸载 Docker 版 |
| `-s, --status` | 查看状态 |
| `-l, --logs` | 查看日志 |
| `-k, --restart` | 重启服务 |
| `-y, --yes` | 免交互确认，用于无人值守安装 |
| `--port <端口>` | 指定监听端口（默认 4000）；低于 1024 时自动为服务授予 `CAP_NET_BIND_SERVICE` |
| `--data-dir <目录>` | 指定数据目录，仅 Docker（默认 `/opt/nbpanel-data`） |
| `--cert <路径>` | TLS 证书，仅二进制，须与 `--key` 同时提供 |
| `--key <路径>` | TLS 私钥，仅二进制 |
| `-h, --help` | 显示帮助 |

无参数运行进入交互菜单。

无人值守安装（自动化脚本 / CI）：

```bash
# 二进制
curl -fsSL https://raw.githubusercontent.com/lima-droid/NB-Panel/main/scripts/install.sh | sudo bash -s -- -y -b --port 4000

# Docker
curl -fsSL https://raw.githubusercontent.com/lima-droid/NB-Panel/main/scripts/install.sh | sudo bash -s -- -y -d --port 4000 --data-dir /opt/nbpanel-data
```

非交互环境必须带 `-y` 并显式给出端口与目录，否则脚本直接报错退出，不会读取标准输入。

---

## ⚙️ CLI 参数

| 参数 | 说明 |
|------|------|
| `--help` | ❓ 帮助 |
| `--version` | ℹ️ 版本 |
| `--port 8080` | 🔌 端口（默认 4000） |
| `--log-level INFO` | 📝 日志级别 |
| `--cert / --key` | 🔒 TLS 证书 |
| `--disable-login` | 🚫 关闭登录 |
| `--sse-debug-log` | 🐛 SSE 调试日志 |
| `--resetpwd` | 🔑 重置密码 |

---

## 🔑 首次登录

首次打开面板时，页面会引导设置管理员账户和密码；安装脚本不会预设或输出账号密码。

> 忘记密码可运行 `nodepassdash --resetpwd`。
> 二进制安装默认创建名为 `nodepassdash` 的 systemd 服务，Docker 安装默认创建名为 `nbpanel` 的容器。

---

## 📋 系统要求

### 二进制安装

- 🐧 **Linux**（需要 `systemd`，如 Debian / Ubuntu / CentOS）
- 🖥️ **x86_64** / **arm64** / **armv7** / **armv6**
- 👑 **root** 权限
- 📡 **curl** 或 **wget**

> 上游二进制为静态编译；Alpine 等非 systemd 系统请使用 Docker 安装。

### Docker 安装

- 🐳 **Docker**（守护进程运行中，支持多架构镜像）

---

## 📝 许可

BSD-3-Clause · 详见 [LICENSE](LICENSE)

## ⚠️ 免责声明

本项目按"现状"提供，不含任何明示或暗示的担保。使用者须遵守当地法律法规并仅用于合法目的。作者不对任何直接、间接、偶发或后果性损害承担责任。

---

## ⭐ Star 历史

[![Stargazers](https://img.shields.io/github/stars/lima-droid/NB-Panel?style=for-the-badge&logo=github&color=gold)](https://github.com/lima-droid/NB-Panel)
