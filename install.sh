#!/usr/bin/env bash
# MTP Node Agent one-click installer (Linux amd64). Run as root.
#
# Network install (recommended):
#   curl -fsSL https://raw.githubusercontent.com/727263/mtp-node-agent-releases/main/install.sh | bash
#   curl -fsSL .../install.sh | PANEL_ALLOW_IP=1.2.3.4,5.6.7.8 bash
#
# Local:
#   sudo bash install.sh
#   sudo FAKETLS_DOMAIN=cloudflare.com bash install.sh
#
# Env:
#   FAKETLS_DOMAIN PUBLIC_IP PANEL_ALLOW_IP LISTEN PREFIX
#   SKIP_TZ=1 SKIP_FIREWALL=1 REPO_BIN RELEASES_REPO
#   AGENT_NOFILE=65536 AGENT_MEM_PERCENT=70
#   PORT_MIN=20000 PORT_MAX=30000
set -euo pipefail
umask 077
RELEASE_VERSION="0.4.0"
RELEASE_SHA256="a1fdce611dcf7e07099b1212b55785ed732393ea237408ad2ec9ff2937980c91"
ASSET="mtp-agent-linux-amd64"
VERIFY_ONLY=0
if [[ "${1:-}" == "--verify" ]]; then VERIFY_ONLY=1; fi

# Capture CLI overrides before defaults / detect
_EXPLICIT_PANEL_ALLOW_IP="${PANEL_ALLOW_IP-}"
_EXPLICIT_PUBLIC_IP="${PUBLIC_IP-}"

PREFIX="${PREFIX:-/opt/mtp-agent}"
SERVICE_NAME="${SERVICE_NAME:-mtp-agent}"
LISTEN="${LISTEN:-:9100}"
FAKETLS_DOMAIN="${FAKETLS_DOMAIN:-storage.googleapis.com}"
PUBLIC_IP="${PUBLIC_IP:-}"
PANEL_ALLOW_IP="${PANEL_ALLOW_IP:-}"
REPO_BIN="${REPO_BIN:-}"
RELEASES_REPO="${RELEASES_REPO:-727263/mtp-node-agent-releases}"
SKIP_TZ="${SKIP_TZ:-0}"
SKIP_FIREWALL="${SKIP_FIREWALL:-0}"
AGENT_NOFILE="${AGENT_NOFILE:-65536}"
AGENT_MEM_PERCENT="${AGENT_MEM_PERCENT:-70}"
PORT_MIN="${PORT_MIN:-20000}"
PORT_MAX="${PORT_MAX:-30000}"

info() { echo "[INFO] $*" >&2; }
warn() { echo "[WARN] $*" >&2; }
error() { echo "[ERR ] $*" >&2; exit 1; }

systemctl_ok() {
  local n=0
  while [[ "$n" -lt 3 ]]; do
    if systemctl "$@" 2>/dev/null; then
      return 0
    fi
    n=$((n + 1))
    if [[ "$n" -lt 3 ]]; then
      warn "systemctl $* 执行失败，重试 ${n}/3..."
      sleep 2
    fi
  done
  return 1
}

start_service() {
  systemctl_ok daemon-reload && systemctl_ok enable "${SERVICE_NAME}" && systemctl_ok restart "${SERVICE_NAME}"
}

set_timezone_shanghai() {
  local target="Asia/Shanghai"
  local current=""
  if [[ "${SKIP_TZ}" == "1" ]]; then
    warn "SKIP_TZ=1, skip timezone"
    return 0
  fi
  if command -v timedatectl >/dev/null 2>&1; then
    current="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
    if [[ "${current}" == "${target}" ]]; then
      info "Timezone already ${target}"
      return 0
    fi
    if timedatectl set-timezone "${target}" 2>/dev/null; then
      info "Timezone set to ${target}"
      return 0
    fi
    warn "timedatectl failed, trying /etc/localtime..."
  fi
  if [[ -f "/usr/share/zoneinfo/${target}" ]]; then
    ln -sf "/usr/share/zoneinfo/${target}" /etc/localtime
    echo "${target}" >/etc/timezone 2>/dev/null || true
    info "Timezone set to ${target}"
  else
    warn "zoneinfo/${target} not found, skip timezone"
  fi
}


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || pwd)"
TMP_BIN=""
cleanup() {
  if [[ -n "${TMP_BIN}" && -f "${TMP_BIN}" ]]; then
    rm -f "${TMP_BIN}"
  fi
}
trap cleanup EXIT

