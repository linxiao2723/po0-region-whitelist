#!/usr/bin/env bash
set -euo pipefail

PO0_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PO0_REGION_TOOL="${PO0_ROOT}/tools/region_tool.py"
REGIONS_JSON="${REGIONS_JSON:-${PO0_ROOT}/data/regions.json}"
DATA_DIR="${DATA_DIR:-${PO0_ROOT}/data}"
PO0_CHAIN_NAME="PO0_REGION_WHITELIST"
PO0_SET_NAME="po0_region_whitelist"
PO0_INCLUDE_FORWARD="${PO0_INCLUDE_FORWARD:-0}"
PO0_PERSIST="${PO0_PERSIST:-1}"
PO0_STATE_DIR="${PO0_STATE_DIR:-/var/lib/po0_region_whitelist}"
PO0_RESTORE_SCRIPT="${PO0_STATE_DIR}/restore.sh"
PO0_CLEAR_SCRIPT="${PO0_STATE_DIR}/clear.sh"
PO0_CUSTOM_ALLOW_FILE="${PO0_STATE_DIR}/custom_allow.txt"
PO0_SERVICE_NAME="po0-region-whitelist.service"
PO0_SERVICE_PATH="/etc/systemd/system/${PO0_SERVICE_NAME}"
PO0_ALLOW_IPS=()
PO0_ALLOW_ARGS=()

po0_python() {
  if command -v python3 >/dev/null 2>&1; then
    python3 "$@"
  elif command -v python >/dev/null 2>&1; then
    python "$@"
  else
    echo "未找到 python3/python，无法读取本地地区数据。" >&2
    return 127
  fi
}

po0_region_tool() {
  po0_python "${PO0_REGION_TOOL}" --regions-json "${REGIONS_JSON}" --data-dir "${DATA_DIR}" "$@"
}

po0_bool_is_true() {
  case "${1:-0}" in
    1|true|TRUE|yes|YES|on|ON) return 0 ;;
    *) return 1 ;;
  esac
}

po0_list_provinces() {
  po0_region_tool list-provinces
}

po0_list_cities() {
  po0_region_tool list-cities "$1"
}

po0_show_provinces() {
  po0_region_tool show-provinces
}

po0_show_cities() {
  po0_region_tool show-cities "$1"
}

po0_resolve_province() {
  po0_region_tool resolve-province "$1"
}

po0_resolve_city() {
  po0_region_tool resolve-city "$1" "$2"
}

po0_collect_cidrs() {
  po0_region_tool collect-cidrs "$@"
}

po0_normalize_network() {
  po0_region_tool normalize-network -- "$1"
}

po0_custom_allow_entries() {
  local raw_entry normalized_entry existing_entry
  local -a emitted=()

  if [[ -f "${PO0_CUSTOM_ALLOW_FILE}" ]]; then
    while IFS= read -r raw_entry; do
      [[ -n "${raw_entry}" ]] || continue
      normalized_entry="$(po0_normalize_network "${raw_entry}")"
      for existing_entry in "${emitted[@]}"; do
        [[ "${existing_entry}" == "${normalized_entry}" ]] && continue 2
      done
      emitted+=("${normalized_entry}")
      printf '%s\n' "${normalized_entry}"
    done < "${PO0_CUSTOM_ALLOW_FILE}"
  fi

  for raw_entry in "${PO0_ALLOW_IPS[@]}"; do
    [[ -n "${raw_entry}" ]] || continue
    normalized_entry="$(po0_normalize_network "${raw_entry}")"
    for existing_entry in "${emitted[@]}"; do
      [[ "${existing_entry}" == "${normalized_entry}" ]] && continue 2
    done
    emitted+=("${normalized_entry}")
    printf '%s\n' "${normalized_entry}"
  done
}

po0_build_allow_args() {
  local allow_entry
  PO0_ALLOW_ARGS=()
  while IFS= read -r allow_entry; do
    [[ -n "${allow_entry}" ]] || continue
    PO0_ALLOW_ARGS+=(--allow-ip "${allow_entry}")
  done < <(po0_custom_allow_entries)
}

