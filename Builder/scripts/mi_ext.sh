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

MI_EXT_DIR="${WORKSPACE}/${DEVICE}/images/mi_ext"
PRODUCT_DIR="${WORKSPACE}/${DEVICE}/images/product"

if [ ! -d "$MI_EXT_DIR" ]; then
    echo -e "${YELLOW}- Không có thư mục mi_ext, bỏ qua bước xử lý mi_ext.${NC}"
    exit 0
fi

# Tận dụng aapt nếu đã được cài sẵn từ product.sh
AAPT_PATH="${WORKSPACE}/android-sdk/build-tools/34.0.0/aapt"
if ! command -v aapt &> /dev/null && [ -f "$AAPT_PATH" ]; then
    export PATH="$PATH:$(dirname "$AAPT_PATH")"
fi

echo -e "${YELLOW}- modifying mi_ext (Region: ${REGION}, EXT4: ${EXT4})${NC}"

debloat_keywords_cn=(
    "VoiceTrigger" "VoiceAssist" "UPTsmService" "Sogou" "PaymentService"
    "MiGame" "MSA" "MIUIgreenguard" "MIUISuperMarket" "MIUISecurityInputMethod"
    "MIUIAiasstService" "CarWith" "AnalyticsCore" "AiAsstVision" "CatchLog"
    "MiuiExtraPhoto" "MiGameCenterSDKService" "MIUIYellowPage" "MIUIQuickSearchBox"
    "MIUIBrowser" "iflytek" "SmartHome" "MiuiScanner" "MiShop" "MiRadio"
    "MiMediaEditor" "MIMediaEditor" "MIpay" "MIPay" "MiPay" "MIUIYoupin"
    "MIUIXiaoAiSpeechEngine" "MIUIVirtualSim" "MIUIVipAccount" "OS2VipAccount"
    "MIUIVideo" "MIUINotes" "MIUINewHome" "MIUIMusicT" "MIUIMiDrive"
    "MIUIHuanji" "MIUIGameCenter" "MIUIEmail" "MIUIDuokanReader" "MIUICompass"
    "MIService" "MIGalleryLockscreen" "Health" "BaiduIME" "BasicDreams"
    "wps-lite" "ThirdAppAssistant"
)

debloat_keywords_global=(
    "YouTube" "YTMusic" "Videos" "PlayAutoInstallStubApp" "Photos"
    "Meet" "Maps" "MSA-Global" "MIUISystemAppUpdater" "Gmail2" "Drive"
    "AnalyticsCore" "Wellbeing" "Turbo" "PersonalSafety"
    "MIUIMusicGlobal" "MIServiceGlobal" "FamilyLinkParentalControls"
    "MIUINotes" "POCOCOMMUNITY_OVERSEA" "MIDrop" "PaymentService_Global"
    "MIUIMiPicks" "GoogleOne_arm64" "GameCenterGlobal" "SearchSelector"
    "MIUIYellowPageGlobal" "HealthConnectStub" "OrangeManualSelector"
    "bygIgnite" "AppBox" "com.dti.telefonica" "com.altice.android.myapps"
    "com.sfr.android.sfrjeux" "MIBrowserGlobal_removable"
    "MIBrowserGlobal_builtin_before_2021" "MIBrowserGlobal" "GoogleNews_xxhdpi"
    "MIUIHuanjiGlobal" "Podcasts" "MICOMMUNITY_OVERSEA" "XMRemoteController"
    "SmartHome" "Opera" "MiCare" "MISTORE_OVERSEA" "BasicDreams"
    "facebook-appmanager" "facebook-installer" "facebook-services"
    "Booking" "TikTok" "LinkedIn" "Netflix" "Amazon" "Spotify"
)

unwanted_apps_cn=(
    "cn.wps.moffice_eng.xiaomi.lite" "com.mfashiongallery.emag" "com.miui.huanji"
    "com.miui.thirdappassistant" "com.android.email" "com.mi.health"
    "com.baidu.input_mi" "com.duokan.phone.remotecontroller" "com.xiaomi.vipaccount"
    "com.miui.virtualsim" "com.xiaomi.mibrain.speech" "com.xiaomi.youpin"
    "com.xiaomi.gamecenter" "com.miui.newmidrive" "com.miui.notes"
    "com.xiaomi.smarthome" "com.miui.mediaeditor" "com.iflytek.inputmethod.miui"
    "com.xiaomi.shop" "com.xiaomi.market" "com.duokan.reader" "com.miui.player"
    "com.android.browser" "com.miui.nextpay" "com.mipay.wallet"
    "com.miui.yellowpage" "com.android.quicksearchbox" "com.miui.voicetrigger"
    "com.miui.video" "com.xiaomi.gamecenter.sdk.service" "com.xiaomi.aiasst.vision"
    "com.miui.greenguard" "com.xiaomi.migameservice" "com.xiaomi.payment"
    "com.xiaomi.aiasst.service" "com.unionpay.tsmservice.mi" "com.miui.carlink"
    "com.miui.voiceassist" "com.sohu.inputmethod.sogou.xiaomi"
    "com.miui.systemAdSolution" "com.miui.analytics" "com.xiaomi.scanner"
    "com.miui.fm" "com.miui.compass" "com.miui.miservice" "com.miui.newhome"
    "com.miui.extraphoto" "com.miui.securityinputmethod" "com.android.dreams.basic"
    "com.bsp.catchlog"
)

