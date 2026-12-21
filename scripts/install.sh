#!/usr/bin/env bash
#
# NB-Panel Installer
# https://github.com/lima-droid/NB-Panel
#
# 用法: bash install.sh [选项]
#
set -Eeuo pipefail
umask 022

# ---------- 常量 ----------
REPO="NodePassProject/NodePassDash"
ASSET_PREFIX="NodePassDash"
INSTALL_DIR="/opt/nodepassdash"
BINARY_NAME="nodepassdash"
SERVICE_NAME="nodepassdash"
SERVICE_USER="nodepass"
DOCKER_IMAGE="ghcr.io/lima-droid/nb-panel:latest"
CONTAINER_NAME="nbpanel"
# 旧版安装脚本创建的容器名，仅用于识别与接管
LEGACY_CONTAINER_NAME="nodepassdash"
DEFAULT_PORT=4000
DEFAULT_DATA_DIR="/opt/nbpanel-data"
INNER_PORT=4000
READY_TIMEOUT=20

# ---------- 运行时状态 ----------
VERSION=""
ARCH=""
ARCHIVE=""
EXTRACT_DIR=""
BINARY_SRC=""
WORKDIR=""
CONTAINER=""
BIND_SPEC=""
SELECTED_PORT=""
DATA_DIR=""
ASSUME_YES=0
OPT_PORT=""
OPT_DATA_DIR=""
OPT_CERT=""
OPT_KEY=""

# ---------- 输出 ----------
ESC=$(printf '\033')
R="${ESC}[31m"
G="${ESC}[32m"
Y="${ESC}[33m"
C="${ESC}[36m"
B="${ESC}[1m"
N="${ESC}[0m"

msg()  { printf ' %s%s>>%s %s%s\n' "$B" "$C" "$N" "$B$*" "$N"; }
ok()   { printf ' %sOK%s %s\n' "$G" "$N" "$*"; }
warn() { printf ' %s!!%s %s\n' "$Y" "$N" "$*"; }
err()  { printf ' %sXX%s %s\n' "$R" "$N" "$*" >&2; exit 1; }
sep()  { printf ' %s------------------------------------------------%s\n' "$C" "$N"; }

cleanup() {
  if [[ -n "$WORKDIR" && -d "$WORKDIR" ]]; then
    rm -rf "$WORKDIR"
  fi
  return 0
}
trap cleanup EXIT
trap 'printf " %sXX%s 安装中断（第 %s 行）\n" "$R" "$N" "$LINENO" >&2' ERR

# ---------- 基础工具 ----------
have() { command -v "$1" >/dev/null 2>&1; }

check_platform() {
  [[ "$(uname -s)" == "Linux" ]] || err "仅支持 Linux"
}

check_root() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || err "请使用 root 权限运行"
}

readp() {
  local prompt="$1" var="$2"
  if [[ ! -t 0 ]]; then
    printf '\n'
    err "非交互环境，请加 -y 并显式指定 --port / --data-dir / --cert / --key"
  fi
  printf ' %s' "$prompt"
  if ! IFS= read -r "$var"; then
    printf '\n'
    printf ' %sXX%s 已取消\n' "$R" "$N" >&2
    exit 130
  fi
}

# confirm "提示" y|n，默认值与 --yes 一起决定结果
confirm() {
  local prompt="$1" def="${2:-y}" ans=""
  if [[ "$ASSUME_YES" -eq 1 ]]; then
    return 0
  fi
  readp "$prompt " ans
  ans=${ans:-$def}
  [[ "$ans" =~ ^[Yy] ]]
}

download_file() {
  local url="$1" out="$2"
  if have curl; then
    curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 300 -o "$out" "$url"
  elif have wget; then
    wget -q --tries=3 --timeout=30 -O "$out" "$url"
  else
    err "缺少下载工具，请先安装 curl 或 wget"
  fi
}

