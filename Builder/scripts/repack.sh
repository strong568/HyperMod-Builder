#!/bin/bash
set -euo pipefail

DEVICE="$1"
WORKSPACE="$2"
EXT4=${3:-false}

RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'

sudo chmod +x "${WORKSPACE}/tools/"*
echo -e "${YELLOW}- Repacking images"

IMG_DIR="${WORKSPACE}/${DEVICE}/images"

# Nhận diện Qualcomm / MediaTek theo fstab thực tế trong vendor/etc
if [ -f "${IMG_DIR}/vendor/etc/fstab.qcom" ]; then
    group_name="qti_dynamic_partitions"
    fstab_file="${IMG_DIR}/vendor/etc/fstab.qcom"
    echo -e "${GREEN}- Detected QUALCOMM (fstab.qcom)"
elif [ -f "${IMG_DIR}/vendor/etc/fstab.emmc" ]; then
    group_name="main"
    fstab_file="${IMG_DIR}/vendor/etc/fstab.emmc"
    echo -e "${GREEN}- Detected MEDIATEK (fstab.emmc)"
else
    fstab_file=$(find "${IMG_DIR}/vendor/etc" -maxdepth 1 -type f -name "fstab.*" | head -n 1)
    group_name="qti_dynamic_partitions"
    echo -e "${YELLOW}- Fallback fstab: ${fstab_file}"
fi

# Chỉ lấy các phân vùng động thực sự có trong fstab (loại bỏ overlay/none/tmpfs/zram)
raw_parts=$(grep -E "^[a-zA-Z0-9_]+" "$fstab_file" | awk '{print $1}' | grep -vE '^(overlay|none|tmpfs|zram)' | sort -u)

touch "${WORKSPACE}/compatible_list.txt"
for device_code in "${IMG_DIR}/product/etc/device_features/"*.xml; do
    [ -f "$device_code" ] && basename "$device_code" .xml >> "${WORKSPACE}/compatible_list.txt"
done

mkdir -p "${IMG_DIR}/config"

if [[ "$EXT4" == true ]]; then
    # Tạo file mke2fs.conf chuẩn Android (loại bỏ orphan_file và metadata_csum_seed của Ubuntu 24.04)
    ANDROID_MKE2FS_CONF="/tmp/android_mke2fs.conf"
    cat <<'EOF' > "$ANDROID_MKE2FS_CONF"
[defaults]
    base_features = sparse_super,large_file,filetype,resize_inode,dir_index,ext_attr
    default_mntopts = acl,user_xattr
    enable_periodic_fsck = 0
    blocksize = 4096
    inode_size = 256
    inode_ratio = 16384

[fs_types]
    ext4 = {
        features = has_journal,extent,huge_file,flex_bg,uninit_bg,dir_nlink,extra_isize
        inode_size = 256
    }
EOF

    for i in product system system_ext vendor; do
        [ -d "${IMG_DIR}/${i}" ] || { echo -e "${RED}[ERROR] Thiếu thư mục ${i}"; exit 1; }
        touch "${IMG_DIR}/config/${i}_fs_config" "${IMG_DIR}/config/${i}_file_contexts"
        sudo python3 "${WORKSPACE}/tools/fspatch.py" "${IMG_DIR}/${i}" "${IMG_DIR}/config/${i}_fs_config"
        sudo python3 "${WORKSPACE}/tools/contextpatch.py" "${IMG_DIR}/${i}" "${IMG_DIR}/config/${i}_file_contexts"

        orig_bytes=$(sudo du -sb "${IMG_DIR}/${i}" | awk '{print $1}')
        if [ "$orig_bytes" -lt 104857600 ]; then
            size_bytes=$(( orig_bytes * 150 / 100 ))
        elif [ "$orig_bytes" -lt 1073741824 ]; then
            size_bytes=$(( orig_bytes * 115 / 100 ))
        else
            size_bytes=$(( orig_bytes * 110 / 100 ))
        fi
        blocks=$(( (size_bytes + 4095) / 4096 ))
        inodes=$(( $(sudo wc -l < "${IMG_DIR}/config/${i}_fs_config") + 256 ))

        echo -e "${GREEN}- Creating ${i}.img in ext4 format (${blocks} blocks, ${inodes} inodes)"
        sudo env MKE2FS_CONFIG="$ANDROID_MKE2FS_CONF" "${WORKSPACE}/tools/mke2fs" \
            -O ^has_journal -L "$i" -I 256 -N "$inodes" -M "/$i" -m 0 -t ext4 -b 4096 \
            "${IMG_DIR}/${i}.img" "$blocks"
        sudo "${WORKSPACE}/tools/e2fsdroid" -e -T 1230768000 \
            -C "${IMG_DIR}/config/${i}_fs_config" \
            -S "${IMG_DIR}/config/${i}_file_contexts" \
            -f "${IMG_DIR}/${i}" -a "/$i" "${IMG_DIR}/${i}.img"
        sudo resize2fs -f -M "${IMG_DIR}/${i}.img" || true
        sudo rm -rf "${IMG_DIR}/${i}"
    done
