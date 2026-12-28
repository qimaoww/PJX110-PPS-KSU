#!/system/bin/sh
# OnePPS rootless KSU module bridge for PJX110-PPS-KSU.
# Invoked exclusively by bin/onepps_ctld (SO_PEERCRED + command allowlist verified).

BINDIR="${0%/*}"
MODDIR="${BINDIR%/bin}"
ZF_CTL="$MODDIR/bin/zeroflash_control.sh"
UFCS_CTL="$MODDIR/bin/ufcs_control.sh"
UFCS_ROOT="/proc/oplus-votable/UFCS_DISABLE"
UFCS_CONFIG="/data/adb/PJX110_PPS_KSU/ufcs.conf"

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

cmd_status() {
  emit_common_telemetry
  kv adapter pjx110
  kv device_name "一加 Ace 3 Pro · PJX110"
  kv cap_pps 1
  kv cap_power_mode discrete
  kv cap_power_min 0
  kv cap_power_max 55
  kv cap_power_presets "0,33,55"
  kv cap_boost_max 2
  kv cap_pps_first 1
  kv cap_dual_cell 1
  kv cap_dtbo 1
  kv dtbo_bridge_ver 1
  kv ko_name "pjx110_pps_runtime.ko"
  kv run_mode ksu_linked
  kv mod_active 1

  _mod_ver=""
  if [ -r "$MODDIR/module.prop" ]; then
    _mod_ver="$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')"
  fi
  kv mod_version "$_mod_ver"

  _zf="$(/system/bin/sh "$ZF_CTL" status 2>/dev/null || true)"
  _st="$(kv_get "$_zf" state)"
  _loaded="$(kv_get "$_zf" loaded)"
  _act_p="$(kv_get "$_zf" active_profile)"
  _cfg_p="$(kv_get "$_zf" configured_profile)"
  _boot="$(kv_get "$_zf" boot_apply)"
  _act_f="$(kv_get "$_zf" active_pps_first)"
  _cfg_f="$(kv_get "$_zf" configured_pps_first)"
  _act_b="$(kv_get "$_zf" active_boost)"
  _cfg_b="$(kv_get "$_zf" configured_boost)"
  _vbat="$(kv_get "$_zf" pps_full_vbat)"
  _fused="$(kv_get "$_zf" fused)"
  _fw="$(kv_get "$_zf" matched_firmware)"
  _hw="$(kv_get "$_zf" hardware_tested)"
  _dtbo="$(kv_get "$_zf" dtbo_active)"
  _msg="$(kv_get "$_zf" message)"
  _ko_src="$(kv_get "$_zf" ko_loaded_source)"
  _ko_rev="$(kv_get "$_zf" ko_loaded_rev)"
  _ko_exp="$(kv_get "$_zf" ko_expected_rev)"
  _ko_lat="$(kv_get "$_zf" ko_is_latest)"
  _ko_match="$(kv_get "$_zf" ko_channel_match)"
  _ko_reb="$(kv_get "$_zf" ko_need_reboot)"
  _ko_reb_msg="$(kv_get "$_zf" ko_reboot_reason)"
  _boot_def="$(kv_get "$_zf" boot_deferred)"
  _boot_def_msg="$(kv_get "$_zf" boot_deferred_reason)"

  _compat=0
  [ "$_st" = "ok" ] && _compat=1
  _eff_p=0
  [ "$_loaded" = "1" ] && _eff_p="${_act_p:-0}"
  _eff_f="${_cfg_f:-0}"
  [ "$_loaded" = "1" ] && _eff_f="${_act_f:-0}"
  _eff_b=0
  if [ "$_loaded" = "1" ] && [ "$_eff_p" != "0" ]; then
    _eff_b="${_act_b:-0}"
  fi
  _led_ok=0
  [ "$_eff_b" != "0" ] && _led_ok=1

  kv ko_supported "$_compat"
  kv dtbo_active "${_dtbo:-0}"
  kv loaded "${_loaded:-0}"
  kv active_w "$_eff_p"
  kv config_w "${_cfg_p:-0}"
  kv boost "${_cfg_b:-0}"
  kv active_boost "$_eff_b"
  kv pps_first "$_eff_f"
  kv led_filter_ok "$_led_ok"
  kv pps_full_vbat "$_vbat"
  kv auto_start "${_boot:-0}"
  kv fuse_tripped "${_fused:-0}"
  if [ "$_fused" = "1" ]; then
    kv fuse_reason "上次开机加载未正常完成，已自动熔断"
  else
    kv fuse_reason ""
  fi
  kv matched_firmware "$_fw"
  kv hardware_tested "${_hw:-0}"
  kv incompat_reason "$_msg"
  kv ko_loaded_source "${_ko_src:-none}"
  kv ko_loaded_rev "${_ko_rev:-0}"
  kv ko_expected_rev "${_ko_exp:-3}"
  kv ko_is_latest "${_ko_lat:-1}"
  kv ko_channel_match "${_ko_match:-1}"
  kv ko_need_reboot "${_ko_reb:-0}"
  kv ko_reboot_reason "$_ko_reb_msg"
  kv boot_deferred "${_boot_def:-0}"
  kv boot_deferred_reason "$_boot_def_msg"

  emit_ufcs_status
}

