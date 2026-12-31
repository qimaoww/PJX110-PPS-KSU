#!/system/bin/sh
# PJX110-PPS-KSU: Zero-offset OPLUS battery capacity unlock library
[ -n "${_PPS_LIB_BATT_UNLOCK_LOADED:-}" ] && return 0
_PPS_LIB_BATT_UNLOCK_LOADED=1

BU_CR="$(printf '\r')"
BU_KO="${BU_KO_OVERRIDE:-$MODDIR/ko/oplus_batt_unlock.ko}"
BU_EXPECTED_KO_SHA="4670926856f1eaf3282e1867419cf4eeb162c6b814fce3ce112af5326116bc2d"
BU_MOD_PARAMS="${BU_MOD_PARAMS_OVERRIDE:-/sys/module/oplus_batt_unlock/parameters}"

BU_STATE_DIR="${BU_STATE_DIR_OVERRIDE:-/data/adb/PJX110_PPS_KSU/batt_unlock}"
BU_CONFIG="$BU_STATE_DIR/config.conf"
BU_PENDING="$BU_STATE_DIR/boot.pending"
BU_FUSE="$BU_STATE_DIR/boot.fuse"
BU_LOG="$BU_STATE_DIR/runtime.log"
BU_BOOT_LOCK="${BU_BOOT_LOCK_OVERRIDE:-/dev/.pjx110_batt_unlock_boot.lock}"

BU_V_ROOT="${BU_VOTABLE_ROOT_OVERRIDE:-/proc/oplus-votable}"
BU_V_TERM="$BU_V_ROOT/GAUGE_TERM_VOLTAGE/status"
BU_V_SHUT="$BU_V_ROOT/GAUGE_SHUTDOWN_VOLTAGE/status"
BU_V_FV_MAX="$BU_V_ROOT/FV_MAX/status"
BU_V_FV_MIN="$BU_V_ROOT/FV_MIN/status"
BU_V_T_TERM="$BU_V_ROOT/TARGET_TERM_VOLTAGE/status"
BU_V_T_SHUT="$BU_V_ROOT/TARGET_SHUTDOWN_VOLTAGE/status"
BU_DEC_DELTA="${BU_DEC_DELTA_OVERRIDE:-/sys/class/oplus_chg/common/dec_delta}"
BU_DEC_CV_CC="${BU_DEC_CV_CC_OVERRIDE:-/proc/charger/dec_cv_cc}"
BU_RESERVE_SOC="${BU_RESERVE_SOC_OVERRIDE:-/proc/charger/reserve_soc_debug}"
BU_DEEP_CNT="${BU_DEEP_CNT_OVERRIDE:-/sys/class/oplus_chg/common/deep_dischg_counts}"

bu_read_line() {
  _brl=""
  if [ -r "$2" ]; then IFS= read -r _brl < "$2" 2>/dev/null || true; _brl="${_brl%"$BU_CR"}"; fi
  eval "$1=\$_brl"
}

bu_log() {
  mkdir -p "$BU_STATE_DIR" 2>/dev/null || true
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo '-')" "$1" >> "$BU_LOG" 2>/dev/null || true
}

bu_parse_votable() {
  _veff=""; _vmin=""; _vmax=""; _vtype=""
  if [ -r "$3" ]; then
    while IFS= read -r _vln; do
      _vln="${_vln%"$BU_CR"}"
      case "$_vln" in
        *effective=*v=*)
          case "$_vln" in *type=Min*) _vtype="Min" ;; *type=Max*) _vtype="Max" ;; esac
          _vtmp="${_vln##*v=}"; _veff="${_vtmp%% *}"; break
          ;;
        *en=1*v=*)
          _vtmp="${_vln##*v=}"; _vv="${_vtmp%% *}"
          case "$_vv" in ''|*[!0-9-]*) continue ;; esac
          if [ -z "$_vmin" ] || [ "$_vv" -lt "$_vmin" ]; then _vmin="$_vv"; fi
          if [ -z "$_vmax" ] || [ "$_vv" -gt "$_vmax" ]; then _vmax="$_vv"; fi
          ;;
      esac
    done < "$3"
  fi
  case "$_veff" in ''|*[!0-9-]*) _veff="" ;; esac
  _vstk="$_veff"
  if [ "$_vtype" = "Min" ] && [ -n "$_vmin" ]; then _vstk="$_vmin"
  elif [ "$_vtype" = "Max" ] && [ -n "$_vmax" ]; then _vstk="$_vmax"
  fi
  eval "$1=\$_veff"
  [ -n "$2" ] && eval "$2=\$_vstk"
}