fetch_release() {
  local url="https://github.com/${RELEASES_REPO}/releases/download/v${RELEASE_VERSION}/${ASSET}"
  TMP_BIN="$(mktemp /tmp/mtp-download-XXXXXX)"
  info "下载 v${RELEASE_VERSION} 的 Linux AMD64 程序"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$TMP_BIN" "$url" || error "下载失败"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$TMP_BIN" "$url" || error "下载失败"
  else
    error "请先安装 curl 或 wget"
  fi
  SRC_BIN="$TMP_BIN"
}

verify_binary() {
  local actual
  command -v sha256sum >/dev/null 2>&1 || error "请先安装 sha256sum"
  actual="$(sha256sum "$SRC_BIN" | awk '{print $1}')"
  [[ "$actual" == "${EXPECTED_SHA256:-$RELEASE_SHA256}" ]] || error "SHA-256 校验失败，请确认安装脚本与程序版本一致"
  info "v${RELEASE_VERSION} 校验成功  $actual"
}

detect_public_ip() {
  curl -4 -fsS --max-time 5 https://ifconfig.me 2>/dev/null \
    || curl -4 -fsS --max-time 5 https://ip.sb 2>/dev/null \
    || curl -4 -fsS --max-time 5 https://api.ipify.org 2>/dev/null \
    || true
}

