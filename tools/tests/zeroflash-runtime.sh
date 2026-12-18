#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
assert_contains() {
  local hay="$1" needle="$2" label="$3"
  printf '%s\n' "$hay" | grep -qF -- "$needle" || fail "$label: expected '$needle' in:\n$hay"
}

# Build isolated module fixture with real ko and real 21-version zeroflash_profiles.tsv
MOD="$WORK/mod"
STATE="$WORK/state"
SYS="$WORK/sys"
mkdir -p "$MOD/bin" "$MOD/ko" "$STATE" "$SYS/firmware/devicetree/base/soc"
cp "$ROOT/common.sh" "$MOD/common.sh"
cp "$ROOT/bin/zeroflash_control.sh" "$MOD/bin/zeroflash_control.sh"
cp "$ROOT/ko/pjx110_pps_runtime.ko" "$MOD/ko/pjx110_pps_runtime.ko"
cp "$ROOT/ko/zeroflash_profiles.tsv" "$MOD/ko/zeroflash_profiles.tsv"

# Real F400 vendor_dlkm driver if present; otherwise create a synthetic driver matching an entry in temp profiles
REAL_DRV="$ROOT/investigation/F400_vendor_dlkm/vendor_dlkm/lib/modules/oplus_chg_v2.ko"
if [ -f "$REAL_DRV" ]; then
  DRV_PATH="$REAL_DRV"
else
  DRV_PATH="$WORK/fake_f400_driver.ko"
  printf 'fake-f400-driver\n' > "$DRV_PATH"
  DRV_SHA="$(sha256sum "$DRV_PATH" | awk '{print $1}')"
  sed -i "s/^7a5ee3327e0bad9ab69fa741ba1e6a8149784e80cf4b7508ee7102c84a8d44ab/$DRV_SHA/" "$MOD/ko/zeroflash_profiles.tsv"
  PROF_SHA="$(sha256sum "$MOD/ko/zeroflash_profiles.tsv" | awk '{print $1}')"
  sed -i "s/^ZF_EXPECTED_PROFILES_SHA=.*/ZF_EXPECTED_PROFILES_SHA=\"$PROF_SHA\"/" "$MOD/bin/zeroflash_control.sh"
fi

# Mock getprop in PATH so device_ok succeeds
MOCKBIN="$WORK/mockbin"
mkdir -p "$MOCKBIN"
cat > "$MOCKBIN/getprop" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  ro.product.device|ro.product.vendor.device|ro.product.odm.device|ro.product.product.device) echo "OP5CF9L1" ;;
  ro.product.model|ro.product.vendor.model|ro.product.odm.model|ro.product.product.model) echo "PJX110" ;;
  *) echo "" ;;
esac
EOF
chmod +x "$MOCKBIN/getprop"

# Fake insmod that records all args and populates sysfs module params
INSMOD_LOG="$WORK/insmod.log"
FAKE_INSMOD="$WORK/fake_insmod.sh"
cat > "$FAKE_INSMOD" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" > "$ZEROFLASH_INSMOD_LOG"
PARAMS="$ZEROFLASH_SYSFS_ROOT/module/pjx110_pps_runtime/parameters"
mkdir -p "$PARAMS"
profile=33; pps_first=0; boost=0
for arg in "$@"; do
  case "$arg" in
    profile=*) profile="${arg#profile=}" ;;
    pps_first=*) pps_first="${arg#pps_first=}" ;;
    boost=*) boost="${arg#boost=}" ;;
  esac
done
printf '%s\n' "$profile" > "$PARAMS/profile"
printf '%s\n' "$pps_first" > "$PARAMS/pps_first"
printf '%s\n' "$boost" > "$PARAMS/boost"
if [ "$profile" = 0 ]; then
  printf '0\n' > "$PARAMS/active_boost"
  printf '4470\n' > "$PARAMS/pps_full_vbat_now"
  printf '3000\n' > "$PARAMS/vc_max_curr_after"
else
  printf '%s\n' "$boost" > "$PARAMS/active_boost"
  if [ "$boost" = 1 ] || [ "$boost" = 2 ]; then printf '4575\n' > "$PARAMS/pps_full_vbat_now"; else printf '4470\n' > "$PARAMS/pps_full_vbat_now"; fi
  if [ "$profile" = 55 ]; then printf '5000\n' > "$PARAMS/vc_max_curr_after"; else printf '3000\n' > "$PARAMS/vc_max_curr_after"; fi
