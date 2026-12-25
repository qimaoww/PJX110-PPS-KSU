#!/system/bin/sh
BINDIR="${0%/*}"
MODDIR="${BINDIR%/bin}"
PPS_STATE_READ_ONLY=1
. "$MODDIR/common.sh"

# Zero-Flash runtime LKM controller. Never reads or writes any partition block.
# Supports all 21 ColorOS 15/16/17 PJX110 firmwares via verified oplus_chg_v2.ko
# SHA256 profile table, enforcing strict GKI 6.1 ABI, payload hash, DTBO
# mutual-exclusion, and boot-guard auto-fuse protections.

ZF_EXPECTED_KERNEL_GLOB="6.1.*-android14-11*"
ZF_EXPECTED_KO_SHA="d1321cbd82c2fe7350e825c8533216f60d407450dc057210b54a78887ee12deb"
ZF_EXPECTED_PROFILES_SHA="7b04bf659ffe910a3d0ce5861fef40c3a17e162902d84f53614acfa4c33823de"
ZF_EXPECTED_KO_REV="4"

zf_paths() {
  ZF_STATE="${ZEROFLASH_STATE_DIR:-$STATE_DIR}"
  ZF_SYS="${ZEROFLASH_SYSFS_ROOT:-/sys}"
  ZF_KO="${ZEROFLASH_KO_PATH:-$MODDIR/ko/pjx110_pps_runtime.ko}"
  ZF_PROFILES="${ZEROFLASH_PROFILES_PATH:-$MODDIR/ko/zeroflash_profiles.tsv}"
  ZF_MOD_PARAMS="$ZF_SYS/module/pjx110_pps_runtime/parameters"
  ZF_DT_PPS="$ZF_SYS/firmware/devicetree/base/soc/oplus,pps_charge"
  ZF_CONFIG="$ZF_STATE/zeroflash.conf"
  ZF_PENDING="$ZF_STATE/zeroflash.pending"
  ZF_FUSE="$ZF_STATE/zeroflash.fuse"
  ZF_LOCK="$ZF_STATE/zeroflash.lock"
  ZF_DEFERRED="${ZEROFLASH_DEFERRED_FILE:-/dev/.onepps_boot_deferred}"
  ZF_WATCH_LOCK="${ZEROFLASH_WATCH_LOCK:-/dev/.onepps_boot_watch.lock}"
}
zf_paths

zf_kv() { printf '%s=%s\n' "$1" "$2"; }
zf_error() { zf_kv state error; zf_kv message "$1"; return 1; }

zf_uname() {
  if [ -n "${ZEROFLASH_FAKE_UNAME:-}" ]; then
    printf '%s\n' "$ZEROFLASH_FAKE_UNAME"
  else
    uname -r 2>/dev/null
  fi
}