get_ip() {
  local ip=""
  if have curl; then
    ip=$(curl -fsS --max-time 5 https://ipv4.ip.sb 2>/dev/null || true)
    [[ -n "$ip" ]] || ip=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)
  elif have wget; then
    ip=$(wget -qO- --timeout=5 https://ipv4.ip.sb 2>/dev/null || true)
    [[ -n "$ip" ]] || ip=$(wget -qO- --timeout=5 https://api.ipify.org 2>/dev/null || true)
  fi
  if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    printf '%s' "$ip"
  else
    printf 'localhost'
  fi
}

validate_port() {
  [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 ))
}

port_in_use() {
  local p="$1"
  if have ss; then
    [[ -n "$(ss -Hltn "sport = :${p}" 2>/dev/null || true)" ]]
  elif have netstat; then
    netstat -ltn 2>/dev/null | awk 'NR>2 { print $4 }' | grep -qE "[:.]${p}$"
  else
    return 1
  fi
}

# 数据目录必须为绝对路径、非系统目录、层级足够深，避免误删
is_safe_data_dir() {
  local raw="$1" real trimmed
  [[ -n "$raw" && "$raw" == /* ]] || return 1
  real=$(realpath -m -- "$raw" 2>/dev/null || printf '%s' "$raw")
  [[ "$real" != "/" ]] || return 1
  trimmed="${real#/}"
  [[ "$trimmed" == */* ]] || return 1
  case "$real" in
    /bin/*|/boot/*|/dev/*|/etc/*|/lib/*|/lib32/*|/lib64/*|/proc/*|/run/*|/sbin/*|/sys/*|/usr/*)
      return 1
      ;;
  esac
  return 0
}

# ---------- 交互参数 ----------
prompt_port() {
  local p
  if [[ -n "$OPT_PORT" ]]; then
    validate_port "$OPT_PORT" || err "端口非法: ${OPT_PORT}"
    SELECTED_PORT="$OPT_PORT"
    return 0
  fi
  while :; do
    readp "监听端口 [${DEFAULT_PORT}]: " p
    p=${p:-$DEFAULT_PORT}
    if validate_port "$p"; then
      SELECTED_PORT="$p"
      return 0
    fi
    warn "端口必须是 1-65535 之间的数字"
  done
}

prompt_data_dir() {
  local d
  if [[ -n "$OPT_DATA_DIR" ]]; then
    is_safe_data_dir "$OPT_DATA_DIR" || err "数据目录不安全: ${OPT_DATA_DIR}"
    DATA_DIR="$OPT_DATA_DIR"
    return 0
  fi
  readp "数据目录 [${DEFAULT_DATA_DIR}]: " d
  d=${d:-$DEFAULT_DATA_DIR}
  is_safe_data_dir "$d" || err "数据目录不安全或过于宽泛: ${d}"
  DATA_DIR="$d"
}

# ---------- 版本与下载 ----------
resolve_arch() {
  case "$(uname -m)" in
    x86_64|amd64)  ARCH="Linux_x86_64" ;;
    aarch64|arm64) ARCH="Linux_arm64" ;;
    armv7l)        ARCH="Linux_armv7hf" ;;
    armv6l)        ARCH="Linux_armv6hf" ;;
    *)             err "不支持的架构: $(uname -m)" ;;
  esac
}

fetch_version() {
  local tag=""
  VERSION=""
  if have curl; then
    tag=$(curl -fsSL --max-time 15 -H 'User-Agent: NB-Panel-Installer' \
      "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
      | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true)
    if [[ -z "$tag" ]]; then
      tag=$(curl -fsSL -o /dev/null -w '%{url_effective}' \
        "https://github.com/${REPO}/releases/latest" 2>/dev/null | sed 's#.*/tag/##' || true)
    fi
  elif have wget; then
    tag=$(wget -qO- --timeout=15 --header='User-Agent: NB-Panel-Installer' \
      "https://api.github.com/repos/${REPO}/releases/latest" 2>/dev/null \
      | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true)
  fi
  if [[ -n "$tag" && "$tag" =~ ^v?[0-9] ]]; then
    VERSION="$tag"
    [[ "$VERSION" == v* ]] || VERSION="v${VERSION}"
    msg "目标版本: ${VERSION}"
  else
    warn "未获取到上游版本号，使用 latest 通道"
  fi
}

verify_sha256() {
  local archive="$1" name="$2" sums="$3"
  local expected actual
  if ! have sha256sum; then
    warn "未找到 sha256sum，跳过校验"
    return 0
  fi
  expected=$(awk -v n="$name" '$2 == n { print $1; exit }' "$sums")
  if [[ -z "$expected" ]]; then
    warn "校验文件中没有 ${name}，跳过校验"
    return 0
  fi
  actual=$(sha256sum "$archive" | awk '{ print $1 }')
  [[ "$actual" == "$expected" ]] || err "SHA256 校验失败: ${name}"
  ok "SHA256 校验通过"
}

download_release() {
  local base asset sums
  resolve_arch
  [[ -n "$WORKDIR" && -d "$WORKDIR" ]] || WORKDIR=$(mktemp -d)

  if [[ -n "$VERSION" ]]; then
    base="https://github.com/${REPO}/releases/download/${VERSION}"
    sums="${ASSET_PREFIX}_${VERSION#v}_checksums.txt"
  else
    base="https://github.com/${REPO}/releases/latest/download"
    sums=""
  fi

  asset="${ASSET_PREFIX}_${ARCH}.tar.gz"
  ARCHIVE="${WORKDIR}/nbpanel.tar.gz"
  msg "下载 ${ASSET_PREFIX} ${VERSION:-latest} (${ARCH})..."
  download_file "${base}/${asset}" "$ARCHIVE" || err "下载失败: ${base}/${asset}"
  [[ -s "$ARCHIVE" ]] || err "下载文件为空"

  if [[ -n "$sums" ]]; then
    if download_file "${base}/${sums}" "${WORKDIR}/checksums.txt" 2>/dev/null; then
      verify_sha256 "$ARCHIVE" "$asset" "${WORKDIR}/checksums.txt"
    else
      warn "未获取到校验文件，跳过 SHA256 校验"
    fi
  else
    warn "无版本号，跳过 SHA256 校验"
  fi

  tar -tzf "$ARCHIVE" >/dev/null 2>&1 || err "安装包损坏或格式不正确"
  EXTRACT_DIR="${WORKDIR}/extract"
  mkdir -p "$EXTRACT_DIR"
  tar -xzf "$ARCHIVE" -C "$EXTRACT_DIR" || err "解压失败"
}

resolve_binary() {
  local rc=0
  BINARY_SRC=$(find "$EXTRACT_DIR" -type f -name "$BINARY_NAME" -print -quit)
  [[ -n "$BINARY_SRC" ]] || err "安装包中未找到 ${BINARY_NAME}"
  chmod +x "$BINARY_SRC"
  "$BINARY_SRC" --version >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) ;;
    126|127) err "二进制无法在当前系统运行（架构不匹配或文件损坏）" ;;
    *) warn "二进制自检返回 ${rc}，继续安装" ;;
  esac
}

