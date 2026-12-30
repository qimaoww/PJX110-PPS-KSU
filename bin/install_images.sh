#!/system/bin/sh
# Installation-only, offline check and legacy cache migration.
# DTBO image triplets are no longer bundled in the module ZIP and are
# downloaded on demand from GitHub when selecting Full Partition Mode.
BINDIR="${0%/*}"
MODDIR="${BINDIR%/bin}"
. "$MODDIR/common.sh"
LOCK_DIR="$STATE_DIR/toggle.lock"
STAGE="$MODDIR/.image-stage.$$"
STAGE_CREATED=0
cleanup() {
  [ "$STAGE_CREATED" != "1" ] || rm -rf "$STAGE"
  release_dtbo_lock "$LOCK_DIR"
}
acquire_dtbo_lock "$LOCK_DIR" || { echo "[!] Another DTBO operation is active; refusing install check."; exit 9; }
trap 'cleanup' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
mkdir "$STAGE" || exit 9
STAGE_CREATED=1
chmod 0700 "$STAGE" || exit 9
runtime_patch_assets_compatible || { echo "[!] Patcher/template integrity check failed."; exit 10; }

# Verify that the bundled arm64 patcher binary executes cleanly on this device.
patcher_out="$("$MODDIR/bin/dtbo-profile-patcher" 2>&1)"
patcher_rc=$?
if [ "$patcher_rc" -ne 2 ] || ! printf '%s\n' "$patcher_out" | grep -Fq 'dtbo-profile-patcher'; then
  echo "[!] Native patcher execution self-test failed (rc=$patcher_rc)."
  exit 10
fi

# Clean any legacy bundled image directories inside the new module path.
[ ! -L "$MODDIR/images" ] || exit 14
rm -rf "$MODDIR/image_sets" "$MODDIR/images" "$MODDIR/installed_images.conf" || exit 14

# Detect current slot/family read-only to check persistent cache or migrate an
# active previous static Full Mode image set across module upgrades (offline).
selected_family=unknown
selected_profile=unknown
selected_slot=""
selected_hash=""
if device_ok && ! trusted_slot_conflict; then
  selected_slot="$(trusted_slot_suffix)"
  case "$selected_slot" in
    _a|_b)
      block="$(find_dtbo_block_for_slot "$selected_slot" 2>/dev/null || true)"
      if [ -n "$block" ]; then
        selected_hash="$(block_hash "$block" 2>/dev/null || true)"
        if is_sha256 "$selected_hash"; then
          selected_family="$(dtbo_family_for_hash "$selected_hash" 2>/dev/null || echo unknown)"
          selected_profile="$(detect_profile_for_hash "$selected_hash" 2>/dev/null || echo unknown)"
        fi
      fi
      ;;
  esac
fi

PREV_MODDIR="${PPS_PREV_MODDIR:-/data/adb/modules/PJX110_PPS_KSU}"
cache_ready=0
if [ "$selected_family" != "unknown" ]; then
  if bundled_family_assets_valid "$selected_family" && [ "$(static_install_family 2>/dev/null || true)" = "$selected_family" ]; then
    cache_ready=1
    echo "[+] 已复用本地缓存的 $(dtbo_family_label "$selected_family") DTBO 镜像集。"
  elif [ -d "$PREV_MODDIR/images" ] && [ "$PREV_MODDIR" != "$MODDIR" ]; then
    # Only migrate old module-embedded images if the user was actively using
    # static Full Mode (PPS flashed or Full Mode previously selected).
    need_migrate=0
    case "$selected_profile" in pps33|pps55) need_migrate=1 ;; esac
    if [ "$need_migrate" = "0" ] && [ -n "$selected_slot" ]; then
      stock_sha="$(stock_sha_for_family "$selected_family" 2>/dev/null || true)"
      [ -n "$stock_sha" ] && static_choice_matches "$selected_slot" "$stock_sha" && need_migrate=1
    fi
    if [ "$need_migrate" = "1" ]; then
      migrate_ok=1
      for profile in stock pps33 pps55; do
        src="$PREV_MODDIR/images/dtbo_${selected_family}_${profile}.img"
        expected="$(profile_sha_for_family "$selected_family" "$profile" 2>/dev/null || true)"
        dst="$STAGE/dtbo_${selected_family}_${profile}.img"
        if [ -f "$src" ] && [ ! -L "$src" ] && cp -f "$src" "$dst" 2>/dev/null &&
           [ "$(hash_file "$dst" 2>/dev/null)" = "$expected" ] &&
           dtbo_avb_footer_valid "$dst" && verify_dtbo_profile "$dst" "$profile"; then
          chmod 0600 "$dst" 2>/dev/null || true
        else
          migrate_ok=0
          break
        fi
      done
      if [ "$migrate_ok" = "1" ] && dtbo_commit_static_triplet "$selected_family" "$STAGE"; then
        cache_ready=1
        echo "[+] 已将旧模块中活跃的 $(dtbo_family_label "$selected_family") DTBO 镜像迁移至持久化缓存。"
      fi
    fi
  fi
fi

if [ "$cache_ready" != "1" ]; then
  echo "[+] 模块不再内置 DTBO 镜像（节省 72 MiB）；动态模式与补丁模式可离线直接使用。"
  echo "[+] 如需 DTBO 全分区模式，请在 WebUI 或 OnePPS 点击「全分区模式」按需从 GitHub 下载（约 1 MB）。"
fi

sync || exit 15
echo "[+] 安装校验完成，本次安装未改动 DTBO。"
