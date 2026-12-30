#!/system/bin/sh
# PJX110-PPS-KSU: DTBO block I/O, AVB verification & verified write-with-rollback
[ -n "${_PPS_LIB_DTBO_IO_LOADED:-}" ] && return 0
_PPS_LIB_DTBO_IO_LOADED=1

find_dtbo_block_for_slot() (
  slot="$1"
  case "$slot" in _a|_b) ;; *) return 1 ;; esac
  for p in "/dev/block/by-name/dtbo${slot}" "/dev/block/bootdevice/by-name/dtbo${slot}" "/dev/block/mapper/dtbo${slot}"
  do
    [ -e "$p" ] || continue
    readlink -f "$p" 2>/dev/null || echo "$p"
    return 0
  done
  return 1
)

find_dtbo_block() (
  s="$(slot_suffix)"
  [ -n "$s" ] || return 1
  find_dtbo_block_for_slot "$s"
)

dump_block() (
  block="$1"; out="$2"
  read_slot="$(trusted_slot_suffix)" || return 1
  dtbo_write_target_valid "$block" "$read_slot" || return 1
  case "$out" in /dev/*|/proc/*|/sys/*|'') return 1 ;; esac
  [ "$out" != "$block" ] && [ ! -L "$out" ] || return 1
  [ ! -e "$out" ] || [ -f "$out" ] || return 1
  rm -f "$out"
  dd if="$block" of="$out" bs=4194304 2>/dev/null
)

block_hash() (
  block="$1"
  hash_file "$block"
)

current_hash() { block_hash "$1"; }

backup_stock() (
  block="$1"; slot="$2"; expected="$3"
  tmp="/data/local/tmp/PJX110_PPS_KSU_backup_$$.img"
  dump_block "$block" "$tmp" || return 1
  h="$(hash_file "$tmp")"
  if [ "$h" != "$expected" ]; then
    echo "[!] Refusing backup: slot $(slot_label "$slot") is not expected stock."
    rm -f "$tmp"; return 1
  fi
  dtbo_avb_footer_valid "$tmp" || {
    echo "[!] Refusing backup: stock DTBO AVB/footer validation failed."
    rm -f "$tmp"; return 1
  }
  cp -f "$tmp" "$BACKUP_DIR/dtbo${slot}_stock.img" || { rm -f "$tmp"; return 1; }
  chmod 0600 "$BACKUP_DIR/dtbo${slot}_stock.img" 2>/dev/null
  if [ -d /sdcard ] || [ -e /sdcard ]; then
    mkdir -p /sdcard/Ace3Pro_PPS_Backup 2>/dev/null
    cp -f "$tmp" "/sdcard/Ace3Pro_PPS_Backup/dtbo${slot}_stock.img" 2>/dev/null || true
  fi
  rm -f "$tmp"
)

file_size_bytes() (
  wc -c < "$1" 2>/dev/null | tr -d ' '
)

block_size_bytes() (
  block="$1"
  if command -v blockdev >/dev/null 2>&1; then
    size="$(blockdev --getsize64 "$block" 2>/dev/null)"
    case "$size" in ''|*[!0-9]*) ;; *) [ "$size" -gt 0 ] && { echo "$size"; return 0; } ;; esac
  fi
  resolved="$(readlink -f "$block" 2>/dev/null)" || return 1
  name="${resolved##*/}"
  sectors="$(cat "/sys/class/block/$name/size" 2>/dev/null)"
  case "$sectors" in ''|*[!0-9]*) return 1 ;; esac
  [ "$sectors" -gt 0 ] && [ "$sectors" -le 2147483647 ] || return 1
  echo "$((sectors * 512))"
)

