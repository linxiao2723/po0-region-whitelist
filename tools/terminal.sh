#!/usr/bin/env bash
# Interactive output goes to stderr so dry-run can be redirected to a script.
ui_accent='' ui_bold='' ui_warn='' ui_ok='' ui_reset=''
if [[ -t 2 && "${TERM:-dumb}" != dumb && -z "${NO_COLOR:-}" ]]; then
  ui_accent=$'\033[1;36m' ui_bold=$'\033[1m' ui_warn=$'\033[1;33m'
  ui_ok=$'\033[1;32m' ui_reset=$'\033[0m'
fi

ui_rule() {
  local width="${COLUMNS:-72}" line
  if [[ -t 2 ]] && command -v stty >/dev/null; then
    width="$(stty size <&2 2>/dev/null | awk '{print $2}')" || width=72
  fi
  [[ "${width}" =~ ^[1-9][0-9]?$ ]] || width=72
  (( width <= 72 )) || width=72
  printf -v line '%*s' "${width}" ''
  printf '%s%s%s\n' "${ui_accent}" "${line// /─}" "${ui_reset}" >&2
}

ui_title() {
  printf '\n%s  po0%s  /  %s%s%s\n' "${ui_accent}" "${ui_reset}" "${ui_bold}" "$1" "${ui_reset}" >&2
  ui_rule
}

ui_step() {
  printf '\n  %s%s%s  %s%s%s\n' "${ui_accent}" "$1" "${ui_reset}" "${ui_bold}" "$2" "${ui_reset}" >&2
}

ui_note() { printf '  %s\n' "$*" >&2; }
ui_warning() { printf '  %s! %s%s\n' "${ui_warn}" "$*" "${ui_reset}" >&2; }
ui_done() { printf '  %s✓ %s%s\n' "${ui_ok}" "$*" "${ui_reset}" >&2; }

ui_read() {
  printf '  %s›%s %s ' "${ui_accent}" "${ui_reset}" "$1" >&2
  if ! IFS= read -r REPLY; then
    printf '\n' >&2
    exit 0
  fi
}

ui_ask() {
  ui_read "$1"
  case "${REPLY}" in
    q|Q) ui_note '已取消。'; exit 0 ;;
  esac
}

ui_modes() {
  local scope='仅入站 INPUT' persist='开'
  case "$(po0_forward_flag)" in
    --tcp-forward) scope='入站 + TCP 转发' ;;
    --with-forward) scope='入站 + 转发（全部协议）' ;;
  esac
  if ! po0_bool_is_true "${PO0_PERSIST}"; then persist='关'; fi
  ui_note "规则范围  ${scope}"
  if [[ "${persist}" == 关 && -f "${PO0_SERVICE_PATH}" ]]; then
    persist='关（不更新已有服务）'
  fi
  ui_note "开机恢复  ${persist}"
}

# Validate the entire batch before a caller changes any saved entries.
ui_networks() {
  local input="$1" entry normalized
  local -a entries
  input="${input//[,，、]/ }"
  read -r -a entries <<< "${input}"
  NETWORKS=()
  for entry in "${entries[@]}"; do
    normalized="$(po0_normalize_network "${entry}")" || return 1
    NETWORKS+=("${normalized}")
  done
}

parse_flags() {
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --tcp-forward) PO0_INCLUDE_FORWARD=tcp ;;
      --with-forward) PO0_INCLUDE_FORWARD=1 ;;
      --no-forward) PO0_INCLUDE_FORWARD=0 ;;
      --persist) PO0_PERSIST=1 ;;
      --no-persist) PO0_PERSIST=0 ;;
      --brief) BRIEF=1 ;;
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