# ---------- 状态判断 ----------
binary_installed() { [[ -f "${INSTALL_DIR}/bin/${BINARY_NAME}" ]]; }
docker_available() { have docker && docker info >/dev/null 2>&1; }

container_exists() {
  local name
  for name in "$CONTAINER_NAME" "$LEGACY_CONTAINER_NAME"; do
    if docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx "$name"; then
      CONTAINER="$name"
      return 0
    fi
  done
  return 1
}

container_data_dir() {
  local db_dir
  db_dir=$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app/db"}}{{.Source}}{{end}}{{end}}' \
    "$CONTAINER" 2>/dev/null || true)
  # 数据布局为 <data_dir>/db，取上一级作为数据根目录
  [[ -n "$db_dir" ]] && dirname "$db_dir"
  return 0
}

container_port() {
  local raw
  raw=$(docker port "$CONTAINER" "${INNER_PORT}/tcp" 2>/dev/null | head -n1 || true)
  printf '%s' "${raw##*:}"
}

# 还原原始端口绑定，保留自定义监听地址（如 127.0.0.1:4000）
resolve_bind() {
  local raw ip port
  BIND_SPEC="${DEFAULT_PORT}:${INNER_PORT}"
  raw=$(docker port "$CONTAINER" "${INNER_PORT}/tcp" 2>/dev/null | head -n1 || true)
  [[ -n "$raw" ]] || return 0
  port="${raw##*:}"
  ip="${raw%:*}"
  ip="${ip#\[}"; ip="${ip%\]}"
  [[ "$port" =~ ^[0-9]+$ ]] || return 0
  case "$ip" in
    ""|0.0.0.0|"::") BIND_SPEC="${port}:${INNER_PORT}" ;;
    *) BIND_SPEC="${ip}:${port}:${INNER_PORT}" ;;
  esac
}