bu_cfg_read() {
  BU_CFG_TERM=0; BU_CFG_SHUT=0; BU_CFG_FV_MAX=0; BU_CFG_FV_MIN=0
  BU_CFG_DEC_DELTA=0; BU_CFG_RESERVE_OFF=0; BU_CFG_BOOT=0
  if [ -r "$BU_CONFIG" ] && [ ! -L "$BU_CONFIG" ]; then
    while IFS='=' read -r _bk _bv; do
      _bv="${_bv%"$BU_CR"}"
      case "$_bk" in
        term_mv)     BU_CFG_TERM="$_bv" ;;
        shutdown_mv) BU_CFG_SHUT="$_bv" ;;
        fv_max_mv)   BU_CFG_FV_MAX="$_bv" ;;
        fv_min_mv)   BU_CFG_FV_MIN="$_bv" ;;
        dec_delta)   BU_CFG_DEC_DELTA="$_bv" ;;
        reserve_off) BU_CFG_RESERVE_OFF="$_bv" ;;
        boot_apply)  BU_CFG_BOOT="$_bv" ;;
      esac
    done < "$BU_CONFIG"
  fi
  for _var in BU_CFG_TERM BU_CFG_SHUT BU_CFG_FV_MAX BU_CFG_FV_MIN BU_CFG_DEC_DELTA; do
    eval "_chk=\$$_var"
    case "$_chk" in ''|*[!0-9]*) eval "$_var=0" ;; esac
  done
  [ "$BU_CFG_RESERVE_OFF" = "1" ] || BU_CFG_RESERVE_OFF=0
  [ "$BU_CFG_BOOT" = "1" ] || BU_CFG_BOOT=0
}

bu_snapshot_live_into_cfg() {
  if [ -d "$BU_MOD_PARAMS" ]; then
    for _pair in "BU_CFG_TERM:active_term_mv" "BU_CFG_SHUT:active_shutdown_mv" "BU_CFG_FV_MAX:active_fv_max_mv" "BU_CFG_FV_MIN:active_fv_min_mv"; do
      bu_read_line _sv "$BU_MOD_PARAMS/${_pair#*:}"
      case "$_sv" in ''|*[!0-9]*) _sv=0 ;; esac
      eval "${_pair%%:*}=\$_sv"
    done
  fi
  if [ -r "$BU_DEC_DELTA" ]; then
    bu_read_line _sd "$BU_DEC_DELTA"; _sd="${_sd#delta=}"
    case "$_sd" in ''|*[!0-9]*) _sd=0 ;; esac; BU_CFG_DEC_DELTA="$_sd"
  fi
  if [ -r "$BU_RESERVE_SOC" ]; then
    _sr="$(< "$BU_RESERVE_SOC" 2>/dev/null)"; [ -z "$_sr" ] && _sr="$(cat "$BU_RESERVE_SOC" 2>/dev/null)"
    [ "${_sr%"$BU_CR"}" = "0,0" ] && BU_CFG_RESERVE_OFF=1 || BU_CFG_RESERVE_OFF=0
  fi
}