unwanted_apps_global=(
    "com.google.android.youtube" "com.google.android.apps.youtube.music"
    "com.google.android.videos" "com.google.android.apps.photos"
    "com.google.android.apps.tachyon" "com.google.android.apps.maps"
    "com.google.android.gm" "com.google.android.apps.docs"
    "com.google.android.apps.wellbeing" "com.google.android.apps.turbo"
    "com.google.android.apps.safetyhub" "com.google.android.gms.supervision"
    "com.google.android.apps.subscriptions.red" "com.google.android.apps.magazines"
    "com.google.android.apps.podcasts" "com.google.android.apps.setupwizard.searchselector"
    "com.google.android.apps.healthdata" "com.miui.msa.global" "com.miui.analytics"
    "com.xiaomi.discover" "com.miui.player" "com.miui.miservice" "com.miui.notes"
    "com.mi.global.pocobbs" "com.mi.global.bbs" "com.mi.global.shop"
    "com.mi.globalbrowser" "com.xiaomi.midrop" "com.xiaomi.payment"
    "com.xiaomi.mipicks" "com.xiaomi.glgm" "com.miui.yellowpage" "com.miui.huanji"
    "com.duokan.phone.remotecontroller" "com.xiaomi.smarthome" "com.opera.browser"
    "com.opera.preinstall" "com.mi.care" "com.xiaomi.micare" "com.dti.telefonica"
    "com.altice.android.myapps" "com.sfr.android.sfrjeux" "com.android.dreams.basic"
    "com.facebook.appmanager" "com.facebook.system" "com.facebook.services"
    "com.booking" "com.zhiliaoapp.musically" "com.ss.android.ugc.trill"
    "com.linkedin.android" "com.netflix.mediaclient" "com.netflix.partner.activation"
    "com.spotify.music" "com.amazon.mShop.android.shopping"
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

dirs=(
    "product/app"
    "product/priv-app"
    "product/data-app"
    "system/app"
    "system/priv-app"
    "system/data-app"
    "system_ext/app"
    "system_ext/priv-app"
    "app"
    "priv-app"
    "data-app"
)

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

# Bước 1: Xóa theo từ khóa tên thư mục / file
for rel_dir in "${dirs[@]}"; do
    target_dir="${MI_EXT_DIR}/${rel_dir}"
    [ -d "$target_dir" ] || continue

    for entry in "$target_dir"/*; do
        [ -e "$entry" ] || continue
        entry_name=$(basename "$entry")
        for kw in "${debloat_keywords[@]}"; do
            if [[ "$entry_name" == *"$kw"* ]]; then
                if [[ "$kw" == "Drive" && "$entry_name" == *Driver* ]]; then
                    continue
                fi
                if [[ "$kw" == "Opera" && "$entry_name" == *Operator* ]]; then
                    continue
                fi
                echo -e "${RED}- Removing [keyword: ${kw}]: mi_ext/${rel_dir}/${entry_name}${NC}"
                sudo rm -rf "$entry"
                break
            fi
        done
    done
done

# Bước 2: Quét thêm bằng aapt để xóa theo package name
if command -v aapt &> /dev/null; then
    for rel_dir in "${dirs[@]}"; do
        target_dir="${MI_EXT_DIR}/${rel_dir}"
        [ -d "$target_dir" ] || continue

        find "$target_dir" -type f -name "*.apk" | while read -r apk; do
            [ -f "$apk" ] || continue
            pkg_name=$(aapt dump badging "$apk" 2>/dev/null | grep -m1 "package: name" | awk -F"'" '{print $2}')
            [ -n "$pkg_name" ] || continue

            if is_in_array "$pkg_name" "${unwanted_apps[@]}"; then
                apk_parent="$(dirname "$apk")"
                if [ "$apk_parent" == "$target_dir" ]; then
                    echo -e "${RED}- Removing [pkg: ${pkg_name}]: ${apk}${NC}"
                    sudo rm -f "$apk"
                else
                    echo -e "${RED}- Removing [pkg: ${pkg_name}]: ${apk_parent}${NC}"
                    sudo rm -rf "$apk_parent"
                fi
            fi
        done
    done
else
    echo -e "${YELLOW}[WARN] Không tìm thấy aapt, chỉ xóa mi_ext theo từ khóa thư mục.${NC}"
fi

# Bước 3 (EXT4): Di chuyển file từ mi_ext sang product (SoutaEver logic + bỏ qua app rỗng) và xóa init.miui.mi_ext.rc
move_files() {
    local src="$1"
    local dest="$2"
    [ -d "$src" ] || return 0
    sudo mkdir -p "$dest"

    local item name
    for item in "$src"/*; do
        [ -e "$item" ] || continue
        name=$(basename "$item")
        [[ "$name" == ".replace" ]] && { sudo rm -f "$item"; continue; }

        if [ -d "$item" ]; then
            if [ -z "$(ls -A "$item" 2>/dev/null)" ]; then
                echo -e "${YELLOW}- [SKIP EMPTY] ${item}${NC}"
                sudo rm -rf "$item"
                continue
            fi
            sudo mkdir -p "${dest}/${name}"
            sudo cp -af "${item}/." "${dest}/${name}/"
            sudo rm -rf "$item"
        else
            sudo mv -f "$item" "${dest}/${name}"
        fi
    done
    echo -e "${GREEN}- Moved: ${src#${MI_EXT_DIR}/} -> ${dest#${PRODUCT_DIR}/}${NC}"
}

move_apps_skip_empty() {
    local src="$1"
    local dest="$2"
    [ -d "$src" ] || return 0
    sudo mkdir -p "$dest"

    local item name
    for item in "$src"/*; do
        [ -e "$item" ] || continue
        name=$(basename "$item")

        if [ -d "$item" ]; then
            # Bỏ qua thư mục rỗng, chỉ có .replace, hoặc không có file .apk > 0 byte
            if ! find -L "$item" -type f -name "*.apk" -size +0c 2>/dev/null | grep -q .; then
                echo -e "${YELLOW}- [SKIP EMPTY APP] Bỏ qua app rỗng: mi_ext/${src#${MI_EXT_DIR}/}/${name}${NC}"
                sudo rm -rf "$item"
                continue
            fi
            sudo find "$item" -type f -name ".replace" -delete 2>/dev/null || true
            [ -e "${dest}/${name}" ] && sudo rm -rf "${dest}/${name}"
            sudo mv "$item" "${dest}/${name}"
            echo -e "${GREEN}- [MOVED APP] ${name} -> product/${dest#${PRODUCT_DIR}/}/${name}${NC}"
        elif [ -f "$item" ]; then
            if [ ! -s "$item" ] || [[ "$name" == ".replace" ]]; then
                echo -e "${YELLOW}- [SKIP EMPTY FILE] ${item}${NC}"
                sudo rm -f "$item"
                continue
            fi
            sudo mv -f "$item" "${dest}/${name}"
            echo -e "${GREEN}- [MOVED FILE] ${name} -> product/${dest#${PRODUCT_DIR}/}/${name}${NC}"
        fi
    done
}

if [[ "$EXT4" == "true" ]]; then
    echo -e "${YELLOW}- [EXT4] Moving files from mi_ext to product partition...${NC}"

    move_files "${MI_EXT_DIR}/product/overlay"         "${PRODUCT_DIR}/overlay"
    move_files "${MI_EXT_DIR}/product/etc/sysconfig"   "${PRODUCT_DIR}/etc/sysconfig"
    move_files "${MI_EXT_DIR}/product/etc/permissions" "${PRODUCT_DIR}/etc/permissions"

    move_apps_skip_empty "${MI_EXT_DIR}/product/app"      "${PRODUCT_DIR}/app"
    move_apps_skip_empty "${MI_EXT_DIR}/product/priv-app" "${PRODUCT_DIR}/priv-app"
    move_apps_skip_empty "${MI_EXT_DIR}/product/data-app" "${PRODUCT_DIR}/data-app"

    # Tìm và xóa init.miui.mi_ext.rc
    INIT_MIUI_EXT="${MI_EXT_DIR}/etc/init/init.miui.mi_ext.rc"
    if [[ -f "$INIT_MIUI_EXT" ]]; then
        sudo rm -f "$INIT_MIUI_EXT"
        echo -e "${GREEN}- Successfully removed $(basename "$INIT_MIUI_EXT")${NC}"
    else
        echo -e "${YELLOW}- Warning: $(basename "$INIT_MIUI_EXT") not found, skipping${NC}"
    fi
else
    echo -e "${BLUE}- Remaining apps in mi_ext:${NC}"
    for rel_dir in "${dirs[@]}"; do
        if [ -d "${MI_EXT_DIR}/${rel_dir}" ]; then
            echo "--- mi_ext/${rel_dir} ---"
            ls -alh "${MI_EXT_DIR}/${rel_dir}/" 2>/dev/null || true
        fi
    done
fi

echo -e "${GREEN}- modified mi_ext${NC}"
