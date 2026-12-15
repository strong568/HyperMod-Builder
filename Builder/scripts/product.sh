#!/bin/bash

DEVICE="$1"
WORKSPACE="$2"
REGION="${3:-ALL}"
EXT4="${4:-false}"

RED='\033[1;31m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
GREEN='\033[1;32m'
NC='\033[0m'

AAPT_PATH="${WORKSPACE}/android-sdk/build-tools/34.0.0/aapt"
if ! command -v aapt &> /dev/null; then
    if [ ! -f "$AAPT_PATH" ]; then
        echo "aapt not found, installing..."
        wget -q https://dl.google.com/android/repository/commandlinetools-linux-9477386_latest.zip
        mkdir -p "${WORKSPACE}/android-sdk/cmdline-tools"
        unzip -q -o commandlinetools-linux-9477386_latest.zip -d "${WORKSPACE}/android-sdk/cmdline-tools"
        yes | "${WORKSPACE}/android-sdk/cmdline-tools/cmdline-tools/bin/sdkmanager" "build-tools;34.0.0" >/dev/null
    fi
    if [ -f "$AAPT_PATH" ]; then
        echo "Found aapt at: $AAPT_PATH"
        export PATH="$PATH:$(dirname "$AAPT_PATH")"
    else
        echo "aapt not found in build-tools directory."
        exit 1
    fi
fi

echo -e "${YELLOW}- modifying product (Region: ${REGION}, EXT4: ${EXT4})${NC}"

if [ "$REGION" == "CN" ]; then
  if [[ -f "${WORKSPACE}/Builder/apps/gboard.apk" ]]; then
    mkdir -p "${WORKSPACE}/${DEVICE}/images/product/priv-app/Gboard"
    mv "${WORKSPACE}/Builder/apps/gboard.apk" "${WORKSPACE}/${DEVICE}/images/product/priv-app/Gboard/"
    if compgen -G "${WORKSPACE}/Builder/permisions/*.xml" > /dev/null; then
      mkdir -p "${WORKSPACE}/${DEVICE}/images/product/etc/permissions"
      mv "${WORKSPACE}/Builder/permisions/"*.xml "${WORKSPACE}/${DEVICE}/images/product/etc/permissions/"
    fi
    echo -e "${GREEN}Gboard APK added successfully.${NC}"
  else
    echo -e "${RED}Gboard APK not found in Builder/apps directory.${NC}"
  fi
fi

# Danh sách từ khóa xóa theo thư mục (CN & Global)
debloat_keywords_cn=(
    "VoiceTrigger"
    "VoiceAssist"
    "UPTsmService"
    "Sogou"
    "PaymentService"
    "MiGame"
    "MSA"
    "MIUIgreenguard"
    "MIUISuperMarket"
    "MIUISecurityInputMethod"
    "MIUIAiasstService"
    "CarWith"
    "AnalyticsCore"
    "AiAsstVision"
    "CatchLog"
    "MiuiExtraPhoto"
    "MiGameCenterSDKService"
    "MIUIYellowPage"
    "MIUIQuickSearchBox"
    "MIUIBrowser"
    "iflytek"
    "SmartHome"
    "MiuiScanner"
    "MiShop"
    "MiRadio"
    "MiMediaEditor"
    "MIMediaEditor"
    "MIpay"
    "MIPay"
    "MiPay"
    "MIUIYoupin"
    "MIUIXiaoAiSpeechEngine"
    "MIUIVirtualSim"
    "MIUIVipAccount"
    "OS2VipAccount"
    "MIUIVideo"
    "MIUINotes"
    "MIUINewHome"
    "MIUIMusicT"
    "MIUIMiDrive"
    "MIUIHuanji"
    "MIUIGameCenter"
    "MIUIEmail"
    "MIUIDuokanReader"
    "MIUICompass"
    "MIService"
    "MIGalleryLockscreen"
    "Health"
    "BaiduIME"
    "BasicDreams"
)