wait_service() {
  local i
  for ((i = 1; i <= READY_TIMEOUT; i++)); do
    if systemctl is-active --quiet "$SERVICE_NAME"; then
      sleep 2
      if systemctl is-active --quiet "$SERVICE_NAME"; then
        return 0
      fi
    fi
    sleep 1
  done
  return 1
}

wait_container() {
  local name="$1" i state
  for ((i = 1; i <= READY_TIMEOUT; i++)); do
    state=$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || true)
    if [[ "$state" == "true" ]]; then
      sleep 2
      state=$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || true)
      if [[ "$state" == "true" ]]; then
        return 0
      fi
    fi
    sleep 1
  done
  return 1
}

# 非 root 服务绑定 1024 以下端口需要 CAP_NET_BIND_SERVICE，用 drop-in 授予
ensure_low_port_caps() {
  local unit="/etc/systemd/system/${SERVICE_NAME}.service"
  local dropdir="/etc/systemd/system/${SERVICE_NAME}.service.d"
  local dropfile="${dropdir}/bind-low-port.conf"
  local unit_port

  unit_port=$(sed -n 's/.*--port \([0-9][0-9]*\).*/\1/p' "$unit" 2>/dev/null | head -n 1)
  [[ -n "$unit_port" ]] || return 0
  if (( unit_port >= 1024 )); then
    return 0
  fi
  [[ -f "$dropfile" ]] && return 0

  mkdir -p "$dropdir"
  {
    printf '[Service]\n'
    printf 'AmbientCapabilities=CAP_NET_BIND_SERVICE\n'
    printf 'CapabilityBoundingSet=CAP_NET_BIND_SERVICE\n'
  } > "$dropfile"
  chmod 644 "$dropfile"
  systemctl daemon-reload
}