zf_driver_path() {
  if [ -n "${ZEROFLASH_DRIVER_PATH:-}" ]; then
    [ -f "$ZEROFLASH_DRIVER_PATH" ] && [ ! -L "$ZEROFLASH_DRIVER_PATH" ] && { printf '%s\n' "$ZEROFLASH_DRIVER_PATH"; return 0; }
    return 1
  fi
  for p in \
    /vendor_dlkm/lib/modules/oplus_chg_v2.ko \
    /vendor/lib/modules/oplus_chg_v2.ko \
    /odm/lib/modules/oplus_chg_v2.ko
  do
    if [ -f "$p" ] && [ ! -L "$p" ]; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

zf_read_param() {
  [ -r "$ZF_MOD_PARAMS/$1" ] || return 1
  cat "$ZF_MOD_PARAMS/$1" 2>/dev/null
}

zf_module_loaded() {
  [ -d "$ZF_MOD_PARAMS" ] && [ -r "$ZF_MOD_PARAMS/profile" ] && [ -r "$ZF_MOD_PARAMS/status" ]
}

zf_dtbo_has_pps() {
  [ -d "$ZF_DT_PPS" ]
}

zf_read_sys() {
  [ -r "$1" ] || return 0
  head -n 1 "$1" 2>/dev/null | tr -d '\r'
}

# Returns 0 (true) when fast-charging is currently active and unsafe for insmod.
# Plain 5V USB (SDP/CDP/DCP/BC12) returns 1 (false) so boot auto-apply runs immediately.
zf_fast_charge_active() {
  if [ -n "${ZEROFLASH_FAKE_FAST_CHG:-}" ]; then
    [ "$ZEROFLASH_FAKE_FAST_CHG" = "1" ]
    return $?
  fi
  _usb_on="$(zf_read_sys "$ZF_SYS/class/power_supply/usb/online")"
  _ac_on="$(zf_read_sys "$ZF_SYS/class/power_supply/ac/online")"
  if [ "$_usb_on" != "1" ] && [ "$_ac_on" != "1" ]; then
    return 1
  fi
  _pps_ing="$(zf_read_sys "$ZF_SYS/class/oplus_chg/battery/ppschg_ing")"
  case "$_pps_ing" in 1|2|3|4) return 0 ;; esac
  _vooc_ing="$(zf_read_sys "$ZF_SYS/class/oplus_chg/battery/voocchg_ing")"
  [ "$_vooc_ing" = "1" ] && return 0
  _ufast="$(zf_read_sys "$ZF_SYS/class/oplus_chg/usb/fast_chg_type")"
  case "$_ufast" in 1|2|3|4|5|6) return 0 ;; esac
  _bfast="$(zf_read_sys "$ZF_SYS/class/oplus_chg/battery/fast_charge")"
  [ "$_bfast" = "1" ] && return 0
  _utype_raw="$(zf_read_sys "$ZF_SYS/class/power_supply/usb/usb_type")"
  _utype="$(printf '%s\n' "$_utype_raw" | sed -n 's/.*\[\([^]]*\)\].*/\1/p')"
  [ -z "$_utype" ] && _utype="$(zf_read_sys "$ZF_SYS/class/power_supply/usb/real_type")"
  case "$_utype" in
    PD|PD_DRP|PD_PPS|PPS|UFCS|VOOC|SUPERVOOC|SVOOC|QC*|HVDCP*) return 0 ;;
  esac
  return 1
}

zf_deferred_label() {
  _dp="$1"; _db="${2:-0}"
  case "$_db" in
    2) printf '%sW · 极速' "$_dp" ;;
    1) printf '%sW · 均衡' "$_dp" ;;
    *) printf '%sW' "$_dp" ;;
  esac
}

zf_mark_deferred() {
  _dp="$1"; _db="${2:-0}"
  (umask 022; printf 'state=waiting_unplug\nprofile=%s\nboost=%s\nsource=ksu\n' "$_dp" "$_db" > "$ZF_DEFERRED") 2>/dev/null || true
}

zf_clear_deferred() {
  rm -f "$ZF_DEFERRED" 2>/dev/null || true
}

zf_spawn_boot_watch() {
  [ -z "${ZEROFLASH_NO_BG_WATCH:-}" ] || return 0
  /system/bin/sh "$0" boot_watch </dev/null >/dev/null 2>&1 &
}

zf_lookup_profile() {
  _want_sha="$1"
  ZF_MATCH_FAMILY=""
  ZF_MATCH_FIRMWARE=""
  ZF_MATCH_TESTED="0"
  ZF_MATCH_KMINOR=""
  ZF_P_CPA_CURR=""
  ZF_P_CPA_DIS=""
  ZF_P_CPA_DEF=""
  ZF_P_CPA_RDY=""
  ZF_P_CPA_SUP=""
  ZF_P_CPA_XDEF=""
  ZF_P_CPA_PRIO=""
  ZF_P_CPA_STRIDE=""
  ZF_P_CPA_LOCK=""
  ZF_P_VC_LOCK=""
  ZF_P_PPS_OSTRAT=""
  ZF_P_PPS_FO=""

  [ -n "$_want_sha" ] && [ -f "$ZF_PROFILES" ] && [ ! -L "$ZF_PROFILES" ] || return 1
  while IFS='|' read -r _sha _fam _fw _tst _kmin _curr _dis _def _rdy _sup _xdef _prio _stride _lock _vclk _ostrat _fo; do
    case "$_sha" in ''|'#'*) continue ;; esac
    if [ "$_sha" = "$_want_sha" ]; then
      ZF_MATCH_FAMILY="$_fam"
      ZF_MATCH_FIRMWARE="$_fw"
      ZF_MATCH_TESTED="$_tst"
      ZF_MATCH_KMINOR="$_kmin"
      ZF_P_CPA_CURR="$_curr"
      ZF_P_CPA_DIS="$_dis"
      ZF_P_CPA_DEF="$_def"
      ZF_P_CPA_RDY="$_rdy"
      ZF_P_CPA_SUP="$_sup"
      ZF_P_CPA_XDEF="$_xdef"
      ZF_P_CPA_PRIO="$_prio"
      ZF_P_CPA_STRIDE="$_stride"
      ZF_P_CPA_LOCK="$_lock"
      ZF_P_VC_LOCK="$_vclk"
      ZF_P_PPS_OSTRAT="$_ostrat"
      ZF_P_PPS_FO="$_fo"
      return 0
    fi
  done < "$ZF_PROFILES"
  return 1
}

