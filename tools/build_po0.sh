#!/usr/bin/env bash
# Build one portable launcher. Only include files needed by the offline menu.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
mkdir -p dist
stage="$(mktemp -d dist/.po0.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT
tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode='u+rwX,go+rX,go-w' \
  -czf "$stage/runtime.tar.gz" quick_start.sh install.sh tools/{terminal.sh,firewall_lib.sh,region_tool.py} \
  data/regions.json data/regions
digest="$(sha256sum "$stage/runtime.tar.gz")"
{
  cat <<'HEADER'
#!/usr/bin/env bash
set -euo pipefail
runtime="$(mktemp -d)"
trap 'rm -rf -- "$runtime"' EXIT
export PO0_AUTO_INSTALL="${PO0_AUTO_INSTALL:-0}"
base64 -d > "$runtime/runtime.tar.gz" <<'PO0_PAYLOAD'
HEADER
  base64 "$stage/runtime.tar.gz"
  echo 'PO0_PAYLOAD'
  printf 'expected=%s\n' "${digest%% *}"
  cat <<'FOOTER'
if ! printf '%s  %s\n' "$expected" "$runtime/runtime.tar.gz" | sha256sum -c --status -; then
  echo 'po0 数据不完整，请重新下载。' >&2
  exit 1
fi
tar -xzf "$runtime/runtime.tar.gz" -C "$runtime"
bash "$runtime/quick_start.sh" "$@"
FOOTER
} > "$stage/po0"
chmod 755 "$stage/po0"
mv "$stage/po0" dist/po0
sha256sum dist/po0