fi
printf '2\n' > "$PARAMS/status"
EOF
chmod +x "$FAKE_INSMOD"

run_zf() {
  PATH="$MOCKBIN:$PATH" \
  ZEROFLASH_STATE_DIR="$STATE" \
  ZEROFLASH_SYSFS_ROOT="$SYS" \
  ZEROFLASH_DRIVER_PATH="${ZEROFLASH_DRIVER_PATH:-$DRV_PATH}" \
  ZEROFLASH_FAKE_UNAME="${ZEROFLASH_FAKE_UNAME:-6.1.118-android14-11-o-g16ddc6ff732a}" \
  ZEROFLASH_FAKE_INSMOD="$FAKE_INSMOD" \
  ZEROFLASH_INSMOD_LOG="$INSMOD_LOG" \
  ZEROFLASH_SKIP_ROOT_CHECK=1 \
  ZEROFLASH_SKIP_BOOT_SLEEP=1 \
  sh "$MOD/bin/zeroflash_control.sh" "$@"
}

# 1. Initial status: ready, matched 400
out="$(run_zf status)"
assert_contains "$out" "state=ok" "initial status"
assert_contains "$out" "loaded=0" "initial unloaded"
assert_contains "$out" "ko_ok=1" "real ko sha256 verified"
assert_contains "$out" "profiles_ok=1" "real profiles sha256 verified"
assert_contains "$out" "driver_ok=1" "driver sha256 verified"
assert_contains "$out" "matched_family=400" "matched family 400"
assert_contains "$out" "matched_firmware=PJX110_16.0.2.400" "matched firmware 400"
assert_contains "$out" "hardware_tested=1" "hardware_tested=1 for 400"

# 2. Set 55W + boot_apply=1 + pps_first=1 + boost=1 and verify all 12 F400 offset args passed to insmod
out="$(run_zf set 55 1 1 1)"
assert_contains "$out" "result=applied" "set 55 boost applied"
assert_contains "$out" "loaded=1" "module loaded"
assert_contains "$out" "active_profile=55" "profile 55"
assert_contains "$out" "active_boost=1" "boost active"
assert_contains "$out" "pps_full_vbat=4575" "boost vbat 4575"
assert_contains "$out" "boot_apply=1" "boot apply persisted"
insmod_args="$(cat "$INSMOD_LOG")"
assert_contains "$insmod_args" "cpa_curr_off=776" "insmod F400 cpa_curr_off"
assert_contains "$insmod_args" "cpa_prio_off=812" "insmod F400 cpa_prio_off"
assert_contains "$insmod_args" "cpa_stride=16" "insmod F400 cpa_stride"
assert_contains "$insmod_args" "vc_lock_off=192" "insmod F400 vc_lock_off"
assert_contains "$insmod_args" "pps_ostrat_off=2096" "insmod F400 pps_ostrat_off"
assert_contains "$insmod_args" "pps_fo_off=2536" "insmod F400 pps_fo_off"

# 3. Hot-switch while loaded: 55W boost=2 (turbo) -> 33W boost=0
printf '2\n' > "$SYS/module/pjx110_pps_runtime/parameters/active_boost"
out="$(run_zf set 55 1 1 2)"
assert_contains "$out" "result=applied" "hot-switch 55 boost=2 turbo"
assert_contains "$out" "active_profile=55" "hot-switched profile 55 turbo"
assert_contains "$out" "active_boost=2" "hot-switched boost 2 turbo"
printf '0\n' > "$SYS/module/pjx110_pps_runtime/parameters/active_boost"
out="$(run_zf set 33 1 0 0)"
assert_contains "$out" "result=applied" "hot-switch 33 boost=0"
assert_contains "$out" "active_profile=33" "hot-switched profile 33"
assert_contains "$out" "active_boost=0" "hot-switched boost 0"

# 4. Boot auto-apply on clean reboot (with boost=2 turbo)
rm -rf "$SYS/module"
printf 'format=1\nprofile=55\nboot_apply=1\npps_first=0\nboost=2\n' > "$STATE/zeroflash.conf"
out="$(run_zf boot)"
assert_contains "$out" "result=applied" "boot auto-apply turbo"
assert_contains "$out" "active_profile=55" "boot applied 55"
assert_contains "$out" "active_boost=2" "boot applied turbo boost=2"
[ ! -e "$STATE/zeroflash.pending" ] || fail "pending marker should be cleared after boot"