bu_cfg_commit() {
  mkdir -p "$BU_STATE_DIR" 2>/dev/null || return 1
  _btmp="$BU_CONFIG.tmp.$$"
  (umask 077; printf 'format=1\nterm_mv=%s\nshutdown_mv=%s\nfv_max_mv=%s\nfv_min_mv=%s\ndec_delta=%s\nreserve_off=%s\nboot_apply=%s\n' \
    "$BU_CFG_TERM" "$BU_CFG_SHUT" "$BU_CFG_FV_MAX" "$BU_CFG_FV_MIN" \
    "$BU_CFG_DEC_DELTA" "$BU_CFG_RESERVE_OFF" "$BU_CFG_BOOT" > "$_btmp") || { rm -f "$_btmp"; return 1; }
  mv -f "$_btmp" "$BU_CONFIG" || { rm -f "$_btmp"; return 1; }
  # When KSU module manages boot_apply, remove any stale standalone service.d hook to prevent double-apply
  if [ "$BU_CFG_BOOT" = "1" ] && [ -z "${BU_STATE_DIR_OVERRIDE:-}" ]; then
    rm -f /data/adb/service.d/onepps_batt_unlock_boot.sh 2>/dev/null || true
  fi
  sync
  return 0
}

bu_hash_file() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" 2>/dev/null | awk '{print tolower($1)}'
  elif command -v toybox >/dev/null 2>&1; then
    toybox sha256sum "$1" 2>/dev/null | awk '{print tolower($1)}'
  fi
}

bu_verify_ko_sha() {
  [ -f "$BU_KO" ] && [ ! -L "$BU_KO" ] || { echo "内置解容驱动缺失，请重新刷入模块" >&2; return 1; }
  _act="$(bu_hash_file "$BU_KO")"
  [ "$_act" = "$BU_EXPECTED_KO_SHA" ] || { echo "解容驱动哈希校验失败，拒绝加载" >&2; return 1; }
  return 0
}

bu_ensure_ko_loaded() {
  [ -d "$BU_MOD_PARAMS" ] && return 0
  bu_verify_ko_sha || return 1
  mkdir -p "$BU_STATE_DIR" 2>/dev/null || true
  (umask 077; printf 'loading=1\n' > "$BU_PENDING") 2>/dev/null || true
  sync
  _iout="$(insmod "$BU_KO" term_mv=0 shutdown_mv=0 fv_max_mv=0 fv_min_mv=0 2>&1)"
  _irc=$?
  rm -f "$BU_PENDING"; sync
  if [ "$_irc" -ne 0 ] || [ ! -d "$BU_MOD_PARAMS" ]; then
    _kerr="$(dmesg 2>/dev/null | grep 'OPLUS_BATT_UNLOCK:' | tail -n 1 | sed 's/.*OPLUS_BATT_UNLOCK:[[:space:]]*//' | tr '\r\n' ' ' | cut -c 1-140)"
    bu_log "INSMOD ERR: rc=${_irc} detail=${_kerr:-$_iout}"
    echo "解容内核驱动加载失败（${_kerr:-${_iout:-内核不兼容或已拒绝}}）" >&2
    return 1
  fi
  bu_log "INSMOD OK"
  return 0
}

bu_write_ko_param() {
  _pname="$1"; _pval="$2"
  [ "$_pval" = "0" ] && [ ! -d "$BU_MOD_PARAMS" ] && return 0
  bu_ensure_ko_loaded || return 1
  _pfile="$BU_MOD_PARAMS/$_pname"
  [ -w "$_pfile" ] || { echo "内核参数不可写: $_pname" >&2; return 1; }
  if ! _werr="$({ printf '%s\n' "$_pval" > "$_pfile"; } 2>&1)"; then
    _werr="$(printf '%s' "$_werr" | tr '\r\n' ' ' | cut -c 1-120)"
    bu_log "WRITE ERR: ${_pname}=${_pval} err=${_werr}"
    echo "写入 ${_pname}=${_pval} 失败（${_werr}）" >&2
    return 1
  fi
  return 0
}

bu_valid_range() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -eq 0 ] || { [ "$1" -ge "$2" ] && [ "$1" -le "$3" ]; }
}

