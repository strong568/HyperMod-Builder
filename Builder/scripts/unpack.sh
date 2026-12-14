#!/bin/bash
set -euo pipefail

sudo apt-get install -y python3 aria2 e2fsprogs attr

URL="$1"
DEVICE="$2"
WORKSPACE="$3"

RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'

sudo chmod -R +rwx "${WORKSPACE}/tools"
sudo chmod +x "${WORKSPACE}/tools/payload-dumper-go"
sudo chmod +x "${WORKSPACE}/tools/extract.erofs"

echo -e "${BLUE}- Downloading package"
aria2c -x16 -j"$(nproc)" -U "Mozilla/5.0" -d "${WORKSPACE}" -o "recovery_rom.zip" "${URL}"

echo -e "${YELLOW}- extracting payload.bin"
7z x -y "${WORKSPACE}/recovery_rom.zip" -o"${WORKSPACE}/${DEVICE}" payload.bin
rm -f "${WORKSPACE}/recovery_rom.zip"

echo -e "${YELLOW}- extracting images"
mkdir -p "${WORKSPACE}/${DEVICE}/images/config"
"${WORKSPACE}/tools/payload-dumper-go" -o "${WORKSPACE}/${DEVICE}/images" "${WORKSPACE}/${DEVICE}/payload.bin" >/dev/null
sudo rm -f "${WORKSPACE}/${DEVICE}/payload.bin"

echo -e "${YELLOW}- decompressing images"
for i in product system system_ext vendor; do
    img="${WORKSPACE}/${DEVICE}/images/${i}.img"
    [ -f "$img" ] || { echo -e "${RED}[ERROR] Thiếu ${img}"; exit 1; }

    fs_info=$(file -b "$img")
    echo -e "${YELLOW}- Decompressing ${i}.img (${fs_info})"

    if echo "$fs_info" | grep -qi "EROFS"; then
        sudo "${WORKSPACE}/tools/extract.erofs" -s -i "$img" -x -o "${WORKSPACE}/${DEVICE}/images/"
    elif echo "$fs_info" | grep -qi "ext[234]"; then
        mnt="/mnt/unpack_${i}"
        sudo mkdir -p "$mnt" "${WORKSPACE}/${DEVICE}/images/${i}"
        sudo mount -o ro,loop "$img" "$mnt"
        sudo cp -a "$mnt"/. "${WORKSPACE}/${DEVICE}/images/${i}/"
        sudo umount "$mnt"
        sudo rmdir "$mnt"
        touch "${WORKSPACE}/${DEVICE}/images/config/${i}_fs_config"
        touch "${WORKSPACE}/${DEVICE}/images/config/${i}_file_contexts"
    else
        echo -e "${RED}[ERROR] Định dạng ${i}.img không hỗ trợ: ${fs_info}"
        exit 1
    fi

    if [ ! -d "${WORKSPACE}/${DEVICE}/images/${i}" ] || [ -z "$(ls -A "${WORKSPACE}/${DEVICE}/images/${i}")" ]; then
        echo -e "${RED}[ERROR] Giải nén ${i}.img thất bại (thư mục rỗng)!"
        exit 1
    fi

    sudo rm -f "$img"
    echo -e "${BLUE}- decompressed $i"
done