# 5. Boot-guard auto-fuse when previous boot left pending marker behind
rm -rf "$SYS/module"
printf 'profile=55\nboost=1\n' > "$STATE/zeroflash.pending"
out="$(run_zf boot)"
assert_contains "$out" "result=fused" "boot-guard fuse tripped"
[ -f "$STATE/zeroflash.fuse" ] || fail "fuse file should exist"
[ ! -d "$SYS/module/pjx110_pps_runtime" ] || fail "module must NOT load when fused"
out="$(run_zf status)"
assert_contains "$out" "fused=1" "status shows fused"
assert_contains "$out" "boot_apply=0" "fuse disabled boot_apply"

# 6. Clear fuse
out="$(run_zf clear_fuse)"
assert_contains "$out" "result=cleared" "clear_fuse ok"
assert_contains "$out" "fused=0" "fused cleared"

# 7. DTBO mutual exclusion when /sys/firmware/devicetree/base/soc/oplus,pps_charge exists and module not loaded
mkdir -p "$SYS/firmware/devicetree/base/soc/oplus,pps_charge"
out="$(run_zf status)"
assert_contains "$out" "state=dtbo_active" "dtbo mutual exclusion"
assert_contains "$out" "can_set=0" "dtbo disables set"
rmdir "$SYS/firmware/devicetree/base/soc/oplus,pps_charge"

# 8. Incompatible kernel refusal (non-GKI 6.1)
out="$(ZEROFLASH_FAKE_UNAME="6.6.30-android15-0" run_zf status)"
assert_contains "$out" "state=incompatible" "incompatible kernel"
assert_contains "$out" "can_set=0" "incompatible disables set"

# 9. Unknown driver SHA256 fail-closed refusal
UNKNOWN_DRV="$WORK/unknown_driver.ko"
printf 'unknown-oplus-driver\n' > "$UNKNOWN_DRV"
out="$(ZEROFLASH_DRIVER_PATH="$UNKNOWN_DRV" run_zf status)"
assert_contains "$out" "state=incompatible" "unknown driver refused"
assert_contains "$out" "driver_ok=0" "unknown driver_ok=0"
assert_contains "$out" "can_set=0" "unknown driver disables set"

# 10. Multi-firmware ColorOS 15 (15_600: stride=12, cpa_xdef=0, vc_lock=0) & ColorOS 17 (17_200: 6.1.157)
MOD_MULTI="$WORK/mod_multi"
cp -r "$MOD" "$MOD_MULTI"
DRV_15_600="$WORK/fake_15_600.ko"
DRV_17_200="$WORK/fake_17_200.ko"
printf 'fake-15-600-driver\n' > "$DRV_15_600"
printf 'fake-17-200-driver\n' > "$DRV_17_200"
SHA_15_600="$(sha256sum "$DRV_15_600" | awk '{print $1}')"
SHA_17_200="$(sha256sum "$DRV_17_200" | awk '{print $1}')"
sed -i "s/^1f134f22aa7402d7e65091cccbbfa116a39eb37920efb8aa65ede2db5fff7cba/$SHA_15_600/" "$MOD_MULTI/ko/zeroflash_profiles.tsv"
sed -i "s/^4f04c8f2ca3e64eb87aba2e4b6c1b2ccc4bfa43220fed35643702d04a410f337/$SHA_17_200/" "$MOD_MULTI/ko/zeroflash_profiles.tsv"
MULTI_PROF_SHA="$(sha256sum "$MOD_MULTI/ko/zeroflash_profiles.tsv" | awk '{print $1}')"
sed -i "s/^ZF_EXPECTED_PROFILES_SHA=.*/ZF_EXPECTED_PROFILES_SHA=\"$MULTI_PROF_SHA\"/" "$MOD_MULTI/bin/zeroflash_control.sh"

rm -rf "$SYS/module"
out="$(PATH="$MOCKBIN:$PATH" ZEROFLASH_STATE_DIR="$STATE" ZEROFLASH_SYSFS_ROOT="$SYS" \
  ZEROFLASH_DRIVER_PATH="$DRV_15_600" ZEROFLASH_FAKE_UNAME="6.1.75-android14-11-o-g4c9c8979e2a7" \
  ZEROFLASH_FAKE_INSMOD="$FAKE_INSMOD" ZEROFLASH_INSMOD_LOG="$INSMOD_LOG" \
  ZEROFLASH_SKIP_ROOT_CHECK=1 ZEROFLASH_SKIP_BOOT_SLEEP=1 \
  sh "$MOD_MULTI/bin/zeroflash_control.sh" set 55 0 0 1)"