zf_config_read() {
  ZF_CFG_PROFILE=0
  ZF_CFG_BOOT_APPLY=0
  ZF_CFG_PPS_FIRST=0
  ZF_CFG_BOOST=0
  [ -e "$ZF_CONFIG" ] || return 0
  [ -f "$ZF_CONFIG" ] && [ ! -L "$ZF_CONFIG" ] || return 1
  awk -F= 'NF != 2 {bad=1}
    $1 !~ /^(format|profile|boot_apply|pps_first|boost)$/ {bad=1}
    seen[$1]++ {bad=1}
    $1=="format" && $2!="1" {bad=1}
    $1=="profile" && $2 !~ /^(0|33|55)$/ {bad=1}
    $1=="boot_apply" && $2 !~ /^[01]$/ {bad=1}
    $1=="pps_first" && $2 !~ /^[01]$/ {bad=1}
    $1=="boost" && $2 !~ /^[012]$/ {bad=1}
    END {if(bad || seen["format"]!=1 || seen["profile"]!=1 || seen["boot_apply"]!=1 || seen["pps_first"]!=1) exit 1}' "$ZF_CONFIG" || return 1
  ZF_CFG_PROFILE="$(manifest_value "$ZF_CONFIG" profile)"
  ZF_CFG_BOOT_APPLY="$(manifest_value "$ZF_CONFIG" boot_apply)"
  ZF_CFG_PPS_FIRST="$(manifest_value "$ZF_CONFIG" pps_first)"
  ZF_CFG_BOOST="$(manifest_value "$ZF_CONFIG" boost 2>/dev/null || echo 0)"
  case "$ZF_CFG_BOOST" in 0|1|2) ;; *) ZF_CFG_BOOST=0 ;; esac
  [ "$ZF_CFG_PROFILE" != 0 ] || [ "$ZF_CFG_BOOT_APPLY" = 0 ]
}

zf_config_write() {
  _p="$1"; _b="$2"; _f="$3"; _boost="${4:-0}"
  mkdir -p "$ZF_STATE" || return 1
  [ ! -L "$ZF_CONFIG" ] || return 1
  _tmp="$ZF_CONFIG.tmp.$$"
  [ ! -e "$_tmp" ] || return 1
  (umask 077; printf 'format=1\nprofile=%s\nboot_apply=%s\npps_first=%s\nboost=%s\n' "$_p" "$_b" "$_f" "$_boost" > "$_tmp") || { rm -f "$_tmp"; return 1; }
  mv -f "$_tmp" "$ZF_CONFIG" || { rm -f "$_tmp"; return 1; }
  sync
}

