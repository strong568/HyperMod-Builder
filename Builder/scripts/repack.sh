#!/bin/bash
set -euo pipefail

DEVICE="$1"
WORKSPACE="$2"
EXT4=${3:-false}
ROM_URL=${4:-""}
DFE=${5:-false}

RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'
NC='\033[0m'

sudo chmod +x "${WORKSPACE}/tools/"*
echo -e "${YELLOW}- Repacking images (EXT4: ${EXT4}, DFE: ${DFE})${NC}"

IMG_DIR="${WORKSPACE}/${DEVICE}/images"
PAYLOAD_JSON="${WORKSPACE}/payload_info.json"
PAYLOAD_SCRIPT="${WORKSPACE}/Builder/scripts/payload_info.py"

# Nếu workflow chưa tạo sẵn payload_info.json, tự đọc từ payload.bin cục bộ hoặc ROM_URL
if [ ! -s "$PAYLOAD_JSON" ] && [ -f "$PAYLOAD_SCRIPT" ]; then
    if [ -f "${WORKSPACE}/${DEVICE}/payload.bin" ]; then
        echo -e "${BLUE}- Reading super metadata from local payload.bin${NC}"
        python3 "$PAYLOAD_SCRIPT" "${WORKSPACE}/${DEVICE}/payload.bin" --json-out "$PAYLOAD_JSON" || true
    elif [ -n "$ROM_URL" ]; then
        echo -e "${BLUE}- Reading super metadata from ROM URL${NC}"
        python3 "$PAYLOAD_SCRIPT" "$ROM_URL" --json-out "$PAYLOAD_JSON" || true
    fi
fi

# Ghi danh sách thiết bị tương thích
touch "${WORKSPACE}/compatible_list.txt"
for device_code in "${IMG_DIR}/product/etc/device_features/"*.xml; do
    if [ -f "$device_code" ]; then
        basename "$device_code" .xml >> "${WORKSPACE}/compatible_list.txt"
    fi
done

mkdir -p "${IMG_DIR}/config"

# Tạo mke2fs.conf chuẩn Android nếu build ext4
ANDROID_MKE2FS_CONF="/tmp/android_mke2fs.conf"
if [[ "$EXT4" == true ]]; then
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
fi

repack_dir_to_img() {
    local part="$1"
    touch "${IMG_DIR}/config/${part}_fs_config" "${IMG_DIR}/config/${part}_file_contexts"
    sudo python3 "${WORKSPACE}/tools/fspatch.py" "${IMG_DIR}/${part}" "${IMG_DIR}/config/${part}_fs_config"
    sudo python3 "${WORKSPACE}/tools/contextpatch.py" "${IMG_DIR}/${part}" "${IMG_DIR}/config/${part}_file_contexts"

    if [[ "$EXT4" == true ]]; then
        local orig_bytes size_bytes blocks inodes
        orig_bytes=$(sudo du -sb "${IMG_DIR}/${part}" | awk '{print $1}')
        if [ "$orig_bytes" -lt 33554432 ]; then
            size_bytes=$(( orig_bytes + 16777216 ))
        elif [ "$orig_bytes" -lt 104857600 ]; then
            size_bytes=$(( orig_bytes * 150 / 100 ))
        elif [ "$orig_bytes" -lt 1073741824 ]; then
            size_bytes=$(( orig_bytes * 115 / 100 ))
        else
            size_bytes=$(( orig_bytes * 110 / 100 ))
        fi

        blocks=$(( (size_bytes + 4095) / 4096 ))
        inodes=$(( $(sudo wc -l < "${IMG_DIR}/config/${part}_fs_config") + 256 ))

        echo -e "${GREEN}- Creating ${part}.img in ext4 format (${blocks} blocks, ${inodes} inodes)${NC}"
        sudo env MKE2FS_CONFIG="$ANDROID_MKE2FS_CONF" "${WORKSPACE}/tools/mke2fs" \
            -O ^has_journal -L "$part" -I 256 -N "$inodes" -M "/$part" -m 0 -t ext4 -b 4096 \
            "${IMG_DIR}/${part}.img" "$blocks"
        sudo "${WORKSPACE}/tools/e2fsdroid" -e -T 1230768000 \
            -C "${IMG_DIR}/config/${part}_fs_config" \
            -S "${IMG_DIR}/config/${part}_file_contexts" \
            -f "${IMG_DIR}/${part}" -a "/$part" "${IMG_DIR}/${part}.img"
        sudo resize2fs -f -M "${IMG_DIR}/${part}.img" || true
    else
        echo -e "${GREEN}- Creating ${part}.img in erofs format${NC}"
        sudo "${WORKSPACE}/tools/mkfs.erofs" --quiet -zlz4hc,9 -T 1230768000 \
            --mount-point "/${part}" \
            --fs-config-file "${IMG_DIR}/config/${part}_fs_config" \
            --file-contexts "${IMG_DIR}/config/${part}_file_contexts" \
            "${IMG_DIR}/${part}.img" "${IMG_DIR}/${part}"
    fi
    sudo rm -rf "${IMG_DIR}/${part}"
}

