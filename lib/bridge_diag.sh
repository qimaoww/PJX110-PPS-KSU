#!/system/bin/sh
# PJX110-PPS-KSU: OnePPS bridge read-only diagnostic collector
[ -n "${_PPS_LIB_BRIDGE_DIAG_LOADED:-}" ] && return 0
_PPS_LIB_BRIDGE_DIAG_LOADED=1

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
    cool_down cpa_current_type cpa_supported_type parallel_chg_mos_status smart_charging_screenoff \
    dec_delta deep_dischg_counts deep_dischg_count_cali deep_dischg_ratio_thr
  diag_dump_sysfs_nodes /proc/charger proc/charger dec_cv_cc reserve_soc_debug
  diag_dump_sysfs_nodes /sys/module/oplus_batt_unlock/parameters oplus_batt_unlock \
    ko_rev status failure_code cfi_hashes_match param_cfi_match module_pinned \
    has_term has_shutdown has_fv_max has_fv_min \
    active_term_mv active_shutdown_mv active_fv_max_mv active_fv_min_mv \
    eff_term_mv eff_shutdown_mv eff_fv_max_mv eff_fv_min_mv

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
  kv ksu_batt_unlock_ko_sha256 "$(diag_hash_file "$MODDIR/ko/oplus_batt_unlock.ko")"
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
  diag_dump_file "batt_unlock_conf" "/data/adb/PJX110_PPS_KSU/batt_unlock/config.conf" 20
  diag_dump_file "batt_unlock_fuse" "/data/adb/PJX110_PPS_KSU/batt_unlock/boot.fuse" 20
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
  diag_dump_file "batt_unlock_log" "/data/adb/PJX110_PPS_KSU/batt_unlock/runtime.log" 80
}