po0_render_ipset_restore() {
  local client_ip="${1:-}"
  shift || true
  po0_build_allow_args
  if [[ -n "${client_ip}" ]]; then
    po0_region_tool render-ipset-restore --client-ip "${client_ip}" "${PO0_ALLOW_ARGS[@]}" "$@"
  else
    po0_region_tool render-ipset-restore "${PO0_ALLOW_ARGS[@]}" "$@"
  fi
}

po0_render_base_ipset_restore() {
  local client_ip="${1:-}"
  shift || true
  if [[ -n "${client_ip}" ]]; then
    po0_region_tool render-ipset-restore --client-ip "${client_ip}" "$@"
  else
    po0_region_tool render-ipset-restore "$@"
  fi
}

po0_render_iptables_commands() {
  if po0_bool_is_true "${PO0_INCLUDE_FORWARD}"; then
    po0_region_tool render-iptables --include-forward
  else
    po0_region_tool render-iptables
  fi
}

po0_render_apply_commands() {
  local client_ip="${1:-}"
  shift || true
  po0_build_allow_args
  if po0_bool_is_true "${PO0_INCLUDE_FORWARD}"; then
    if [[ -n "${client_ip}" ]]; then
      po0_region_tool render-apply --include-forward --client-ip "${client_ip}" "${PO0_ALLOW_ARGS[@]}" "$@"
    else
      po0_region_tool render-apply --include-forward "${PO0_ALLOW_ARGS[@]}" "$@"
    fi
  else
    if [[ -n "${client_ip}" ]]; then
      po0_region_tool render-apply --client-ip "${client_ip}" "${PO0_ALLOW_ARGS[@]}" "$@"
    else
      po0_region_tool render-apply "${PO0_ALLOW_ARGS[@]}" "$@"
    fi
  fi
}

po0_render_clear_commands() {
  po0_region_tool render-clear
}

po0_require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "此操作需要 root 权限，请使用 sudo 或 root 用户运行。" >&2
    exit 1
  fi
}

po0_install_dependencies() {
  echo "检测到缺少 iptables/ipset，开始使用系统默认软件源自动安装..." >&2

  if command -v apt-get >/dev/null 2>&1; then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y iptables ipset
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y iptables ipset
  elif command -v yum >/dev/null 2>&1; then
    yum install -y iptables ipset
  elif command -v apk >/dev/null 2>&1; then
    apk add --no-cache iptables ipset
  elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive refresh || true
    zypper --non-interactive install iptables ipset
  else
    echo "未识别到 apt-get/dnf/yum/apk/zypper，无法自动安装 iptables/ipset。" >&2
    return 1
  fi
}

po0_require_commands() {
  local missing=0
  for command_name in iptables ipset; do
    if ! command -v "${command_name}" >/dev/null 2>&1; then
      echo "缺少命令：${command_name}" >&2
      missing=1
    fi
  done
  if [[ "${missing}" -ne 0 ]]; then
    if ! po0_bool_is_true "${PO0_AUTO_INSTALL:-1}"; then
      echo "已关闭自动联网安装。请离线安装 iptables、ipset，或配置可用软件源后设置 PO0_AUTO_INSTALL=1。" >&2
      exit 1
    fi
    po0_install_dependencies || {
      echo "自动安装失败，请检查系统软件源后重试。" >&2
      exit 1
    }
  fi

  missing=0
  for command_name in iptables ipset; do
    if ! command -v "${command_name}" >/dev/null 2>&1; then
      echo "安装后仍缺少命令：${command_name}" >&2
      missing=1
    fi
  done
  if [[ "${missing}" -ne 0 ]]; then
    echo "依赖未安装完整，请检查系统软件源或包名。" >&2
    exit 1
  fi
}

po0_detect_ssh_client_ip() {
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    awk '{print $1}' <<<"${SSH_CONNECTION}"
  else
    true
  fi
}

