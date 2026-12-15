#!/bin/bash
set -euo pipefail

DEVICE="$1"
WORKSPACE="$2"
EXT4=${3:-false}
DFE=${4:-false}

RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'
NC='\033[0m'

IMG_DIR="${WORKSPACE}/${DEVICE}/images"
BOOT_LOCK_FLAGS="androidboot.flash.locked=1 androidboot.verifiedbootstate=green androidboot.vbmeta.device_state=locked"

echo -e "${YELLOW}- modifying Vendor (EXT4: ${EXT4}, DFE: ${DFE})${NC}"

# 1. Xóa bloatware trong vendor
unwanted_files=("voicecommand" "IFAAService" "MipayService" "SoterService" "TimeService")
dirs=("images/vendor/etc" "images/vendor/app")

for dir in "${dirs[@]}"; do
  for file in "${unwanted_files[@]}"; do
    while IFS= read -r -d '' appsuite; do
      if [ -n "$appsuite" ] && [ -d "$appsuite" ]; then
        echo -e "${YELLOW}- removing: $file from $dir${NC}"
        sudo rm -rf "$appsuite"
      fi
    done < <(find "${WORKSPACE}/${DEVICE}/${dir}/" -type d -name "*$file" -print0 2>/dev/null || true)
  done
done

# 2. Bổ sung 2 file sensormodule camera cho munch (POCO F4 / Redmi K40S)
if [[ "${DEVICE,,}" == munch* ]]; then
  MUNCH_CAM_SRC="${WORKSPACE}/Builder/devices/Munch/vendor/lib64/camera"
  MUNCH_CAM_DST="${IMG_DIR}/vendor/lib64/camera"
  munch_cam_bins=(
    "com.qti.sensormodule.munch_ofilm_imx582_wide.bin"
    "com.qti.sensormodule.munch_sunny_ov64b40_wide.bin"
  )

  echo -e "${YELLOW}- [munch] Adding camera sensor modules to vendor/lib64/camera${NC}"
  sudo mkdir -p "$MUNCH_CAM_DST"

  for bin_file in "${munch_cam_bins[@]}"; do
    src_path="${MUNCH_CAM_SRC}/${bin_file}"
    if [ -f "$src_path" ]; then
      sudo cp -f "$src_path" "${MUNCH_CAM_DST}/${bin_file}"
      sudo chmod 644 "${MUNCH_CAM_DST}/${bin_file}"
      echo -e "${GREEN}  + Added: ${bin_file}${NC}"
    else
      echo -e "${RED}  [WARN] Không tìm thấy file nguồn: ${src_path}${NC}"
    fi
  done
fi

# 3. Comment các dòng overlay (trừ camera/audio) trong fstab khi build EXT4
if [[ "$EXT4" == true ]]; then
  for fstab_file in "${IMG_DIR}/vendor/etc/"fstab.*; do
    [ -f "$fstab_file" ] || continue
    if [[ "$fstab_file" =~ charger_fw_fstab\.qti|charger_fstab\.qti|fstab\.enableswap ]]; then
      continue
    fi
    if [[ "$fstab_file" =~ fstab\.qcom|fstab\.qti|fstab\.default|fstab\.emmc|fstab\.mt[0-9]+ ]]; then
      echo -e "${YELLOW}- Patching overlay in ${fstab_file}${NC}"
      sudo python3 - "$fstab_file" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
out = []
changed = 0

for line in lines:
    stripped = line.lstrip()
    has_overlay = re.search(r"\boverlay\b", line, flags=re.IGNORECASE) is not None
    is_protected = re.search(r"(camera|audio)", line, flags=re.IGNORECASE) is not None
    already_commented = stripped.startswith("#")

    if has_overlay and not is_protected and not already_commented:
        indent = line[: len(line) - len(stripped)]
        out.append(f"{indent}#{stripped}")
        changed += 1
    else:
        out.append(line)

path.write_text("\n".join(out) + ("\n" if lines else ""), encoding="utf-8")
print(f"  -> Commented {changed} overlay line(s) in {path.name}")
PY
      echo -e "${GREEN}${fstab_file} patched${NC}"
    fi
  done
fi

# --- Hàm gỡ bỏ AVB (và giải mã DFE nếu bật) trong một file fstab ---
patch_fstab_avb_dfe() {
  local fstab="$1"
  local label="$2"

  echo "Processing: ${label}"

  # Nếu bật DFE: chuyển đổi fileencryption thành fileencryptable
  if [[ "$DFE" == true ]] && grep -q 'fileencryption' "$fstab"; then
    sudo sed -i 's/fileencryption/fileencryptable/g' "$fstab"
    echo " -> [DFE] Replaced 'fileencryption' with 'fileencryptable'"
  fi

  # Gỡ các cờ AVB phức tạp
  sudo sed -i -E 's/,avb_keys=[^, \t]*//g' "$fstab"
  sudo sed -i -E 's/,avb=vbmeta[^, \t]*//g' "$fstab"
  sudo sed -i -E 's/,avb=[^, \t]*//g' "$fstab"

  # Gỡ các cờ avb độc lập
  sudo sed -i -E 's/,avb//g' "$fstab"
  sudo sed -i -E 's/avb,//g' "$fstab"

  # Dọn dẹp dấu phẩy và khoảng trắng dư thừa
  sudo sed -i 's/,,*/,/g' "$fstab"
  sudo sed -i 's/, / /g' "$fstab"
  sudo sed -i 's/ ,/ /g' "$fstab"
  sudo sed -i -E 's/,[ \t]*$//g' "$fstab"

  sudo chmod 644 "$fstab"
  echo " -> Removed AVB flags successfully"
}

