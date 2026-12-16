#!/bin/bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")"; pwd)
PROJECT_ROOT=$(cd "${SCRIPT_DIR}/.."; pwd)
BUILD_ROOT="${BUILD_ROOT:-/tmp/PlumeFrancaise-package}"
OUTPUT_DIR="${OUTPUT_DIR:-${PROJECT_ROOT}/..}"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${PROJECT_ROOT}/Info.plist")
APP_NAME="Plume-Francaise.app"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

rm -rf "${BUILD_ROOT}"
mkdir -p "${BUILD_ROOT}/root" "${OUTPUT_DIR}"

if xcodebuild -version >/dev/null 2>&1; then
    xcodebuild \
        -workspace "${PROJECT_ROOT}/PlumeFrancaise.xcworkspace" \
        -scheme PlumeFrancaise \
        -configuration Release \
        -destination 'generic/platform=macOS' \
        -derivedDataPath "${BUILD_ROOT}/DerivedData" \
        'ARCHS=arm64 x86_64' \
        ONLY_ACTIVE_ARCH=NO \
        MACOSX_DEPLOYMENT_TARGET=13.5 \
        CODE_SIGNING_ALLOWED=NO \
        build

    ditto \
        "${BUILD_ROOT}/DerivedData/Build/Products/Release/PlumeFrancaise.app" \
        "${BUILD_ROOT}/root/${APP_NAME}"
else
    ARCH_FLAGS="-arch arm64 -arch x86_64" bash "${PROJECT_ROOT}/build.sh" "${BUILD_ROOT}/root/${APP_NAME}"
fi

# Technical preview release chain: this app is ad-hoc signed and not notarized.
# It is not a Developer ID signature.
xattr -cr "${BUILD_ROOT}/root/${APP_NAME}"
codesign --force --deep --sign - "${BUILD_ROOT}/root/${APP_NAME}"
xattr -cr "${BUILD_ROOT}/root/${APP_NAME}"

POSTINSTALL_ACTION="${PKG_POSTINSTALL_ACTION:-none}"
sed "s/__POSTINSTALL_ACTION__/${POSTINSTALL_ACTION}/" \
    "${SCRIPT_DIR}/PackageInfo" > "${BUILD_ROOT}/PackageInfo"

pkgbuild \
    --info "${BUILD_ROOT}/PackageInfo" \
    --root "${BUILD_ROOT}/root" \
    --identifier "github.jinyanshao.inputmethod.PlumeFrancaise" \
    --version "${VERSION}" \
    --install-location "/Library/Input Methods" \
    --scripts "${SCRIPT_DIR}/scripts" \
    "${OUTPUT_DIR}/Plume-Francaise-${VERSION}.pkg"

codesign --verify --deep --strict --verbose=2 "${BUILD_ROOT}/root/${APP_NAME}"
lipo -archs "${BUILD_ROOT}/root/${APP_NAME}/Contents/MacOS/PlumeFrancaise"
pkgutil --check-signature "${OUTPUT_DIR}/Plume-Francaise-${VERSION}.pkg" || true