# ---------- 二进制安装 ----------
install_binary() {
  have systemctl || err "当前系统没有 systemd，请改用 Docker 安装"
  if binary_installed; then
    warn "已存在二进制安装，请使用 --upgrade"
    return 0
  fi
  if container_exists; then
    warn "检测到 Docker 版同时存在，两种安装方式可能冲突"
  fi

  local port cert_path="" key_path="" tls_args="" proto="http" ip_addr
  prompt_port
  port="$SELECTED_PORT"
  if port_in_use "$port"; then
    warn "端口 ${port} 已被占用"
  fi

  if [[ -n "$OPT_CERT" || -n "$OPT_KEY" ]]; then
    [[ -n "$OPT_CERT" && -n "$OPT_KEY" ]] || err "--cert 与 --key 必须同时提供"
    cert_path="$OPT_CERT"
    key_path="$OPT_KEY"
  elif [[ "$ASSUME_YES" -eq 0 ]]; then
    local https=""
    readp "启用 HTTPS? [y/N]: " https
    if [[ "$https" =~ ^[Yy] ]]; then
      readp "TLS 证书路径: " cert_path
      readp "TLS 私钥路径: " key_path
    fi
  fi

  if [[ -n "$cert_path" ]]; then
    cert_path=$(realpath -- "$cert_path" 2>/dev/null || printf '%s' "$cert_path")
    key_path=$(realpath -- "$key_path" 2>/dev/null || printf '%s' "$key_path")
    [[ -f "$cert_path" ]] || err "证书文件不存在: ${cert_path}"
    [[ -f "$key_path" ]] || err "私钥文件不存在: ${key_path}"
    tls_args=" --cert ${INSTALL_DIR}/certs/server.crt --key ${INSTALL_DIR}/certs/server.key"
    proto="https"
  fi

  echo
  if ! confirm "确认安装? [Y/n]:" y; then
    echo
    warn "安装已取消"
    return 0
  fi

  fetch_version
  download_release
  resolve_binary
  ip_addr=$(get_ip)

  msg "创建系统用户..."
  if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    useradd --system --home-dir "$INSTALL_DIR" --shell /bin/false "$SERVICE_USER"
  fi

  msg "创建目录..."
  mkdir -p "$INSTALL_DIR"/{bin,db,logs,certs}

  msg "安装二进制文件..."
  install -m 755 -o root -g root "$BINARY_SRC" "$INSTALL_DIR/bin/$BINARY_NAME"
  ln -sf "$INSTALL_DIR/bin/$BINARY_NAME" "/usr/local/bin/$BINARY_NAME" || warn "符号链接创建失败，可忽略"

  {
    printf 'PORT=%s\n' "$port"
    printf 'DB_PATH=%s/db/database.db\n' "$INSTALL_DIR"
  } > "$INSTALL_DIR/config.env"

  if [[ -n "$cert_path" ]]; then
    msg "安装证书..."
    install -m 644 "$cert_path" "$INSTALL_DIR/certs/server.crt"
    install -m 600 "$key_path" "$INSTALL_DIR/certs/server.key"
    {
      printf 'CERT_PATH=%s/certs/server.crt\n' "$INSTALL_DIR"
      printf 'KEY_PATH=%s/certs/server.key\n' "$INSTALL_DIR"
    } >> "$INSTALL_DIR/config.env"
  fi

  chown -R "$SERVICE_USER:$SERVICE_USER" "$INSTALL_DIR/db" "$INSTALL_DIR/logs" "$INSTALL_DIR/certs"
  chown "$SERVICE_USER:$SERVICE_USER" "$INSTALL_DIR" "$INSTALL_DIR/config.env"

  msg "注册 systemd 服务..."
  cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=NB-Panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${SERVICE_USER}
Group=${SERVICE_USER}
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=-${INSTALL_DIR}/config.env
ExecStart=${INSTALL_DIR}/bin/${BINARY_NAME} --port ${port}${tls_args}
Restart=always
RestartSec=5
NoNewPrivileges=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

  ensure_low_port_caps
  systemctl daemon-reload
  systemctl enable --quiet "$SERVICE_NAME"
  systemctl start "$SERVICE_NAME" || true
  if ! wait_service; then
    journalctl -u "$SERVICE_NAME" -n 20 --no-pager 2>/dev/null || true
    err "服务启动失败，请检查上方日志"
  fi

  echo
  sep
  printf ' %s安装完成%s\n' "$G" "$N"
  sep
  printf '   URL:     %s%s://%s:%s%s\n' "$C" "$proto" "$ip_addr" "$port" "$N"
  printf '   配置:    %s/config.env\n' "$INSTALL_DIR"
  printf '   路径:    %s/bin/%s\n' "$INSTALL_DIR" "$BINARY_NAME"
  printf '   %s首次打开面板时请设置管理员账户%s\n' "$Y" "$N"
  sep
  echo
}

upgrade_binary() {
  if ! binary_installed; then
    warn "二进制版未安装"
    return 0
  fi

  fetch_version
  download_release
  resolve_binary

  local target="${INSTALL_DIR}/bin/${BINARY_NAME}"
  local backup="${target}.bak"
  msg "备份当前版本..."
  install -m 755 "$target" "$backup"

  msg "停止服务并替换二进制..."
  systemctl stop "$SERVICE_NAME" 2>/dev/null || true
  if ! install -m 755 "$BINARY_SRC" "$target"; then
    install -m 755 "$backup" "$target"
    systemctl start "$SERVICE_NAME" 2>/dev/null || true
    err "替换二进制失败，已恢复旧版本"
  fi

  ensure_low_port_caps
  if systemctl start "$SERVICE_NAME" && wait_service; then
    rm -f "$backup"
    ok "二进制升级完成"
    return 0
  fi

  warn "新版本启动失败，正在回滚..."
  install -m 755 "$backup" "$target"
  systemctl start "$SERVICE_NAME" 2>/dev/null || true
  err "升级失败，已回滚到旧版本"
}

uninstall_binary() {
  if ! binary_installed; then
    warn "二进制版未安装"
    return 0
  fi

  if ! confirm "确认卸载二进制版? [y/N]:" n; then
    return 0
  fi

  systemctl stop "$SERVICE_NAME" 2>/dev/null || true
  systemctl disable "$SERVICE_NAME" 2>/dev/null || true
  rm -f "/etc/systemd/system/${SERVICE_NAME}.service"
  rm -rf "/etc/systemd/system/${SERVICE_NAME}.service.d"
  systemctl daemon-reload
  systemctl reset-failed "$SERVICE_NAME" 2>/dev/null || true

  rm -rf "$INSTALL_DIR"
  rm -f "/usr/local/bin/${BINARY_NAME}"

  if id "$SERVICE_USER" >/dev/null 2>&1; then
    userdel "$SERVICE_USER" 2>/dev/null || true
  fi

  ok "二进制版已卸载（含服务、用户与全部文件）"
}