ensure_raw_img() {
    local img="$1"
    local magic
    magic=$(od -An -tx1 -N4 "$img" 2>/dev/null | tr -d ' \n')
    if [[ "$magic" == "3aff26ed" ]]; then
        echo -e "${YELLOW}- Converting sparse image $(basename "$img") to raw${NC}"
        sudo simg2img "$img" "${img}.raw"
        sudo mv -f "${img}.raw" "$img"
    fi
}

# Thuộc tính phân vùng trong super: ext4 RW dùng none, erofs dùng readonly
part_attr="readonly"
if [[ "$EXT4" == true ]]; then
    part_attr="none"
fi

super_partition=()
lpargs=()

if [ -s "$PAYLOAD_JSON" ] && jq -e '.device_size > 0 and (.groups | length) > 0' "$PAYLOAD_JSON" >/dev/null 2>&1; then
    arch=$(jq -r '.architecture' "$PAYLOAD_JSON")
    is_vab=$(jq -r '.is_vab' "$PAYLOAD_JSON")
    block_size=$(jq -r '.block_size // 4096' "$PAYLOAD_JSON")
    device_size=$(jq -r '.device_size' "$PAYLOAD_JSON")
    group_count=$(jq -r '.groups | length' "$PAYLOAD_JSON")

    echo -e "${GREEN}- Loaded super layout from payload.bin:${NC}"
    echo -e "  Architecture : ${arch} (is_vab=${is_vab})"
    echo -e "  Super Size   : ${device_size} bytes ($(( device_size / 1048576 )) MiB)"
    echo -e "  Block Size   : ${block_size}"

    # Repack tất cả các phân vùng thuộc payload.bin đang ở dạng thư mục
    mapfile -t all_payload_parts < <(jq -r '.groups[].partitions[]' "$PAYLOAD_JSON")
    for pname in "${all_payload_parts[@]}"; do
        if [ -d "${IMG_DIR}/${pname}" ]; then
            repack_dir_to_img "$pname"
        fi
    done

    lpargs=(
        --metadata-size 65536
        --super-name super
        --block-size "$block_size"
        --metadata-slots 3
        --device "super:${device_size}"
    )
    if [[ "$is_vab" == "true" ]]; then
        lpargs+=(--virtual-ab)
    fi
    lpargs+=(--sparse)

    total_aligned_all=0
    for (( g_idx=0; g_idx<group_count; g_idx++ )); do
        g_name=$(jq -r ".groups[$g_idx].name" "$PAYLOAD_JSON")
        g_max_size=$(jq -r ".groups[$g_idx].size" "$PAYLOAD_JSON")
        mapfile -t g_parts < <(jq -r ".groups[$g_idx].partitions[]" "$PAYLOAD_JSON")
        if [ "${#g_parts[@]}" -eq 0 ]; then
            continue
        fi

        g_actual_total=0
        g_valid_parts=()
        for pname in "${g_parts[@]}"; do
            if [ -f "${IMG_DIR}/${pname}.img" ]; then
                ensure_raw_img "${IMG_DIR}/${pname}.img"
                psize=$(stat -c%s "${IMG_DIR}/${pname}.img")
                g_actual_total=$(( g_actual_total + psize ))
                aligned_p=$(( ((psize + 1048575) / 1048576) * 1048576 ))
                total_aligned_all=$(( total_aligned_all + aligned_p ))
                g_valid_parts+=("$pname")
                super_partition+=("$pname")
            else
                echo -e "${YELLOW}[WARN] Phân vùng '${pname}' có trong payload.bin nhưng không thấy ${pname}.img (bỏ qua)${NC}"
            fi
        done

        if [[ "$is_vab" == "true" ]]; then
            max_allowed_in_super=$(( device_size - 4194304 ))
        else
            max_allowed_in_super=$(( (device_size / 2) - 4194304 ))
        fi

        if [ "$g_max_size" -le 0 ] || [ "$g_max_size" -gt "$max_allowed_in_super" ]; then
            g_max_size="$max_allowed_in_super"
        fi

        if [ "$g_actual_total" -gt "$g_max_size" ]; then
            if [ "$g_actual_total" -le "$max_allowed_in_super" ]; then
                g_max_size=$(( ((g_actual_total + 4194304 + block_size - 1) / block_size) * block_size ))
                if [ "$g_max_size" -gt "$max_allowed_in_super" ]; then
                    g_max_size="$max_allowed_in_super"
                fi
            else
                overflow_mb=$(( (g_actual_total - max_allowed_in_super + 1048575) / 1048576 ))
                echo -e "${RED}[ERROR] Nhóm '${g_name}': tổng phân vùng (${g_actual_total} bytes) vượt giới hạn super vật lý (${max_allowed_in_super} bytes) ~${overflow_mb} MiB!${NC}"
                echo -e "${RED}        Hãy chuyển về erofs (ext4=false) hoặc xóa thêm app thừa.${NC}"
                exit 1
            fi
        fi

        echo -e "${BLUE}- Group '${g_name}': used $(( g_actual_total / 1048576 )) MiB / max $(( g_max_size / 1048576 )) MiB | parts: ${g_valid_parts[*]}${NC}"

        if [[ "$is_vab" == "true" ]]; then
            lpargs+=(
                --group "${g_name}_a:${g_max_size}"
                --group "${g_name}_b:0"
            )
        else
            lpargs+=(
                --group "${g_name}_a:${g_max_size}"
                --group "${g_name}_b:${g_max_size}"
            )
        fi

        for pname in "${g_valid_parts[@]}"; do
            psize=$(stat -c%s "${IMG_DIR}/${pname}.img")
            lpargs+=(
                --partition "${pname}_a:${part_attr}:${psize}:${g_name}_a"
                --image "${pname}_a=${IMG_DIR}/${pname}.img"
                --partition "${pname}_b:${part_attr}:0:${g_name}_b"
            )
        done
    done

    if [ $(( total_aligned_all + 2097152 )) -gt "$device_size" ]; then
        echo -e "${RED}[ERROR] Tổng dung lượng căn chỉnh 1MiB (${total_aligned_all} bytes) + metadata vượt quá super (${device_size} bytes)!${NC}"
        exit 1
    fi