batt_unlock_emit_status() {
  _has_term=0; _has_shut=0; _has_fmax=0; _has_fmin=0
  [ -r "$BU_V_TERM" ] && _has_term=1
  [ -r "$BU_V_SHUT" ] && _has_shut=1
  [ -r "$BU_V_FV_MAX" ] && _has_fmax=1
  [ -r "$BU_V_FV_MIN" ] && _has_fmin=1
  if [ "$_has_term$_has_shut$_has_fmax$_has_fmin" = "0000" ]; then
    printf 'cap_batt_unlock=0\n'
    return 0
  fi

  _has_dd=0; [ -r "$BU_DEC_DELTA" ] && _has_dd=1
  _has_res=0; [ -r "$BU_RESERVE_SOC" ] && _has_res=1
  _has_dc=0; [ -r "$BU_DEEP_CNT" ] && _has_dc=1

  _bu_loaded=0; _ovr_term=0; _ovr_shut=0; _ovr_fmax=0; _ovr_fmin=0
  if [ -d "$BU_MOD_PARAMS" ]; then
    _bu_loaded=1
    bu_read_line _ovr_term "$BU_MOD_PARAMS/active_term_mv"
    bu_read_line _ovr_shut "$BU_MOD_PARAMS/active_shutdown_mv"
    bu_read_line _ovr_fmax "$BU_MOD_PARAMS/active_fv_max_mv"
    bu_read_line _ovr_fmin "$BU_MOD_PARAMS/active_fv_min_mv"
    for _ov in _ovr_term _ovr_shut _ovr_fmax _ovr_fmin; do
      eval "_ovv=\$$_ov"
      case "$_ovv" in ''|*[!0-9]*) eval "$_ov=0" ;; esac
    done
  fi

  bu_parse_votable _eff_term _stk_term "$BU_V_TERM"
  bu_parse_votable _eff_shut _stk_shut "$BU_V_SHUT"
  bu_parse_votable _eff_fmax _stk_fmax "$BU_V_FV_MAX"
  bu_parse_votable _eff_fmin _stk_fmin "$BU_V_FV_MIN"
  bu_parse_votable _tgt_term "" "$BU_V_T_TERM"
  bu_parse_votable _tgt_shut "" "$BU_V_T_SHUT"

  _live_term="$_eff_term"; [ "$_ovr_term" != "0" ] && _live_term="$_ovr_term"
  _live_shut="$_eff_shut"; [ "$_ovr_shut" != "0" ] && _live_shut="$_ovr_shut"
  _live_fmax="$_eff_fmax"; [ "$_ovr_fmax" != "0" ] && _live_fmax="$_ovr_fmax"
  _live_fmin="$_eff_fmin"; [ "$_ovr_fmin" != "0" ] && _live_fmin="$_ovr_fmin"

  _dd_val="0"
  if [ "$_has_dd" = "1" ]; then
    bu_read_line _dd_raw "$BU_DEC_DELTA"
    case "$_dd_raw" in delta=*) _dd_val="${_dd_raw#delta=}" ;; *) _dd_val="$_dd_raw" ;; esac
    case "$_dd_val" in ''|*[!0-9-]*) _dd_val="0" ;; esac
  fi

  _fv_dec="0"
  if [ -r "$BU_DEC_CV_CC" ]; then
    _dcv_raw="$(< "$BU_DEC_CV_CC" 2>/dev/null)"
    [ -z "$_dcv_raw" ] && bu_read_line _dcv_raw "$BU_DEC_CV_CC"
    case "$_dcv_raw" in *fv_dec=*) _tmp="${_dcv_raw#*fv_dec=}"; _fv_dec="${_tmp%%,*}" ;; esac
  fi

  _res_chg=""; _res_dis=""
  if [ "$_has_res" = "1" ]; then
    _res_raw="$(< "$BU_RESERVE_SOC" 2>/dev/null)"
    [ -z "$_res_raw" ] && _res_raw="$(cat "$BU_RESERVE_SOC" 2>/dev/null)"
    _res_raw="${_res_raw%"$BU_CR"}"
    case "$_res_raw" in *,*) _res_chg="${_res_raw%%,*}"; _res_dis="${_res_raw#*,}" ;; esac
    case "$_res_chg" in ''|*[!0-9]*) _res_chg="" ;; esac
    case "$_res_dis" in ''|*[!0-9]*) _res_dis="" ;; esac
  fi

  _dc_val=""
  if [ "$_has_dc" = "1" ]; then
    bu_read_line _dc_val "$BU_DEEP_CNT"
    case "$_dc_val" in ''|*[!0-9]*) _dc_val="" ;; esac
  fi

  bu_cfg_read
  _fused=0; [ -e "$BU_FUSE" ] && _fused=1

  printf 'cap_batt_unlock=1\nbu_loaded=%s\nbu_has_term=%s\nbu_has_shut=%s\nbu_has_fv_max=%s\nbu_has_fv_min=%s\nbu_has_dec_delta=%s\nbu_has_reserve_soc=%s\nbu_has_deep_cnt=%s\nbu_eff_term=%s\nbu_eff_shut=%s\nbu_eff_fv_max=%s\nbu_eff_fv_min=%s\nbu_stock_term=%s\nbu_stock_shut=%s\nbu_stock_fv_max=%s\nbu_stock_fv_min=%s\nbu_ovr_term=%s\nbu_ovr_shut=%s\nbu_ovr_fv_max=%s\nbu_ovr_fv_min=%s\nbu_target_term=%s\nbu_target_shut=%s\nbu_dec_delta=%s\nbu_fv_dec=%s\nbu_reserve_chg=%s\nbu_reserve_dis=%s\nbu_deep_cnt=%s\nbu_boot_apply=%s\nbu_fuse_tripped=%s\nbu_rec_term=2850\nbu_rec_shut=2800\nbu_rec_fv_max=4520\nbu_rec_fv_min=0\n' \
    "$_bu_loaded" "$_has_term" "$_has_shut" "$_has_fmax" "$_has_fmin" "$_has_dd" "$_has_res" "$_has_dc" \
    "$_live_term" "$_live_shut" "$_live_fmax" "$_live_fmin" \
    "$_stk_term" "$_stk_shut" "$_stk_fmax" "$_stk_fmin" \
    "$_ovr_term" "$_ovr_shut" "$_ovr_fmax" "$_ovr_fmin" \
    "$_tgt_term" "$_tgt_shut" "$_dd_val" "$_fv_dec" "$_res_chg" "$_res_dis" "$_dc_val" \
    "$BU_CFG_BOOT" "$_fused"
}

