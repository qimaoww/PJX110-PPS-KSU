#!/system/bin/sh
# PJX110-PPS-KSU: Zero-Flash status reporting, insmod runner & boot-unplug watcher
[ -n "${_PPS_LIB_ZF_RUNTIME_LOADED:-}" ] && return 0
_PPS_LIB_ZF_RUNTIME_LOADED=1

zf_status() (
  device_ok || { zf_error '仅支持 PJX110'; return 1; }
  config_ok=1
  zf_config_read || { config_ok=0; ZF_CFG_PROFILE=0; ZF_CFG_BOOT_APPLY=0; ZF_CFG_PPS_FIRST=0; ZF_CFG_BOOST=0; }
  zf_check_env

  zf_kv schema 1
  zf_kv loaded "$ZF_LOADED"
  zf_kv active_profile "$ZF_ACTIVE_PROFILE"
  zf_kv active_pps_first "$ZF_ACTIVE_PPS_FIRST"
  zf_kv active_boost "$ZF_ACTIVE_BOOST"
  zf_kv pps_full_vbat "$ZF_PPS_FULL_VBAT"
  zf_kv vc_max_curr "$ZF_VC_CURR"
  zf_kv configured_profile "$ZF_CFG_PROFILE"
  zf_kv boot_apply "$ZF_CFG_BOOT_APPLY"
  zf_kv configured_pps_first "$ZF_CFG_PPS_FIRST"
  zf_kv configured_boost "$ZF_CFG_BOOST"
  zf_kv config_valid "$config_ok"
  zf_kv fused "$ZF_FUSED"
  zf_kv kernel "$ZF_KERNEL"
  zf_kv expected_kernel "$ZF_EXPECTED_KERNEL_GLOB"
  zf_kv ko_ok "$ZF_KO_OK"
  zf_kv profiles_ok "$ZF_PROFILES_OK"
  zf_kv driver_ok "$ZF_DRV_OK"
  zf_kv matched_family "$ZF_MATCH_FAMILY"
  zf_kv matched_firmware "$ZF_MATCH_FIRMWARE"
  zf_kv hardware_tested "$ZF_MATCH_TESTED"
  zf_kv dtbo_active "$ZF_DTBO_ACTIVE"
  zf_kv ko_loaded_source "$ZF_KO_SOURCE"
  zf_kv ko_loaded_rev "$ZF_KO_REV"
  zf_kv ko_expected_rev "$ZF_EXPECTED_KO_REV"
  zf_kv ko_is_latest "$ZF_KO_IS_LATEST"
  zf_kv ko_channel_match "$ZF_KO_CHANNEL_MATCH"
  zf_kv ko_need_reboot "$ZF_KO_NEED_REBOOT"
  zf_kv ko_reboot_reason "$ZF_KO_REBOOT_REASON"

  _boot_def=0
  _boot_def_reason=""
  if [ "$ZF_LOADED" = 0 ] && [ "$ZF_FUSED" = 0 ] && [ "$ZF_CFG_BOOT_APPLY" = 1 ] && [ "$ZF_CFG_PROFILE" != 0 ] && [ -f "$ZF_DEFERRED" ]; then
    _boot_def=1
    _boot_def_reason="开机时正在快充，拔线后自动启用 $(zf_deferred_label "$ZF_CFG_PROFILE" "$ZF_CFG_BOOST")"
  fi
  zf_kv boot_deferred "$_boot_def"
  zf_kv boot_deferred_reason "$_boot_def_reason"

  if [ "$ZF_DTBO_ACTIVE" = 1 ]; then
    zf_kv state dtbo_active
    zf_kv can_set 0
    zf_kv message "$ZF_REASON"
    return 0
  fi
  if [ "$ZF_COMPAT" != 1 ]; then
    zf_kv state incompatible
    zf_kv can_set 0
    zf_kv message "$ZF_REASON"
    return 0
  fi

  can_set=1
  if [ "$ZF_LOADED" = 1 ] && [ ! -w "$ZF_MOD_PARAMS/profile" ]; then
    can_set=0
  fi
  zf_kv state ok
  zf_kv can_set "$can_set"
  [ -z "$ZF_REASON" ] || zf_kv message "$ZF_REASON"
)