# ---------- Docker ----------
install_docker() {
  docker_available || err "Docker 未安装或未运行，请先启动 Docker"
  if container_exists; then
    warn "已检测到容器 ${CONTAINER}，请使用 --upgrade"
    return 0
  fi

  local port ip_addr
  echo
  sep
  printf ' %sDocker 安装%s\n' "$B" "$N"
  sep

  prompt_port
  port="$SELECTED_PORT"
  if port_in_use "$port"; then
    warn "端口 ${port} 已被占用"
  fi

  prompt_data_dir

  echo
  if ! confirm "确认安装? [Y/n]:" y; then
    echo
    warn "安装已取消"
    return 0
  fi

  ip_addr=$(get_ip)

  msg "创建数据目录..."
  mkdir -p "$DATA_DIR"/{logs,public,db}
  chmod 755 "$DATA_DIR" "$DATA_DIR/logs" "$DATA_DIR/public"
  chmod 700 "$DATA_DIR/db"

  msg "拉取 Docker 镜像..."
  docker pull "$DOCKER_IMAGE" || err "镜像拉取失败: ${DOCKER_IMAGE}"

  msg "启动容器..."
  docker run -d \
    --name "$CONTAINER_NAME" \
    --restart=always \
    --log-opt max-size=10m \
    --log-opt max-file=3 \
    -p "${port}:${INNER_PORT}" \
    -e PORT="${INNER_PORT}" \
    -v "${DATA_DIR}/logs:/app/logs" \
    -v "${DATA_DIR}/db:/app/db" \
    -v "${DATA_DIR}/public:/app/public" \
    "$DOCKER_IMAGE" >/dev/null || err "容器启动失败"

  if ! wait_container "$CONTAINER_NAME"; then
    docker logs --tail 20 "$CONTAINER_NAME" 2>&1 || true
    err "容器未正常运行，请检查上方日志"
  fi

  echo
  sep
  printf ' %s安装完成%s\n' "$G" "$N"
  sep
  printf '   数据:    %s\n' "$DATA_DIR"
  printf '   URL:     %shttp://%s:%s%s\n' "$C" "$ip_addr" "$port" "$N"
  printf '   %s首次打开面板时请设置管理员账户%s\n' "$Y" "$N"
  sep
  echo
}

upgrade_docker() {
  docker_available || err "Docker 未安装或未运行"
  if ! container_exists; then
    warn "Docker 版未安装"
    return 0
  fi

  local data_dir new_name
  resolve_bind
  data_dir=$(container_data_dir)

  if [[ -z "$data_dir" ]]; then
    data_dir="$DEFAULT_DATA_DIR"
    [[ -d "$data_dir" ]] || err "无法识别容器数据目录，请手动升级"
  fi
  is_safe_data_dir "$data_dir" || err "数据目录不安全或过于宽泛: ${data_dir}"

  msg "拉取最新镜像..."
  docker pull "$DOCKER_IMAGE" || err "镜像拉取失败: ${DOCKER_IMAGE}"

  msg "重建容器（绑定 ${BIND_SPEC}，数据 ${data_dir}）..."
  mkdir -p "$data_dir"/{logs,public,db}
  chmod 755 "$data_dir" "$data_dir/logs" "$data_dir/public"
  chmod 700 "$data_dir/db"

  # 停旧容器但保留，新容器以临时名启动；失败时自动恢复旧容器
  docker stop "$CONTAINER" >/dev/null 2>&1 || true
  new_name="${CONTAINER}-new"
  docker rm -f "$new_name" >/dev/null 2>&1 || true

  if ! docker run -d \
    --name "$new_name" \
    --restart=always \
    --log-opt max-size=10m \
    --log-opt max-file=3 \
    -p "$BIND_SPEC" \
    -e PORT="${INNER_PORT}" \
    -v "${data_dir}/logs:/app/logs" \
    -v "${data_dir}/db:/app/db" \
    -v "${data_dir}/public:/app/public" \
    "$DOCKER_IMAGE" >/dev/null; then
    docker rm -f "$new_name" >/dev/null 2>&1 || true
    docker start "$CONTAINER" >/dev/null 2>&1 || true
    err "新容器启动失败，已恢复旧容器"
  fi

  if ! wait_container "$new_name"; then
    docker logs --tail 20 "$new_name" 2>&1 || true
    docker rm -f "$new_name" >/dev/null 2>&1 || true
    docker start "$CONTAINER" >/dev/null 2>&1 || true
    err "新容器未正常运行，已恢复旧容器"
  fi

  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker rename "$new_name" "$CONTAINER"
  ok "Docker 升级完成"
}