zf_read_current() {
  _zf="$(/system/bin/sh "$ZF_CTL" status 2>/dev/null || true)"
  CUR_LOADED="$(kv_get "$_zf" loaded)"
  CUR_PROFILE="$(kv_get "$_zf" configured_profile)"
  [ "$CUR_LOADED" = "1" ] && CUR_PROFILE="$(kv_get "$_zf" active_profile)"
  : "${CUR_PROFILE:=0}"
  CUR_BOOT="$(kv_get "$_zf" boot_apply)"
  : "${CUR_BOOT:=0}"
  CUR_FIRST="$(kv_get "$_zf" configured_pps_first)"
  [ "$CUR_LOADED" = "1" ] && CUR_FIRST="$(kv_get "$_zf" active_pps_first)"
  : "${CUR_FIRST:=0}"
  CUR_BOOST="$(kv_get "$_zf" configured_boost)"
  [ "$CUR_LOADED" = "1" ] && [ "$CUR_PROFILE" != "0" ] && CUR_BOOST="$(kv_get "$_zf" active_boost)"
  : "${CUR_BOOST:=0}"
}

run_zf_set() {
  _t="$1"; _b="$2"; _f="$3"; _bs="$4"
  [ "$_t" = "0" ] && { _b=0; _bs=0; }
  _out="$(/system/bin/sh "$ZF_CTL" set "$_t" "$_b" "$_f" "$_bs" 2>&1)"
  _rc=$?
  _res="$(kv_get "$_out" result)"
  _msg="$(kv_get "$_out" message)"
  if [ "$_rc" -ne 0 ] || [ "$_res" != "applied" ]; then
    echo "${_msg:-动态模式切换失败，请先拔掉充电线后重试}" >&2
    return 1
  fi
  if [ "$_t" = "0" ]; then
    echo "已切换原厂"
  else
    case "$_bs" in
      2) echo "已生效 ${_t}W · 极速" ;;
      1) echo "已生效 ${_t}W · 均衡加速" ;;
      *) echo "已生效 ${_t}W" ;;
    esac
  fi
}

diag_hash_file() {
  if [ ! -f "$1" ]; then
    echo "missing"
    return 0
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" 2>/dev/null | awk '{print tolower($1)}'
  elif command -v toybox >/dev/null 2>&1; then
    toybox sha256sum "$1" 2>/dev/null | awk '{print tolower($1)}'
  else
    echo "no_sha256_tool"
  fi
}

diag_dump_sysfs_nodes() {
  _dir="$1"; _prefix="$2"; shift 2
  [ -d "$_dir" ] || return 0
  for _n in "$@"; do
    _p="$_dir/$_n"
    if [ -f "$_p" ] && [ -r "$_p" ]; then
      _v="$(head -n 1 "$_p" 2>/dev/null | tr -d '\r\n')"
      [ -n "$_v" ] && printf '%s/%s=%s\n' "$_prefix" "$_n" "$_v"
    fi
  done
}