zf_run_insmod() {
  _profile="$1"; _first="$2"; _boost="${3:-0}"
  if [ -n "${ZEROFLASH_FAKE_INSMOD:-}" ]; then
    "$ZEROFLASH_FAKE_INSMOD" "$ZF_KO" \
      "activate=1" "profile=$_profile" "pps_first=$_first" "boost=$_boost" "ko_source=1" \
      "cpa_curr_off=$ZF_P_CPA_CURR" "cpa_dis_off=$ZF_P_CPA_DIS" \
      "cpa_def_off=$ZF_P_CPA_DEF" "cpa_rdy_off=$ZF_P_CPA_RDY" \
      "cpa_sup_off=$ZF_P_CPA_SUP" "cpa_xdef_off=$ZF_P_CPA_XDEF" \
      "cpa_prio_off=$ZF_P_CPA_PRIO" "cpa_stride=$ZF_P_CPA_STRIDE" \
      "cpa_lock_off=$ZF_P_CPA_LOCK" "vc_lock_off=$ZF_P_VC_LOCK" \
      "pps_ostrat_off=$ZF_P_PPS_OSTRAT" "pps_fo_off=$ZF_P_PPS_FO"
  else
    insmod "$ZF_KO" \
      "activate=1" "profile=$_profile" "pps_first=$_first" "boost=$_boost" "ko_source=1" \
      "cpa_curr_off=$ZF_P_CPA_CURR" "cpa_dis_off=$ZF_P_CPA_DIS" \
      "cpa_def_off=$ZF_P_CPA_DEF" "cpa_rdy_off=$ZF_P_CPA_RDY" \
      "cpa_sup_off=$ZF_P_CPA_SUP" "cpa_xdef_off=$ZF_P_CPA_XDEF" \
      "cpa_prio_off=$ZF_P_CPA_PRIO" "cpa_stride=$ZF_P_CPA_STRIDE" \
      "cpa_lock_off=$ZF_P_CPA_LOCK" "vc_lock_off=$ZF_P_VC_LOCK" \
      "pps_ostrat_off=$ZF_P_PPS_OSTRAT" "pps_fo_off=$ZF_P_PPS_FO"
  fi
}

zf_last_kernel_error() {
  [ -z "${ZEROFLASH_FAKE_INSMOD:-}" ] || return 0
  command -v dmesg >/dev/null 2>&1 || return 0
  dmesg 2>/dev/null | grep 'PJX110_PPS_RUNTIME:' | grep -E 'failed|mismatch|unplug|missing|invalid|expected|partial|not found' | tail -n 1 | sed 's/.*PJX110_PPS_RUNTIME:[[:space:]]*//' | tr '\r\n' '  ' | cut -c 1-160
}

zf_boot_watch() {
  if ! mkdir "$ZF_WATCH_LOCK" 2>/dev/null; then
    _old_pid="$(cat "$ZF_WATCH_LOCK/pid" 2>/dev/null || true)"
    if [ -n "$_old_pid" ] && kill -0 "$_old_pid" 2>/dev/null; then
      return 0
    fi
    rm -rf "$ZF_WATCH_LOCK" 2>/dev/null || true
    mkdir "$ZF_WATCH_LOCK" 2>/dev/null || return 0
  fi
  printf '%s\n' "$$" > "$ZF_WATCH_LOCK/pid" 2>/dev/null || true
  trap 'rm -rf "$ZF_WATCH_LOCK" 2>/dev/null || true' EXIT INT TERM HUP

  _interval="${ZEROFLASH_WATCH_INTERVAL:-3}"
  _settle="${ZEROFLASH_WATCH_SETTLE:-2}"
  _max_loops="${ZEROFLASH_WATCH_MAX_LOOPS:-28800}"
  _i=0
  while [ "$_i" -lt "$_max_loops" ]; do
    [ ! -e "$MODDIR/disable" ] && [ ! -e "$MODDIR/remove" ] || { zf_clear_deferred; return 0; }
    [ ! -e "$ZF_FUSE" ] || { zf_clear_deferred; return 0; }
    if zf_module_loaded || zf_dtbo_has_pps; then
      zf_clear_deferred
      return 0
    fi
    if ! zf_config_read || [ "$ZF_CFG_BOOT_APPLY" != 1 ] || [ "$ZF_CFG_PROFILE" = 0 ]; then
      zf_clear_deferred
      return 0
    fi
    if ! zf_fast_charge_active; then
      [ "$_settle" -gt 0 ] && sleep "$_settle"
      if ! zf_fast_charge_active && ! zf_module_loaded; then
        _out="$(ZEROFLASH_NO_BG_WATCH=1 zf_mutate boot 2>/dev/null || true)"
        _res="$(printf '%s\n' "$_out" | sed -n 's/^result=//p' | head -n 1)"
        if [ "$_res" = "applied" ] || [ "$_res" = "fused" ] || zf_module_loaded; then
          zf_clear_deferred
          return 0
        fi
        if [ "$_res" != "deferred" ]; then
          zf_clear_deferred
          return 0
        fi
      fi
    fi
    sleep "$_interval"
    _i=$((_i + 1))
  done
  zf_clear_deferred
  return 0
}