atomic_dtbo_copy() (
  source="$1"; destination="$2"; expected="$3"
  case "$destination" in
    "$DYNAMIC_DIR"/slot_a/stock.img|"$DYNAMIC_DIR"/slot_a/pps33.img|"$DYNAMIC_DIR"/slot_a/pps55.img|\
    "$DYNAMIC_DIR"/slot_b/stock.img|"$DYNAMIC_DIR"/slot_b/pps33.img|"$DYNAMIC_DIR"/slot_b/pps55.img) ;;
    *) return 1 ;;
  esac
  [ ! -b "$destination" ] && [ ! -L "$destination" ] || return 1
  is_sha256 "$expected" || return 1
  [ -f "$source" ] && [ "$(hash_file "$source")" = "$expected" ] || return 1
  dtbo_avb_footer_valid "$source" || return 1
  temporary="${destination}.tmp.$$"
  [ ! -e "$temporary" ] && [ ! -L "$temporary" ] || return 1
  cp -f "$source" "$temporary" || return 1
  chmod 0600 "$temporary" 2>/dev/null
  [ "$(hash_file "$temporary")" = "$expected" ] && dtbo_avb_footer_valid "$temporary" || {
    rm -f "$temporary"; return 1
  }
  sync || return 1
  mv -f "$temporary" "$destination" || return 1
  sync || return 1
  return 0
)

dtbo_avb_footer_valid() (
  image="$1"
  [ -f "$image" ] || return 1
  size="$(file_size_bytes "$image")"
  case "$size" in ''|*[!0-9]*) return 1 ;; esac
  [ "$size" -ge 64 ] || return 1
  magic="$(tail -c 64 "$image" 2>/dev/null | od -An -tx1 -N4 2>/dev/null | tr -d ' \r\n' | tr '[:upper:]' '[:lower:]')"
  [ "$magic" = "41564266" ] || return 1
  patcher="${MODDIR:-}/bin/dtbo-profile-patcher"
  if [ -x "$patcher" ] && runtime_patch_assets_compatible; then
    "$patcher" verify "$image" >/dev/null 2>&1 || return 1
  fi
  return 0
)

verify_dtbo_profile() (
  image="$1"; profile="$2"
  case "$profile" in stock|pps33|pps55) ;; *) return 1 ;; esac
  runtime_patch_assets_compatible || return 1
  output="$("$MODDIR/bin/dtbo-profile-patcher" verify "$image" 2>/dev/null)" || return 1
  printf '%s\n' "$output" | grep -Fqx 'state=ok' || return 1
  printf '%s\n' "$output" | grep -Fqx "profile=$profile"
)

dtbo_block_device_valid() { [ -b "$1" ]; }

dtbo_write_target_valid() (
  block="$1"; slot="$2"
  case "$slot" in _a|_b) ;; *) return 1 ;; esac
  trusted_slot_conflict && return 1
  [ "$(trusted_slot_suffix)" = "$slot" ] || return 1
  expected_block="$(find_dtbo_block_for_slot "$slot")" || return 1
  [ -n "$block" ] && [ "$block" = "$expected_block" ] && dtbo_block_device_valid "$block"
)

