#!/usr/bin/env bash
# MTP 普通版 卸载。所有操作在完整读取脚本后才开始，交互从 SSH 终端读取。
set -euo pipefail
umask 077

die() { printf '已停止  %s\n' "$*" >&2; exit 1; }
cancel() { echo '已取消，未更改节点。'; exit 0; }
ask() {
  printf '%s' "$1" >&2
  IFS= read -r reply <&3 || cancel
}
check_path() {
  [[ ! -L "$1" && "$(realpath -m -- "$1")" == "$1" ]] || die "路径异常或存在符号链接 $1"
}
# 仅删除本节点明确使用的文件，附加文件和挂载目录不递归清理。
remove_files() {
  local item
  for item in "$@"; do
    [[ -e "$item" || -L "$item" ]] || continue
    [[ -f "$item" || -L "$item" ]] || die "不是常规文件，请检查 $item"
    rm -f -- "$item"
  done
}
remove_empty() {
  local dir
  for dir in "$@"; do
    if [[ -d "$dir" ]]; then rmdir -- "$dir" 2>/dev/null || echo "保留非空或挂载目录 $dir"; fi
  done
}

readonly title='MTP 普通版' service='mtp-agent' home='/opt/mtp-agent'
readonly unit="$service.service" unitfile="/etc/systemd/system/$service.service"
readonly data="$home/data"
installed=0
keep_unit=0
check_service() {
  local state
  state="$(systemctl show "$unit" -p LoadState -p FragmentPath -p ActiveState -p WorkingDirectory -p ExecStart)" ||
    grep -Fxq 'LoadState=not-found' <<<"$state" || die "无法确认 $unit 的状态，请检查 systemd"
  if [[ ! -e "$unitfile" && ! -L "$unitfile" ]]; then
    grep -Fxq 'LoadState=not-found' <<<"$state" && grep -Fxq 'ActiveState=inactive' <<<"$state" ||
      die "存在其他路径的服务或仍在运行的进程，请检查 $unit"
    installed=0
    return
  fi
  check_path "$unitfile"
  [[ -f "$unitfile" ]] && grep -Fxq "WorkingDirectory=$home" "$unitfile" &&
    grep -Fxq "ExecStart=$launch" "$unitfile" &&
    grep -Fxq "LoadState=loaded" <<<"$state" &&
    grep -Fxq "FragmentPath=$unitfile" <<<"$state" &&
    grep -Fxq "WorkingDirectory=$home" <<<"$state" &&
    grep -Fq "path=$exe " <<<"$state" && grep -Fq "argv[]=$launch " <<<"$state" || die "服务路径或启动命令不匹配，拒绝卸载 $unit"
  installed=1
}
check_layout() {
  local p
  for p in "$home" "$home/bin" "$data" "$config" "$exe"; do check_path "$p"; done
  check_service
  if [[ ! -e "$home" && "$installed" == 0 ]]; then
    echo "未发现 $title 的默认安装，未做更改。"
    exit 0
  fi
  [[ -f "$config" ]] || die "缺少节点配置 $config"
  if (( !installed )); then
    local other
    for other in /etc/systemd/system/*.service; do
      if [[ -f "$other" ]] && grep -Fxq "WorkingDirectory=$home" "$other"; then
        die "检测到自定义服务 $other，请先核对安装路径"
      fi
    done
  fi
  check_config
}

stop_node() {
  if (( installed )); then
    systemctl stop "$unit"
    local status
    status="$(systemctl show -p ActiveState --value "$unit")"
    [[ "$status" == inactive || "$status" == failed ]] || die "服务仍在运行，保留文件"
    systemctl disable "$unit"
  fi
  # 另有手工启动的实例时，不应在进程运行中移除文件。
  local process
  for process in /proc/[0-9]*/exe; do
    if [[ "$process" -ef "$exe" || "$process" -ef "$exe.bak" ]]; then
      die "仍有节点进程运行，请核对 $process 后再试，保留节点文件"
    fi
  done
  if (( installed && !keep_unit )); then
    remove_files "$unitfile"
    systemctl daemon-reload
  fi
}

readonly config="$home/config.yaml" exe="$home/bin/$service"
readonly launch="$exe -config $config"
check_config() {
  grep -q '^api_token:' "$config" && grep -q '^panel_pass:' "$config" || die "配置与 MTP 节点不符"
  if grep -q '^ad_tag:' "$config"; then die "发现广告版配置，拒绝按普通版卸载"; fi
  local dir
  dir="$(sed -n 's/^data_dir:[[:space:]]*//p' "$config")"
  case "$dir" in
    "$data"|\""$data"\"|\'"$data"\'|data|\"data\"|\'data\') ;;
    *) die "发现自定义或不明确的数据路径，请先核对 $config 中的 data_dir" ;;
  esac
}
uninstall_node() {
  stop_node
  remove_files "$exe" "$exe.bak" "$exe.new" "$home/VERSION"
  remove_empty "$home/bin"
  if [[ "$mode" == 2 ]]; then
    remove_files "$data/accounts.json" "$data/accounts.json.tmp"
    local tmp
    for tmp in "$home"/.config-*.tmp; do
      [[ "${tmp##*/}" =~ ^\.config-[0-9]+\.tmp$ ]] && remove_files "$tmp"
    done
    remove_files "$config.bak" "$config"
    remove_empty "$data" "$home"
    echo "已卸载 $title 并清除节点配置、账号、令牌和流量记录。"
  else
    echo "已卸载 $title，保留 $config 和 $data/。重新安装同版本类型即可沿用数据。"
  fi
}

main() {
  case "${1:-}" in
    -h|--help) echo "用法  bash uninstall.sh [--dry-run]  仅处理 $title 默认安装，--dry-run 只检查。"; return ;;
    ''|--dry-run) ;;
    *) die "不支持此参数，请使用 --help" ;;
  esac
  (( $# <= 1 )) || die "参数过多"
  [[ "$(uname -s)" == Linux && "$(id -u)" == 0 ]] || die "请在 Linux 服务器上以 root 运行"
  check_layout
  printf '\n%s 节点卸载\n服务  %s\n目录  %s\n' "$title" "$unit" "$home"
  if (( !installed )); then echo '服务已移除，仅检测到本地文件。'; fi
  echo '卸载会影响本节点接入的所有机器人。不会修改防火墙、限速规则或云安全组。'
  echo '仅处理本版本的节点及数据，其他节点不受影响。'
  if [[ "${1:-}" == --dry-run ]]; then echo '检查完成，未执行卸载。'; return; fi
  if ! { exec 3</dev/tty; } 2>/dev/null; then die "需要交互终端，请通过 SSH 登录后运行"; fi
  printf '\n  1) 卸载并保留配置和用户数据（默认）\n  2) 卸载并永久删除本节点配置和用户数据\n  0) 取消\n\n'
  ask '请选择 [1]  '
  case "$reply" in
    1|'') mode=1 ;;
    2) mode=2 ;;
    *) cancel ;;
  esac
  if [[ "$mode" == 2 ]]; then
    echo "即将永久删除 $title 的所有本地机器人配置、访问令牌、代理账号、密钥和流量记录。"
    ask '此操作不可撤销，请输入大写 DELETE 确认，其他输入取消  '
    [[ "$reply" == DELETE ]] || cancel
  fi
  # 交互期间可能进行了升级或更换了服务，停服前再次核对。
  local was_installed="$installed"
  check_layout
  [[ "$installed" == "$was_installed" ]] || die "服务状态已改变，请重新运行脚本"
  uninstall_node
}

main "$@"
