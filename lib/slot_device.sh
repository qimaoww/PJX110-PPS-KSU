#!/system/bin/sh
# PJX110-PPS-KSU: Device verification, firmware version, driver check & A/B slot resolution
[ -n "${_PPS_LIB_SLOT_DEVICE_LOADED:-}" ] && return 0
_PPS_LIB_SLOT_DEVICE_LOADED=1

device_ok() (
  vals="$(
    for k in ro.product.device ro.product.vendor.device ro.product.odm.device ro.build.product ro.product.model; do
      getprop "$k" 2>/dev/null
    done
  )"
  echo "$vals" | grep -Eiq 'corvette|PJX110'
)

system_firmware_version() (
  for key in \
    ro.build.version.ota \
    ro.oplus.version.ota \
    ro.build.display.id \
    ro.system.build.version.incremental \
    ro.build.version.incremental
  do
    value="$(getprop "$key" 2>/dev/null)"
    case "$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')" in
      ''|unknown|null|none) continue ;;
    esac
    printf '%s\n' "$value"
    return 0
  done
  echo "UNKNOWN"
  return 1
)

pps_driver_compatible() (
  for module in \
    /vendor_dlkm/lib/modules/oplus_chg_v2.ko \
    /vendor/lib/modules/oplus_chg_v2.ko \
    /odm/lib/modules/oplus_chg_v2.ko
  do
    [ -r "$module" ] || continue
    if grep -Fq "$PPS_DRIVER_MARKER" "$module" 2>/dev/null; then
      echo "$module"
      return 0
    fi
  done
  return 1
)

runtime_patch_assets_compatible() (
  patcher="$MODDIR/bin/dtbo-profile-patcher"
  template="$MODDIR/templates/pps33-template.dtbo"
  [ -r "$patcher" ] && [ -r "$template" ] || return 1
  [ "$(hash_file "$patcher" 2>/dev/null)" = "$PPS_PATCHER_SHA256" ] || return 1
  [ "$(hash_file "$template" 2>/dev/null)" = "$PPS_TEMPLATE_SHA256" ] || return 1
)

normalize_slot() (
  s="$(printf '%s' "$1" | sed "s/[[:space:]\"']//g")"
  case "$s" in
    _a|a|A|0) echo "_a" ;;
    _b|b|B|1) echo "_b" ;;
    *) echo "" ;;
  esac
)

bootconfig_value() (
  key="$1"
  [ -r /proc/bootconfig ] || return 1
  awk -v k="$key" '
    $1 == k {
      sub(/^[^=]*=[[:space:]]*/, "", $0)
      gsub(/[[:space:]"]/, "", $0)
      print $0
      exit
    }
  ' /proc/bootconfig 2>/dev/null
)

cmdline_value() (
  key="$1"
  [ -r /proc/cmdline ] || return 1
  tr ' ' '\n' < /proc/cmdline 2>/dev/null |
    awk -F= -v k="$key" '$1 == k { print substr($0, index($0, "=") + 1); exit }'
)

slot_from_bootconfig() (
  normalize_slot "$(bootconfig_value androidboot.slot_suffix)"
)

slot_from_cmdline() (
  normalize_slot "$(cmdline_value androidboot.slot_suffix)"
)

slot_from_bootctl() (
  command -v bootctl >/dev/null 2>&1 || return 1
  normalize_slot "$(bootctl get-current-slot 2>/dev/null | head -n 1)"
)

slot_from_getprop() (
  s="$(getprop ro.boot.slot_suffix 2>/dev/null)"
  if [ -z "$s" ]; then
    s="$(getprop ro.boot.slot 2>/dev/null)"
  fi
  normalize_slot "$s"
)

slot_suffix() (
  for fn in slot_from_bootconfig slot_from_cmdline slot_from_bootctl slot_from_getprop; do
    s="$($fn 2>/dev/null)"
    case "$s" in
      _a|_b) echo "$s"; return 0 ;;
    esac
  done
  echo ""
)

trusted_slot_suffix() (
  for fn in slot_from_bootconfig slot_from_cmdline slot_from_bootctl; do
    s="$($fn 2>/dev/null)"
    case "$s" in
      _a|_b) echo "$s"; return 0 ;;
    esac
  done
  echo ""
  return 1
)

slot_source() (
  s="$(slot_from_bootconfig 2>/dev/null)"
  [ -n "$s" ] && { echo "/proc/bootconfig"; return 0; }
  s="$(slot_from_cmdline 2>/dev/null)"
  [ -n "$s" ] && { echo "/proc/cmdline"; return 0; }
  s="$(slot_from_bootctl 2>/dev/null)"
  [ -n "$s" ] && { echo "bootctl"; return 0; }
  s="$(slot_from_getprop 2>/dev/null)"
  [ -n "$s" ] && { echo "getprop"; return 0; }
  echo "unknown"
)

# Return success (0) only when kernel/bootloader-derived slot sources disagree.
trusted_slot_conflict() (
  first=""
  for fn in slot_from_bootconfig slot_from_cmdline slot_from_bootctl; do
    s="$($fn 2>/dev/null)"
    [ -n "$s" ] || continue
    if [ -z "$first" ]; then
      first="$s"
    elif [ "$s" != "$first" ]; then
      return 0
    fi
  done
  return 1
)

# Android properties may be intentionally spoofed by root-hiding modules.
# This is diagnostic only and never a write blocker.
prop_slot_conflict() (
  selected="$(slot_suffix)"
  prop="$(slot_from_getprop 2>/dev/null)"
  [ -n "$selected" ] && [ -n "$prop" ] && [ "$selected" != "$prop" ]
)

slot_label() {
  case "$1" in _a) echo "A" ;; _b) echo "B" ;; *) echo "UNKNOWN" ;; esac
}
