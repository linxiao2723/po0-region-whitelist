#!/usr/bin/env bash
set -euo pipefail

REPO="${PO0_REPO:-linxiao2723/po0-region-whitelist}"
BRANCH="${PO0_BRANCH:-main}"
DEST="${PO0_DEST:-/opt/po0-region-whitelist}"
ARCHIVE_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"
PROXY_URL="${PO0_HTTP_PROXY:-${https_proxy:-${HTTPS_PROXY:-}}}"

if [[ -n "${PROXY_URL}" ]]; then
  export http_proxy="${PROXY_URL}"
  export https_proxy="${PROXY_URL}"
  export HTTP_PROXY="${PROXY_URL}"
  export HTTPS_PROXY="${PROXY_URL}"
fi

command -v curl >/dev/null 2>&1 || {
  echo "curl is required." >&2
  exit 1
}
command -v tar >/dev/null 2>&1 || {
  echo "tar is required." >&2
  exit 1
}

TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR}"' EXIT

echo "Downloading ${REPO}@${BRANCH}..."
curl -fsSL "${ARCHIVE_URL}" | tar -xz -C "${TEMP_DIR}"

SOURCE_DIR="$(find "${TEMP_DIR}" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
[[ -n "${SOURCE_DIR}" && -f "${SOURCE_DIR}/install.sh" ]] || {
  echo "Downloaded archive does not contain install.sh." >&2
  exit 1
}

if [[ "${EUID}" -eq 0 ]]; then
  mkdir -p "${DEST}"
  cp -a "${SOURCE_DIR}"/. "${DEST}"/
  exec bash "${DEST}/install.sh" apply "$@"
else
  sudo mkdir -p "${DEST}"
  sudo cp -a "${SOURCE_DIR}"/. "${DEST}"/
  if [[ -n "${PROXY_URL}" ]]; then
    exec sudo env \
      http_proxy="${PROXY_URL}" \
      https_proxy="${PROXY_URL}" \
      HTTP_PROXY="${PROXY_URL}" \
      HTTPS_PROXY="${PROXY_URL}" \
      bash "${DEST}/install.sh" apply "$@"
  fi
  exec sudo bash "${DEST}/install.sh" apply "$@"
fi