else
    echo -e "${YELLOW}[WARN] Không đọc được payload_info.json, dùng chế độ fallback theo fstab${NC}"

    if [ -f "${IMG_DIR}/vendor/etc/fstab.qcom" ]; then
        group_name="qti_dynamic_partitions"
        fstab_file="${IMG_DIR}/vendor/etc/fstab.qcom"
    elif [ -f "${IMG_DIR}/vendor/etc/fstab.emmc" ]; then
        group_name="main"
        fstab_file="${IMG_DIR}/vendor/etc/fstab.emmc"
    else
        fstab_file=$(find "${IMG_DIR}/vendor/etc" -maxdepth 1 -type f -name "fstab.*" | head -n 1)
        group_name="qti_dynamic_partitions"
    fi

    raw_parts=$(grep -E "^[a-zA-Z0-9_]+" "$fstab_file" | awk '{print $1}' | grep -vE '^(overlay|none|tmpfs|zram)' | sort -u)

    for pname in product system system_ext vendor mi_ext; do
        if [ -d "${IMG_DIR}/${pname}" ]; then
            repack_dir_to_img "$pname"
        fi
    done

    if [ -f "${IMG_DIR}/mi_ext.img" ] && ! echo "$raw_parts" | grep -qx "mi_ext"; then
        raw_parts="${raw_parts}"$'\n'"mi_ext"
    fi

    total_size=0
    block_size=4096
    declare -A part_sizes
    for pname in $raw_parts; do
        if [ -f "${IMG_DIR}/${pname}.img" ]; then
            ensure_raw_img "${IMG_DIR}/${pname}.img"
            psize=$(stat -c%s "${IMG_DIR}/${pname}.img")
            part_sizes["$pname"]="$psize"
            total_size=$(( total_size + psize ))
            super_partition+=("$pname")
        fi
    done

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
            --partition "${pname}_a:${part_attr}:${part_sizes[$pname]}:${group_name}_a"
            --image "${pname}_a=${IMG_DIR}/${pname}.img"
            --partition "${pname}_b:${part_attr}:0:${group_name}_b"
        )
    done