cmd_batt_unlock_preset() {
  bu_cfg_read
  case "$1" in
    stock)
      bu_write_ko_param term_mv 0 || return 1; bu_write_ko_param shutdown_mv 0 || return 1
      bu_write_ko_param fv_max_mv 0 || return 1; bu_write_ko_param fv_min_mv 0 || return 1
      [ -w "$BU_DEC_DELTA" ] && printf '0\n' > "$BU_DEC_DELTA" 2>/dev/null || true
      BU_CFG_TERM=0; BU_CFG_SHUT=0; BU_CFG_FV_MAX=0; BU_CFG_FV_MIN=0; BU_CFG_DEC_DELTA=0
      [ "$BU_CFG_RESERVE_OFF" = "0" ] && BU_CFG_BOOT=0
      rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      bu_log "PRESET stock OK"; echo "已恢复全部解容参数为原厂策略"
      ;;
    standard)
      bu_write_ko_param term_mv 2850 || return 1; bu_write_ko_param shutdown_mv 2800 || return 1
      bu_write_ko_param fv_max_mv 4520 || return 1; bu_write_ko_param fv_min_mv 0 || return 1
      [ -w "$BU_DEC_DELTA" ] && printf '0\n' > "$BU_DEC_DELTA" 2>/dev/null || true
      BU_CFG_TERM=2850; BU_CFG_SHUT=2800; BU_CFG_FV_MAX=4520; BU_CFG_FV_MIN=0; BU_CFG_DEC_DELTA=0
      rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      bu_log "PRESET standard OK"; echo "已生效标准解容（2850 / 2800 / 4520 mV，保留过压保护）"
      ;;
    *) echo "无效的解容挡位: $1" >&2; return 22 ;;
  esac
}