zf_check_env() {
  ZF_COMPAT=0
  ZF_REASON=""
  ZF_KERNEL="$(zf_uname)"
  ZF_KO_OK=0
  ZF_PROFILES_OK=0
  ZF_DRV_OK=0
  ZF_DTBO_ACTIVE=0
  ZF_LOADED=0
  ZF_ACTIVE_PROFILE=0
  ZF_ACTIVE_PPS_FIRST=0
  ZF_ACTIVE_BOOST=0
  ZF_PPS_FULL_VBAT=""
  ZF_VC_CURR=""
  ZF_FUSED=0
  ZF_MATCH_FAMILY=""
  ZF_MATCH_FIRMWARE=""
  ZF_MATCH_TESTED="0"
  ZF_MATCH_KMINOR=""
  ZF_KO_SOURCE="none"
  ZF_KO_REV="0"
  ZF_KO_IS_LATEST="1"
  ZF_KO_CHANNEL_MATCH="1"
  ZF_KO_NEED_REBOOT="0"
  ZF_KO_REBOOT_REASON=""

  [ -f "$ZF_FUSE" ] && ZF_FUSED=1
  if zf_module_loaded; then
    ZF_LOADED=1
    ZF_ACTIVE_PROFILE="$(zf_read_param profile)"
    ZF_ACTIVE_PPS_FIRST="$(zf_read_param pps_first 2>/dev/null || echo 0)"
    ZF_ACTIVE_BOOST="$(zf_read_param active_boost 2>/dev/null || zf_read_param boost 2>/dev/null || echo 0)"
    ZF_PPS_FULL_VBAT="$(zf_read_param pps_full_vbat_now 2>/dev/null || echo '')"
    ZF_VC_CURR="$(zf_read_param vc_max_curr_after 2>/dev/null || echo '')"
    case "$ZF_ACTIVE_PROFILE" in 0|33|55) ;; *) ZF_ACTIVE_PROFILE=0 ;; esac
    case "$ZF_ACTIVE_PPS_FIRST" in 0|1) ;; *) ZF_ACTIVE_PPS_FIRST=0 ;; esac
    case "$ZF_ACTIVE_BOOST" in 0|1|2) ;; *) ZF_ACTIVE_BOOST=0 ;; esac

    _raw_src="$(zf_read_param ko_source 2>/dev/null | tr -d '\r\n' || echo '')"
    case "$_raw_src" in
      1) ZF_KO_SOURCE="ksu" ;;
      2) ZF_KO_SOURCE="apk" ;;
      *) ZF_KO_SOURCE="legacy" ;;
    esac
    _raw_rev="$(zf_read_param ko_rev 2>/dev/null | tr -d '\r\n' || echo '')"
    case "$_raw_rev" in
      ''|*[!0-9]*)
        if [ -r "$ZF_MOD_PARAMS/turbo_ready" ]; then
          ZF_KO_REV="2"
        else
          ZF_KO_REV="1"
        fi
        ;;
      *) ZF_KO_REV="$_raw_rev" ;;
    esac
    if [ "$ZF_KO_REV" -lt "$ZF_EXPECTED_KO_REV" ]; then
      ZF_KO_IS_LATEST="0"
    else
      ZF_KO_IS_LATEST="1"
    fi
    if [ "$ZF_KO_SOURCE" = "ksu" ]; then
      ZF_KO_CHANNEL_MATCH="1"
    else
      ZF_KO_CHANNEL_MATCH="0"
    fi
    if [ "$ZF_KO_IS_LATEST" != "1" ]; then
      ZF_KO_NEED_REBOOT="1"
      if [ "$ZF_KO_REV" = "1" ]; then
        ZF_KO_REBOOT_REASON="内存驻留旧版驱动 (r1，不支持极速)，请重启生效最新"
      else
        ZF_KO_REBOOT_REASON="内存驻留旧版驱动 (r${ZF_KO_REV})，重启生效最新 (r${ZF_EXPECTED_KO_REV})"
      fi
    elif [ "$ZF_KO_SOURCE" = "apk" ]; then
      ZF_KO_NEED_REBOOT="1"
      ZF_KO_REBOOT_REASON="内存仍运行 APK 驱动，重启后切回 KSU 模块"
    elif [ "$ZF_KO_CHANNEL_MATCH" != "1" ]; then
      ZF_KO_NEED_REBOOT="1"
      ZF_KO_REBOOT_REASON="内核驱动来源未知，请重启生效 KSU 最新驱动"
    fi
  fi

  if [ "$ZF_LOADED" = 0 ] && zf_dtbo_has_pps; then
    ZF_DTBO_ACTIVE=1
  fi

  if [ -f "$ZF_KO" ] && [ ! -L "$ZF_KO" ]; then
    _ko_sha="$(hash_file "$ZF_KO" 2>/dev/null)"
    [ "$_ko_sha" = "$ZF_EXPECTED_KO_SHA" ] && ZF_KO_OK=1
  fi

  if [ -f "$ZF_PROFILES" ] && [ ! -L "$ZF_PROFILES" ]; then
    _prof_sha="$(hash_file "$ZF_PROFILES" 2>/dev/null)"
    [ "$_prof_sha" = "$ZF_EXPECTED_PROFILES_SHA" ] && ZF_PROFILES_OK=1
  fi

  _drv="$(zf_driver_path 2>/dev/null || true)"
  if [ -n "$_drv" ] && [ "$ZF_PROFILES_OK" = 1 ]; then
    _drv_sha="$(hash_file "$_drv" 2>/dev/null)"
    if zf_lookup_profile "$_drv_sha"; then
      ZF_DRV_OK=1
    fi
  fi

  if [ "$ZF_DTBO_ACTIVE" = 1 ]; then
    ZF_REASON="当前已运行 DTBO 模式，请先恢复原厂 DTBO 并重启后再用动态模式"
    return 0
  fi
  if [ "$ZF_KO_OK" != 1 ] || [ "$ZF_PROFILES_OK" != 1 ]; then
    ZF_REASON="动态模式内核模块或适配表缺失/校验失败，请重装模块"
    return 0
  fi
  case "$ZF_KERNEL" in
    6.1.*-android14-11*) ;;
    *)
      ZF_REASON="当前内核（$ZF_KERNEL）非 Android 14 GKI 6.1，请使用 DTBO 模式"
      return 0
      ;;
  esac
  if [ "$ZF_DRV_OK" != 1 ]; then
    ZF_REASON="当前充电驱动（oplus_chg_v2.ko）未在 21 个已适配版本表中，请使用 DTBO 模式"
    return 0
  fi
  ZF_COMPAT=1
}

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