else
    for partition in product system system_ext vendor; do
        [ -d "${IMG_DIR}/${partition}" ] || { echo -e "${RED}[ERROR] Thiếu thư mục ${partition}"; exit 1; }
        touch "${IMG_DIR}/config/${partition}_fs_config" "${IMG_DIR}/config/${partition}_file_contexts"
        sudo python3 "${WORKSPACE}/tools/fspatch.py" "${IMG_DIR}/${partition}" "${IMG_DIR}/config/${partition}_fs_config"
        sudo python3 "${WORKSPACE}/tools/contextpatch.py" "${IMG_DIR}/${partition}" "${IMG_DIR}/config/${partition}_file_contexts"
        echo -e "${GREEN}- Creating ${partition}.img in erofs format"
        sudo "${WORKSPACE}/tools/mkfs.erofs" --quiet -zlz4hc,9 -T 1230768000 \
            --mount-point "/${partition}" \
            --fs-config-file "${IMG_DIR}/config/${partition}_fs_config" \
            --file-contexts "${IMG_DIR}/config/${partition}_file_contexts" \
            "${IMG_DIR}/${partition}.img" "${IMG_DIR}/${partition}"
        sudo rm -rf "${IMG_DIR}/${partition}"
    done
fi

# Lọc các phân vùng thực tế có file .img tồn tại để gộp vào super.img
super_partition=()
for pname in $raw_parts; do
    if [ -f "${IMG_DIR}/${pname}.img" ]; then
        super_partition+=("$pname")
    fi
done

if [ "${#super_partition[@]}" -eq 0 ]; then
    echo -e "${RED}[ERROR] Không có phân vùng nào để tạo super.img!"
    ls -lh "${IMG_DIR}"
    exit 1
fi
echo "Super partitions: ${super_partition[*]}"

total_size=0
block_size=4096
declare -A part_sizes
for pname in "${super_partition[@]}"; do
    psize=$(stat -c%s "${IMG_DIR}/${pname}.img")
    part_sizes["$pname"]="$psize"
    total_size=$(( total_size + psize ))
done

# Căn chỉnh group_size và device_size (mặc định 8.5 GiB = 9126805504 cho munch/Qualcomm VAB)
group_size=$(( ((total_size + 4194304 + block_size - 1) / block_size) * block_size ))
device_size=9126805504
if [ $(( group_size + 4194304 )) -gt "$device_size" ]; then
    device_size=$(( ((group_size + 16777216 + 1048575) / 1048576) * 1048576 ))
fi

lpargs=(
    --metadata-size 65536
    --super-name super
    --block-size "$block_size"
    --metadata-slots 3
    --device "super:${device_size}"
    --group "${group_name}_a:${group_size}"
    --group "${group_name}_b:0"
    --virtual-ab
    --sparse
)

for pname in "${super_partition[@]}"; do
    lpargs+=(
        --partition "${pname}_a:readonly:${part_sizes[$pname]}:${group_name}_a"
        --image "${pname}_a=${IMG_DIR}/${pname}.img"
        --partition "${pname}_b:readonly:0:${group_name}_b"
    )
done

sudo "${WORKSPACE}/tools/lpmake" "${lpargs[@]}" --output "${IMG_DIR}/super.img"

if [ ! -s "${IMG_DIR}/super.img" ]; then
    echo -e "${RED}[ERROR] lpmake không tạo được super.img!"
    exit 1
fi
ls -lh "${IMG_DIR}/super.img"

for pname in "${super_partition[@]}"; do
    sudo rm -f "${IMG_DIR}/${pname}.img"
done

echo -e "${YELLOW}- Downloading and preparing ${DEVICE} fastboot working directory"
mkdir -p "${WORKSPACE}/zip/images"

LATEST_RELEASE_URL=$(curl -s https://api.github.com/repos/Jefino9488/Fastboot-Flasher/releases/latest | grep "browser_download_url.*zip" | cut -d '"' -f 4)
aria2c -x16 -j"$(nproc)" -U "Mozilla/5.0" -o "fastboot_flasher_latest.zip" "${LATEST_RELEASE_URL}"
unzip -q -o "fastboot_flasher_latest.zip" -d "${WORKSPACE}/zip"
rm -f "fastboot_flasher_latest.zip"

[ -f "${WORKSPACE}/magisk/new-boot.img" ] && mv -f "${WORKSPACE}/magisk/new-boot.img" "${IMG_DIR}/magisk_boot.img"

echo -e "${YELLOW}- Patching vbmeta"
for vb in vbmeta.img vbmeta_system.img vbmeta_vendor.img; do
    if [ -f "${IMG_DIR}/${vb}" ]; then
        sudo "${WORKSPACE}/tools/vbmeta-disable-verification" "${IMG_DIR}/${vb}"
    fi
done

mv -f "${WORKSPACE}/compatible_list.txt" "${WORKSPACE}/zip/compatible_list.txt"
sudo cp -f "${IMG_DIR}"/*.img "${WORKSPACE}/zip/images/"
ls -lh "${WORKSPACE}/zip/images/"

cd "${WORKSPACE}/zip"
echo -e "${YELLOW}- Zipping fastboot files"
7z a -tzip -mx=1 "${WORKSPACE}/zip/${DEVICE}_fastboot.zip" ./*
ls -lh "${WORKSPACE}/zip/${DEVICE}_fastboot.zip"
echo -e "${GREEN}- ${DEVICE}_fastboot.zip created successfully"