cmd_batt_unlock_param() {
  _key="$1"; _val="$2"
  bu_cfg_read
  [ ! -f "$BU_CONFIG" ] && bu_snapshot_live_into_cfg
  case "$_key" in
    term)
      bu_valid_range "$_val" 2500 3500 || { echo "截止电压需为 0 或 2500–3500 mV" >&2; return 22; }
      bu_write_ko_param term_mv "$_val" || return 1
      BU_CFG_TERM="$_val"; rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      [ "$_val" = "0" ] && echo "电量计截止电压已恢复原厂" || echo "电量计截止电压已设为 ${_val} mV"
      ;;
    shut)
      bu_valid_range "$_val" 2500 3500 || { echo "关机电压需为 0 或 2500–3500 mV" >&2; return 22; }
      bu_write_ko_param shutdown_mv "$_val" || return 1
      BU_CFG_SHUT="$_val"; rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      [ "$_val" = "0" ] && echo "软件关机电压已恢复原厂" || echo "软件关机电压已设为 ${_val} mV"
      ;;
    fv_max)
      bu_valid_range "$_val" 4100 4550 || { echo "浮充上限需为 0 或 4100–4550 mV" >&2; return 22; }
      bu_write_ko_param fv_max_mv "$_val" || return 1
      BU_CFG_FV_MAX="$_val"; rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      [ "$_val" = "0" ] && echo "浮充电压上限已恢复原厂" || echo "浮充电压上限已设为 ${_val} mV"
      ;;
    fv_min)
      bu_valid_range "$_val" 4100 4550 || { echo "浮充下限需为 0 或 4100–4550 mV" >&2; return 22; }
      bu_write_ko_param fv_min_mv "$_val" || return 1
      BU_CFG_FV_MIN="$_val"; rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      [ "$_val" = "0" ] && echo "浮充电压下限已恢复原厂" || echo "浮充电压下限已设为 ${_val} mV"
      ;;
    fv_both)
      bu_valid_range "$_val" 4100 4550 || { echo "浮充电压需为 0 或 4100–4550 mV" >&2; return 22; }
      bu_write_ko_param fv_max_mv "$_val" || return 1
      bu_write_ko_param fv_min_mv "$_val" || return 1
      BU_CFG_FV_MAX="$_val"; BU_CFG_FV_MIN="$_val"; rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      [ "$_val" = "0" ] && echo "浮充上下限已恢复原厂" || echo "浮充上下限已同步设为 ${_val} mV"
      ;;
    dec_delta)
      bu_valid_range "$_val" 0 100 || { echo "浮充降压修正需为 0–100 mV" >&2; return 22; }
      [ -w "$BU_DEC_DELTA" ] || { echo "dec_delta 节点不可写" >&2; return 1; }
      printf '%s\n' "$_val" > "$BU_DEC_DELTA" || { echo "写入 dec_delta 失败" >&2; return 1; }
      BU_CFG_DEC_DELTA="$_val"; bu_cfg_commit || return 1
      [ "$_val" = "0" ] && echo "浮充降压修正已恢复厂商策略" || echo "浮充降压修正已设为 +${_val} mV"
      ;;
    reserve_soc)
      case "$_val" in 0|1) ;; *) echo "预留电量参数无效" >&2; return 22 ;; esac
      [ -w "$BU_RESERVE_SOC" ] || { echo "reserve_soc_debug 节点不可写" >&2; return 1; }
      if [ "$_val" = "1" ]; then
        printf '0,0\n' > "$BU_RESERVE_SOC" || { echo "解除预留电量失败" >&2; return 1; }
        BU_CFG_RESERVE_OFF=1
      else
        printf '3,3\n' > "$BU_RESERVE_SOC" || { echo "恢复预留电量失败" >&2; return 1; }
        BU_CFG_RESERVE_OFF=0
      fi
      bu_cfg_commit || return 1
      [ "$_val" = "1" ] && echo "已解除 3% 预留电量（0,0）" || echo "已恢复原厂 3% 预留电量（3,3）"
      ;;
    boot)
      case "$_val" in 0|1) ;; *) echo "开机保持参数无效" >&2; return 22 ;; esac
      if [ "$_val" = "1" ] && [ "$BU_CFG_TERM" = "0" ] && [ "$BU_CFG_SHUT" = "0" ] && \
         [ "$BU_CFG_FV_MAX" = "0" ] && [ "$BU_CFG_FV_MIN" = "0" ] && \
         [ "$BU_CFG_DEC_DELTA" = "0" ] && [ "$BU_CFG_RESERVE_OFF" = "0" ]; then
        bu_snapshot_live_into_cfg
      fi
      BU_CFG_BOOT="$_val"; rm -f "$BU_FUSE"; bu_cfg_commit || return 1
      [ "$_val" = "1" ] && echo "已开启开机自动保持解容" || echo "已关闭开机自动保持"
      ;;
    clear_deep)
      [ -w "$BU_DEEP_CNT" ] || { echo "深放计数节点不可写" >&2; return 1; }
      printf '0\n' > "$BU_DEEP_CNT" || { echo "清零深放计数失败" >&2; return 1; }
      bu_log "CLEAR deep_dischg_counts -> 0"
      echo "已归零电量计深放计数"
      ;;
    clear_fuse)
      rm -f "$BU_FUSE" "$BU_PENDING" 2>/dev/null || true; sync
      echo "已清除解容开机熔断标记"
      ;;
    *) echo "不支持的解容参数: $_key" >&2; return 22 ;;
  esac
}