zf_apply_loaded() {
  _target="$1"; _first="$2"; _boost="${3:-0}"
  ZF_APPLY_ERR=""
  _cur_p="$(zf_read_param profile 2>/dev/null || echo '')"
  _cur_f="$(zf_read_param pps_first 2>/dev/null || echo '')"
  _cur_b="$(zf_read_param boost 2>/dev/null || echo '')"
  _cur_ab="$(zf_read_param active_boost 2>/dev/null || echo '')"

  # Apply profile only when changed (enforces idle check in kernel; returns EBUSY if fast-charging).
  if [ "$_cur_p" != "$_target" ]; then
    if ! _werr="$({ printf '%s\n' "$_target" > "$ZF_MOD_PARAMS/profile"; } 2>&1)"; then
      ZF_APPLY_ERR="profile=$_target: ${_werr}"
      return 2
    fi
  fi
  if [ -w "$ZF_MOD_PARAMS/pps_first" ] && [ "$_cur_f" != "$_first" ]; then
    if ! _werr="$({ printf '%s\n' "$_first" > "$ZF_MOD_PARAMS/pps_first"; } 2>&1)"; then
      ZF_APPLY_ERR="pps_first=$_first: ${_werr}"
      return 2
    fi
  fi
  _expect_b=0
  if [ "$_target" != 0 ]; then
    _expect_b="$_boost"
    if [ "$_expect_b" = 2 ] && [ "$(zf_read_param turbo_ready 2>/dev/null || echo 1)" = 0 ]; then
      _expect_b=1
    fi
  fi
  if [ -w "$ZF_MOD_PARAMS/boost" ] && { [ "$_cur_b" != "$_boost" ] || [ "$_cur_ab" != "$_expect_b" ]; }; then
    if ! _werr="$({ printf '%s\n' "$_boost" > "$ZF_MOD_PARAMS/boost"; } 2>&1)"; then
      ZF_APPLY_ERR="boost=$_boost: ${_werr}"
      return 2
    fi
  fi
  _read_p="$(zf_read_param profile)"
  [ "$_read_p" = "$_target" ] || return 1
  if [ -r "$ZF_MOD_PARAMS/active_boost" ]; then
    _read_b="$(zf_read_param active_boost)"
    [ "$_read_b" = "$_expect_b" ] || return 1
  fi
  return 0
}