detect_ssh_client_ip() {
  local ip=""
  if [[ -n "${SSH_CLIENT:-}" ]]; then
    ip="${SSH_CLIENT%% *}"
  elif [[ -n "${SSH_CONNECTION:-}" ]]; then
    ip="${SSH_CONNECTION%% *}"
  fi
  if [[ "${ip}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || [[ "${ip}" == *:* ]]; then
    echo "${ip}"
  fi
}

panel_port_from_listen() {
  local p="${LISTEN##*:}"
  if [[ "${p}" =~ ^[0-9]+$ ]]; then
    echo "${p}"
  else
    echo "9100"
  fi
}

yaml_set() {
  local file="$1" key="$2" val="$3"
  if grep -qE "^${key}:" "${file}"; then
    sed -i.bak -E "s|^${key}:.*|${key}: \"${val}\"|" "${file}"
    rm -f "${file}.bak"
  else
    echo "${key}: \"${val}\"" >>"${file}"
  fi
}

yaml_get() {
  local file="$1" key="$2"
  grep -E "^${key}:" "${file}" 2>/dev/null | head -1 \
    | sed -E "s/^${key}:[[:space:]]*//; s/^\"//; s/\"$//; s/^'//; s/'$//" || true
}

# Piped installs must not pick up unrelated files in the working directory.
SRC_BIN="$REPO_BIN"
if [[ -z "$SRC_BIN" && -n "${BASH_SOURCE[0]:-}" && -f "$SCRIPT_DIR/$ASSET" ]]; then
  SRC_BIN="$SCRIPT_DIR/$ASSET"
fi
if [[ -z "$SRC_BIN" ]]; then fetch_release; fi
verify_binary
if [[ "$VERIFY_ONLY" == 1 ]]; then exit 0; fi
[[ "$(id -u)" == 0 ]] || error "请以 root 身份运行"
[[ "$(uname -s)" == Linux && "$(uname -m)" == x86_64 ]] || error "此安装包仅支持 Linux AMD64"
CFG="$PREFIX/config.yaml"
if [[ -f "$CFG" ]]; then
  LISTEN="$(yaml_get "$CFG" listen)"
  LISTEN="${LISTEN:-:9100}"
  FAKETLS_DOMAIN="$(yaml_get "$CFG" faketls_domain)"
  PORT_MIN="$(yaml_get "$CFG" port_min)"
  PORT_MAX="$(yaml_get "$CFG" port_max)"
  PORT_MIN="${PORT_MIN:-20000}"
  PORT_MAX="${PORT_MAX:-30000}"
fi
PANEL_PORT="$(panel_port_from_listen)"
[[ "$PORT_MIN" =~ ^[1-9][0-9]{0,4}$ && "$PORT_MAX" =~ ^[1-9][0-9]{0,4}$ ]] || error "端口必须为有效整数"
(( PORT_MIN <= PORT_MAX && PORT_MAX <= 65535 )) || error "请检查起始端口和结束端口"
(( PANEL_PORT < PORT_MIN || PANEL_PORT > PORT_MAX )) || error "端口范围不能包含管理端口"
set_timezone_shanghai
mkdir -p "$PREFIX/bin" "$PREFIX/data"
if [[ -f "$PREFIX/bin/mtp-agent" ]]; then
  install -m 755 "$PREFIX/bin/mtp-agent" "$PREFIX/bin/mtp-agent.bak"
fi
install -m 755 "$SRC_BIN" "$PREFIX/bin/mtp-agent.new"
mv -f "$PREFIX/bin/mtp-agent.new" "$PREFIX/bin/mtp-agent"
printf '%s\n' "$RELEASE_VERSION" >"$PREFIX/VERSION"


# Resolve public IP: explicit CLI > auto-detect (panel_allow_ip is NOT set at install; use panel Settings)
if [[ -z "${_EXPLICIT_PUBLIC_IP}" ]]; then
  PUBLIC_IP="$(detect_public_ip)"
else
  PUBLIC_IP="${_EXPLICIT_PUBLIC_IP}"
fi

if [[ -n "${_EXPLICIT_PANEL_ALLOW_IP}" ]]; then
  PANEL_ALLOW_IP="${_EXPLICIT_PANEL_ALLOW_IP}"
else
  PANEL_ALLOW_IP=""
fi

FRESH_INSTALL=0
API_TOKEN=""
PANEL_PASS=""

if [[ ! -f "$CFG" ]]; then
  FRESH_INSTALL=1
  API_TOKEN="$(openssl rand -hex 32 2>/dev/null || head -c 32 /dev/urandom | xxd -p -c 32)"
  PANEL_PASS="$(openssl rand -hex 16 2>/dev/null || head -c 16 /dev/urandom | xxd -p)"
  cat >"$CFG" <<EOF
listen: "${LISTEN}"
api_token: "${API_TOKEN}"
panel_user: "admin"
panel_pass: "${PANEL_PASS}"
public_ip: "${PUBLIC_IP}"
panel_allow_ip: "${PANEL_ALLOW_IP}"
faketls_domain: "${FAKETLS_DOMAIN}"
data_dir: "${PREFIX}/data"
port_min: ${PORT_MIN}
port_max: ${PORT_MAX}
concurrency: 4096
tolerate_skew_sec: 30
EOF
  chmod 600 "$CFG"
else
  info "沿用已有配置和机器人令牌 $CFG"
  chmod 600 "$CFG"
  # public_ip: CLI overrides; else fill if empty
  if [[ -n "${_EXPLICIT_PUBLIC_IP}" ]]; then
    yaml_set "$CFG" "public_ip" "${_EXPLICIT_PUBLIC_IP}"
    PUBLIC_IP="${_EXPLICIT_PUBLIC_IP}"
  else
    cur="$(yaml_get "$CFG" "public_ip")"
    if [[ -z "${cur}" && -n "${PUBLIC_IP}" ]]; then
      yaml_set "$CFG" "public_ip" "${PUBLIC_IP}"
    elif [[ -n "${cur}" ]]; then
      PUBLIC_IP="${cur}"
    fi
  fi

  # panel_allow_ip: only explicit CLI overrides; otherwise keep existing or leave empty
  if [[ -n "${_EXPLICIT_PANEL_ALLOW_IP}" ]]; then
    yaml_set "$CFG" "panel_allow_ip" "${_EXPLICIT_PANEL_ALLOW_IP}"
    PANEL_ALLOW_IP="${_EXPLICIT_PANEL_ALLOW_IP}"
  else
    cur="$(yaml_get "$CFG" "panel_allow_ip")"
    PANEL_ALLOW_IP="${cur}"
    if ! grep -qE '^panel_allow_ip:' "$CFG"; then
      echo "panel_allow_ip: \"\"" >>"$CFG"
    fi
  fi

fi

if [[ -n "${PUBLIC_IP}" ]]; then
  info "Public IP: ${PUBLIC_IP}"
else
  warn "Could not detect public IP; set PUBLIC_IP=... or in panel"
fi
if [[ -n "${PANEL_ALLOW_IP}" ]]; then
  info "Panel/API allow IPs: ${PANEL_ALLOW_IP}"
else
  info "Panel/API IP filter: off (set panel_allow_ip in panel Settings after login)"
fi

# systemd + resource limits
MEM_BYTES=""
if [[ "${AGENT_MEM_PERCENT}" =~ ^[0-9]+$ ]] && [[ "${AGENT_MEM_PERCENT}" -gt 0 ]]; then
  MEM_BYTES="$(awk -v p="${AGENT_MEM_PERCENT}" \
    '/^MemTotal:/ {printf "%d", $2 * 1024 / 100 * p}' /proc/meminfo 2>/dev/null || true)"
fi

{
  cat <<EOF
[Unit]
Description=MTP Node Agent
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
WorkingDirectory=${PREFIX}
Environment=TZ=Asia/Shanghai
ExecStart=${PREFIX}/bin/mtp-agent -config ${CFG}
Restart=always
RestartSec=3
LimitNOFILE=${AGENT_NOFILE}
AmbientCapabilities=CAP_NET_BIND_SERVICE
EOF
  if [[ -n "${MEM_BYTES}" && "${MEM_BYTES}" -gt 0 ]]; then
    echo "MemoryAccounting=yes"
    echo "MemoryMax=${MEM_BYTES}"
    info "Resource limits: NOFILE=${AGENT_NOFILE} MemoryMax=$((MEM_BYTES / 1024 / 1024)) MiB (${AGENT_MEM_PERCENT}%)"
  else
    info "Resource limits: NOFILE=${AGENT_NOFILE} (no MemoryMax)"
  fi
  cat <<'EOF'

[Install]
WantedBy=multi-user.target
EOF
} >/etc/systemd/system/${SERVICE_NAME}.service

# ---------- firewall ----------
iptables_rebuild_panel_allow() {
  local port="$1"
  local ip
  while iptables -D INPUT -p tcp --dport "${port}" -j DROP -m comment --comment "mtp-agent-api-deny" 2>/dev/null; do :; done
  while iptables -D INPUT -p tcp --dport "${port}" -j ACCEPT -m comment --comment "mtp-agent-api" 2>/dev/null; do :; done
  while iptables -D INPUT -p tcp -s 127.0.0.1 --dport "${port}" -j ACCEPT -m comment --comment "mtp-agent-api-local" 2>/dev/null; do :; done
  if [[ -n "${PANEL_ALLOW_IP}" ]]; then
    IFS=',' read -ra _ips <<< "${PANEL_ALLOW_IP}"
    for ip in "${_ips[@]}"; do
      ip="$(echo "${ip}" | xargs)"
      [[ -n "${ip}" ]] || continue
      while iptables -D INPUT -p tcp -s "${ip}" --dport "${port}" -j ACCEPT -m comment --comment "mtp-agent-api" 2>/dev/null; do :; done
    done
    iptables -I INPUT -p tcp --dport "${port}" -j DROP -m comment --comment "mtp-agent-api-deny" || true
    iptables -I INPUT -p tcp -s 127.0.0.1 --dport "${port}" -j ACCEPT -m comment --comment "mtp-agent-api-local" || true
    for ip in "${_ips[@]}"; do
      ip="$(echo "${ip}" | xargs)"
      [[ -n "${ip}" ]] || continue
      iptables -I INPUT -p tcp -s "${ip}" --dport "${port}" -j ACCEPT -m comment --comment "mtp-agent-api" || true
    done
  else
    iptables -I INPUT -p tcp --dport "${port}" -j ACCEPT -m comment --comment "mtp-agent-api" || true
  fi
}

persist_iptables() {
  if command -v netfilter-persistent >/dev/null 2>&1; then
    netfilter-persistent save >/dev/null 2>&1 || true
  elif command -v service >/dev/null 2>&1 && [[ -f /etc/init.d/iptables ]]; then
    service iptables save >/dev/null 2>&1 || true
  else
    mkdir -p /etc/iptables
    iptables-save >/etc/iptables/rules.v4 2>/dev/null || true
    ip6tables-save >/etc/iptables/rules.v6 2>/dev/null || true
  fi
}

open_firewall() {
  if [[ "${SKIP_FIREWALL}" == "1" ]]; then
    warn "SKIP_FIREWALL=1, skip firewall"
    return 0
  fi
  if [[ "${PORT_MIN}" -gt "${PORT_MAX}" ]]; then
    warn "invalid port range ${PORT_MIN}-${PORT_MAX}, skip firewall"
    return 0
  fi

  local opened=0
  local allow_note="any"
  local ip
  [[ -n "${PANEL_ALLOW_IP}" ]] && allow_note="${PANEL_ALLOW_IP}"

  if command -v ufw >/dev/null 2>&1; then
    info "UFW: panel ${PANEL_PORT}←${allow_note}; MTP ${PORT_MIN}:${PORT_MAX}"
    ufw delete allow "${PANEL_PORT}/tcp" >/dev/null 2>&1 || true
    if [[ -n "${PANEL_ALLOW_IP}" ]]; then
      IFS=',' read -ra _ips <<< "${PANEL_ALLOW_IP}"
      for ip in "${_ips[@]}"; do
        ip="$(echo "${ip}" | xargs)"
        [[ -n "${ip}" ]] || continue
        ufw allow from "${ip}" to any port "${PANEL_PORT}" proto tcp comment 'mtp-agent-api' >/dev/null 2>&1 || true
      done
    else
      ufw allow "${PANEL_PORT}/tcp" comment 'mtp-agent-api' >/dev/null 2>&1 || true
    fi
    ufw allow "${PORT_MIN}:${PORT_MAX}/tcp" comment 'mtp-accounts' >/dev/null 2>&1 || true
    if ufw status 2>/dev/null | grep -qi "Status: active"; then
      info "UFW active"
    else
      warn "UFW inactive; rules written. Enable carefully after allowing SSH: ufw enable"
    fi
    opened=1
  fi

  if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
    info "firewalld: panel←${allow_note}; MTP ${PORT_MIN}-${PORT_MAX}"
    firewall-cmd --permanent --remove-port="${PANEL_PORT}/tcp" >/dev/null 2>&1 || true
    if [[ -n "${PANEL_ALLOW_IP}" ]]; then
      IFS=',' read -ra _ips <<< "${PANEL_ALLOW_IP}"
      for ip in "${_ips[@]}"; do
        ip="$(echo "${ip}" | xargs)"
        [[ -n "${ip}" ]] || continue
        firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${ip}\" port port=\"${PANEL_PORT}\" protocol=\"tcp\" accept" >/dev/null 2>&1 || true
      done
    else
      firewall-cmd --permanent --add-port="${PANEL_PORT}/tcp" >/dev/null 2>&1 || true
    fi
    firewall-cmd --permanent --add-port="${PORT_MIN}-${PORT_MAX}/tcp" >/dev/null 2>&1 || true
    firewall-cmd --reload >/dev/null 2>&1 || true
    opened=1
  fi

  if command -v iptables >/dev/null 2>&1; then
    info "iptables: panel←${allow_note}; MTP ${PORT_MIN}:${PORT_MAX}"
    iptables_rebuild_panel_allow "${PANEL_PORT}"
    if ! iptables -C INPUT -p tcp --dport "${PORT_MIN}:${PORT_MAX}" -j ACCEPT -m comment --comment "mtp-accounts" 2>/dev/null; then
      iptables -I INPUT -p tcp --dport "${PORT_MIN}:${PORT_MAX}" -j ACCEPT -m comment --comment "mtp-accounts" || true
    fi
    persist_iptables
    opened=1
  fi

  if [[ "${opened}" -eq 0 ]]; then
    warn "No UFW/firewalld/iptables; configure cloud security group:"
    warn "  panel ${PANEL_PORT}/tcp only from: ${allow_note}"
    warn "  MTP ${PORT_MIN}-${PORT_MAX}/tcp"
  else
    warn "Also mirror rules in cloud security group if any"
  fi
}

open_firewall

start_service || error "服务启动失败，请检查 journalctl -u $SERVICE_NAME"
sleep 1
systemctl is-active --quiet "$SERVICE_NAME" || error "节点未能启动，请检查 journalctl -u $SERVICE_NAME"

SHOW_IP="${PUBLIC_IP:-YOUR_IP}"
echo
if [[ "$FRESH_INSTALL" == 1 ]]; then
  echo "==== MTP 普通版 v$RELEASE_VERSION 安装完成 ===="
  echo "管理用户名  admin"
  echo "管理密码  $PANEL_PASS"
  echo "机器人 1 访问令牌  $API_TOKEN"
else
  echo "==== MTP 普通版 v$RELEASE_VERSION 更新完成，已保留原配置 ===="
fi
echo "管理面板  http://$SHOW_IP:$PANEL_PORT/panel/"
echo "机器人节点地址  http://$SHOW_IP:$PANEL_PORT"
echo "机器人 1 起始端口  $PORT_MIN"
echo "机器人 1 结束端口  $PORT_MAX"
echo "面板允许来源  ${PANEL_ALLOW_IP:-未限制，请在设置中添加管理员和机器人服务器的出口 IP}"
echo "配置文件  $CFG"
echo "需要接入更多机器人时，请在管理面板的「机器人管理」中添加。"
echo "请核对每台机器人的端口范围和云安全组。"