# --- Hàm patch cmdline trong vendor_boot header sang LOCKED/GREEN ---
patch_vendor_boot_header() {
  local header_file="$1"
  [ -f "$header_file" ] || return 1

  echo -e "${BLUE}>>> Patching vendor_boot header: ${header_file}${NC}"

  # 1. Dọn dẹp cờ cũ nếu đã từng patch trước đó
  sudo sed -i -E 's/androidboot\.flash\.locked=[^ ]* *//g' "$header_file"
  sudo sed -i -E 's/androidboot\.verifiedbootstate=[^ ]* *//g' "$header_file"
  sudo sed -i -E 's/androidboot\.vbmeta\.device_state=[^ ]* *//g' "$header_file"

  # 2. Chèn cờ LOCKED/GREEN trước bootconfig (nếu có) hoặc ngay sau cmdline=
  if grep -q "^cmdline=.*bootconfig" "$header_file"; then
    sudo sed -i -E "/^cmdline=/ s/bootconfig/${BOOT_LOCK_FLAGS} bootconfig/" "$header_file"
  elif grep -q "^cmdline=." "$header_file"; then
    sudo sed -i "s|^cmdline=|cmdline=${BOOT_LOCK_FLAGS} |" "$header_file"
  elif grep -q "^cmdline=$" "$header_file"; then
    sudo sed -i "s|^cmdline=$|cmdline=${BOOT_LOCK_FLAGS}|" "$header_file"
  else
    echo "cmdline=${BOOT_LOCK_FLAGS}" | sudo tee -a "$header_file" >/dev/null
  fi

  # 3. Dọn dẹp dòng trống thừa
  sudo sed -i '/^[[:space:]]*$/d' "$header_file"
  sudo chmod 644 "$header_file"

  echo ">>> Dòng cmdline sau khi patch:"
  grep "^cmdline=" "$header_file" || true
  echo -e "${GREEN}- Hoàn tất: Trạng thái Boot đã được chuyển sang LOCKED/GREEN.${NC}"
}

