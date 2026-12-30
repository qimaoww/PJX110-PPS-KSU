#!/system/bin/sh
# PJX110-PPS-KSU: Zero-Flash environment detection, profile lookup & config I/O
[ -n "${_PPS_LIB_ZF_ENV_LOADED:-}" ] && return 0
_PPS_LIB_ZF_ENV_LOADED=1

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