cmd_batt_unlock_batch() {
  _old_ifs="$IFS"; IFS=','; set -- $1; IFS="$_old_ifs"
  [ "$#" -eq 5 ] || { echo "批量参数格式无效" >&2; return 22; }
  _t="$1"; _s="$2"; _fx="$3"; _fn="$4"; _dd="$5"
  bu_valid_range "$_t" 2500 3500 || { echo "截止电压超出范围（2500–3500 mV）" >&2; return 22; }
  bu_valid_range "$_s" 2500 3500 || { echo "关机电压超出范围（2500–3500 mV）" >&2; return 22; }
  bu_valid_range "$_fx" 4100 4550 || { echo "浮充上限超出范围（4100–4550 mV）" >&2; return 22; }
  bu_valid_range "$_fn" 4100 4550 || { echo "浮充下限超出范围（4100–4550 mV）" >&2; return 22; }
  bu_valid_range "$_dd" 0 100 || { echo "降压修正超出范围（0–100 mV）" >&2; return 22; }

  bu_cfg_read
  bu_write_ko_param term_mv "$_t" || return 1
  bu_write_ko_param shutdown_mv "$_s" || return 1
  bu_write_ko_param fv_max_mv "$_fx" || return 1
  bu_write_ko_param fv_min_mv "$_fn" || return 1
  [ -w "$BU_DEC_DELTA" ] && printf '%s\n' "$_dd" > "$BU_DEC_DELTA" 2>/dev/null || true
  BU_CFG_TERM="$_t"; BU_CFG_SHUT="$_s"; BU_CFG_FV_MAX="$_fx"; BU_CFG_FV_MIN="$_fn"; BU_CFG_DEC_DELTA="$_dd"
  rm -f "$BU_FUSE"; bu_cfg_commit || return 1
  bu_log "BATCH OK: term=${_t} shut=${_s} fv_max=${_fx} fv_min=${_fn} dd=${_dd}"
  echo "已应用自定义解容参数"
}

