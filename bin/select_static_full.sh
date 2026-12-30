#!/system/bin/sh
BINDIR="${0%/*}"
MODDIR="${BINDIR%/bin}"
. "$MODDIR/common.sh"

# Confirmation values only: discover the actual device and slot independently.
[ "$#" = 2 ] && is_sha256 "$2" || exit 2
case "$1" in _a|_b) ;; *) exit 2 ;; esac
device_ok || exit 10
lock="$STATE_DIR/toggle.lock"
acquire_dtbo_lock "$lock" || { echo '另一个 DTBO 操作正在执行。'; exit 9; }
tmp=''
trap '[ -z "$tmp" ] || rm -f "$tmp"; release_dtbo_lock "$lock"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
slot="$(trusted_slot_suffix)"
[ "$slot" = "$1" ] && ! trusted_slot_conflict || { echo '当前槽位已变化或不可信。'; exit 11; }
block="$(find_dtbo_block_for_slot "$slot")" && dtbo_write_target_valid "$block" "$slot" || exit 11
current="$(block_hash "$block")"
[ "$current" = "$2" ] || { echo '当前 DTBO 已变化，请重新校验。'; exit 12; }
family="$(dtbo_family_for_hash "$current")" || exit 12
stock_sha="$(stock_sha_for_family "$family")" || exit 12
[ "$current" = "$stock_sha" ] || {
  echo '仅支持在原厂 DTBO 状态下选择全分区模式。'; exit 13
}

manifest="$(dynamic_manifest_for_slot "$slot")" || exit 14
clear_stale_dynamic=0
if [ -e "$manifest" ] || [ -L "$manifest" ]; then
  [ -f "$manifest" ] && [ ! -L "$manifest" ] && dynamic_manifest_valid "$slot" || {
    echo '动态模式清单异常，拒绝切换全分区模式。'; exit 13
  }
  [ "$(manifest_value "$manifest" stock_sha)" != "$current" ] || {
    echo '当前槽位已由动态/补丁模式管理，无法直接覆盖。'; exit 13
  }
  clear_stale_dynamic=1
fi

downloaded=0
if ! bundled_family_assets_valid "$family" || [ "$(static_install_family 2>/dev/null || true)" != "$family" ]; then
  download_family_images "$family" || {
    echo '无法从 GitHub 获取并校验当前固件完整镜像集，请检查网络后重试（也可使用补丁模式）。'
    exit 13
  }
  downloaded=1
fi

bundled_family_assets_valid "$family" || {
  echo '完整镜像集校验未通过，拒绝选择全分区模式。'; exit 13
}

dtbo_write_target_valid "$block" "$slot" && [ "$(block_hash "$block")" = "$current" ] || {
  echo '当前 DTBO 在校验过程中发生变化，请重试。'; exit 12
}

if [ "$clear_stale_dynamic" = "1" ]; then
  slot_dir="$(dynamic_slot_dir "$slot")" || exit 14
  rm -f "$manifest" "$slot_dir/stock.img" "$slot_dir/pps33.img" "$slot_dir/pps55.img" 2>/dev/null || true
fi

[ "$(full_stock_owner "$slot" "$current")" = "$family" ] || {
  echo '未匹配当前槽的原厂 DTBO 与镜像集登记。'; exit 13
}

choice="$(static_choice_path "$slot")" || exit 14
[ ! -L "$choice" ] && { [ ! -e "$choice" ] || [ -f "$choice" ]; } || exit 14
umask 077
tmp="$(mktemp "$STATE_DIR/.full-choice.XXXXXX")" || exit 14
printf '%s\n' "$current" > "$tmp" || exit 14
dtbo_write_target_valid "$block" "$slot" && [ "$(block_hash "$block")" = "$current" ] || exit 12
mv -f "$tmp" "$choice" || exit 14
tmp=''
if [ "$downloaded" = "1" ]; then
  echo "已从 GitHub 下载并校验 $(dtbo_family_label "$family") 镜像集，已选择全分区模式（未写入 DTBO）。"
else
  echo '已选择全分区模式，未写入 DTBO。'
fi