po0_run_rendered_commands() {
  local command_line
  while IFS= read -r command_line; do
    [[ -z "${command_line}" ]] && continue
    echo "+ ${command_line}"
    bash -euo pipefail -c "${command_line}"
  done
}

po0_apply_runtime_rules() {
  local client_ip="${1:-}"
  shift || true

  local ipset_restore
  ipset_restore="$(po0_render_ipset_restore "${client_ip}" "$@")"
  echo "+ ipset restore (atomic swap)"
  printf '%s\n' "${ipset_restore}" | ipset restore

  po0_render_iptables_commands | po0_run_rendered_commands
}

po0_write_restore_script() {
  local client_ip="${1:-}"
  shift || true

  local ipset_restore iptables_commands
  ipset_restore="$(po0_render_base_ipset_restore "${client_ip}" "$@")"
  iptables_commands="$(po0_render_iptables_commands)"

  mkdir -p "${PO0_STATE_DIR}"
  cat > "${PO0_RESTORE_SCRIPT}" <<EOF
#!/usr/bin/env bash
set -euo pipefail

ipset restore <<'__PO0_IPSET__'
${ipset_restore}
__PO0_IPSET__

if [[ -f "${PO0_CUSTOM_ALLOW_FILE}" ]]; then
  while IFS= read -r entry; do
    [[ -n "\${entry}" ]] || continue
    ipset add "${PO0_SET_NAME}" "\${entry}" -exist
  done < "${PO0_CUSTOM_ALLOW_FILE}"
fi

${iptables_commands}
EOF
  chmod 700 "${PO0_RESTORE_SCRIPT}"
}

po0_persist_custom_allow_entries() {
  local allow_entry temp_file
  mkdir -p "${PO0_STATE_DIR}"
  temp_file="${PO0_CUSTOM_ALLOW_FILE}.tmp"
  : > "${temp_file}"
  while IFS= read -r allow_entry; do
    [[ -n "${allow_entry}" ]] || continue
    printf '%s\n' "${allow_entry}" >> "${temp_file}"
  done < <(po0_custom_allow_entries)
  mv "${temp_file}" "${PO0_CUSTOM_ALLOW_FILE}"
  chmod 600 "${PO0_CUSTOM_ALLOW_FILE}"
}

po0_write_clear_script() {
  local clear_commands
  clear_commands="$(po0_render_clear_commands)"

  mkdir -p "${PO0_STATE_DIR}"
  cat > "${PO0_CLEAR_SCRIPT}" <<EOF
#!/usr/bin/env bash
set -euo pipefail

${clear_commands}
EOF
  chmod 700 "${PO0_CLEAR_SCRIPT}"
}

po0_write_service_file() {
  cat > "${PO0_SERVICE_PATH}" <<EOF
[Unit]
Description=Restore po0 region whitelist firewall
After=local-fs.target
Before=network-pre.target
Wants=network-pre.target

[Service]
Type=oneshot
ExecStart=${PO0_RESTORE_SCRIPT}
ExecStop=${PO0_CLEAR_SCRIPT}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
}

po0_enable_persistence() {
  local client_ip="${1:-}"
  shift || true

  if ! po0_bool_is_true "${PO0_PERSIST}"; then
    return 0
  fi
  if ! command -v systemctl >/dev/null 2>&1; then
    echo "未找到 systemctl，无法安装开机恢复服务；当前规则仍已生效。" >&2
    return 1
  fi

  po0_persist_custom_allow_entries
  po0_write_restore_script "${client_ip}" "$@"
  po0_write_clear_script
  po0_write_service_file
  systemctl daemon-reload
  systemctl enable "${PO0_SERVICE_NAME}" >/dev/null
  systemctl start "${PO0_SERVICE_NAME}"
}

