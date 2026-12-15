#!/usr/bin/env bash
set -euo pipefail

PO0_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "${PO0_DIR}/install.sh" ]]; then
  PO0_DIR="${PO0_DIR}/po0_whitelist"
fi
INSTALL_SH="${PO0_DIR}/install.sh"
[[ -f "${INSTALL_SH}" ]] || { echo '找不到 install.sh，请检查安装目录。' >&2; exit 1; }
source "${PO0_DIR}/tools/firewall_lib.sh"
source "${PO0_DIR}/tools/terminal.sh"

run_install() {
  if [[ "${EUID}" -eq 0 || "$1" == help ]] ||
    { [[ "$1" == dry-run || "$1" == preview ]] && [[ ! -f "${PO0_CUSTOM_ALLOW_FILE}" || -r "${PO0_CUSTOM_ALLOW_FILE}" ]]; }; then
    bash "${INSTALL_SH}" "$@"
  else
    sudo env SSH_CONNECTION="${SSH_CONNECTION:-}" NO_COLOR="${NO_COLOR:-}" \
      PO0_AUTO_INSTALL="${PO0_AUTO_INSTALL:-1}" bash "${INSTALL_SH}" "$@"
  fi
}

usage() { run_install help; }

print_header() {
  ui_title '地区白名单  /  IPv4'
  ui_modes
  ui_step '◆' '地区规则'
  ui_note "${ui_accent}[1]${ui_reset} 预览配置      ${ui_accent}[2]${ui_reset} 应用配置"
  ui_note "${ui_accent}[3]${ui_reset} 查看状态"
  ui_step '◆' '自定义放行'
  ui_note "${ui_accent}[4]${ui_reset} 查看列表"
  ui_note "${ui_accent}[5]${ui_reset} 添加 IP       ${ui_accent}[6]${ui_reset} 移除 IP"
  ui_step '◆' '本次配置选项'
  ui_note "${ui_accent}[F]${ui_reset} 转发范围      ${ui_accent}[P]${ui_reset} 切换开机恢复"
  printf '\n' >&2
  ui_rule
  ui_note "${ui_warn}[C] 清除规则${ui_reset}    [H] 帮助    [0] 退出"
}

edit_ips() {
  local action="$1" label='添加'
  if [[ "${action}" == remove-ip ]]; then
    label='移除'
    run_install list-ip || return 1
  fi
  while true; do
    ui_read "${label} IPv4 / CIDR，多个用空格分隔 [回车返回]："
    case "${REPLY}" in ''|q|Q) return 0 ;; esac
    if ui_networks "${REPLY}" && (( ${#NETWORKS[@]} )); then break; fi
  done
  ui_note "将${label}：${NETWORKS[*]}"
  ui_read '输入 YES 确认，回车取消：'
  if [[ "${REPLY}" == YES ]]; then run_install "${action}" "${NETWORKS[@]}"; fi
}

run_menu() {
  local forward persist
  local -a extra=()
  local entry
  parse_flags "$@"
  for entry in "${PO0_ALLOW_IPS[@]}"; do extra+=(--allow-ip "${entry}"); done
  while true; do
    print_header
    ui_read '选择操作：'
    case "${REPLY,,}" in
      1|2)
        forward="$(po0_forward_flag)" persist=--no-persist
        if po0_bool_is_true "${PO0_PERSIST}"; then persist=--persist; fi
        if [[ "${REPLY}" == 1 ]]; then
          run_install preview "${forward}" "${persist}" "${extra[@]}" || ui_warning '预览失败，请检查上方提示。'
        else
          run_install apply "${forward}" "${persist}" "${extra[@]}" || ui_warning '应用未完成，请查看状态。'
        fi ;;
      3) run_install status --brief || ui_warning '无法查询状态。' ;;
      4) run_install list-ip || ui_warning '读取失败。' ;;
      5) edit_ips allow-ip || ui_warning '添加未完成。' ;;
      6) edit_ips remove-ip || ui_warning '移除未完成。' ;;
      f)
        ui_read '转发范围 [1 仅 TCP / 2 全部协议 / 3 不限制转发 / 回车不改]：'
        case "${REPLY}" in
          1) PO0_INCLUDE_FORWARD=tcp ;;
          2) PO0_INCLUDE_FORWARD=1 ;;
          3) PO0_INCLUDE_FORWARD=0 ;;
          '') ;;
          *) ui_warning '选项无效，未修改转发范围。' ;;
        esac ;;
      p) if po0_bool_is_true "${PO0_PERSIST}"; then PO0_PERSIST=0; else PO0_PERSIST=1; fi ;;
      c)
        ui_warning '将清除本工具的规则、自定义 IP 和开机恢复服务。'
        ui_read '输入 CLEAR 确认，回车取消：'
        if [[ "${REPLY}" == CLEAR ]]; then run_install clear || ui_warning '清除未完成。'; fi ;;
      h|help|\?) run_install help ;;
      0|q|exit) return 0 ;;
      *) ui_warning '请选择菜单中的数字或字母。' ;;
    esac
  done
}

case "${1:-menu}" in
  menu)
    export PO0_AUTO_INSTALL="${PO0_AUTO_INSTALL:-0}"
    if (( $# )); then shift; fi
    run_menu "$@" ;;
  help|-h|--help) run_install help ;;
  dry-run|apply|status|clear|list-ip|allow-ip|remove-ip) run_install "$@" ;;
  *) echo "未知操作：$1" >&2; exit 2 ;;
esac