diag_dump_file() {
  _label="$1"; _path="$2"; _max="${3:-80}"
  if [ -f "$_path" ] && [ -r "$_path" ]; then
    printf -- '--- %s (%s) ---\n' "$_label" "$_path"
    tail -n "$_max" "$_path" 2>/dev/null | tr -d '\r'
  else
    printf -- '--- %s (%s): missing ---\n' "$_label" "$_path"
  fi
}

cmd_diag() {
  _ota="$(getprop ro.build.version.ota)"
  [ -z "$_ota" ] && _ota="$(getprop ro.oplus.version.ota)"

  echo "=== DIAG_META ==="
  kv diag_schema 1
  kv diag_source ksu_bridge
  kv diag_time "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)"
  kv uptime "$(read_node /proc/uptime)"
  kv uname "$(uname -a 2>/dev/null)"
  kv model "$(getprop ro.product.model)"
  kv device "$(getprop ro.product.device)"
  kv build_display "$(getprop ro.build.display.id)"
  kv ota_ver "$_ota"
  kv android_rel "$(getprop ro.build.version.release)"
  kv sdk "$(getprop ro.build.version.sdk)"
  kv slot_suffix "$(getprop ro.boot.slot_suffix)"
  kv fingerprint "$(getprop ro.build.fingerprint)"
  kv safemode "$(getprop persist.sys.safemode)/$(getprop ro.sys.safemode)"
  kv boot_completed "$(getprop sys.boot_completed)"
  _app_uid="$(awk '$1=="io.github.qimaoww.onepps"{print $2; exit}' /data/system/packages.list 2>/dev/null)"
  if [ -n "$_app_uid" ]; then
    kv app_uid "$_app_uid"
    kv app_cgroup_freeze "$(read_node "/sys/fs/cgroup/apps/uid_${_app_uid}/cgroup.freeze")"
  fi
  _bg_xml="/data/user_de/0/com.oplus.battery/shared_prefs/power_settings_is_changed.xml"
  _bg_raw="$(cat "$_bg_xml" 2>/dev/null || true)"
  if [ -n "$_bg_raw" ]; then
    if printf '%s\n' "$_bg_raw" | grep -Fq 'name="io.github.qimaoww.oneppsbackground" value="true"'; then
      kv coloros_bg_allow 1
    else
      kv coloros_bg_allow 0
    fi
  fi

  echo ""
  echo "=== DIAG_VOTABLES ==="
  if [ -d /proc/oplus-votable ]; then
    for _vd in /proc/oplus-votable/*; do
      [ -d "$_vd" ] || continue
      _vn="${_vd##*/}"
      if [ -r "$_vd/status" ]; then
        _st="$(head -n 40 "$_vd/status" 2>/dev/null | tr -d '\r')"
        if [ -n "$_st" ]; then
          printf '[%s]\n%s\n' "$_vn" "$_st"
        fi
      fi
      case "$_vn" in
        COOL_DOWN|UFCS_DISABLE|PPS_CURR|PPS_DISABLE)
          _fa="$(read_node "$_vd/force_active")"
          _fv="$(read_node "$_vd/force_val")"
          [ -n "$_fa$_fv" ] && printf '%s.force: active=%s val=%s\n' "$_vn" "$_fa" "$_fv"
          ;;
      esac
    done
  else
    echo "votable_dir=missing"
  fi

  echo ""
  echo "=== DIAG_POWER_SYSFS ==="
  for _psn in battery bms usb usb_port ac mains usb-main wireless; do
    diag_dump_sysfs_nodes "/sys/class/power_supply/$_psn" "ps/$_psn" \
      status capacity capacity_level temp voltage_now voltage_min voltage_max voltage_ocv \
      voltage_cell1 voltage_cell2 current_now current_avg current_max charge_now charge_full \
      charge_full_design cycle_count health present online type real_type usb_type model_name \
      input_current_limit constant_charge_current constant_charge_voltage charge_type
  done
  diag_dump_sysfs_nodes /sys/class/oplus_chg/battery oplus/battery \
    battery_soh battery_fcc battery_cc battery_rm battery_notify_code fast_charge \
    fastchg_to_normal fastchg_to_warm ppschg_ing ppschg_power ppschg_type voocchg_ing \
    mmi_charging_enable cool_down ui_soc soc smooth_soc battery_temp shell_temp sub_temp \
    voltage_cell1 voltage_cell2 batt_vbus em_mode charge_technology charge_timeout \
    bcc_current smart_charging_screenoff
  diag_dump_sysfs_nodes /sys/class/oplus_chg/usb oplus/usb \
    fast_chg_type otg_online usb_status typec_cc_orientation water_detected connector_temp \
    usb_temp1 usb_temp2 pd_svooc pps_max_watt adapter_id real_type usb_type
  diag_dump_sysfs_nodes /sys/class/oplus_chg/common oplus/common \
    cool_down cpa_current_type cpa_supported_type parallel_chg_mos_status smart_charging_screenoff

  echo ""
  echo "=== DIAG_KERNEL_DRIVER ==="
  echo "--- loaded_modules ---"
  grep -Ei '^(pjx110_pps_runtime|opd2407_pps_cpa|oplus_chg|oplus_pps|oplus_ufcs|oplus_vooc|oplus_cpa)' /proc/modules 2>/dev/null || echo "none"

  echo "--- pjx110_pps_runtime_params ---"
  if [ -d /sys/module/pjx110_pps_runtime/parameters ]; then
    for _pf in /sys/module/pjx110_pps_runtime/parameters/*; do
      [ -r "$_pf" ] || continue
      printf '%s=%s\n' "${_pf##*/}" "$(head -n 1 "$_pf" 2>/dev/null | tr -d '\r\n')"
    done
  else
    echo "module_not_loaded=1"
  fi

  echo "--- integrity_and_symbols ---"
  if [ -d /sys/firmware/devicetree/base/soc/oplus,pps_charge ]; then
    kv dt_pps_node_exists 1
  else
    kv dt_pps_node_exists 0
  fi

  _drv=""
  for _dp in /vendor_dlkm/lib/modules/oplus_chg_v2.ko /vendor/lib/modules/oplus_chg_v2.ko /odm/lib/modules/oplus_chg_v2.ko; do
    if [ -f "$_dp" ] && [ ! -L "$_dp" ]; then
      _drv="$_dp"
      break
    fi
  done
  if [ -n "$_drv" ]; then
    _drv_sha="$(diag_hash_file "$_drv")"
    _drv_sz="$(wc -c < "$_drv" 2>/dev/null | tr -d ' ')"
    kv oplus_chg_v2_path "$_drv"
    kv oplus_chg_v2_size "$_drv_sz"
    kv oplus_chg_v2_sha256 "$_drv_sha"
    if [ -f "$MODDIR/ko/zeroflash_profiles.tsv" ]; then
      _mrow="$(grep "^${_drv_sha}|" "$MODDIR/ko/zeroflash_profiles.tsv" 2>/dev/null | head -n 1 | cut -d'|' -f2-4)"
      kv oplus_chg_v2_profile_match "${_mrow:-UNMATCHED}"
    fi
  else
    kv oplus_chg_v2_path missing
  fi

  kv ksu_ko_sha256 "$(diag_hash_file "$MODDIR/ko/pjx110_pps_runtime.ko")"
  kv ksu_profiles_sha256 "$(diag_hash_file "$MODDIR/ko/zeroflash_profiles.tsv")"
  kv apk_ko_sha256 "$(diag_hash_file /data/adb/onepps/devices/pjx110/pjx110_pps_runtime.ko)"
  kv apk_profiles_sha256 "$(diag_hash_file /data/adb/onepps/devices/pjx110/zeroflash_profiles.tsv)"
  kv apk_payload_stamp "$(read_node /data/adb/onepps/.apk_ver)"
  kv ksu_mod_disable "$([ -f "$MODDIR/disable" ] && echo 1 || echo 0)"
  kv ksu_mod_remove "$([ -f "$MODDIR/remove" ] && echo 1 || echo 0)"
  kv service_hook_exists "$([ -f /data/adb/service.d/onepps_boot.sh ] && echo 1 || echo 0)"
  kv ctld_running "$(ps -A 2>/dev/null | grep '[o]nepps_ctld' | head -n 2 | awk '{print $2 ":" $NF}' | tr '\n' ' ')"

  if [ ! -r /sys/module/pjx110_pps_runtime/parameters/ko_rev ] && [ -r /proc/kallsyms ] && [ "$(read_node /proc/sys/kernel/kptr_restrict)" != "2" ]; then
    _ks="$(grep -F -e pjx110_boost_set -e apply_boost_state /proc/kallsyms 2>/dev/null | head -n 4)"
    _a="$(printf '%s\n' "$_ks" | awk '$3=="pjx110_boost_set"{print $1; exit}')"
    _b="$(printf '%s\n' "$_ks" | awk '$3=="apply_boost_state"{print $1; exit}')"
    if [ -n "$_a" ] && [ -n "$_b" ]; then
      if [ "$_a" = "0000000000000000" ] || [ "$_b" = "0000000000000000" ]; then
        kv kallsyms_boost_delta present_masked
      else
        kv kallsyms_boost_delta "$(printf '0x%x' "$((0x$_b - 0x$_a))")"
      fi
    else
      kv kallsyms_boost_delta none
    fi
  fi

  diag_dump_file "ksu_module_prop" "$MODDIR/module.prop" 20
  diag_dump_file "zeroflash_conf" "/data/adb/PJX110_PPS_KSU/zeroflash.conf" 20
  diag_dump_file "ufcs_conf" "/data/adb/PJX110_PPS_KSU/ufcs.conf" 20
  diag_dump_file "zeroflash_fuse" "/data/adb/PJX110_PPS_KSU/zeroflash.fuse" 20
  diag_dump_file "zeroflash_pending" "/data/adb/PJX110_PPS_KSU/zeroflash.pending" 20
  diag_dump_file "boot_deferred" "/dev/.onepps_boot_deferred" 20

  echo ""
  echo "=== DIAG_DMESG ==="
  _dm="$(dmesg 2>/dev/null | tail -n 8000 | grep -E 'PJX110_PPS_RUNTIME|opd2407_pps_cpa|OPLUS_CHG\[(PPS|CPA|UFCS|VOOC|ADSP|sc8517|VIRTUAL_CP|CHG_WIRED|MMS_WIRED|BATT|GAUGE|WLS|COMMON)\]|oplus_third_pps|cp not work|pdo set|pps config|voltage_cell|PPS_BOOST_VOTER|HIDL_VOTER|LED_ON_VOTER|COOL_DOWN|UFCS_DISABLE' | grep -Fv 'oplus_chg_8350_reg_dump' | tail -n 300)"
  if [ -n "$_dm" ]; then
    printf '%s\n' "$_dm"
  else
    echo "(no targeted charging/driver dmesg lines)"
    dmesg 2>/dev/null | tail -n 4000 | grep -E 'oplus_chg|pps|ufcs|vooc|typec|tcpc|pd_engine' | grep -Fv 'oplus_chg_8350_reg_dump' | tail -n 60
  fi

  echo ""
  echo "=== DIAG_RUNTIME_LOG ==="
  diag_dump_file "onepps_runtime_log" "/data/adb/PJX110_PPS_KSU/onepps_runtime.log" 120
  diag_dump_file "zeroflash_log" "/data/adb/PJX110_PPS_KSU/zeroflash.log" 80
}