po0_disable_persistence() {
  if command -v systemctl >/dev/null 2>&1 && [[ -f "${PO0_SERVICE_PATH}" ]]; then
    systemctl disable --now "${PO0_SERVICE_NAME}" >/dev/null 2>&1 || true
    rm -f "${PO0_SERVICE_PATH}"
    systemctl daemon-reload || true
  fi
  rm -rf "${PO0_STATE_DIR}"
}

po0_apply_rules() {
  local client_ip="${1:-}"
  shift || true

  po0_apply_runtime_rules "${client_ip}" "$@"
  echo "运行时规则已应用。" >&2
  po0_enable_persistence "${client_ip}" "$@"
}

po0_add_custom_allow() {
  local raw_entry normalized_entry
  po0_require_root
  po0_require_commands
  mkdir -p "${PO0_STATE_DIR}"
  touch "${PO0_CUSTOM_ALLOW_FILE}"
  chmod 600 "${PO0_CUSTOM_ALLOW_FILE}"

  for raw_entry in "$@"; do
    normalized_entry="$(po0_normalize_network "${raw_entry}")"
    if ! grep -Fxq "${normalized_entry}" "${PO0_CUSTOM_ALLOW_FILE}"; then
      printf '%s\n' "${normalized_entry}" >> "${PO0_CUSTOM_ALLOW_FILE}"
    fi
    if ipset list "${PO0_SET_NAME}" >/dev/null 2>&1; then
      ipset add "${PO0_SET_NAME}" "${normalized_entry}" -exist
    fi
    echo "已放行：${normalized_entry}"
  done

  if [[ ! -f "${PO0_SERVICE_PATH}" ]]; then
    echo "提示：当前未安装开机恢复服务，自定义 IP 已记录，但需先执行一次 apply 才会在开机时恢复。" >&2
  fi
}

po0_remove_custom_allow() {
  local raw_entry normalized_entry temp_file
  po0_require_root
  po0_require_commands
  mkdir -p "${PO0_STATE_DIR}"
  touch "${PO0_CUSTOM_ALLOW_FILE}"
  chmod 600 "${PO0_CUSTOM_ALLOW_FILE}"

  for raw_entry in "$@"; do
    normalized_entry="$(po0_normalize_network "${raw_entry}")"
    temp_file="${PO0_CUSTOM_ALLOW_FILE}.tmp"
    awk -v target="${normalized_entry}" '$0 != target' "${PO0_CUSTOM_ALLOW_FILE}" > "${temp_file}"
    mv "${temp_file}" "${PO0_CUSTOM_ALLOW_FILE}"
    if ipset list "${PO0_SET_NAME}" >/dev/null 2>&1; then
      ipset del "${PO0_SET_NAME}" "${normalized_entry}" -exist 2>/dev/null || true
    fi
    echo "已移除自定义放行：${normalized_entry}"
  done
}

po0_list_custom_allow() {
  echo "== 自定义放行 IPv4 / CIDR =="
  if [[ -s "${PO0_CUSTOM_ALLOW_FILE}" ]]; then
    cat "${PO0_CUSTOM_ALLOW_FILE}"
  else
    echo "暂无自定义放行项。"
  fi
}

po0_clear_all_rules() {
  po0_disable_persistence
  po0_render_clear_commands | po0_run_rendered_commands
}

po0_status_persistence() {
  echo
  echo "== persistence service =="
  if command -v systemctl >/dev/null 2>&1 && [[ -f "${PO0_SERVICE_PATH}" ]]; then
    local enabled_state active_state
    enabled_state="$(systemctl is-enabled "${PO0_SERVICE_NAME}" 2>/dev/null || true)"
    active_state="$(systemctl is-active "${PO0_SERVICE_NAME}" 2>/dev/null || true)"
    echo "service: ${PO0_SERVICE_NAME}"
    echo "enabled: ${enabled_state:-unknown}"
    echo "active: ${active_state:-unknown}"
    echo "state dir: ${PO0_STATE_DIR}"
    echo "custom allow file: ${PO0_CUSTOM_ALLOW_FILE}"
  else
    echo "未安装开机恢复服务。"
  fi
}
