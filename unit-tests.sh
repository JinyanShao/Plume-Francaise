#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")"; pwd)
arch=$(uname -m)

python3 "${SCRIPT_DIR}/Tests/verify_xcode_project.py"

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if xcodebuild -version >/dev/null 2>&1; then
  if [ ! -f "${SCRIPT_DIR}/Pods/Target Support Files/Pods-PlumeFrancaise/Pods-PlumeFrancaise.debug.xcconfig" ]; then
    (cd "${SCRIPT_DIR}" && pod install)
  fi

  xcodebuild test \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    ONLY_ACTIVE_ARCH=YES \
    -workspace "${SCRIPT_DIR}/PlumeFrancaise.xcworkspace/" \
    -scheme PlumeFrancaise \
    -destination "platform=macOS,arch=${arch}"
  exit 0
fi

echo "Xcode.app not found; compiling and running isolated XCTest suite via Apple Command Line Tools..."
if [ ! -d "${SCRIPT_DIR}/Pods/FMDB/src/fmdb" ] || [ ! -d "${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Core" ]; then
  echo "Error: CocoaPods dependencies are missing under ${SCRIPT_DIR}/Pods." >&2
  echo "Run 'pod install' first, then re-run 'bash unit-tests.sh'." >&2
  exit 1
fi
SDK_PATH=$(xcrun --sdk macosx --show-sdk-path)
TEST_BUILD_DIR=$(mktemp -d /tmp/plume-clt-tests.XXXXXX)
trap 'rm -rf "${TEST_BUILD_DIR}"' EXIT

TEST_APP="${TEST_BUILD_DIR}/PlumeFrancaiseTests.app"
mkdir -p "${TEST_APP}/Contents/MacOS" "${TEST_APP}/Contents/Resources"

COMMON_FLAGS=(
  -arch "${arch}"
  -isysroot "${SDK_PATH}"
  -mmacosx-version-min=13.5
  -O1
  -g
  -fobjc-arc
  -include "${SCRIPT_DIR}/PlumeFrancaise_Prefix.pch"
  -I"${SCRIPT_DIR}/Tests/CLTRunner"
  -I"${SCRIPT_DIR}/src"
  -I"${SCRIPT_DIR}/Pods/FMDB/src/fmdb"
  -I"${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Core"
  -I"${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Requests"
  -I"${SCRIPT_DIR}/Pods/GCDWebServer/GCDWebServer/Responses"
)

OBJ_FILES=()
for src_file in \
  "${SCRIPT_DIR}"/Pods/FMDB/src/fmdb/*.m \
  "${SCRIPT_DIR}"/Pods/GCDWebServer/GCDWebServer/Core/*.m \
  "${SCRIPT_DIR}"/Pods/GCDWebServer/GCDWebServer/Requests/*.m \
  "${SCRIPT_DIR}"/Pods/GCDWebServer/GCDWebServer/Responses/*.m \
  "${SCRIPT_DIR}/src/InputApplicationDelegate.m" \
  "${SCRIPT_DIR}/src/WebServer.m"
do
  obj="${TEST_BUILD_DIR}/$(basename "${src_file}").o"
  clang "${COMMON_FLAGS[@]}" -Wno-deprecated-declarations -c "${src_file}" -o "${obj}"
  OBJ_FILES+=("${obj}")
done

for mm_file in \
  "${SCRIPT_DIR}/src/ConversionEngine.mm" \
  "${SCRIPT_DIR}/src/PlumeCandidateWindow.mm" \
  "${SCRIPT_DIR}/src/InputController.mm" \
  "${SCRIPT_DIR}/Tests/CLTRunner/main_test_runner.mm" \
  "${SCRIPT_DIR}/Tests/TestConversionEngine.mm" \
  "${SCRIPT_DIR}/Tests/TestWebServer.mm"
do
  obj="${TEST_BUILD_DIR}/$(basename "${mm_file}").o"
  clang++ "${COMMON_FLAGS[@]}" -std=c++17 -Wno-deprecated-declarations -c "${mm_file}" -o "${obj}"
  OBJ_FILES+=("${obj}")
done

clang++ \
  -arch "${arch}" \
  -isysroot "${SDK_PATH}" \
  -mmacosx-version-min=13.5 \
  -fobjc-arc \
  "${OBJ_FILES[@]}" \
  -framework Cocoa \
  -framework Carbon \
  -framework InputMethodKit \
  -framework QuartzCore \
  -framework SystemConfiguration \
  -framework CFNetwork \
  -framework Security \
  -lsqlite3 \
  -lz \
  -o "${TEST_APP}/Contents/MacOS/PlumeFrancaiseTests"

sed 's/\$(PRODUCT_BUNDLE_IDENTIFIER)/github.jinyanshao.inputmethod.PlumeFrancaise.Tests/g' \
  "${SCRIPT_DIR}/Info.plist" > "${TEST_APP}/Contents/Info.plist"

ln -s "${SCRIPT_DIR}/dictionary/french.sqlite3" "${TEST_APP}/Contents/Resources/french.sqlite3"
ln -s "${SCRIPT_DIR}/web" "${TEST_APP}/Contents/Resources/web"

"${TEST_APP}/Contents/MacOS/PlumeFrancaiseTests"
