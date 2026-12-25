#!/bin/bash

echo
echo "--------------------------------------"
echo "          AOSP 16.0 Buildbot          "
echo "                  by                  "
echo "                ponces                "
echo "--------------------------------------"
echo

set -e

export BUILD_NUMBER="$(date +%y%m%d)"

[ -z "$OUTPUT_DIR" ] && OUTPUT_DIR="$PWD/output"
[ -z "$BUILD_ROOT" ] && BUILD_ROOT="$PWD/treble_aosp"
[ -z "$BUILD_VARIANT" ] && BUILD_VARIANT="$1"

initRepos() {
    echo "--> Initializing workspace"
    repo init -u https://android.googlesource.com/platform/manifest -b android-16.0.0_r2 --git-lfs
    echo

    echo "--> Preparing local manifest"
    mkdir -p .repo/local_manifests
    cp $BUILD_ROOT/build/default.xml .repo/local_manifests/default.xml
    cp $BUILD_ROOT/build/remove.xml .repo/local_manifests/remove.xml
    echo
}

syncRepos() {
    echo "--> Syncing repos"
    repo sync -c --force-sync --no-clone-bundle --no-tags -j$(nproc --ignore=2) || repo sync -c --force-sync --no-clone-bundle --no-tags -j$(nproc --ignore=2)
    echo
}

applyPatches() {
    echo "--> Applying TrebleDroid patches"
    bash $BUILD_ROOT/patch.sh $BUILD_ROOT trebledroid
    echo

    echo "--> Applying personal patches"
    bash $BUILD_ROOT/patch.sh $BUILD_ROOT personal
    echo

    echo "--> Applying staging patches"
    bash $BUILD_ROOT/patch.sh $BUILD_ROOT staging
    echo

    echo "--> Generating makefiles"
    cd device/phh/treble
    cp $BUILD_ROOT/build/aosp.mk .
    bash generate.sh aosp
    cd ../../..
    echo
}

setupEnv() {
    echo "--> Setting up build environment"
    mkdir -p $OUTPUT_DIR
    source build/envsetup.sh
    source build/core/build_id.mk
    echo
}

buildTrebleApp() {
    echo "--> Building treble_app"
    cd treble_app
    bash build.sh release
    cp TrebleApp.apk ../vendor/hardware_overlay/TrebleApp/app.apk
    cd ..
    echo
}

buildVariant() {
    echo "--> Building $1"
    lunch "$1"-bp2a-userdebug
    make -j$(nproc --ignore=2) installclean
    make -j$(nproc --ignore=2) systemimage
    make -j$(nproc --ignore=2) target-files-package otatools
    bash $BUILD_ROOT/sign.sh "vendor/ponces-priv/keys" $OUT/signed-target_files.zip
    unzip -joq $OUT/signed-target_files.zip IMAGES/system.img -d $OUT
    mv $OUT/system.img $OUTPUT_DIR/system-"$1".img
    echo
}

buildVariants() {
    buildVariant treble_arm64_bvN
    buildVariant treble_arm64_bgN
}

generatePackages() {
    echo "--> Generating packages"
    buildDate="$(date +%Y%m%d)"
    find $OUTPUT_DIR/ -name "system-treble_*.img" | while read file; do
        filename="$(basename $file)"
        [[ "$filename" == *"_bvN"* ]] && variant="vanilla" || variant="gapps"
        name="aosp-arm64-ab-${variant}-16.0-$buildDate"
        xz -cv "$file" -T0 > $OUTPUT_DIR/"$name".img.xz
    done
    rm -rf $OUTPUT_DIR/system-*.img
    echo
}

generateOta() {
    echo "--> Generating OTA file"
    version="$(date +v%Y.%m.%d)"
    buildDate="$(date +%Y%m%d)"
    timestamp="$START"
    json="{\"version\": \"$version\",\"date\": \"$timestamp\",\"variants\": ["
    find $OUTPUT_DIR/ -name "aosp-*-16.0-$buildDate.img.xz" | sort | {
        while read file; do
            filename="$(basename $file)"
            [[ "$filename" == *"-vanilla"* ]] && variant="v" || variant="g"
            name="treble_arm64_b${variant}N"
            size=$(wc -c $file | awk '{print $1}')
            url="https://github.com/ponces/treble_aosp/releases/download/$version/$filename"
            json="${json} {\"name\": \"$name\",\"size\": \"$size\",\"url\": \"$url\"},"
        done
        json="${json%?}]}"
        echo "$json" | jq . > $BUILD_ROOT/config/ota.json
    }
    echo
}