uninstall_docker() {
  if ! docker_available; then
    warn "Docker 未安装或未运行"
    return 0
  fi
  if ! container_exists; then
    warn "Docker 版未安装"
    return 0
  fi

  if ! confirm "确认卸载 Docker 版? [y/N]:" n; then
    return 0
  fi

  local data_dir
  data_dir=$(container_data_dir)

  docker stop "$CONTAINER" >/dev/null 2>&1 || true
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  docker rm -f "${CONTAINER_NAME}-new" "${LEGACY_CONTAINER_NAME}-new" >/dev/null 2>&1 || true
  docker rmi "$DOCKER_IMAGE" >/dev/null 2>&1 || true

  if [[ -z "$data_dir" ]]; then
    ok "Docker 版已卸载"
    return 0
  fi

  if confirm "删除数据目录 ${data_dir}? [y/N]:" n; then
    is_safe_data_dir "$data_dir" || err "拒绝删除危险路径: ${data_dir}"
    rm -rf "$data_dir"
    ok "Docker 版与数据目录已删除"
    return 0
  fi

  ok "Docker 版已卸载（数据目录保留: ${data_dir}）"
}

# ---------- 状态 / 日志 / 重启 ----------
show_status() {
  local port="" ver=""
  echo
  echo "  二进制:"
  if binary_installed; then
    port=$(sed -n 's/^PORT=//p' "$INSTALL_DIR/config.env" 2>/dev/null || true)
    ver=$("$INSTALL_DIR/bin/$BINARY_NAME" --version 2>/dev/null | head -n1 || true)
    if systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null; then
      echo "    状态: 运行中"
      echo "    端口: ${port:-$DEFAULT_PORT}"
    else
      echo "    状态: 已停止"
    fi
    [[ -z "$ver" ]] || echo "    版本: ${ver}"
  else
    echo "    未安装"
  fi

  echo
  echo "  Docker:"
  if container_exists; then
    port=$(container_port)
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER"; then
      echo "    状态: 运行中"
      echo "    端口: ${port:-$DEFAULT_PORT}"
      echo "    数据: $(container_data_dir)"
    else
      echo "    状态: 已停止"
    fi
  else
    echo "    未安装"
  fi
  echo
}

show_logs() {
  if container_exists; then
    docker logs --tail 50 "$CONTAINER"
  elif binary_installed; then
    journalctl -u "$SERVICE_NAME" -n 50 --no-pager
  else
    warn "未检测到已安装的 NB-Panel"
  fi
}

restart_panel() {
  if container_exists; then
    docker restart "$CONTAINER" >/dev/null
    ok "Docker 容器已重启"
  elif binary_installed; then
    systemctl restart "$SERVICE_NAME"
    ok "systemd 服务已重启"
  else
    warn "未检测到已安装的 NB-Panel"
  fi
}

# ---------- 菜单 ----------
install_menu() {
  local method=""
  echo
  sep
  printf ' %s选择安装方式%s\n' "$B" "$N"
  sep
  echo "   1. 二进制 (systemd)"
  echo "   2. Docker"
  sep
  readp "请选择 [1/2]: " method
  echo

  case "$method" in
    2) install_docker ;;
    *) install_binary ;;
  esac
}

