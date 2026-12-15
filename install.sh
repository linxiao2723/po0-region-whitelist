#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${ROOT}/tools/firewall_lib.sh"
source "${ROOT}/tools/terminal.sh"

usage() {
  cat <<'EOF'
po0 省/市白名单一键脚本

用法：
  bash quick_start.sh               打开中文管理菜单
  bash install.sh apply [--allow-ip IP/CIDR] [--tcp-forward|--with-forward|--no-forward] [--persist|--no-persist]
  bash install.sh dry-run [--allow-ip IP/CIDR] [--tcp-forward|--with-forward|--no-forward]
  bash install.sh allow-ip IP/CIDR [IP/CIDR...]
  bash install.sh remove-ip IP/CIDR [IP/CIDR...]
  bash install.sh list-ip
  bash install.sh status [--brief]
  bash install.sh clear

说明：
  apply 会让未命中白名单的所有入站端口全部拒绝。
  --allow-ip 可重复使用，例如：--allow-ip 1.2.3.4 --allow-ip 10.0.0.0/24。
  apply 完成后，也可使用 allow-ip/remove-ip 随时管理自定义放行项。
  默认限制本机入站和 TCP 转发；--with-forward 限制所有转发，--no-forward 仅限制本机入站。
  默认会安装开机恢复服务；若只想改当前运行态，可使用 --no-persist。
  建议先运行 dry-run，确认地区和命令后再 apply。
EOF
}

print_modes() {
  local allow_entries entry
  ui_modes
  allow_entries="$(po0_custom_allow_entries)"
  if [[ -n "${allow_entries}" ]]; then
    ui_note '额外放行  IPv4 / CIDR'
    while IFS= read -r entry; do ui_note "          ${entry}"; done <<< "${allow_entries}"
  else
    ui_note '额外放行  无'
  fi
}

interactive_select_codes() {
  local provinces province name count cities city city_name unused
  while true; do
    SELECTED_CODES=() SELECTED_NAMES=()
    ui_step '1/3' '选择放行地区'
    po0_show_provinces >&2
    ui_note '编号或名称可混用，例如 19 上海；多个用空格或逗号分隔。'
    while true; do
      ui_ask '省份 [q 取消]：'
      if provinces="$(po0_region_tool resolve-selection -- "${REPLY}")"; then break; fi
    done
    # Keep stdin available for the next prompt, including over a piped SSH session.
    while IFS=$'\t' read -r province name count <&3; do
      if [[ "${count}" == 0 ]]; then
        SELECTED_CODES+=("${province}")
        SELECTED_NAMES+=("${name}（全市）")
        continue
      fi
      printf '\n' >&2
      po0_show_cities "${province}" >&2
      while true; do
        ui_ask '城市 [0 全省 / b 重选省份 / q 取消]：'
        case "${REPLY}" in b|B) continue 3 ;; esac
        if cities="$(po0_region_tool resolve-selection --province "${province}" -- "${REPLY}")"; then break; fi
      done
      while IFS=$'\t' read -r city city_name unused; do
        SELECTED_CODES+=("${city}")
        if [[ "${city}" == "${province}" ]]; then
          SELECTED_NAMES+=("${name}（全省）")
        else
          SELECTED_NAMES+=("${name} / ${city_name}")
        fi
      done <<< "${cities}"
    done 3<<< "${provinces}"
    break
  done
}

prompt_allow_ips() {
  local detected
  CLIENT_IP=''
  detected="$(po0_detect_ssh_client_ip)"
  ui_step '2/3' 'SSH 与额外放行'
  if [[ -z "${detected}" ]]; then
    ui_warning '未检测到 SSH 来源，请确认管理地址已放行。'
  elif [[ "${detected}" == *:* ]]; then
    ui_note '当前 SSH 使用 IPv6，本工具只管理 IPv4。'
  else
    while true; do
      ui_ask "放行当前 SSH 地址 ${detected}？[Y/n]"
      case "${REPLY,,}" in
        y|yes|'') CLIENT_IP="${detected}"; break ;;
        n|no) break ;;
        *) ui_warning '请输入 y 或 n。' ;;
      esac
    done
  fi
  ui_note '例如 198.51.100.8, 203.0.113.0/24'
  while true; do
    ui_ask '额外 IPv4 / CIDR [回车跳过 / q 取消]：'
    if ui_networks "${REPLY}"; then
      PO0_ALLOW_IPS+=("${NETWORKS[@]}")
      return 0
    fi
  done
}