debloat_keywords_global=(
    "YouTube"
    "YTMusic"
    "Videos"
    "PlayAutoInstallStubApp"
    "Photos"
    "Meet"
    "Maps"
    "MSA-Global"
    "MIUISystemAppUpdater"
    "Gmail2"
    "Drive"
    "AnalyticsCore"
    "Wellbeing"
    "Turbo"
    "PersonalSafety"
    "MIUIMusicGlobal"
    "MIServiceGlobal"
    "FamilyLinkParentalControls"
    "MIUINotes"
    "POCOCOMMUNITY_OVERSEA"
    "MIDrop"
    "PaymentService_Global"
    "MIUIMiPicks"
    "GoogleOne_arm64"
    "GameCenterGlobal"
    "SearchSelector"
    "MIUIYellowPageGlobal"
    "HealthConnectStub"
    "OrangeManualSelector"
    "bygIgnite"
    "AppBox"
    "com.dti.telefonica"
    "com.altice.android.myapps"
    "com.sfr.android.sfrjeux"
    "MIBrowserGlobal_removable"
    "MIBrowserGlobal_builtin_before_2021"
    "GoogleNews_xxhdpi"
    "MIUIHuanjiGlobal"
    "Podcasts"
    "MICOMMUNITY_OVERSEA"
    "XMRemoteController"
    "SmartHome"
    "Opera"
    "MiCare"
    "MISTORE_OVERSEA"
    "BasicDreams"
)

# Danh sách package name tương ứng (dùng với aapt để bắt triệt để kể cả khi đổi tên thư mục)
unwanted_apps_cn=(
    "cn.wps.moffice_eng.xiaomi.lite"
    "com.mfashiongallery.emag"
    "com.miui.huanji"
    "com.miui.thirdappassistant"
    "com.android.email"
    "com.mi.health"
    "com.baidu.input_mi"
    "com.duokan.phone.remotecontroller"
    "com.xiaomi.vipaccount"
    "com.miui.virtualsim"
    "com.xiaomi.mibrain.speech"
    "com.xiaomi.youpin"
    "com.xiaomi.gamecenter"
    "com.miui.newmidrive"
    "com.miui.notes"
    "com.xiaomi.smarthome"
    "com.miui.mediaeditor"
    "com.iflytek.inputmethod.miui"
    "com.xiaomi.shop"
    "com.xiaomi.market"
    "com.duokan.reader"
    "com.miui.player"
    "com.android.browser"
    "com.miui.nextpay"
    "com.mipay.wallet"
    "com.miui.yellowpage"
    "com.android.quicksearchbox"
    "com.miui.voicetrigger"
    "com.miui.video"
    "com.xiaomi.gamecenter.sdk.service"
    "com.xiaomi.aiasst.vision"
    "com.miui.greenguard"
    "com.xiaomi.migameservice"
    "com.xiaomi.payment"
    "com.xiaomi.aiasst.service"
    "com.unionpay.tsmservice.mi"
    "com.miui.carlink"
    "com.miui.voiceassist"
    "com.sohu.inputmethod.sogou.xiaomi"
    "com.miui.systemAdSolution"
    "com.miui.analytics"
    "com.xiaomi.scanner"
    "com.miui.fm"
    "com.miui.compass"
    "com.miui.miservice"
    "com.miui.newhome"
    "com.miui.extraphoto"
    "com.miui.securityinputmethod"
    "com.android.dreams.basic"
    "com.bsp.catchlog"
)

unwanted_apps_global=(
    "com.google.android.youtube"
    "com.google.android.apps.youtube.music"
    "com.google.android.videos"
    "com.google.android.apps.photos"
    "com.google.android.apps.tachyon"
    "com.google.android.apps.maps"
    "com.google.android.gm"
    "com.google.android.apps.docs"
    "com.google.android.apps.wellbeing"
    "com.google.android.apps.turbo"
    "com.google.android.apps.safetyhub"
    "com.google.android.gms.supervision"
    "com.google.android.apps.subscriptions.red"
    "com.google.android.apps.magazines"
    "com.google.android.apps.podcasts"
    "com.google.android.apps.setupwizard.searchselector"
    "com.google.android.apps.healthdata"
    "com.miui.msa.global"
    "com.miui.analytics"
    "com.xiaomi.discover"
    "com.miui.player"
    "com.miui.miservice"
    "com.miui.notes"
    "com.mi.global.pocobbs"
    "com.mi.global.bbs"
    "com.mi.global.shop"
    "com.mi.globalbrowser"
    "com.xiaomi.midrop"
    "com.xiaomi.payment"
    "com.xiaomi.mipicks"
    "com.xiaomi.glgm"
    "com.miui.yellowpage"
    "com.miui.huanji"
    "com.duokan.phone.remotecontroller"
    "com.xiaomi.smarthome"
    "com.opera.browser"
    "com.opera.preinstall"
    "com.mi.care"
    "com.xiaomi.micare"
    "com.dti.telefonica"
    "com.altice.android.myapps"
    "com.sfr.android.sfrjeux"
    "com.android.dreams.basic"
)