bytezero() {
    echo "--> Adding ByteZero apps"
    mkdir -p device/phh/treble/bytezero
    mkdir -p $BUILD_ROOT/device-utilities/device-apps

    # Baixa os 3
    curl -L -o $BUILD_ROOT/device-utilities/device-apps/microg.apk $(curl -s https://api.github.com/repos/microg/GmsCore/releases/latest | jq -r '.assets[] | select(.name | contains("com.google.android.gms")) | .browser_download_url' | head -1)
    curl -L -o $BUILD_ROOT/device-utilities/device-apps/vending.apk $(curl -s https://api.github.com/repos/microg/GmsCore/releases/latest | jq -r '.assets[] | select(.name | contains("com.android.vending")) | .browser_download_url' | head -1)
    curl -L -o $BUILD_ROOT/device-utilities/device-apps/cromite.apk $(curl -s https://api.github.com/repos/uazo/cromite/releases/latest | jq -r '.assets[] | select(.name=="arm64_ChromePublic.apk") | .browser_download_url')

    cp $BUILD_ROOT/device-utilities/device-apps/microg.apk device/phh/treble/bytezero/
    cp $BUILD_ROOT/device-utilities/device-apps/vending.apk device/phh/treble/bytezero/
    cp $BUILD_ROOT/device-utilities/device-apps/cromite.apk device/phh/treble/bytezero/
    cp $BUILD_ROOT/device-utilities/bootanimation.zip device/phh/treble/bootanimation.zip

    cat > device/phh/treble/bytezero/privapp-permissions-bytezero.xml <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<permissions>
    <privapp-permissions package="com.google.android.gms">
        <permission name="android.permission.INSTALL_LOCATION_PROVIDER"/>
        <permission name="android.permission.ACCESS_COARSE_LOCATION"/>
        <permission name="android.permission.ACCESS_FINE_LOCATION"/>
        <permission name="android.permission.ACCESS_BACKGROUND_LOCATION"/>
        <permission name="android.permission.FAKE_PACKAGE_SIGNATURE"/>
    </privapp-permissions>
    <privapp-permissions package="com.android.vending">
        <permission name="android.permission.FAKE_PACKAGE_SIGNATURE"/>
    </privapp-permissions>
</permissions>
EOF

    cat >> device/phh/treble/aosp.mk <<'EOF'
PRODUCT_COPY_FILES += \
    device/phh/treble/bootanimation.zip:$(TARGET_COPY_OUT_PRODUCT)/media/bootanimation.zip \
    device/phh/treble/bytezero/microg.apk:$(TARGET_COPY_OUT_PRODUCT)/priv-app/microG/microG.apk \
    device/phh/treble/bytezero/vending.apk:$(TARGET_COPY_OUT_PRODUCT)/priv-app/FakeStore/FakeStore.apk \
    device/phh/treble/bytezero/cromite.apk:$(TARGET_COPY_OUT_PRODUCT)/app/Cromite/Cromite.apk \
    device/phh/treble/bytezero/privapp-permissions-bytezero.xml:$(TARGET_COPY_OUT_PRODUCT)/etc/permissions/privapp-permissions-bytezero.xml
EOF
    echo "--> Removing Dynamic System Update"
    sed -i '/DynamicSystemInstallationService/d' build/make/target/product/handheld_system.mk
    echo
}

--git-lfs

START=$(date +%s)

initRepos
syncRepos
applyPatches
bytezero
setupEnv
buildTrebleApp
[ ! -z "$BUILD_VARIANT" ] && buildVariant "$BUILD_VARIANT" || buildVariants
generatePackages
generateOta

END=$(date +%s)
ELAPSEDM=$(($(($END-$START))/60))
ELAPSEDS=$(($(($END-$START))-$ELAPSEDM*60))

echo "--> Buildbot completed in $ELAPSEDM minutes and $ELAPSEDS seconds"
echo