run_apply_or_dry_run() {
  local mode="$1" cidr_count label
  local -a initial_ips=("${PO0_ALLOW_IPS[@]}")
  if [[ -f "${PO0_CUSTOM_ALLOW_FILE}" && ! -r "${PO0_CUSTOM_ALLOW_FILE}" ]]; then
    ui_warning '无法读取已保存的自定义地址，请用 sudo 或 root 重新运行。'
    return 1
  fi
  while true; do
    PO0_ALLOW_IPS=("${initial_ips[@]}")
    if [[ "${mode}" == apply ]]; then ui_title '配置 IPv4 白名单'; else ui_title '预览 IPv4 白名单'; fi
    interactive_select_codes
    prompt_allow_ips
    cidr_count="$(po0_collect_cidrs "${SELECTED_CODES[@]}" | wc -l)"
    ui_step '3/3' '核对规则'
    ui_rule
    for label in "${SELECTED_NAMES[@]}"; do ui_note "放行地区  ${label}"; done
    ui_note "地区网段  ${cidr_count} 条（已去重）"
    ui_note "SSH 放行  ${CLIENT_IP:-未单独放行}"
    print_modes
    if [[ "$(po0_forward_flag)" != --no-forward ]]; then
      ui_note '转发拦截  丢弃范围内白名单外的新连接（含端口映射）'
    fi
    ui_rule
    case "${mode}" in
      dry-run)
        po0_render_apply_commands "${CLIENT_IP}" "${SELECTED_CODES[@]}"
        return ;;
      preview)
        ui_done '仅预览，未修改规则。'
        ui_ask '回车返回菜单 / d 查看完整命令 / b 重选：'
        case "${REPLY}" in
          b|B) continue ;;
          d|D) po0_render_apply_commands "${CLIENT_IP}" "${SELECTED_CODES[@]}" ;;
        esac
        return 0 ;;
      apply)
        po0_require_root
        ui_warning '未放行的来源将无法新建 IPv4 入站连接，包括 SSH。'
        while true; do
          ui_ask '输入大写 YES 应用 / b 重选 / 回车取消：'
          case "${REPLY}" in
            YES) break 2 ;;
            b|B) continue 2 ;;
            '') ui_note '已取消。'; return 0 ;;
            *) ui_warning '尚未应用，请输入大写 YES，或回车取消。' ;;
          esac
        done ;;
    esac
  done
  po0_require_commands
  po0_apply_rules "${CLIENT_IP}" "${SELECTED_CODES[@]}"
  if po0_bool_is_true "${PO0_PERSIST}"; then
    ui_done "已启用开机恢复：${PO0_SERVICE_NAME}"
  fi
}

show_forward_status() {
  local counters
  if ! counters="$(iptables -t mangle -nvxL FORWARD 2>/dev/null)"; then
    ui_warning '读取转发规则失败。'
    return
  fi
  if [[ "${counters}" == *po0-fwd-tcp* ]]; then
    ui_done "TCP 转发拦截已启用，已丢弃 $(awk '/po0-fwd-tcp/ {print $1; exit}' <<< "${counters}") 个包"
  elif [[ "${counters}" == *po0-fwd-all* ]]; then
    ui_done "全部转发拦截已启用，已丢弃 $(awk '/po0-fwd-all/ {print $1; exit}' <<< "${counters}") 个包"
  elif iptables -C FORWARD -j "${PO0_CHAIN_NAME}" 2>/dev/null; then
    ui_note '转发范围  全部协议（旧版规则）'
  else
    ui_note '转发范围  未启用'
  fi
}

status_rules() {
  po0_require_root
  if [[ "${BRIEF:-0}" == 1 ]]; then
    local header enabled
    ui_title '当前 IPv4 规则'
    if command -v iptables >/dev/null; then
      if iptables -C INPUT -j "${PO0_CHAIN_NAME}" 2>/dev/null; then
        ui_done 'INPUT 已接入白名单'
      else
        ui_note 'INPUT 未检测到白名单跳转'
      fi
      show_forward_status
    else
      ui_warning '未安装 iptables。'
    fi
    if header="$(LC_ALL=C ipset list "${PO0_SET_NAME}" -terse 2>/dev/null)"; then
      ui_note "集合条目  $(awk '/^Number of entries:/ {print $NF}' <<< "${header}")"
    else
      ui_note '未读取到 ipset 集合。'
    fi
    enabled="$(systemctl is-enabled "${PO0_SERVICE_NAME}" 2>/dev/null || true)"
    case "${enabled}" in
      enabled) ui_done '开机恢复已启用' ;;
      disabled) ui_note '开机恢复  已禁用' ;;
      ''|not-found) ui_note '开机恢复  未检测到' ;;
      *) ui_note "开机恢复  ${enabled}" ;;
    esac
    ui_note '完整规则  bash install.sh status'
    return 0
  fi
  echo "== ipset: ${PO0_SET_NAME} =="
  if command -v ipset >/dev/null 2>&1; then
    ipset list "${PO0_SET_NAME}" 2>/dev/null || true
  else
    echo "ipset 未安装"
  fi
  echo
  echo "== iptables chain: ${PO0_CHAIN_NAME} =="
  if command -v iptables >/dev/null 2>&1; then
    iptables -S "${PO0_CHAIN_NAME}" 2>/dev/null || true
    show_forward_status
  else
    echo "iptables 未安装"
  fi
  po0_status_persistence
  echo
  po0_list_custom_allow
}

clear_rules() {
  po0_require_root
  po0_require_commands
  po0_clear_all_rules
  echo "已清除本脚本管理的规则，并移除开机恢复服务。"
}

main() {
  local command="${1:-apply}"
  if [[ "$#" -gt 0 ]]; then
    shift
  fi

  case "${command}" in
    menu) exec bash "${ROOT}/quick_start.sh" menu "$@" ;;
    allow-ip)
      [[ "$#" -gt 0 ]] || {
        echo "请提供至少一个 IPv4 或 CIDR。" >&2
        exit 2
      }
      po0_add_custom_allow "$@"
      return
      ;;
    remove-ip)
      [[ "$#" -gt 0 ]] || {
        echo "请提供至少一个 IPv4 或 CIDR。" >&2
        exit 2
      }
      po0_remove_custom_allow "$@"
      return
      ;;
    list-ip)
      po0_require_root
      po0_list_custom_allow
      return
      ;;
  esac

  parse_flags "$@"

  case "${command}" in
    apply|dry-run|preview) run_apply_or_dry_run "${command}" ;;
    status) status_rules ;;
    clear) clear_rules ;;
    -h|--help|help) usage ;;
    *) usage; exit 2 ;;
  esac
}

main "$@"
