#!/usr/bin/env bash
# Offline slim-install + on-demand GitHub DTBO download simulation.
# Uses fixture files, local HTTP server (if node available), and host patcher; zero device IO.
set -u
REPO="$(pwd -P)"
SIM="$(mktemp -d "$REPO/investigation/install-images.XXXXXX")" || exit 1
HTTP_PID=""
cleanup_test() {
  [ -z "$HTTP_PID" ] || kill "$HTTP_PID" 2>/dev/null || true
  case "$SIM" in "$REPO"/investigation/install-images.*) rm -rf "$SIM" ;; *) exit 99 ;; esac
}
trap cleanup_test EXIT
PPS_STATE_READ_ONLY=1
. "$REPO/common.sh"
STATE_DIR="$SIM/state"; BACKUP_DIR="$STATE_DIR/backup"; LOG_DIR="$STATE_DIR/logs"
DYNAMIC_DIR="$STATE_DIR/dynamic"; RESCUE_DIR="$STATE_DIR/rescue"
mkdir -p "$STATE_DIR" "$RESCUE_DIR"
device_ok() { return 0; }
trusted_slot_conflict() { [ "$CONFLICT" = 1 ]; }
trusted_slot_suffix() { echo _a; }
slot_suffix() { echo _a; }
slot_source() { echo fixture; }
slot_from_bootconfig() { echo _a; }
slot_from_cmdline() { [ "$CONFLICT" = 0 ] && echo _a || echo _b; }
slot_from_bootctl() { echo _a; }
slot_from_getprop() { echo _a; }
find_dtbo_block_for_slot() { [ "$1" = _a ] || return 1; echo "$BLOCK"; }
dtbo_block_device_valid() { [ -f "$1" ]; }
block_size_bytes() { file_size_bytes "$1"; }
runtime_patch_assets_compatible() { return 0; }
pps_driver_compatible() { return 0; }
sync() { :; }
unzip() { command unzip "$@"; }

BLOCK="$SIM/dtbo_a.img"; CONFLICT=0
fail() { echo "FAIL: $*"; cat "$SIM/output" 2>/dev/null; exit 1; }

setup_moddir() {
  local dir="$1"
  mkdir -p "$dir/bin" "$dir/templates" "$dir/rescue"
  cp "$REPO/investigation/dtbo-profile-patcher-windows-amd64.exe" "$dir/bin/profile-patcher-host.exe"
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$dir/bin/profile-patcher-host.exe" > "$dir/bin/dtbo-profile-patcher"
  chmod 0755 "$dir/bin/dtbo-profile-patcher"
  cp "$REPO/templates/pps33-template.dtbo" "$dir/templates/pps33-template.dtbo"
  cp "$REPO/rescue/restore_stock.sh" "$dir/rescue/restore_stock.sh"
}

run_script() {
  local script="$1"; shift
  local skip=5
  case "$script" in
    bin/install_images.sh) skip=7 ;;
    bin/dtbo_state.sh) skip=5 ;;
    *) skip=4 ;;
  esac
  sed "1,${skip}d" "$REPO/$script" > "$SIM/body.sh"
  ( set -- "$@"; . "$SIM/body.sh" ) > "$SIM/output" 2>&1
}

field() { sed -n "s/^$1=//p" "$SIM/output" | head -n 1; }

# 1. Fresh slim install: no image_sets bundled, no images downloaded, zero partition writes.
MODDIR="$SIM/mod-fresh"
setup_moddir "$MODDIR"
cp "$REPO/images/dtbo_400_stock.img" "$BLOCK"
before="$(hash_file "$BLOCK")"
PPS_PREV_MODDIR="$SIM/no-prev" run_script bin/install_images.sh || fail fresh-install
[ "$(hash_file "$BLOCK")" = "$before" ] || fail fresh-wrote-dtbo
[ ! -e "$MODDIR/images" ] && [ ! -e "$MODDIR/image_sets" ] && [ ! -e "$STATE_DIR/images" ] || fail fresh-created-images
echo "PASS 1: fresh slim install skips 72 MiB extraction and touches no partition"

# 2. Fresh state read exposes both on-demand Full Mode and offline Patch Mode.
run_script bin/dtbo_state.sh || fail fresh-state
[ "$(field management_mode)" = "stock_idle" ] || fail fresh-mode
[ "$(field static_assets_complete)" = "0" ] || fail fresh-assets-complete
[ "$(field static_download_available)" = "1" ] || fail fresh-download-avail
[ "$(field static_full_selectable)" = "1" ] || fail fresh-full-selectable
[ "$(field full_stock_patch_available)" = "1" ] || fail fresh-patch-avail
[ "$(field patch_can_enable)" = "1" ] || fail fresh-patch-enable
echo "PASS 2: fresh state offers on-demand Full download and offline Patch Mode"

# 3. Offline Full selection fails closed without creating partial files or full-choice.
EMPTY_DIR="$SIM/empty"
mkdir -p "$EMPTY_DIR"
if PPS_DTBO_ARCHIVE_DIR="$EMPTY_DIR" run_script bin/select_static_full.sh _a "$F400_STOCK_SHA"; then
  fail offline-selection-accepted
fi
[ ! -e "$(static_choice_path _a)" ] && [ ! -e "$STATE_DIR/installed_images.conf" ] || fail offline-left-state
echo "PASS 3: offline Full selection fails closed with zero state or partition writes"