write_verify() (
  image="$1"; expected="$2"; block="$3"; fallback="$4"; fallback_sha="$5"; slot="$6"; expected_current="${7:-}"
  is_sha256 "$expected" || { echo "[!] Invalid expected DTBO hash; refusing write."; return 1; }
  is_sha256 "$expected_current" || { echo "[!] Missing current DTBO hash; refusing write."; return 1; }

  source_family="$(dtbo_family_for_hash "$expected_current" 2>/dev/null)"
  static_pps=0
  if dynamic_profile_for_hash "$slot" "$expected_current" >/dev/null; then
    target_profile="$(dynamic_profile_for_hash "$slot" "$expected")"
    case "$target_profile" in
      stock) ;;
      pps33|pps55)
        runtime_patch_assets_compatible && verify_dtbo_profile "$image" "$target_profile" || {
          echo "[!] Dynamic PPS integrity/structure is unavailable; refusing write."; return 1
        }
        ;;
      *) echo "[!] Target is not a registered dynamic endpoint; refusing write."; return 1 ;;
    esac
    required_stock_sha="$(dynamic_sha_for_profile "$slot" stock)" || return 1
  else
    [ "$source_family" != "unknown" ] && [ -n "$source_family" ] || return 1
    [ "$(dtbo_family_for_hash "$expected" 2>/dev/null)" = "$source_family" ] || {
      echo "[!] Refusing cross-firmware DTBO write."; return 1
    }
    required_stock_sha="$(stock_sha_for_family "$source_family")" || return 1
    if [ "$expected" != "$required_stock_sha" ]; then
      static_mode_selected "$slot" "$source_family" || { echo '[!] 请先选择当前槽位的全分区模式。'; return 1; }
      static_pps=1
    fi
  fi
  [ "$fallback_sha" = "$required_stock_sha" ] || {
    echo "[!] Fallback is not the exact firmware stock endpoint; refusing write."; return 1
  }

  dtbo_write_target_valid "$block" "$slot" || {
    echo "[!] Refusing write: target is not the fixed DTBO block for trusted slot $slot."
    return 1
  }

  isz="$(file_size_bytes "$image")"
  bsz="$(block_size_bytes "$block")" || {
    echo "[!] Cannot determine DTBO partition size; refusing write."
    return 1
  }
  case "$bsz" in ''|*[!0-9]*) echo "[!] Invalid DTBO partition size; refusing write."; return 1 ;; esac
  if [ "$isz" != "$bsz" ]; then
    echo "[!] Image/partition size mismatch: image=$isz block=$bsz"
    echo "[!] Refusing DTBO write."
    return 1
  fi

  ih="$(hash_file "$image")"
  [ "$ih" = "$expected" ] || { echo "[!] Embedded image hash mismatch; refusing write."; return 1; }
  dtbo_avb_footer_valid "$image" || {
    echo "[!] Refusing DTBO write: AVB footer/VBMeta validation failed or was removed."
    return 1
  }
  [ -f "$fallback" ] && [ "$(file_size_bytes "$fallback")" = "$bsz" ] &&
    [ "$(hash_file "$fallback")" = "$fallback_sha" ] && dtbo_avb_footer_valid "$fallback" || {
    echo "[!] Exact stock rollback image is unavailable; refusing write."; return 1
  }
  if runtime_patch_assets_compatible; then
    verify_dtbo_profile "$fallback" stock || {
      echo "[!] Rollback image is not structurally verified stock; refusing write."; return 1
    }
  fi

  restore_fallback() {
    [ -n "$fallback" ] && [ -f "$fallback" ] || return 1
    is_sha256 "$fallback_sha" || return 1
    [ "$(file_size_bytes "$fallback")" = "$bsz" ] || return 1
    [ "$(hash_file "$fallback")" = "$fallback_sha" ] || return 1
    dtbo_avb_footer_valid "$fallback" || return 1
    echo "[!] Attempting immediate exact-family stock restore..."
    dtbo_write_target_valid "$block" "$slot" || return 1
    dd if="$fallback" of="$block" bs=4194304 2>/dev/null || return 1
    sync
    restore_hash="$(block_hash "$block")" || restore_hash=""
    if [ "$restore_hash" = "$fallback_sha" ]; then
      echo "[+] Stock DTBO restored."
      return 0
    fi
    echo "[!] WARNING: restore verification failed."
    return 1
  }

  echo "[*] Writing DTBO..."
  [ "$(block_hash "$block")" = "$expected_current" ] || {
    echo "[!] Current DTBO changed after preparation; refusing overwrite."
    return 1
  }
  dtbo_write_target_valid "$block" "$slot" || {
    echo "[!] DTBO target changed during validation; refusing write."
    return 1
  }
  if [ "$static_pps" = 1 ] && ! static_mode_selected "$slot" "$source_family"; then
    echo '[!] 全分区模式登记已变化，拒绝写入。'; return 1
  fi
  if ! dd if="$image" of="$block" bs=4194304 2>/dev/null; then
    echo "[!] DTBO write command failed."
    restore_fallback || true
    return 1
  fi
  sync
  rh="$(block_hash "$block")" || rh=""
  if [ "$rh" = "$expected" ]; then
    echo "[+] DTBO readback verified: $rh"
    return 0
  fi

  echo "[!] Readback verification failed."
  restore_fallback || true
  return 1
)
