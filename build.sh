#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")"; pwd)
OUTPUT_APP="${1:-/tmp/PlumeFrancaise/build/release/PlumeFrancaise.app}"
ARCH_FLAGS="${ARCH_FLAGS:--arch arm64 -arch x86_64}"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if xcodebuild -version >/dev/null 2>&1; then
  xcodebuild -version
  clang -v
  rm -rf /tmp/PlumeFrancaise
  xcodebuild clean -workspace "${SCRIPT_DIR}/PlumeFrancaise.xcworkspace/" -scheme PlumeFrancaise
  xcodebuild \
    -workspace "${SCRIPT_DIR}/PlumeFrancaise.xcworkspace/" \
    -scheme PlumeFrancaise \
    -destination "generic/platform=macOS,name=Any Mac" \
    -configuration "Release" \
    MACOSX_DEPLOYMENT_TARGET=13.5 \
    CONFIGURATION_BUILD_DIR=/tmp/PlumeFrancaise/build/release \
    BUILD_LIBRARY_FOR_DISTRIBUTION=YES
  if [ "${OUTPUT_APP}" != "/tmp/PlumeFrancaise/build/release/PlumeFrancaise.app" ]; then
    mkdir -p "$(dirname "${OUTPUT_APP}")"
    rm -rf "${OUTPUT_APP}"
    ditto "/tmp/PlumeFrancaise/build/release/PlumeFrancaise.app" "${OUTPUT_APP}"
  fi
  exit 0
fi

echo "Xcode.app not found; building Universal app bundle directly with Apple Command Line Tools..."
if [ ! -d "${SCRIPT_DIR}/Pods/FMDB/src/fmdb" ] || [ ! -d "${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Core" ]; then
  echo "Error: CocoaPods dependencies are missing under ${SCRIPT_DIR}/Pods." >&2
  echo "Run 'pod install' first, then re-run 'bash build.sh'." >&2
  exit 1
fi
SDK_PATH=$(xcrun --sdk macosx --show-sdk-path)
OBJ_DIR=$(mktemp -d /tmp/plume-clt-objs.XXXXXX)
trap 'rm -rf "${OBJ_DIR}"' EXIT

COMMON_FLAGS=(
  ${ARCH_FLAGS}
  -isysroot "${SDK_PATH}"
  -mmacosx-version-min=13.5
  -O2
  -fobjc-arc
  -include "${SCRIPT_DIR}/PlumeFrancaise_Prefix.pch"
  -I"${SCRIPT_DIR}/src"
  -I"${SCRIPT_DIR}/Pods/FMDB/src/fmdb"
  -I"${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Core"
  -I"${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Requests"
  -I"${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Responses"
)

C_OBJ_FILES=()
for src_file in \
  "${SCRIPT_DIR}"/Pods/FMDB/src/fmdb/*.m \
  "${SCRIPT_DIR}"/Pods/GCDWebServer/GCDWebServer/Core/*.m \
  "${SCRIPT_DIR}"/Pods/GCDWebServer/GCDWebServer/Requests/*.m \
  "${SCRIPT_DIR}"/Pods/GCDWebServer/GCDWebServer/Responses/*.m \
  "${SCRIPT_DIR}/src/InputApplicationDelegate.m" \
  "${SCRIPT_DIR}/src/WebServer.m"
do
  obj="${OBJ_DIR}/$(basename "${src_file}").o"
  clang "${COMMON_FLAGS[@]}" -Wno-deprecated-declarations -c "${src_file}" -o "${obj}"
  C_OBJ_FILES+=("${obj}")
done

for mm_file in \
  "${SCRIPT_DIR}/src/ConversionEngine.mm" \
  "${SCRIPT_DIR}/src/PlumeCandidateWindow.mm" \
  "${SCRIPT_DIR}/src/InputController.mm" \
  "${SCRIPT_DIR}/src/main.mm"
do
  obj="${OBJ_DIR}/$(basename "${mm_file}").o"
  clang++ "${COMMON_FLAGS[@]}" -std=c++17 -Wno-deprecated-declarations -c "${mm_file}" -o "${obj}"
  C_OBJ_FILES+=("${obj}")
done

rm -rf "${OUTPUT_APP}"
mkdir -p "${OUTPUT_APP}/Contents/MacOS" "${OUTPUT_APP}/Contents/Resources"

clang++ \
  ${ARCH_FLAGS} \
  -isysroot "${SDK_PATH}" \
  -mmacosx-version-min=13.5 \
  -fobjc-arc \
  "${C_OBJ_FILES[@]}" \
  -framework Cocoa \
  -framework Carbon \
  -framework InputMethodKit \
  -framework QuartzCore \
  -framework SystemConfiguration \
  -framework CFNetwork \
  -framework Security \
  -lsqlite3 \
  -lz \
  -o "${OUTPUT_APP}/Contents/MacOS/PlumeFrancaise"

sed 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/github.jinyanshao.inputmethod.PlumeFrancaise/g' \
  "${SCRIPT_DIR}/Info.plist" > "${OUTPUT_APP}/Contents/Info.plist"

cp "${SCRIPT_DIR}/PlumeFrancaise.icns" "${OUTPUT_APP}/Contents/Resources/"
cp "${SCRIPT_DIR}/PlumeFrancaise.png" "${OUTPUT_APP}/Contents/Resources/"
cp "${SCRIPT_DIR}/PlumeFrancaise.tiff" "${OUTPUT_APP}/Contents/Resources/"
cp "${SCRIPT_DIR}/dictionary/french.sqlite3" "${OUTPUT_APP}/Contents/Resources/"
ditto "${SCRIPT_DIR}/web" "${OUTPUT_APP}/Contents/Resources/web"
if command -v ibtool >/dev/null 2>&1; then
  ibtool --errors --warnings --notices --output-format human-readable-text --compile "${OUTPUT_APP}/Contents/Resources/PreferencesMenu.nib" "${SCRIPT_DIR}/PreferencesMenu.xib" || true
fi
codesign --force --deep --sign - "${OUTPUT_APP}"

echo "Built ${OUTPUT_APP} ($(lipo -archs "${OUTPUT_APP}/Contents/MacOS/PlumeFrancaise"))"