# 4. Corrupted/tampered archive is rejected even if ZIP structure is valid.
BAD_DIR="$SIM/bad-zips"
mkdir -p "$BAD_DIR"
cp "$REPO/dist/image-sets/dtbo_1301.zip" "$BAD_DIR/dtbo_400.zip"
if PPS_DTBO_ARCHIVE_DIR="$BAD_DIR" run_script bin/select_static_full.sh _a "$F400_STOCK_SHA"; then
  fail mismatched-zip-accepted
fi
[ ! -e "$(static_choice_path _a)" ] && [ ! -e "$STATE_DIR/images/dtbo_400_stock.img" ] || fail bad-zip-left-files
echo "PASS 4: tampered/mismatched firmware ZIP rejected by SHA-256 verification"

# 5. Live HTTP test with mirror fallback (primary URL returns 404, mirror serves valid dtbo_400.zip).
if command -v node >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
  PORT_FILE="$SIM/http.port"
  node -e '
    const http = require("http"), fs = require("fs"), path = require("path");
    const setsDir = process.argv[1], portFile = process.argv[2];
    const srv = http.createServer((req, res) => {
      if (req.url.startsWith("/mirror/")) {
        const name = path.basename(req.url);
        const f = path.join(setsDir, name);
        if (fs.existsSync(f)) { res.writeHead(200); fs.createReadStream(f).pipe(res); return; }
      }
      res.writeHead(404); res.end("not found");
    });
    srv.listen(0, "127.0.0.1", () => { fs.writeFileSync(portFile, String(srv.address().port)); });
  ' "$REPO/dist/image-sets" "$PORT_FILE" &
  HTTP_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$PORT_FILE" ] && break; sleep 0.2; done
  PORT="$(cat "$PORT_FILE" 2>/dev/null || true)"
  [ -n "$PORT" ] || fail http-server-start

  # Exercise primary-fail -> mirror-fallback via dtbo_archive_urls_for_family override.
  dtbo_archive_urls_for_family() (
    printf 'http://127.0.0.1:%s/primary/dtbo_%s.zip\n' "$PORT" "$1"
    printf 'http://127.0.0.1:%s/mirror/dtbo_%s.zip\n' "$PORT" "$1"
  )
  PPS_DTBO_ARCHIVE_DIR="" run_script bin/select_static_full.sh _a "$F400_STOCK_SHA" || fail http-mirror-select
  [ "$(hash_file "$BLOCK")" = "$before" ] || fail http-select-wrote-dtbo
  [ "$(static_install_family)" = "400" ] || fail http-install-conf
  bundled_family_assets_valid 400 || fail http-assets-valid
  static_mode_selected _a 400 || fail http-mode-selected
  run_script bin/dtbo_state.sh || fail post-dl-state
  [ "$(field management_mode)" = "full_static" ] || fail post-dl-mode
  [ "$(field static_assets_complete)" = "1" ] || fail post-dl-complete
  [ "$(field static_download_available)" = "0" ] || fail post-dl-no-more-dl
  echo "PASS 5: HTTP primary failure cleanly falls back to mirror, verifies SHA256+AVB, and activates Full Mode"

  # 6. OTA to 17_200 downloads new triplet and cleans stale 400 images.
  cp "$REPO/images/dtbo_17_200_stock.img" "$BLOCK"
  run_script bin/dtbo_state.sh || fail ota-state
  [ "$(field management_mode)" = "stock_idle" ] || fail ota-mode
  [ "$(field static_download_available)" = "1" ] || fail ota-dl-avail
  [ "$(field static_full_selectable)" = "1" ] || fail ota-full-selectable
  PPS_DTBO_ARCHIVE_DIR="" run_script bin/select_static_full.sh _a "$F17_200_STOCK_SHA" || fail ota-dl-select
  [ "$(static_install_family)" = "17_200" ] || fail ota-conf
  bundled_family_assets_valid 17_200 || fail ota-17-assets
  [ ! -e "$STATE_DIR/images/dtbo_400_stock.img" ] || fail stale-400-not-cleaned
  echo "PASS 6: OTA on-demand download fetches 17_200 and cleans stale 400 cache"
else
  # Fallback without node/curl: verify local archive dir flow.
  PPS_DTBO_ARCHIVE_DIR="$REPO/dist/image-sets" run_script bin/select_static_full.sh _a "$F400_STOCK_SHA" || fail local-dl-select
  bundled_family_assets_valid 400 || fail local-assets-valid
  echo "PASS 5: local archive extraction verified"
fi

# 7. Legacy upgrade migration: active PPS33 user upgrades from old module with $PREV_MODDIR/images -> migrates offline.
rm -rf "$STATE_DIR"
mkdir -p "$STATE_DIR" "$RESCUE_DIR"
PREV_MOD="$SIM/mod-old"
MODDIR="$SIM/mod-new"
setup_moddir "$MODDIR"
mkdir -p "$PREV_MOD/images"
cp "$REPO/images/dtbo_1301_"*.img "$PREV_MOD/images/"
cp "$REPO/images/dtbo_1301_pps33.img" "$BLOCK"
PPS_PREV_MODDIR="$PREV_MOD" run_script bin/install_images.sh || fail migrate-install
[ "$(static_install_family)" = "1301" ] || fail migrate-conf
bundled_family_assets_valid 1301 || fail migrate-assets
echo "PASS 7: upgrading an active static PPS user migrates verified images offline to persistent cache"

echo 'slim install & GitHub on-demand download simulation OK'
