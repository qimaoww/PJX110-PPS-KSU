#!/system/bin/sh
# PJX110-PPS-KSU: OnePPS bridge telemetry & UFCS snapshot helpers
[ -n "${_PPS_LIB_BRIDGE_TELEMETRY_LOADED:-}" ] && return 0
_PPS_LIB_BRIDGE_TELEMETRY_LOADED=1

kv() { printf '%s=%s\n' "$1" "$2"; }

read_node() {
  if [ -r "$1" ]; then
    head -n 1 "$1" 2>/dev/null | tr -d '\r'
  fi
}

extract_bracket() {
  printf '%s\n' "$1" | sed -n 's/.*\[\([^]]*\)\].*/\1/p'
}

kv_get() {
  printf '%s\n' "$1" | sed -n "s/^$2=//p" | head -n 1 | tr -d '\r'
}

emit_common_telemetry() {
  _ps="/sys/class/power_supply"
  _oplus="/sys/class/oplus_chg/battery"
  _bat="$_ps/battery"
  [ -d "$_bat" ] || _bat="$_ps/bms"
  _usb="$_ps/usb"
  [ -d "$_usb" ] || _usb="$_ps/usb_port"
  _ac="$_ps/ac"
  [ -d "$_ac" ] || _ac="$_ps/mains"
  _main="$_ps/usb-main"

  _oplus_drv=0
  _bat_i_unit="uA"
  if [ -d "$_oplus" ] || [ "$(read_node "$_bat/model_name")" = "oplus battery" ]; then
    _oplus_drv=1
    _bat_i_unit="mA"
  fi

  _model="$(getprop ro.product.model)"
  _dev="$(getprop ro.product.device)"
  _build="$(getprop ro.build.display.id)"
  _ota="$(getprop ro.build.version.ota)"
  [ -z "$_ota" ] && _ota="$(getprop ro.oplus.version.ota)"
  _kver="$(uname -r)"

  _cd_val=""
  _cd_voter=""
  if [ -r /proc/oplus-votable/COOL_DOWN/status ]; then
    _cd_line="$(grep 'effective=' /proc/oplus-votable/COOL_DOWN/status 2>/dev/null | head -n 1 | tr -d '\r')"
    _cd_voter="$(printf '%s\n' "$_cd_line" | sed -n 's/.*effective=\([^ ]*\).*/\1/p')"
    _cd_val="$(printf '%s\n' "$_cd_line" | sed -n 's/.*v=\([-0-9]*\).*/\1/p')"
  fi

  _soc="$(read_node "$_bat/capacity")"
  _chg_st="$(read_node "$_bat/status")"
  _temp="$(read_node "$_bat/temp")"
  _batt_v="$(read_node "$_bat/voltage_now")"
  _batt_i="$(read_node "$_bat/current_now")"

  _cell1=""
  _cell2=""
  if [ -r "$_bat/voltage_cell1" ]; then _cell1="$(read_node "$_bat/voltage_cell1")"; fi
  if [ -r "$_bat/voltage_cell2" ]; then _cell2="$(read_node "$_bat/voltage_cell2")"; fi
  if [ -z "$_cell1" ] && [ -r "$_oplus/voltage_cell1" ]; then _cell1="$(read_node "$_oplus/voltage_cell1")"; fi
  if [ -z "$_cell2" ] && [ -r "$_oplus/voltage_cell2" ]; then _cell2="$(read_node "$_oplus/voltage_cell2")"; fi
  if [ -z "$_cell1" ] && [ "$_oplus_drv" = "1" ] && [ -r "$_bat/voltage_min" ]; then
    _cell1="$_batt_v"
    _cell2="$(read_node "$_bat/voltage_min")"
  fi

  _usb_on="$(read_node "$_usb/online")"
  _ac_on="$(read_node "$_ac/online")"
  if [ "$_usb_on" = "1" ] || [ "$_ac_on" = "1" ]; then
    _usb_on=1
  elif [ "$_usb_on" = "0" ] || [ "$_ac_on" = "0" ]; then
    _usb_on=0
  fi
  if [ "$_usb_on" = "0" ]; then
    _usb_v=""
    _usb_i=""
  else
    _usb_v="$(read_node "$_usb/voltage_now")"
    [ -z "$_usb_v" ] && _usb_v="$(read_node "$_main/voltage_now")"
    _usb_i="$(read_node "$_usb/current_now")"
    [ -z "$_usb_i" ] && _usb_i="$(read_node "$_main/current_now")"
  fi
  _usb_type_raw="$(read_node "$_usb/usb_type")"
  _usb_proto="$(extract_bracket "$_usb_type_raw")"
  [ -z "$_usb_proto" ] && _usb_proto="$(read_node "$_usb/real_type")"
  [ -z "$_usb_proto" ] && _usb_proto="$(read_node "$_usb/type")"
  _wls_on="$(read_node "$_ps/wireless/online")"
  _pps_ing="$(read_node "$_oplus/ppschg_ing")"
  _vooc_ing="$(read_node "$_oplus/voocchg_ing")"
  _usb_fast_chg="$(read_node /sys/class/oplus_chg/usb/fast_chg_type)"
  _fast_chg="$_usb_fast_chg"
  [ -z "$_fast_chg" ] && _fast_chg="$(read_node "$_oplus/fast_charge")"
  _soh="$(read_node "$_oplus/battery_soh")"
  _cycle="$(read_node "$_oplus/battery_cc")"
  [ -z "$_cycle" ] && _cycle="$(read_node "$_bat/cycle_count")"
  _fcc="$(read_node "$_oplus/battery_fcc")"
  if [ -z "$_fcc" ]; then
    _cf="$(read_node "$_bat/charge_full")"
    case "$_cf" in ''|*[!0-9]*) ;; *) [ "$_cf" -gt 50000 ] && _fcc="$((_cf / 1000))" || _fcc="$_cf" ;; esac
  fi
  _design="$(read_node "$_oplus/design_capacity")"
  if [ -z "$_design" ]; then
    _cfd="$(read_node "$_bat/charge_full_design")"
    case "$_cfd" in ''|*[!0-9]*) ;; *) [ "$_cfd" -gt 50000 ] && _design="$((_cfd / 1000))" || _design="$_cfd" ;; esac
  fi
  _rm="$(read_node "$_oplus/battery_rm")"
  if [ -z "$_rm" ]; then
    _ccnt="$(read_node "$_bat/charge_counter")"
    case "$_ccnt" in ''|*[!0-9]*) ;; *) [ "$_ccnt" -gt 50000 ] && _rm="$((_ccnt / 1000))" || _rm="$_ccnt" ;; esac
  fi
  _btype="$(read_node "$_oplus/battery_type")"
  _bhealth="$(read_node "$_bat/health")"
  _shell_t=""
  _qmax=""
  if [ -r "$_oplus/battery_log_head" ] && [ -r "$_oplus/battery_log_content" ]; then
    _bl_h="$(read_node "$_oplus/battery_log_head")"
    _bl_c="$(read_node "$_oplus/battery_log_content")"
    if [ -n "$_bl_h" ] && [ -n "$_bl_c" ]; then
      _bl_parsed="$(awk -F, -v h="$_bl_h" -v c="$_bl_c" 'BEGIN {
        nh = split(h, ha, ","); nc = split(c, ca, ",");
        st = ""; qm = "";
        for (i = 1; i <= nh && i <= nc; i++) {
          if (ha[i] == "shell_temp") st = ca[i];
          else if (ha[i] == "batt_qmax") qm = ca[i];
        }
        printf "%s:%s\n", st, qm;
      }' 2>/dev/null || true)"
      case "$_bl_parsed" in
        *:*)
          _shell_t="${_bl_parsed%%:*}"
          _qmax="${_bl_parsed#*:}"
          ;;
      esac
      case "$_shell_t" in ''|*[!0-9-]*) _shell_t="" ;; esac
      case "$_qmax" in ''|*[!0-9]*) _qmax="" ;; esac
    fi
  fi
  _pps_ht="$(read_node /sys/module/pjx110_pps_runtime/parameters/pps_high_temp_now)"

  kv model "$_model"
  kv device "$_dev"
  kv build "$_build"
  kv ota_ver "$_ota"
  kv kver "$_kver"
  kv cooldown_voter "$_cd_voter"
  kv cooldown_val "$_cd_val"
  kv soc "$_soc"
  kv chg_status "$_chg_st"
  kv temp_x10 "$_temp"
  kv shell_temp_x10 "$_shell_t"
  kv batt_v "$_batt_v"
  kv cell1_v "$_cell1"
  kv cell2_v "$_cell2"
  kv batt_i "$_batt_i"
  kv batt_i_unit "$_bat_i_unit"
  kv usb_online "${_usb_on:-0}"
  kv wireless_online "${_wls_on:-0}"
  kv usb_v "$_usb_v"
  kv usb_i "$_usb_i"
  kv usb_proto "$_usb_proto"
  kv ppschg_ing "$_pps_ing"
  kv vooc_active "$_vooc_ing"
  kv usb_fast_chg_type "$_usb_fast_chg"
  kv fast_charge "$_fast_chg"
  kv soh "$_soh"
  kv batt_cycle "$_cycle"
  kv batt_fcc_mah "$_fcc"
  kv batt_design_mah "$_design"
  kv batt_rm_mah "$_rm"
  kv batt_qmax_mah "$_qmax"
  kv batt_type "$_btype"
  kv batt_health "$_bhealth"
  kv pps_high_temp_now "$_pps_ht"
  _bg_xml="/data/user_de/0/com.oplus.battery/shared_prefs/power_settings_is_changed.xml"
  _bg_raw="$(cat "$_bg_xml" 2>/dev/null || true)"
  if [ -n "$_bg_raw" ]; then
    if printf '%s\n' "$_bg_raw" | grep -Fq 'name="io.github.qimaoww.oneppsbackground" value="true"'; then
      kv coloros_bg_allow 1
    else
      kv coloros_bg_allow 0
    fi
  fi
}