get_magiskboot() {
  if [ -x "${WORKSPACE}/tools/magiskboot" ]; then
    echo "${WORKSPACE}/tools/magiskboot"
    return 0
  elif command -v magiskboot >/dev/null 2>&1; then
    command -v magiskboot
    return 0
  fi

  local tmp_mb="/tmp/magiskboot"
  if [ -x "$tmp_mb" ]; then
    echo "$tmp_mb"
    return 0
  fi

  # Lấy tag bản Magisk mới nhất qua redirect (tránh rate-limit GitHub API)
  local latest_tag apk_url=""
  latest_tag=$(curl -fsSLI -o /dev/null -w '%{url_effective}' https://github.com/topjohnwu/Magisk/releases/latest 2>/dev/null | awk -F'/tag/' '{print $2}' || true)
  if [ -n "$latest_tag" ]; then
    apk_url="https://github.com/topjohnwu/Magisk/releases/download/${latest_tag}/Magisk-${latest_tag}.apk"
  else
    apk_url=$(curl -sL https://api.github.com/repos/topjohnwu/Magisk/releases/latest \
      | jq -r '.assets[] | select(.name | test("^Magisk-v.*\\.apk$")) | .browser_download_url' \
      | head -n 1 || true)
  fi

  if [ -n "$apk_url" ] && [ "$apk_url" != "null" ]; then
    if curl -fsSL "$apk_url" -o /tmp/magisk_latest.apk; then
      unzip -p /tmp/magisk_latest.apk "lib/x86_64/libmagiskboot.so" > "$tmp_mb" 2>/dev/null || true
      rm -f /tmp/magisk_latest.apk
      if [ -s "$tmp_mb" ]; then
        chmod +x "$tmp_mb"
        echo "$tmp_mb"
        return 0
      fi
    fi
  fi
  return 1
}

# 4. PHẦN 1 & 2: Gỡ AVB (+ DFE nếu bật) trên fstab & Patch cmdline vendor_boot sang LOCKED/GREEN
echo -e "${YELLOW}>>> [1/2] Processing FSTAB files (AVB strip | DFE=${DFE})...${NC}"
FOUND_FSTAB=false

TARGET_DIRS=(
  "${IMG_DIR}/vendor/etc"
  "${IMG_DIR}/vendor_boot/ramdisk/first_stage_ramdisk"
  "${IMG_DIR}/vendor_boot/ramdisk/first_stage_ramdisk/system/etc"
)

for dir in "${TARGET_DIRS[@]}"; do
  if [ -d "$dir" ]; then
    for fstab in "$dir"/fstab.*; do
      [ -f "$fstab" ] || continue
      [[ "$(basename "$fstab")" == "fstab.enableswap" ]] && continue
      FOUND_FSTAB=true
      patch_fstab_avb_dfe "$fstab" "$(basename "$dir")/$(basename "$fstab")"
    done
  fi
done

echo -e "${YELLOW}>>> [2/2] Processing vendor_boot (Ramdisk FSTAB + Header LOCKED/GREEN)...${NC}"

if [ -d "${IMG_DIR}/vendor_boot" ] && [ -f "${IMG_DIR}/vendor_boot/header" ]; then
  # Trường hợp vendor_boot đã được giải nén sẵn thành thư mục
  patch_vendor_boot_header "${IMG_DIR}/vendor_boot/header"
elif [ -f "${IMG_DIR}/vendor_boot.img" ]; then
  # Trường hợp vendor_boot đang ở dạng ảnh .img -> tự unpack bằng magiskboot -h để lấy cả header và ramdisk
  if MAGISKBOOT=$(get_magiskboot); then
    echo -e "${BLUE}- Unpacking vendor_boot.img using $(basename "$MAGISKBOOT")...${NC}"
    VB_WORK="/tmp/patch_vendor_boot"
    sudo rm -rf "$VB_WORK"
    mkdir -p "$VB_WORK"

    if (cd "$VB_WORK" && sudo "$MAGISKBOOT" unpack -h "${IMG_DIR}/vendor_boot.img" >/dev/null 2>&1); then
      vb_modified=false

      # 4.1. Patch fstab.* bên trong tất cả ramdisk .cpio (hỗ trợ cả vendor_boot v3 & v4)
      while IFS= read -r -d '' cpio_file; do
        mapfile -t fstab_entries < <(
          cpio -t < "$cpio_file" 2>/dev/null \
            | sed 's|^\./||; s|^/||' \
            | grep -E '(^|/)fstab\.[^/]+$' \
            | grep -vE '(^|/)fstab\.enableswap$' || true
        )
        for entry in "${fstab_entries[@]}"; do
          [ -n "$entry" ] || continue
          tmp_fstab="${VB_WORK}/tmp_fstab"
          rm -f "$tmp_fstab"
          if sudo "$MAGISKBOOT" cpio "$cpio_file" "extract ${entry} ${tmp_fstab}" >/dev/null 2>&1 && [ -f "$tmp_fstab" ]; then
            FOUND_FSTAB=true
            vb_modified=true
            patch_fstab_avb_dfe "$tmp_fstab" "vendor_boot:$(basename "$cpio_file"):${entry}"
            sudo "$MAGISKBOOT" cpio "$cpio_file" "add 0644 ${entry} ${tmp_fstab}" >/dev/null 2>&1
          fi
        done
      done < <(find "$VB_WORK" -type f -name "*.cpio" -print0)

      # 4.2. Patch cmdline trong header của vendor_boot
      if [ -f "${VB_WORK}/header" ]; then
        patch_vendor_boot_header "${VB_WORK}/header"
        vb_modified=true
      else
        echo -e "${YELLOW}[WARN] Không tìm thấy file header sau khi unpack vendor_boot.img!${NC}"
      fi

      # 4.3. Repack lại vendor_boot.img
      if [ "$vb_modified" == true ]; then
        if (cd "$VB_WORK" && sudo "$MAGISKBOOT" repack "${IMG_DIR}/vendor_boot.img" "${VB_WORK}/new_vendor_boot.img" >/dev/null 2>&1) && [ -s "${VB_WORK}/new_vendor_boot.img" ]; then
          sudo mv -f "${VB_WORK}/new_vendor_boot.img" "${IMG_DIR}/vendor_boot.img"
          echo -e "${GREEN}- Repacked vendor_boot.img successfully${NC}"
        else
          echo -e "${RED}[ERROR] Không thể repack vendor_boot.img!${NC}"
          sudo rm -rf "$VB_WORK"
          exit 1
        fi
      fi
    else
      echo -e "${YELLOW}[WARN] Không thể unpack vendor_boot.img, giữ nguyên ảnh gốc${NC}"
    fi
    sudo rm -rf "$VB_WORK"
  else
    echo -e "${YELLOW}[WARN] Không tải được magiskboot, bỏ qua patch vendor_boot.img${NC}"
  fi
else
  echo -e "${YELLOW}[WARN] Không tìm thấy vendor_boot.img cho thiết bị này, bỏ qua patch vendor_boot.${NC}"
fi

if [ "$FOUND_FSTAB" = false ]; then
  echo -e "${YELLOW}Warning: No fstab.* files found in specified directories${NC}"
else
  echo -e "${GREEN}- Hoàn tất: Đã gỡ sạch AVB khỏi fstab.${NC}"
fi

echo -e "${BLUE}- modified vendor${NC}"
