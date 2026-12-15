#!/usr/bin/env bash
set -euo pipefail

REPO="${PO0_REPO:-linxiao2723/po0-region-whitelist}"
BRANCH="${PO0_BRANCH:-main}"
DEST="${PO0_DEST:-/opt/po0-region-whitelist}"
PROXY_URL="${PO0_HTTP_PROXY:-${https_proxy:-${HTTPS_PROXY:-}}}"
ARCHIVE_URL="${PO0_ARCHIVE_URL:-}"
if [[ -z "${ARCHIVE_URL}" && -n "${PO0_BASE_URL:-}" ]]; then
  ARCHIVE_URL="${PO0_BASE_URL%/}/po0-region-whitelist.tar.gz"
fi

# Preserve the original GitHub path and its redirect to codeload. A static
# mirror must serve the file directly, never redirect to port 443 or GitHub.
if [[ -n "${ARCHIVE_URL}" ]]; then
  [[ "${ARCHIVE_URL}" == https://* ]] || { echo '自定义下载地址必须使用 HTTPS。' >&2; exit 2; }
  REDIRECTS=0
  AUTO_INSTALL="${PO0_AUTO_INSTALL:-0}"
  SOURCE='自定义 HTTPS 地址'
else
  ARCHIVE_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"
  REDIRECTS=5
  AUTO_INSTALL="${PO0_AUTO_INSTALL:-1}"
  SOURCE="${REPO}@${BRANCH}"
fi
if [[ -n "${PROXY_URL}" ]]; then
  export http_proxy="${PROXY_URL}"
  export https_proxy="${PROXY_URL}"
  export HTTP_PROXY="${PROXY_URL}"
  export HTTPS_PROXY="${PROXY_URL}"
fi

ENTRY=install.sh
case "${1:-menu}" in
  menu) ENTRY=quick_start.sh ;;
  apply|dry-run|status|help) ;;
  *) set -- apply "$@" ;;  # legacy bootstrap.sh --with-forward, --allow-ip, ...
esac
for cmd in curl tar; do
  command -v "${cmd}" >/dev/null || { echo "缺少命令：${cmd}" >&2; exit 1; }
done
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR}"' EXIT
printf '  po0  /  正在下载：%s\n' "${SOURCE}" >&2
curl -q -fsSL --proto '=https' --proto-redir '=https' --max-redirs "${REDIRECTS}" \
  --connect-timeout 15 --max-time 180 -o "${TEMP_DIR}/package.tar.gz" "${ARCHIVE_URL}"
if [[ -n "${PO0_SHA256:-}" ]]; then
  [[ "${PO0_SHA256}" =~ ^[a-fA-F0-9]{64}$ ]] || { echo 'SHA-256 格式错误。' >&2; exit 2; }
  printf '%s  %s\n' "${PO0_SHA256}" "${TEMP_DIR}/package.tar.gz" | sha256sum -c - >&2
fi
mkdir "${TEMP_DIR}/source"
tar -xzf "${TEMP_DIR}/package.tar.gz" --strip-components=1 -C "${TEMP_DIR}/source"
for file in install.sh quick_start.sh tools/{terminal.sh,firewall_lib.sh,region_tool.py} data/regions.json; do
  [[ -f "${TEMP_DIR}/source/${file}" ]] || { echo "安装包缺少 ${file}。" >&2; exit 1; }
done

as_root=()
if (( EUID != 0 )); then as_root=(sudo); fi
"${as_root[@]}" mkdir -p "${DEST}"
"${as_root[@]}" cp -a "${TEMP_DIR}/source/." "${DEST}/"
rm -rf "${TEMP_DIR}"
trap - EXIT
printf '  已安装到 %s\n  再次打开：bash %q/quick_start.sh\n' "${DEST}" "${DEST}" >&2
if (( EUID == 0 )); then
  export PO0_AUTO_INSTALL="${AUTO_INSTALL}"
  exec bash "${DEST}/${ENTRY}" "$@"
fi
proxy_env=()
if [[ -n "${PROXY_URL}" ]]; then
  proxy_env=(http_proxy="${PROXY_URL}" https_proxy="${PROXY_URL}" HTTP_PROXY="${PROXY_URL}" HTTPS_PROXY="${PROXY_URL}")
fi
exec sudo env "${proxy_env[@]}" SSH_CONNECTION="${SSH_CONNECTION:-}" NO_COLOR="${NO_COLOR:-}" \
  PO0_AUTO_INSTALL="${AUTO_INSTALL}" bash "${DEST}/${ENTRY}" "$@"
