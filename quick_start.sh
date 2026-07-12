#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -x "${SCRIPT_DIR}/install.sh" || -f "${SCRIPT_DIR}/install.sh" ]]; then
  PO0_DIR="${SCRIPT_DIR}"
elif [[ -x "${SCRIPT_DIR}/po0_whitelist/install.sh" || -f "${SCRIPT_DIR}/po0_whitelist/install.sh" ]]; then
  PO0_DIR="${SCRIPT_DIR}/po0_whitelist"
else
  echo "install.sh not found. Put this script inside po0_whitelist or its parent directory." >&2
  exit 1
fi

INSTALL_SH="${PO0_DIR}/install.sh"

run_install() {
  local action="$1"
  if [[ "${EUID}" -eq 0 ]]; then
    bash "${INSTALL_SH}" "${action}"
  else
    sudo bash "${INSTALL_SH}" "${action}"
  fi
}

print_header() {
  cat <<EOF
po0 whitelist launcher
directory: ${PO0_DIR}

1) dry-run
2) apply
3) status
4) clear
5) help
0) exit
EOF
}

print_help() {
  cat <<'EOF'
usage:
  ./quick_start.sh                open menu
  ./quick_start.sh dry-run        select regions and print commands only
  ./quick_start.sh apply          select regions and apply rules
  ./quick_start.sh status         show current rules
  ./quick_start.sh clear          clear current rules

notes:
  1. Run dry-run first, then apply.
  2. apply restricts all inbound traffic not in the whitelist, including SSH.
  3. The script can temporarily add your current SSH client IP to the whitelist.
EOF
}

run_menu() {
  while true; do
    echo
    print_header
    read -r -p "choice: " choice
    case "${choice}" in
      1) run_install dry-run ;;
      2) run_install apply ;;
      3) run_install status ;;
      4) run_install clear ;;
      5) print_help ;;
      0) exit 0 ;;
      *) echo "invalid choice" >&2 ;;
    esac
  done
}

main() {
  local action="${1:-menu}"
  case "${action}" in
    menu) run_menu ;;
    dry-run|apply|status|clear) run_install "${action}" ;;
    help|-h|--help) print_help ;;
    *)
      echo "unknown argument: ${action}" >&2
      print_help
      exit 2
      ;;
  esac
}

main "$@"
