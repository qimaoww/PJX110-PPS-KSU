#!/system/bin/sh
# PJX110-PPS-KSU: Battery capacity unlock CLI facade
BINDIR="${0%/*}"
MODDIR="${BINDIR%/bin}"
# shellcheck disable=SC1091
. "$MODDIR/lib/batt_unlock.sh"

case "${1:-status}" in
  status)  batt_unlock_emit_status ;;
  preset)  cmd_batt_unlock_preset "${2:-}" ;;
  param)   cmd_batt_unlock_param "${2:-}" "${3:-}" ;;
  batch)   cmd_batt_unlock_batch "${2:-}" ;;
  boot)    cmd_batt_unlock_boot ;;
  restore) cmd_batt_unlock_restore ;;
  *) echo "unsupported batt_unlock action: ${1:-}" >&2; exit 22 ;;
esac
