#!/system/bin/sh
# PJX110-PPS-KSU: On-demand GitHub DTBO image-set download with mirror fallback,
# strict 64-hex SHA-256 pinning, AVB footer and structural profile verification.
[ -n "${_PPS_LIB_DTBO_DOWNLOAD_LOADED:-}" ] && return 0
_PPS_LIB_DTBO_DOWNLOAD_LOADED=1

DTBO_GITHUB_REPO="${PPS_DTBO_GITHUB_REPO:-qimaoww/PJX110-PPS-KSU}"
DTBO_RELEASE_TAG="${PPS_DTBO_RELEASE_TAG:-dtbo-images}"
DTBO_DEFAULT_MIRRORS="https://gh-proxy.org/ https://hk.gh-proxy.com/ https://ghproxy.net/"

dtbo_zip_magic_ok() (
  file="$1"
  [ -f "$file" ] && [ -s "$file" ] || return 1
  magic="$(od -An -tx1 -N4 "$file" 2>/dev/null | tr -d ' \r\n' | tr '[:upper:]' '[:lower:]')"
  [ "$magic" = "504b0304" ]
)

dtbo_unzip_entry() (
  archive="$1"; member="$2"; dest="$3"
  if command -v unzip >/dev/null 2>&1; then
    unzip -p "$archive" "$member" > "$dest" 2>/dev/null && return 0
  fi
  for bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    if [ -x "$bb" ]; then
      "$bb" unzip -p "$archive" "$member" > "$dest" 2>/dev/null && return 0
    fi
  done
  return 1
)

dtbo_http_fetch() (
  url="$1"; dest="$2"
  ct="${PPS_DTBO_CONNECT_TIMEOUT:-5}"
  mt="${PPS_DTBO_MAX_TIME:-18}"
  rm -f "$dest"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout "$ct" --max-time "$mt" -A "PJX110-PPS-KSU/1.3" -o "$dest" "$url" >/dev/null 2>&1 &&
      [ -s "$dest" ] && return 0
    rm -f "$dest"
  fi
  for bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    if [ -x "$bb" ]; then
      "$bb" wget -q -T "$mt" -O "$dest" "$url" >/dev/null 2>&1 &&
        [ -s "$dest" ] && return 0
      rm -f "$dest"
    fi
  done
  if command -v wget >/dev/null 2>&1; then
    wget -q -T "$mt" -O "$dest" "$url" >/dev/null 2>&1 &&
      [ -s "$dest" ] && return 0
    rm -f "$dest"
  fi
  return 1
)

dtbo_archive_urls_for_family() (
  family="$1"
  file="dtbo_${family}.zip"
  if [ -n "${PPS_DTBO_DOWNLOAD_BASE_URL:-}" ]; then
    base="${PPS_DTBO_DOWNLOAD_BASE_URL%/}"
    printf '%s/%s\n' "$base" "$file"
    return 0
  fi
  official="https://github.com/${DTBO_GITHUB_REPO}/releases/download/${DTBO_RELEASE_TAG}/${file}"
  printf '%s\n' "$official"
  mirrors="${PPS_DTBO_MIRRORS-$DTBO_DEFAULT_MIRRORS}"
  [ "$mirrors" = "none" ] && return 0
  for prefix in $mirrors; do
    [ -n "$prefix" ] || continue
    case "$prefix" in
      */) printf '%s%s\n' "$prefix" "$official" ;;
      *)  printf '%s/%s\n' "$prefix" "$official" ;;
    esac
  done
)

dtbo_verify_extracted_triplet() (
  family="$1"; archive="$2"; stage="$3"
  dtbo_zip_magic_ok "$archive" || return 1
  for profile in stock pps33 pps55; do
    dest="$stage/dtbo_${family}_${profile}.img"
    expected="$(profile_sha_for_family "$family" "$profile")" || return 1
    rm -f "$dest"
    dtbo_unzip_entry "$archive" "${profile}.img" "$dest" || return 1
    [ "$(hash_file "$dest" 2>/dev/null)" = "$expected" ] || return 1
    dtbo_avb_footer_valid "$dest" || return 1
    if runtime_patch_assets_compatible; then
      verify_dtbo_profile "$dest" "$profile" || return 1
    fi
    chmod 0600 "$dest" 2>/dev/null || true
  done
)