zf_mutate() (
  action="$1"; target="${2:-}"; boot_apply="${3:-}"; pps_first="${4:-0}"; boost="${5:-0}"
  if [ -z "${ZEROFLASH_SKIP_ROOT_CHECK:-}" ]; then
    [ "$(id -u)" = 0 ] && device_ok || { zf_error '需要目标设备 Root 权限'; return 1; }
  else
    device_ok || { zf_error '仅支持 PJX110'; return 1; }
  fi

  case "$action" in
    set)
      case "$target:$boot_apply:$pps_first:$boost" in
        0:0:0:0|0:0:1:0|0:0:0:1|0:0:1:1|0:0:0:2|0:0:1:2|\
        33:0:0:0|33:0:0:1|33:0:0:2|33:0:1:0|33:0:1:1|33:0:1:2|\
        33:1:0:0|33:1:0:1|33:1:0:2|33:1:1:0|33:1:1:1|33:1:1:2|\
        55:0:0:0|55:0:0:1|55:0:0:2|55:0:1:0|55:0:1:1|55:0:1:2|\
        55:1:0:0|55:1:0:1|55:1:0:2|55:1:1:0|55:1:1:1|55:1:1:2) ;;
        *) zf_error '无效的动态模式参数'; return 1 ;;
      esac
      [ "$target" != 0 ] || boost=0
      ;;
    boot|restore|clear_fuse) ;;
    *) return 1 ;;
  esac

  mkdir -p "$ZF_STATE" || return 1
  acquire_dtbo_lock "$ZF_LOCK" || { zf_error '动态模式操作进行中，请稍候'; return 1; }
  cleanup_zf() {
    rc=$?
    trap - EXIT INT TERM HUP
    release_dtbo_lock "$ZF_LOCK"
    exit "$rc"
  }
  trap cleanup_zf EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP

  if [ "$action" = clear_fuse ]; then
    rm -f "$ZF_FUSE" "$ZF_PENDING"
    zf_clear_deferred
    sync
    zf_kv result cleared
    zf_status
    return 0
  fi

  if [ "$action" = restore ]; then
    if zf_module_loaded; then
      [ -w "$ZF_MOD_PARAMS/boost" ] && printf '0\n' > "$ZF_MOD_PARAMS/boost" 2>/dev/null || true
      [ -w "$ZF_MOD_PARAMS/profile" ] && printf '0\n' > "$ZF_MOD_PARAMS/profile" 2>/dev/null || true
    fi
    rm -f "$ZF_CONFIG" "$ZF_PENDING" "$ZF_FUSE"
    zf_clear_deferred
    sync
    zf_kv result restored
    return 0
  fi

  if [ "$action" = boot ]; then
    [ ! -e "$MODDIR/disable" ] && [ ! -e "$MODDIR/remove" ] || return 0
    # Boot-guard auto-fuse: if a previous insmod never cleared pending, trip fuse and skip.
    if [ -e "$ZF_PENDING" ]; then
      (umask 077; printf 'tripped=1\nreason=previous_boot_incomplete\n' > "$ZF_FUSE") || true
      rm -f "$ZF_PENDING"
      if zf_config_read; then
        zf_config_write "$ZF_CFG_PROFILE" 0 "$ZF_CFG_PPS_FIRST" "$ZF_CFG_BOOST" || true
      fi
      sync
      zf_kv result fused
      zf_kv message '上次加载未正常完成，已自动熔断并关闭开机自启'
      return 0
    fi
    [ ! -e "$ZF_FUSE" ] || return 0
    zf_config_read || return 1
    [ "$ZF_CFG_BOOT_APPLY" = 1 ] || return 0
    case "$ZF_CFG_PROFILE" in 33|55) ;; *) return 0 ;; esac
    target="$ZF_CFG_PROFILE"
    boot_apply=1
    pps_first="$ZF_CFG_PPS_FIRST"
    boost="$ZF_CFG_BOOST"
  fi

  zf_check_env
  if [ "$ZF_DTBO_ACTIVE" = 1 ]; then
    zf_error "$ZF_REASON"
    return 1
  fi
  if [ "$ZF_COMPAT" != 1 ]; then
    zf_error "$ZF_REASON"
    return 1
  fi

  if [ "$ZF_LOADED" = 1 ]; then
    zf_clear_deferred
    zf_apply_loaded "$target" "$pps_first" "$boost"
    rc=$?
    if [ "$rc" -eq 2 ]; then
      _aerr="$(printf '%s' "${ZF_APPLY_ERR:-}" | tr '\r\n' '  ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | cut -c 1-140)"
      case "$_aerr" in
        *"Resource busy"*|*"busy"*)
          zf_error '当前正在快充，请先拔掉充电线再切换档位'
          ;;
        *"boost=2:"*"Invalid argument"*)
          zf_error '当前内核内存仍驻留旧版模块（不支持极速档），请重启手机后再切换'
          ;;
        *"Invalid argument"*)
          zf_error "参数被内核拒绝（${_aerr}），请重启手机后重试"
          ;;
        *)
          _kerr="$(zf_last_kernel_error)"
          _detail="${_aerr:-$_kerr}"
          if [ -n "$_detail" ]; then
            zf_error "档位切换失败（${_detail}），请拔线后重试"
          else
            zf_error '当前正在快充或接口拒绝写入，请先拔掉充电线再切换档位'
          fi
          ;;
      esac
      return 1
    elif [ "$rc" -ne 0 ]; then
      zf_error '热切换回读校验失败，请刷新状态'
      return 1
    fi
  else
    if [ "$target" = 0 ]; then
      # Already stock and module not loaded; just persist config cleanly.
      zf_clear_deferred
    else
      if [ "$action" = boot ] && zf_fast_charge_active; then
        zf_mark_deferred "$target" "$boost"
        zf_spawn_boot_watch
        zf_kv result deferred
        zf_status
        return 0
      fi
      # Set pending guard before insmod so an unexpected crash trips boot-guard next boot.
      (umask 077; printf 'profile=%s\nboost=%s\n' "$target" "$boost" > "$ZF_PENDING") || { zf_error '无法写入熔断保护标记'; return 1; }
      sync
      if ! _insmod_out="$(zf_run_insmod "$target" "$pps_first" "$boost" 2>&1)"; then
        rm -f "$ZF_PENDING"
        sync
        _kerr="$(zf_last_kernel_error)"
        _ierr="$(printf '%s' "$_insmod_out" | tr '\r\n' '  ' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | cut -c 1-140)"
        _detail="${_kerr:-$_ierr}"
        if [ "$action" = boot ]; then
          case "$_detail" in
            *"fast charge active"*|*"unplug"*|*"busy"*)
              zf_mark_deferred "$target" "$boost"
              zf_spawn_boot_watch
              zf_kv result deferred
              zf_status
              return 0
              ;;
          esac
          if zf_fast_charge_active; then
            zf_mark_deferred "$target" "$boost"
            zf_spawn_boot_watch
            zf_kv result deferred
            zf_status
            return 0
          fi
        fi
        if [ -n "$_detail" ]; then
          zf_error "内核模块加载失败（${_detail}），请拔线后重试"
        else
          zf_error '内核模块加载失败（可能正在快充或状态异常），请拔线后重试'
        fi
        return 1
      fi
      if [ "$action" = boot ] && [ -z "${ZEROFLASH_SKIP_BOOT_SLEEP:-}" ]; then
        sleep 2
      fi
      _st="$(zf_read_param status 2>/dev/null || echo '')"
      _pf="$(zf_read_param profile 2>/dev/null || echo '')"
      if [ "$_st" != 2 ] || [ "$_pf" != "$target" ]; then
        rm -f "$ZF_PENDING"
        sync
        _fc="$(zf_read_param failure_code 2>/dev/null || echo '')"
        _kerr="$(zf_last_kernel_error)"
        if [ -n "$_kerr" ]; then
          zf_error "模块加载状态异常（status=${_st:-?} fc=${_fc:-?} profile=${_pf:-?}：${_kerr}），建议重启恢复原厂"
        else
          zf_error "模块加载状态异常（status=${_st:-?} fc=${_fc:-?} profile=${_pf:-?}），建议重启恢复原厂"
        fi
        return 1
      fi
      rm -f "$ZF_PENDING"
      zf_clear_deferred
      sync
    fi
  fi

  if [ "$action" = set ]; then
    rm -f "$ZF_FUSE"
    [ "$boot_apply" = 1 ] && [ "$target" != 0 ] || zf_clear_deferred
    zf_config_write "$target" "$boot_apply" "$pps_first" "$boost" || { zf_error '配置保存失败'; return 1; }
  fi

  zf_kv result applied
  zf_status
)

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

zf_main() {
  case "${1:-status}" in
    status) [ "$#" -le 1 ] && zf_status ;;
    set)
      if [ "$#" = 3 ]; then
        zf_mutate set "$2" "$3" 0 0
      elif [ "$#" = 4 ]; then
        zf_mutate set "$2" "$3" "$4" 0
      elif [ "$#" = 5 ]; then
        zf_mutate set "$2" "$3" "$4" "$5"
      else
        zf_error 'usage: zeroflash_control.sh set <0|33|55> <0|1> [0|1] [0|1|2]'
      fi
      ;;
    boot|restore|clear_fuse) [ "$#" = 1 ] && zf_mutate "$1" ;;
    boot_watch) [ "$#" = 1 ] && zf_boot_watch ;;
    *) zf_error 'usage: zeroflash_control.sh status|set <0|33|55> <0|1> [0|1] [0|1|2]|boot|boot_watch|restore|clear_fuse' ;;
  esac
}
zf_main "$@"