uninstall_menu() {
  local has_bin=0 has_dkr=0 u=""
  if binary_installed; then has_bin=1; fi
  if container_exists; then has_dkr=1; fi

  if [[ $has_bin -eq 1 && $has_dkr -eq 1 ]]; then
    echo "  检测到两种安装方式:"
    echo "    1) 二进制"
    echo "    2) Docker"
    echo "    3) 全部"
    readp "请选择 [1/2/3]: " u
    case "$u" in
      2) uninstall_docker ;;
      3) uninstall_binary; uninstall_docker ;;
      *) uninstall_binary ;;
    esac
  elif [[ $has_dkr -eq 1 ]]; then
    uninstall_docker
  elif [[ $has_bin -eq 1 ]]; then
    uninstall_binary
  else
    warn "未检测到已安装的 NB-Panel"
  fi
}

main_menu() {
  local choice=""
  while :; do
    echo
    printf ' %s------------------------------------------------%s\n' "$B$C" "$N"
    printf ' %s     NB-Panel 管理脚本%s\n' "$B$C" "$N"
    printf ' %s  github.com/lima-droid/NB-Panel%s\n' "$B$C" "$N"
    printf ' %s------------------------------------------------%s\n' "$B$C" "$N"
    echo
    echo "    1. 安装"
    echo "    2. 卸载"
    echo "    3. 升级"
    echo "    4. 状态"
    echo "    5. 日志"
    echo "    6. 重启"
    echo "    0. 退出"
    echo
    readp "请选择 [0-6]: " choice

    case "$choice" in
      1) install_menu ;;
      2) echo; uninstall_menu ;;
      3)
        echo
        if container_exists; then
          upgrade_docker
        elif binary_installed; then
          upgrade_binary
        else
          warn "未检测到已安装的 NB-Panel"
        fi
        ;;
      4) show_status ;;
      5) show_logs ;;
      6) restart_panel ;;
      0) exit 0 ;;
      *) warn "无效选项" ;;
    esac

    echo
    readp "按回车键返回... " _ || true
  done
}

# ---------- 主入口 ----------
usage() {
  cat <<'EOF'
用法: bash install.sh [选项]

  -b, --binary          二进制安装 (systemd)
  -d, --docker          Docker 安装
  -u, --upgrade         升级已安装版本
  -r, --remove          卸载二进制版
  -R, --remove-docker   卸载 Docker 版
  -s, --status          查看状态
  -l, --logs            查看日志
  -k, --restart         重启服务

  -y, --yes             免交互确认
      --port <端口>     指定监听端口
      --data-dir <目录> 指定数据目录（Docker）
      --cert <路径>     TLS 证书（二进制）
      --key <路径>      TLS 私钥（二进制）
  -h, --help            显示帮助

  (无参数)              进入交互菜单
EOF
}

main() {
  local action=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -b|--binary)        action="install_binary" ;;
      -d|--docker)        action="install_docker" ;;
      -u|--upgrade)       action="upgrade" ;;
      -r|--remove)        action="uninstall_binary" ;;
      -R|--remove-docker) action="uninstall_docker" ;;
      -s|--status)        action="show_status" ;;
      -l|--logs)          action="show_logs" ;;
      -k|--restart)       action="restart_panel" ;;
      -y|--yes)           ASSUME_YES=1 ;;
      --port)             shift; OPT_PORT="${1:-}" ;;
      --data-dir)         shift; OPT_DATA_DIR="${1:-}" ;;
      --cert)             shift; OPT_CERT="${1:-}" ;;
      --key)              shift; OPT_KEY="${1:-}" ;;
      -h|--help)          usage; exit 0 ;;
      *)                  usage; exit 1 ;;
    esac
    shift
  done

  case "$action" in
    ""|install_binary|install_docker|upgrade|uninstall_binary|uninstall_docker|restart_panel)
      check_platform
      check_root
      ;;
  esac

  case "$action" in
    install_binary)     install_binary ;;
    install_docker)     install_docker ;;
    uninstall_binary)   uninstall_binary ;;
    uninstall_docker)   uninstall_docker ;;
    upgrade)
      if container_exists; then
        upgrade_docker
      elif binary_installed; then
        upgrade_binary
      else
        warn "未检测到已安装的 NB-Panel"
      fi
      ;;
    show_status)        show_status ;;
    show_logs)          show_logs ;;
    restart_panel)      restart_panel ;;
    "")
      if [[ -t 0 ]]; then
        main_menu
      else
        usage
        exit 1
      fi
      ;;
  esac
}

main "$@"