cmd_batt_unlock_boot() {
  mkdir "$BU_BOOT_LOCK" 2>/dev/null || return 0
  trap 'rmdir "$BU_BOOT_LOCK" 2>/dev/null || true' EXIT
  if [ "$(getprop persist.sys.safemode 2>/dev/null)" = "1" ] || [ "$(getprop ro.sys.safemode 2>/dev/null)" = "1" ]; then
    bu_log "BOOT SKIP: Android safe mode"; return 0
  fi
  if [ -e "$BU_PENDING" ]; then
    mkdir -p "$BU_STATE_DIR" 2>/dev/null || true
    (umask 077; printf 'tripped=1\nreason=previous_boot_incomplete\n' > "$BU_FUSE") || true
    rm -f "$BU_PENDING" 2>/dev/null || true
    bu_cfg_read; BU_CFG_BOOT=0; bu_cfg_commit || true
    bu_log "FUSE TRIPPED: previous boot incomplete"; return 0
  fi
  [ ! -e "$BU_FUSE" ] || return 0
  bu_cfg_read; [ "$BU_CFG_BOOT" = "1" ] || return 0

  if [ "$BU_CFG_TERM" != "0" ] || [ "$BU_CFG_SHUT" != "0" ] || \
     [ "$BU_CFG_FV_MAX" != "0" ] || [ "$BU_CFG_FV_MIN" != "0" ]; then
    bu_verify_ko_sha || return 0
    mkdir -p "$BU_STATE_DIR" 2>/dev/null || return 0
    (umask 077; printf 'boot_apply=1\n' > "$BU_PENDING") || return 0; sync
    if [ ! -d "$BU_MOD_PARAMS" ]; then
      insmod "$BU_KO" "term_mv=$BU_CFG_TERM" "shutdown_mv=$BU_CFG_SHUT" \
        "fv_max_mv=$BU_CFG_FV_MAX" "fv_min_mv=$BU_CFG_FV_MIN" >> "$BU_LOG" 2>&1 || true
    else
      bu_write_ko_param term_mv "$BU_CFG_TERM" >/dev/null 2>&1 || true
      bu_write_ko_param shutdown_mv "$BU_CFG_SHUT" >/dev/null 2>&1 || true
      bu_write_ko_param fv_max_mv "$BU_CFG_FV_MAX" >/dev/null 2>&1 || true
      bu_write_ko_param fv_min_mv "$BU_CFG_FV_MIN" >/dev/null 2>&1 || true
    fi
    sleep 2; rm -f "$BU_PENDING"; sync
  fi
  [ "$BU_CFG_DEC_DELTA" != "0" ] && [ -w "$BU_DEC_DELTA" ] && printf '%s\n' "$BU_CFG_DEC_DELTA" > "$BU_DEC_DELTA" 2>/dev/null || true
  [ "$BU_CFG_RESERVE_OFF" = "1" ] && [ -w "$BU_RESERVE_SOC" ] && printf '0,0\n' > "$BU_RESERVE_SOC" 2>/dev/null || true
  bu_log "BOOT APPLY OK: term=${BU_CFG_TERM} shut=${BU_CFG_SHUT} fv_max=${BU_CFG_FV_MAX} fv_min=${BU_CFG_FV_MIN} dd=${BU_CFG_DEC_DELTA} res_off=${BU_CFG_RESERVE_OFF}"
}

cmd_batt_unlock_restore() {
  bu_cfg_read
  if [ "$BU_CFG_TERM" != "0" ] || [ "$BU_CFG_SHUT" != "0" ] || \
     [ "$BU_CFG_FV_MAX" != "0" ] || [ "$BU_CFG_FV_MIN" != "0" ]; then
    if [ -d "$BU_MOD_PARAMS" ]; then
      bu_write_ko_param term_mv 0 >/dev/null 2>&1 || true
      bu_write_ko_param shutdown_mv 0 >/dev/null 2>&1 || true
      bu_write_ko_param fv_max_mv 0 >/dev/null 2>&1 || true
      bu_write_ko_param fv_min_mv 0 >/dev/null 2>&1 || true
    fi
  fi
  [ "$BU_CFG_DEC_DELTA" != "0" ] && [ -w "$BU_DEC_DELTA" ] && printf '0\n' > "$BU_DEC_DELTA" 2>/dev/null || true
  [ "$BU_CFG_RESERVE_OFF" = "1" ] && [ -w "$BU_RESERVE_SOC" ] && printf '3,3\n' > "$BU_RESERVE_SOC" 2>/dev/null || true
  return 0
}