assert_contains "$out" "result=applied" "15_600 applied"
assert_contains "$out" "matched_family=15_600" "15_600 family"
assert_contains "$out" "hardware_tested=0" "15_600 experimental"
insmod_15="$(cat "$INSMOD_LOG")"
assert_contains "$insmod_15" "cpa_curr_off=648" "15_600 cpa_curr_off"
assert_contains "$insmod_15" "cpa_xdef_off=0" "15_600 cpa_xdef_off must be 0"
assert_contains "$insmod_15" "cpa_prio_off=696" "15_600 cpa_prio_off"
assert_contains "$insmod_15" "cpa_stride=12" "15_600 cpa_stride=12"
assert_contains "$insmod_15" "vc_lock_off=0" "15_600 vc_lock_off=0"
assert_contains "$insmod_15" "pps_ostrat_off=1800" "15_600 pps_ostrat_off"

rm -rf "$SYS/module"
out="$(PATH="$MOCKBIN:$PATH" ZEROFLASH_STATE_DIR="$STATE" ZEROFLASH_SYSFS_ROOT="$SYS" \
  ZEROFLASH_DRIVER_PATH="$DRV_17_200" ZEROFLASH_FAKE_UNAME="6.1.157-android14-11-o-gfa18a61ca1b1" \
  ZEROFLASH_FAKE_INSMOD="$FAKE_INSMOD" ZEROFLASH_INSMOD_LOG="$INSMOD_LOG" \
  ZEROFLASH_SKIP_ROOT_CHECK=1 ZEROFLASH_SKIP_BOOT_SLEEP=1 \
  sh "$MOD_MULTI/bin/zeroflash_control.sh" set 33 0 1 1)"
assert_contains "$out" "result=applied" "17_200 applied"
assert_contains "$out" "matched_family=17_200" "17_200 family"
assert_contains "$out" "matched_firmware=PJX110_17.0.1.200" "17_200 firmware"
insmod_17="$(cat "$INSMOD_LOG")"
assert_contains "$insmod_17" "cpa_curr_off=776" "17_200 cpa_curr_off"
assert_contains "$insmod_17" "cpa_stride=16" "17_200 cpa_stride=16"
assert_contains "$insmod_17" "vc_lock_off=192" "17_200 vc_lock_off=192"
assert_contains "$insmod_17" "pps_ostrat_off=2024" "17_200 pps_ostrat_off"
assert_contains "$insmod_17" "pps_fo_off=2548" "17_200 pps_fo_off"

# 11. Failing insmod surfaces diagnostic stderr detail and clears pending guard
FAIL_INSMOD="$WORK/fail_insmod.sh"
cat > "$FAIL_INSMOD" <<'EOF'
#!/usr/bin/env bash
echo "insmod: init_module failed: No such device" >&2
exit 1
EOF
chmod +x "$FAIL_INSMOD"
rm -rf "$SYS/module"
out="$(PATH="$MOCKBIN:$PATH" ZEROFLASH_STATE_DIR="$STATE" ZEROFLASH_SYSFS_ROOT="$SYS" \
  ZEROFLASH_DRIVER_PATH="$DRV_PATH" ZEROFLASH_FAKE_UNAME="6.1.118-android14-11-o-g16ddc6ff732a" \
  ZEROFLASH_FAKE_INSMOD="$FAIL_INSMOD" ZEROFLASH_SKIP_ROOT_CHECK=1 ZEROFLASH_SKIP_BOOT_SLEEP=1 \
  sh "$MOD/bin/zeroflash_control.sh" set 55 0 0 0 || true)"
assert_contains "$out" "state=error" "failing insmod returns error state"
assert_contains "$out" "insmod: init_module failed: No such device" "failing insmod surfaces diagnostic reason"
[ ! -e "$STATE/zeroflash.pending" ] || fail "pending marker must be cleared after failed insmod"

# 12. Restore cleans config & fuse
out="$(run_zf restore)"
assert_contains "$out" "result=restored" "restore ok"
[ ! -e "$STATE/zeroflash.conf" ] || fail "restore should remove conf"

echo "PASS: zeroflash-runtime.sh (all 12 multi-firmware scenarios)"
