#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${ROOT}/tools/firewall_lib.sh"

usage() {
  cat <<'EOF'
po0 省/市白名单一键脚本

用法：
  ./install.sh apply [--allow-ip IP/CIDR] [--with-forward] [--persist|--no-persist]
  ./install.sh dry-run [--allow-ip IP/CIDR] [--with-forward]
  ./install.sh allow-ip IP/CIDR [IP/CIDR...]
  ./install.sh remove-ip IP/CIDR [IP/CIDR...]
  ./install.sh list-ip
  ./install.sh status
  ./install.sh clear

说明：
  apply 会让未命中白名单的所有入站端口全部拒绝。
  --allow-ip 可重复使用，例如：--allow-ip 1.2.3.4 --allow-ip 10.0.0.0/24。
  apply 完成后，也可使用 allow-ip/remove-ip 随时管理自定义放行项。
  默认只托管 INPUT 链；加上 --with-forward 后会连 FORWARD 一起限制。
  默认会安装开机恢复服务；若只想改当前运行态，可使用 --no-persist。
  建议先运行 dry-run，确认地区和命令后再 apply。
EOF
}

split_user_list() {
  local input="$1"
  input="${input//,/ }"
  input="${input//，/ }"
  input="${input//、/ }"
  printf '%s\n' ${input}
}

read_from_tty() {
  local prompt="$1"
  local value
  if [[ -r /dev/tty ]]; then
    read -r -p "${prompt}" value < /dev/tty
  else
    read -r -p "${prompt}" value
  fi
  printf '%s\n' "${value}"
}

parse_flags() {
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --with-forward) PO0_INCLUDE_FORWARD=1 ;;
      --no-forward) PO0_INCLUDE_FORWARD=0 ;;
      --persist) PO0_PERSIST=1 ;;
      --no-persist) PO0_PERSIST=0 ;;
      --allow-ip)
        if [[ "$#" -lt 2 ]]; then
          echo "--allow-ip 后面必须提供 IPv4 或 CIDR。" >&2
          exit 2
        fi
        PO0_ALLOW_IPS+=("$2")
        shift
        ;;
      -h|--help|help)
        usage
        exit 0
        ;;
      *)
        echo "未知选项：$1" >&2
        usage
        exit 2
        ;;
    esac
    shift
  done
}

print_modes() {
  local forward_mode persistence_mode allow_entries
  if po0_bool_is_true "${PO0_INCLUDE_FORWARD}"; then
    forward_mode="INPUT + FORWARD"
  else
    forward_mode="INPUT only"
  fi

  if po0_bool_is_true "${PO0_PERSIST}"; then
    persistence_mode="enabled"
  else
    persistence_mode="disabled"
  fi

  echo "当前模式：${forward_mode}, persistence=${persistence_mode}"
  allow_entries="$(po0_custom_allow_entries)"
  if [[ -n "${allow_entries}" ]]; then
    echo "额外放行 IP/CIDR："
    printf '%s\n' "${allow_entries}"
  fi
}

interactive_select_codes() {
  SELECTED_CODES=()
  echo "请选择省/自治区/直辖市：" >&2
  po0_show_provinces >&2
  echo >&2
  echo "输入编号或省份名称，多个用空格/逗号分隔，例如：1 2 广东省 江苏省" >&2

  local province_input
  province_input="$(read_from_tty "省份: ")"
  [[ -n "${province_input}" ]] || {
    echo "未输入省份。" >&2
    exit 1
  }

  local province_selector province_code city_input city_selector city_code
  while IFS= read -r province_selector; do
    [[ -n "${province_selector}" ]] || continue
    province_code="$(po0_resolve_province "${province_selector}")"

    echo >&2
    po0_show_cities "${province_code}" >&2
    echo "输入 0/全省/全市，或输入城市编号/城市名称，多个用空格/逗号分隔，例如：1 2 深圳市 广州市" >&2
    city_input="$(read_from_tty "城市: ")"
    [[ -n "${city_input}" ]] || {
      echo "未输入城市选择。" >&2
      exit 1
    }

    if [[ "${city_input}" == "0" || "${city_input}" == "全省" || "${city_input}" == "全市" ]]; then
      SELECTED_CODES+=("${province_code}")
    else
      while IFS= read -r city_selector; do
        [[ -n "${city_selector}" ]] || continue
        city_code="$(po0_resolve_city "${province_code}" "${city_selector}")"
        SELECTED_CODES+=("${city_code}")
      done < <(split_user_list "${city_input}")
    fi
  done < <(split_user_list "${province_input}")
}

confirm_client_ip() {
  local client_ip="$1"
  if [[ -z "${client_ip}" ]]; then
    echo ""
    return
  fi

  echo "检测到当前 SSH 客户端 IP：${client_ip}" >&2
  read -r -p "是否加入本次白名单以避免断连？[Y/n] " answer
  case "${answer:-Y}" in
    y|Y|yes|YES) echo "${client_ip}" ;;
    *) echo "" ;;
  esac
}

prompt_custom_allow_ips() {
  local allow_input allow_entry normalized_entry
  allow_input="$(read_from_tty "额外放行 IPv4/CIDR（可留空，多个用空格或逗号分隔）: ")"
  [[ -n "${allow_input}" ]] || return

  while IFS= read -r allow_entry; do
    [[ -n "${allow_entry}" ]] || continue
    normalized_entry="$(po0_normalize_network "${allow_entry}")"
    PO0_ALLOW_IPS+=("${normalized_entry}")
  done < <(split_user_list "${allow_input}")
}

run_apply_or_dry_run() {
  local dry_run="$1"
  local -a selected_codes
  interactive_select_codes
  selected_codes=("${SELECTED_CODES[@]}")
  if [[ "${#selected_codes[@]}" -eq 0 ]]; then
    echo "未选择任何地区。" >&2
    exit 1
  fi

  local client_ip
  client_ip="$(confirm_client_ip "$(po0_detect_ssh_client_ip)")"
  prompt_custom_allow_ips

  echo
  print_modes
  echo "将使用以下地区代码：${selected_codes[*]}"
  echo

  if [[ "${dry_run}" == "1" ]]; then
    po0_render_apply_commands "${client_ip}" "${selected_codes[@]}"
    return
  fi

  po0_require_root
  po0_require_commands
  echo "即将应用规则：未命中白名单的所有入站端口都会被拒绝。"
  read -r -p "确认继续？输入 YES: " confirm
  if [[ "${confirm}" != "YES" ]]; then
    echo "已取消。"
    exit 0
  fi

  po0_apply_rules "${client_ip}" "${selected_codes[@]}"
  echo "规则已应用。"
  if po0_bool_is_true "${PO0_PERSIST}"; then
    echo "已安装开机恢复服务：${PO0_SERVICE_NAME}"
  fi
}

status_rules() {
  po0_require_root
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
    apply) run_apply_or_dry_run 0 ;;
    dry-run) run_apply_or_dry_run 1 ;;
    status) status_rules ;;
    clear) clear_rules ;;
    -h|--help|help) usage ;;
    *) usage; exit 2 ;;
  esac
}

main "$@"
