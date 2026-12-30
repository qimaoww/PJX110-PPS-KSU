#!/system/bin/sh
BINDIR="${0%/*}"
MODDIR="${BINDIR%/bin}"
PPS_STATE_READ_ONLY=1
. "$MODDIR/common.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/zf_env.sh"
# shellcheck disable=SC1091
. "$MODDIR/lib/zf_runtime.sh"

# Zero-Flash runtime LKM controller facade. Never reads or writes any partition block.
# Keeps SHA-256 anchors and turbo capability anchors (55:0:0:2 / ZF_APPLY_ERR="boost=)
# in this entry file for cross-version OnePPS compatibility & automated catalog checks.

ZF_EXPECTED_KERNEL_GLOB="6.1.*-android14-11*"
ZF_EXPECTED_KO_SHA="df1f06371abf0d8901296caa360f2b2a72223380ab3b85e1b1ee2f41ecaeb3d7"
ZF_EXPECTED_PROFILES_SHA="7b04bf659ffe910a3d0ce5861fef40c3a17e162902d84f53614acfa4c33823de"
ZF_EXPECTED_KO_REV="8"

zf_paths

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
      zf_clear_deferred
    else
      if [ "$action" = boot ] && zf_fast_charge_active; then
        zf_mark_deferred "$target" "$boost"
        zf_spawn_boot_watch
        zf_kv result deferred
        zf_status
        return 0
      fi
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