dtbo_commit_static_triplet() (
  family="$1"; stage="$2"
  label="$(dtbo_family_label "$family")"
  [ "$label" != "UNKNOWN" ] || return 1
  target_dir="$(static_images_dir)" || return 1
  [ ! -L "$target_dir" ] || return 1
  mkdir -p "$target_dir" || return 1
  chmod 0700 "$target_dir" 2>/dev/null || true

  for profile in stock pps33 pps55; do
    src="$stage/dtbo_${family}_${profile}.img"
    expected="$(profile_sha_for_family "$family" "$profile")" || return 1
    dst="$target_dir/dtbo_${family}_${profile}.img"
    tmp="$target_dir/.dtbo_${family}_${profile}.img.tmp.$$"
    [ ! -L "$dst" ] && [ ! -b "$dst" ] && [ ! -e "$tmp" ] || return 1
    mv -f "$src" "$tmp" || return 1
    chmod 0600 "$tmp" 2>/dev/null || true
    [ "$(hash_file "$tmp" 2>/dev/null)" = "$expected" ] || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$dst" || { rm -f "$tmp"; return 1; }
  done

  conf="$(static_state_install_conf)" || return 1
  [ ! -L "$conf" ] || return 1
  conf_tmp="$STATE_DIR/.installed_images.conf.tmp.$$"
  printf 'family=%s\nfirmware=%s\n' "$family" "$label" > "$conf_tmp" || { rm -f "$conf_tmp"; return 1; }
  chmod 0600 "$conf_tmp" 2>/dev/null || true
  mv -f "$conf_tmp" "$conf" || { rm -f "$conf_tmp"; return 1; }

  # Remove stale images belonging to other firmware families after new set is verified.
  for old in "$target_dir"/dtbo_*.img; do
    [ -e "$old" ] || continue
    case "${old##*/}" in
      "dtbo_${family}_stock.img"|"dtbo_${family}_pps33.img"|"dtbo_${family}_pps55.img") ;;
      *) rm -f "$old" 2>/dev/null || true ;;
    esac
  done
  sync || true
)

# Download (or extract from local override archive dir) and strictly verify a
# firmware family's 3 DTBO images into persistent $STATE_DIR/images/.
# Caller MUST hold toggle.lock.
download_family_images() (
  family="$1"
  label="$(dtbo_family_label "$family")"
  [ "$label" != "UNKNOWN" ] || {
    echo "[!] 未知固件标识，拒绝下载 DTBO 镜像。"
    return 1
  }
  mkdir -p "$STATE_DIR" || return 1
  stage="$STATE_DIR/.dtbo-dl.$$"
  rm -rf "$stage" 2>/dev/null
  mkdir -p "$stage" || return 1
  chmod 0700 "$stage" 2>/dev/null || true
  trap 'rm -rf "$stage" 2>/dev/null' EXIT

  archive="$stage/dtbo_${family}.zip"
  verified_source=""

  if [ -n "${PPS_DTBO_ARCHIVE_DIR:-}" ]; then
    local_zip="${PPS_DTBO_ARCHIVE_DIR%/}/dtbo_${family}.zip"
    if [ -f "$local_zip" ] && cp -f "$local_zip" "$archive" 2>/dev/null; then
      if dtbo_verify_extracted_triplet "$family" "$archive" "$stage"; then
        verified_source="local:$local_zip"
      fi
    fi
  else
    urls="$(dtbo_archive_urls_for_family "$family")"
    idx=0
    for url in $urls; do
      idx=$((idx + 1))
      rm -f "$archive" "$stage"/dtbo_*.img
      if [ "$idx" -eq 1 ]; then
        echo "[*] 正在从 GitHub 下载 $label 镜像集（dtbo_${family}.zip）..."
      else
        echo "[*] 直连失败，尝试代理镜像 #$((idx - 1)) 下载 $label 镜像集..."
      fi
      if ! dtbo_http_fetch "$url" "$archive"; then
        echo "[!] 下载失败：$url"
        continue
      fi
      if dtbo_verify_extracted_triplet "$family" "$archive" "$stage"; then
        verified_source="$url"
        break
      fi
      echo "[!] 镜像 SHA256 或 AVB 校验未通过，丢弃该源：$url"
    done
  fi

  if [ -z "$verified_source" ]; then
    echo "[!] 无法从 GitHub 或镜像源获取并通过校验的 $label DTBO 镜像，请检查网络后重试。"
    return 1
  fi

  dtbo_commit_static_triplet "$family" "$stage" || {
    echo "[!] $label DTBO 镜像写入本地缓存失败。"
    return 1
  }
  echo "[+] 已下载并校验 $label 三档完整镜像（SHA256 + AVB 通过）。"
  return 0
)