case "${1:-status}" in
  status)
    cmd_status
    ;;
  apply)
    zf_read_current
    run_zf_set "$2" "$CUR_BOOT" "$CUR_FIRST" "$CUR_BOOST"
    ;;
  disable)
    zf_read_current
    run_zf_set 0 0 "$CUR_FIRST" 0
    ;;
  set_boost)
    zf_read_current
    if [ "$CUR_PROFILE" = "0" ]; then
      echo "请先启用 33W 或 55W 动态模式后再调节充电加速" >&2
      exit 2
    fi
    run_zf_set "$CUR_PROFILE" "$CUR_BOOT" "$CUR_FIRST" "$2"
    ;;
  set_pps_first)
    zf_read_current
    run_zf_set "$CUR_PROFILE" "$CUR_BOOT" "$2" "$CUR_BOOST"
    ;;
  set_autoboot)
    zf_read_current
    if [ "$2" = "1" ] && [ "$CUR_PROFILE" = "0" ]; then
      echo "请先启用 33W 或 55W 档位后再开启开机自动应用" >&2
      exit 2
    fi
    run_zf_set "$CUR_PROFILE" "$2" "$CUR_FIRST" "$CUR_BOOST"
    ;;
  clear_fuse)
    _out="$(/system/bin/sh "$ZF_CTL" clear_fuse 2>&1)"
    _rc=$?
    _res="$(kv_get "$_out" result)"
    if [ "$_rc" -ne 0 ] || [ "$_res" != "cleared" ]; then
      echo "$(kv_get "$_out" message)" >&2
      exit 1
    fi
    echo "已清除开机熔断标记"
    ;;
  set_ufcs)
    _dis="$2"
    _boot="${3:-0}"
    [ "$_dis" = "0" ] && _boot=0
    _out="$(/system/bin/sh "$UFCS_CTL" set "$_dis" "$_boot" 2>&1)"
    _rc=$?
    _res="$(kv_get "$_out" result)"
    _msg="$(kv_get "$_out" message)"
    if [ "$_rc" -ne 0 ] || [ "$_res" != "applied" ]; then
      echo "${_msg:-UFCS 设置失败}" >&2
      exit 1
    fi
    if [ "$_dis" = "1" ]; then echo "已关闭 UFCS 协议"; else echo "已恢复系统默认 UFCS"; fi
    ;;
  logs)
    echo "=== PJX110 动态模式与充电日志 ==="
    dmesg 2>/dev/null | grep -Ei 'pjx110_pps_runtime|OPLUS_CHG\[(CPA|PPS|UFCS)\]|oplus_third_pps_target_voltage_check|voltage_cell1' | tail -n 36
    ;;
  diag)
    cmd_diag
    ;;
  dtbo_status)
    /system/bin/sh "$MODDIR/bin/dtbo_state.sh"
    ;;
  dtbo_mode)
    case "${2:-}" in
      enable)
        /system/bin/sh "$MODDIR/bin/patch_mode.sh" enable
        ;;
      recheck)
        /system/bin/sh "$MODDIR/bin/patch_mode.sh" recheck
        ;;
      promote)
        /system/bin/sh "$MODDIR/bin/promote_full.sh"
        ;;
      select_static)
        _snap="$(/system/bin/sh "$MODDIR/bin/dtbo_state.sh" 2>/dev/null || true)"
        _slot="$(kv_get "$_snap" slot_suffix)"
        _sha="$(kv_get "$_snap" sha256)"
        if [ -z "$_slot" ] || [ -z "$_sha" ]; then
          echo "无法读取当前槽位或 DTBO 哈希，请先校验 DTBO" >&2
          exit 1
        fi
        /system/bin/sh "$MODDIR/bin/select_static_full.sh" "$_slot" "$_sha"
        ;;
      *)
        echo "不支持的 DTBO 模式操作: ${2:-}" >&2
        exit 22
        ;;
    esac
    ;;
  dtbo_apply)
    _target="${2:-}"
    case "$_target" in
      stock|pps33|pps55) ;;
      *)
        echo "不支持的 DTBO 档位: $_target" >&2
        exit 22
        ;;
    esac
    _snap="$(/system/bin/sh "$MODDIR/bin/dtbo_state.sh" 2>/dev/null || true)"
    _mm="$(kv_get "$_snap" management_mode)"
    if [ "$_mm" = "patch" ]; then
      /system/bin/sh "$MODDIR/bin/patch_toggle.sh" "$_target"
    else
      /system/bin/sh "$MODDIR/bin/toggle.sh" "$_target"
    fi
    ;;
  reboot)
    sync
    /system/bin/svc power reboot 2>/dev/null || /system/bin/reboot
    ;;
  *)
    echo "unsupported action: ${1:-}" >&2
    exit 22
    ;;
esac
