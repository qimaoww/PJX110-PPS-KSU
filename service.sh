#!/system/bin/sh
MODDIR="${0%/*}"
[ ! -e "$MODDIR/disable" ] && [ ! -e "$MODDIR/remove" ] || exit 0

# Start rootless OnePPS bridge daemon immediately (abstract Unix socket \0onepps_ctl).
if [ -x "$MODDIR/bin/onepps_ctld" ] && [ -f "$MODDIR/bin/onepps_bridge.sh" ]; then
  "$MODDIR/bin/onepps_ctld" "$MODDIR/bin/onepps_bridge.sh" >/dev/null 2>&1 &
fi

# One bounded boot application, never poll or fight another program's changes.
count=0
while [ "$count" -lt 90 ]; do
  [ ! -e "$MODDIR/disable" ] && [ ! -e "$MODDIR/remove" ] || exit 0
  if [ "$(getprop sys.boot_completed)" = 1 ] && [ -r /proc/oplus-votable/UFCS_DISABLE/status ]; then
    sh "$MODDIR/bin/ufcs_control.sh" boot
    ufcs_rc=$?
    if [ -f "$MODDIR/bin/zeroflash_control.sh" ]; then
      sh "$MODDIR/bin/zeroflash_control.sh" boot
      zf_rc=$?
    else
      zf_rc=0
    fi
    if [ -f "$MODDIR/bin/batt_unlock_control.sh" ]; then
      sh "$MODDIR/bin/batt_unlock_control.sh" boot >/dev/null 2>&1 || true
    fi
    [ "$ufcs_rc" -eq 0 ] && exit "$zf_rc"
    exit "$ufcs_rc"
  fi
  count=$((count + 1))
  sleep 2
done
exit 0