emit_ufcs_status() {
  _ub=0
  if [ -f "$UFCS_CONFIG" ] && [ ! -L "$UFCS_CONFIG" ]; then
    _ub="$(sed -n 's/^boot_apply=//p' "$UFCS_CONFIG" 2>/dev/null | head -n 1 | tr -d '\r')"
    case "$_ub" in 0|1) ;; *) _ub=0 ;; esac
  fi
  if [ -r "$UFCS_ROOT/status" ] && [ -r "$UFCS_ROOT/force_active" ] && [ -r "$UFCS_ROOT/force_val" ]; then
    _act="$(read_node "$UFCS_ROOT/force_active")"
    _val="$(read_node "$UFCS_ROOT/force_val")"
    _eff="$(sed -n 's/^UFCS_DISABLE: effective=.* type=Set_any v=\([01]\)$/\1/p' "$UFCS_ROOT/status" 2>/dev/null | head -n 1)"
    _dis=0
    [ "$_act" = "1" ] && [ "$_val" != "0" ] && _dis=1
    [ "$_dis" = "1" ] || _ub=0
    kv cap_ufcs 1
    kv ufcs_available 1
    kv ufcs_disabled "$_dis"
    kv ufcs_effective "${_eff:-0}"
    kv ufcs_boot "$_ub"
  else
    kv cap_ufcs 0
    kv ufcs_available 0
    kv ufcs_disabled 0
    kv ufcs_effective 0
    kv ufcs_boot 0
  fi
}