if [ "$REGION" == "CN" ]; then
    debloat_keywords=("${debloat_keywords_cn[@]}")
    unwanted_apps=("${unwanted_apps_cn[@]}")
elif [ "$REGION" == "Global" ]; then
    debloat_keywords=("${debloat_keywords_global[@]}")
    unwanted_apps=("${unwanted_apps_global[@]}")
else
    debloat_keywords=("${debloat_keywords_cn[@]}" "${debloat_keywords_global[@]}")
    unwanted_apps=("${unwanted_apps_cn[@]}" "${unwanted_apps_global[@]}")
fi

replace_apps=()
dirs=("images/product/app" "images/product/priv-app" "images/product/data-app")
REPLACEMENT_DIR="${WORKSPACE}/Builder/apps"

is_in_array() {
    local needle="$1"
    shift
    [ -n "$needle" ] || return 1
    local item
    for item in "$@"; do
        [[ "$item" == "$needle" ]] && return 0
    done
    return 1
}

delete_by_keywords() {
    local target_dir="$1"
    [ -d "$target_dir" ] || return 0
    local app_dir app_name kw
    for app_dir in "$target_dir"/*; do
        [ -d "$app_dir" ] || continue
        app_name=$(basename "$app_dir")
        for kw in "${debloat_keywords[@]}"; do
            if [[ "$app_name" == *"$kw"* ]]; then
                if [[ "$kw" == "Drive" && "$app_name" == *Driver* ]]; then
                    continue
                fi
                if [[ "$kw" == "Opera" && "$app_name" == *Operator* ]]; then
                    continue
                fi
                echo -e "${RED}Deleting [keyword: ${kw}]: ${app_dir}${NC}"
                sudo rm -rf "$app_dir"
                break
            fi
        done
    done
}

# Bước 1: Xóa nhanh theo từ khóa tên thư mục
for dir in "${dirs[@]}"; do
    delete_by_keywords "${WORKSPACE}/${DEVICE}/${dir}"
done

# Bước 2: Quét aapt trên các APK còn lại để xóa theo package name và thay APK
for dir in "${dirs[@]}"; do
    TARGET_ROOT="${WORKSPACE}/${DEVICE}/${dir}"
    [ -d "$TARGET_ROOT" ] || continue
    echo -e "${BLUE}Searching in directory: ${TARGET_ROOT}${NC}"
    find "$TARGET_ROOT" -type f -name "*.apk" | while read -r apk; do
        [ -f "$apk" ] || continue
        PACKAGE_NAME=$(aapt dump badging "$apk" 2>/dev/null | grep -m1 "package: name" | awk -F"'" '{print $2}')
        [ -n "$PACKAGE_NAME" ] || continue
        echo -e "${GREEN}Package found: $PACKAGE_NAME in $apk${NC}"

        if is_in_array "$PACKAGE_NAME" "${unwanted_apps[@]}"; then
            echo -e "${RED}Deleting unwanted app $PACKAGE_NAME and its directory: $apk${NC}"
            sudo rm -rf "$(dirname "$apk")"
            continue
        fi

        if [ "${#replace_apps[@]}" -gt 0 ] && is_in_array "$PACKAGE_NAME" "${replace_apps[@]}"; then
            REPLACEMENT_APK="${REPLACEMENT_DIR}/${PACKAGE_NAME}.apk"
            REPLACEMENT_ZIP="${REPLACEMENT_DIR}/${PACKAGE_NAME}.zip"
            TARGET_DIR="$(dirname "$apk")"
            ORIGINAL_NAME="$(basename "$TARGET_DIR")"

            if [[ -f "$REPLACEMENT_ZIP" ]]; then
                unzip -j -o "$REPLACEMENT_ZIP" "${PACKAGE_NAME}.apk" -d "$TARGET_DIR" 2>/dev/null
                if [[ -f "${TARGET_DIR}/${PACKAGE_NAME}.apk" ]]; then
                    REPLACEMENT_APK="${TARGET_DIR}/${PACKAGE_NAME}.apk"
                else
                    echo -e "${RED}No ${PACKAGE_NAME}.apk found inside $REPLACEMENT_ZIP, skipping...${NC}"
                    continue
                fi
            fi

            if [[ -f "$REPLACEMENT_APK" ]]; then
                FILE_SIZE=$(stat -c%s "$REPLACEMENT_APK")
                if (( FILE_SIZE > 1048576 )); then
                    echo -e "${YELLOW}Replacement APK path: $REPLACEMENT_APK (Size: $((FILE_SIZE / 1024)) KB)${NC}"
                    echo -e "${YELLOW}Replacing $apk with $REPLACEMENT_APK and renaming to $ORIGINAL_NAME.apk${NC}"
                    if mv -f "$REPLACEMENT_APK" "${TARGET_DIR}/${ORIGINAL_NAME}.apk"; then
                        echo -e "${GREEN}Successfully replaced and renamed to: ${TARGET_DIR}/${ORIGINAL_NAME}.apk${NC}"
                    else
                        echo -e "${RED}Failed to rename $REPLACEMENT_APK to ${TARGET_DIR}/${ORIGINAL_NAME}.apk${NC}"
                    fi
                else
                    echo -e "${RED}Replacement APK $REPLACEMENT_APK is less than 1 MB (Size: $((FILE_SIZE / 1024)) KB), skipping...${NC}"
                fi
            else
                echo -e "${RED}Replacement APK not found for $PACKAGE_NAME, skipping...${NC}"
            fi
        fi
    done
done

# Bước 3: Nếu build ext4, quét và di chuyển thư mục NFC từ product/pangu/system/{app,priv-app} ra product/{app,priv-app}
if [[ "$EXT4" == "true" ]]; then
    PRODUCT_DIR="${WORKSPACE}/${DEVICE}/images/product"
    PANGU_SYS="${PRODUCT_DIR}/pangu/system"
    moved_nfc=0

    echo -e "${YELLOW}- [EXT4] Scanning NFC apps in product/pangu/system...${NC}"
    for sub in app priv-app; do
        src_root="${PANGU_SYS}/${sub}"
        dst_root="${PRODUCT_DIR}/${sub}"
        [ -d "$src_root" ] || continue

        while IFS= read -r -d '' nfc_dir; do
            nfc_name=$(basename "$nfc_dir")
            sudo mkdir -p "$dst_root"
            if [ -e "${dst_root}/${nfc_name}" ]; then
                echo -e "${YELLOW}  [OVERWRITE] Replacing existing product/${sub}/${nfc_name}${NC}"
                sudo rm -rf "${dst_root}/${nfc_name}"
            fi
            sudo mv "$nfc_dir" "${dst_root}/${nfc_name}"
            echo -e "${GREEN}  [MOVED] product/pangu/system/${sub}/${nfc_name} -> product/${sub}/${nfc_name}${NC}"
            moved_nfc=$(( moved_nfc + 1 ))
        done < <(find "$src_root" -mindepth 1 -maxdepth 1 -type d -iname "*nfc*" -print0)
    done

    if [ "$moved_nfc" -eq 0 ]; then
        echo -e "${YELLOW}- [EXT4] Không tìm thấy thư mục NFC nào trong product/pangu/system/{app,priv-app}.${NC}"
    fi
fi

ls -alh "${WORKSPACE}/${DEVICE}/images/product/data-app/" 2>/dev/null || true
ls -alh "${WORKSPACE}/${DEVICE}/images/product/app/" 2>/dev/null || true
ls -alh "${WORKSPACE}/${DEVICE}/images/product/etc/permissions/" 2>/dev/null || true
ls -alh "${WORKSPACE}/${DEVICE}/images/product/priv-app/" 2>/dev/null || true
echo -e "${BLUE}- modified product${NC}"