fi

if [ "${#super_partition[@]}" -eq 0 ]; then
    echo -e "${RED}[ERROR] Không có phân vùng nào để tạo super.img!${NC}"
    ls -lh "${IMG_DIR}"
    exit 1
fi
echo "Super partitions: ${super_partition[*]}"

sudo "${WORKSPACE}/tools/lpmake" "${lpargs[@]}" --output "${IMG_DIR}/super.img"

if [ ! -s "${IMG_DIR}/super.img" ]; then
    echo -e "${RED}[ERROR] lpmake không tạo được super.img!${NC}"
    exit 1
fi
ls -lh "${IMG_DIR}/super.img"

for pname in "${super_partition[@]}"; do
    sudo rm -f "${IMG_DIR}/${pname}.img"
done

echo -e "${YELLOW}- Downloading and preparing ${DEVICE} fastboot working directory${NC}"
mkdir -p "${WORKSPACE}/zip/images"

LATEST_RELEASE_URL=$(curl -s https://api.github.com/repos/Jefino9488/Fastboot-Flasher/releases/latest | grep "browser_download_url.*zip" | cut -d '"' -f 4)
aria2c -x16 -j"$(nproc)" -U "Mozilla/5.0" -o "fastboot_flasher_latest.zip" "${LATEST_RELEASE_URL}"
unzip -q -o "fastboot_flasher_latest.zip" -d "${WORKSPACE}/zip"
rm -f "fastboot_flasher_latest.zip"

if [ -f "${WORKSPACE}/magisk/new-boot.img" ]; then
    mv -f "${WORKSPACE}/magisk/new-boot.img" "${IMG_DIR}/magisk_boot.img"
fi

if [[ "$DFE" == true ]]; then
    echo -e "${YELLOW}- [DFE] Bỏ qua Patching vbmeta (giữ nguyên vbmeta gốc)${NC}"
else
    echo -e "${YELLOW}- Patching vbmeta${NC}"
    for vb in vbmeta.img vbmeta_system.img vbmeta_vendor.img; do
        if [ -f "${IMG_DIR}/${vb}" ]; then
            sudo "${WORKSPACE}/tools/vbmeta-disable-verification" "${IMG_DIR}/${vb}"
        fi
    done
fi

mv -f "${WORKSPACE}/compatible_list.txt" "${WORKSPACE}/zip/compatible_list.txt"
sudo cp -f "${IMG_DIR}"/*.img "${WORKSPACE}/zip/images/"
ls -lh "${WORKSPACE}/zip/images/"

cd "${WORKSPACE}/zip"
echo -e "${YELLOW}- Zipping fastboot files${NC}"
7z a -tzip -mx=1 "${WORKSPACE}/zip/${DEVICE}_fastboot.zip" ./*
ls -lh "${WORKSPACE}/zip/${DEVICE}_fastboot.zip"
echo -e "${GREEN}- ${DEVICE}_fastboot.zip created successfully${NC}"
