#!/system/bin/sh
# PJX110-PPS-KSU shared runtime library facade.
# Preserves 100% backward compatibility for all bin/*.sh, customize.sh, uninstall.sh & tests.

STATE_DIR="/data/adb/PJX110_PPS_KSU"
BACKUP_DIR="$STATE_DIR/backup"
LOG_DIR="$STATE_DIR/logs"
DYNAMIC_DIR="$STATE_DIR/dynamic"
RESCUE_DIR="$STATE_DIR/rescue"
if [ "${PPS_STATE_READ_ONLY:-0}" != "1" ]; then
  mkdir -p "$BACKUP_DIR" "$LOG_DIR" "$DYNAMIC_DIR" "$RESCUE_DIR" 2>/dev/null
fi

_PPS_LIB_DIR=""
if [ -n "${MODDIR:-}" ] && [ -d "$MODDIR/lib" ]; then
  _PPS_LIB_DIR="$MODDIR/lib"
elif [ -n "${REPO:-}" ] && [ -d "$REPO/lib" ]; then
  _PPS_LIB_DIR="$REPO/lib"
elif [ -d "${0%/*}/lib" ]; then
  _PPS_LIB_DIR="${0%/*}/lib"
elif [ -d "./lib" ]; then
  _PPS_LIB_DIR="./lib"
fi

# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/lock_hash.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/firmware_catalog.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/slot_device.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/dtbo_dynamic.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/dtbo_mode.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/dtbo_io.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/dtbo_rescue.sh"
# shellcheck disable=SC1091
. "$_PPS_LIB_DIR/dtbo_download.sh"
