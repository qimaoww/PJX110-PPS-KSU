#!/system/bin/sh
# PJX110-PPS-KSU: Static Full vs Patch Mode & OTA transition policies
[ -n "${_PPS_LIB_DTBO_MODE_LOADED:-}" ] && return 0
_PPS_LIB_DTBO_MODE_LOADED=1

bundled_stock_asset_valid() (
  family="$1"
  image="$(stock_image_for_family "$family")" || return 1
  expected="$(stock_sha_for_family "$family")" || return 1
  [ -f "$image" ] && [ "$(hash_file "$image")" = "$expected" ] || return 1
  dtbo_avb_footer_valid "$image"
)

bundled_family_assets_valid() (
  family="$1"
  for profile in stock pps33 pps55; do
    image="$(profile_image_for_family "$family" "$profile")" || return 1
    expected="$(profile_sha_for_family "$family" "$profile")" || return 1
    [ -f "$image" ] && [ "$(hash_file "$image")" = "$expected" ] || return 1
    dtbo_avb_footer_valid "$image" || return 1
  done
)

static_install_family() (
  installed="$MODDIR/installed_images.conf"
  [ -f "$installed" ] && [ -r "$installed" ] && [ ! -L "$installed" ] || return 1
  awk -F= 'NF != 2 || $1 !~ /^(family|firmware)$/ {bad=1} seen[$1]++ {bad=1} END {if(bad || seen["family"]!=1 || seen["firmware"]!=1)exit 1}' "$installed" || return 1
  family="$(manifest_value "$installed" family)"
  label="$(dtbo_family_label "$family")"
  [ "$label" != UNKNOWN ] && [ "$(manifest_value "$installed" firmware)" = "$label" ] || return 1
  printf '%s\n' "$family"
)

# Same generation: match the installed set or the active slot's registered
# Full set. A PPS endpoint, damaged set or ambiguous manifest cannot qualify.
full_stock_owner() (
  slot="$1"; current="$2"
  manifest="$(dynamic_manifest_for_slot "$slot")" && is_sha256 "$current" || return 1
  if [ -e "$manifest" ] || [ -L "$manifest" ]; then
    [ -f "$manifest" ] && [ ! -L "$manifest" ] && dynamic_manifest_valid "$slot" || return 1
    [ "$(manifest_value "$manifest" mode)" = full ] && [ "$(manifest_value "$manifest" stock_sha)" = "$current" ] || return 1
    echo dynamic
  else
    family="$(static_install_family)" || return 1
    [ "$(stock_sha_for_family "$family")" = "$current" ] && echo "$family"
  fi
)

full_stock_patch_allowed() (
  owner="$(full_stock_owner "$1" "$2")" || return 1
  case "$owner" in dynamic) dynamic_assets_valid "$1" full ;; *) bundled_family_assets_valid "$owner" ;; esac
)

# Explicit mode selection is necessary but never sufficient for a PPS write:
# the install record, slot, image hashes, AVB and rollback still need validation.
static_choice_path() (
  case "$1" in _a|_b) printf '%s/full-choice%s\n' "$STATE_DIR" "$1" ;; *) return 1 ;; esac
)

static_choice_matches() (
  file="$(static_choice_path "$1")" && is_sha256 "$2" || return 1
  [ ! -L "$file" ] && [ -f "$file" ] && [ "$(file_size_bytes "$file")" = 65 ] && [ "$(cat "$file")" = "$2" ]
)

static_mode_selected() (
  slot="$1"; family="$2"
  stock="$(stock_sha_for_family "$family")" || return 1
  static_choice_matches "$slot" "$stock" && [ "$(full_stock_owner "$slot" "$stock")" = "$family" ]
)

full_patch_transition() (
  if full_stock_patch_allowed "$1" "$2"; then echo full_stock
  elif ota_patch_transition_allowed "$1" "$2"; then echo ota
  else return 1; fi
)

# OTA is a separate transition to a different, exact stock generation.
ota_patch_transition_allowed() (
  slot="$1"; current="$2"
  case "$slot" in _a|_b) ;; *) return 1 ;; esac
  is_sha256 "$current" || return 1
  [ "$(detect_profile_for_hash "$current" 2>/dev/null)" = "stock" ] || return 1
  family="$(dtbo_family_for_hash "$current" 2>/dev/null)" || return 1
  installed="$MODDIR/installed_images.conf"
  manifest="$(dynamic_manifest_for_slot "$slot")" || return 1
  if [ -e "$installed" ] || [ -L "$installed" ]; then
    old_family="$(static_install_family)" || return 1
    [ "$old_family" != "$family" ] || return 1
  else
    [ -f "$manifest" ] && [ ! -L "$manifest" ] || return 1
    [ "$(dynamic_mode_for_slot "$slot")" = patch ] || return 1
    dynamic_profile_for_hash "$slot" "$current" >/dev/null && return 1
    dynamic_stock_asset_valid "$slot" || return 1
    for profile in stock pps33 pps55; do
      image="$(profile_image_for_family "$family" "$profile")" || return 1
      [ ! -e "$image" ] && [ ! -L "$image" ] || return 1
    done
  fi
  bundled_family_assets_valid "$family" && return 1
  if [ -e "$manifest" ] || [ -L "$manifest" ]; then
    [ ! -L "$manifest" ] || return 1
    dynamic_manifest_valid "$slot" || return 1
    [ "$(manifest_value "$manifest" stock_sha)" != "$current" ] || return 1
  fi
  return 0
)
