#!/bin/bash
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
current_phase="初始化"
phase_started=$SECONDS
trap 'status=$?; if [ "$status" -eq 0 ]; then echo "[RESULT] BUILD_SCRIPT_SUCCESS"; else echo "[RESULT] BUILD_SCRIPT_FAILED phase=$current_phase exit=$status elapsed=$((SECONDS-phase_started))s"; fi' EXIT
start_phase() {
  current_phase="$1"
  phase_started=$SECONDS
  echo "[PHASE] START $current_phase $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
finish_phase() {
  echo "[PHASE] DONE $current_phase elapsed=$((SECONDS-phase_started))s $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
start_phase "检查Xcode环境"
if ! command -v xcodebuild >/dev/null 2>&1; then
  echo 'This script requires macOS with Xcode and the iOS SDK.' >&2
  exit 1
fi
finish_phase
start_phase "组装运行时"
python3 "$project_root/scripts/assemble_runtime.py"
finish_phase
# Mac App Store PKG support needs the Go/TCI bridge. Set IPADN_REQUIRE_MACPKG=1
# (CI does) to fail instead of building an IPA without it.
macpkg_flags=""
start_phase "编译Mac PKG桥接库"
if bash "$project_root/scripts/build_mac_pkg_bridge.sh"; then
  macpkg_flags="$(cat "$project_root/build/macpkg/link-flags.txt")"
elif [ "${IPADN_REQUIRE_MACPKG:-0}" = "1" ]; then
  echo 'Mac PKG bridge build failed.' >&2
  exit 1
else
  echo 'warning: Mac PKG bridge not built; Mac App Store PKG downloads will be unavailable.' >&2
fi
finish_phase
# Native installation needs the Rust library. Set IPADN_REQUIRE_NATIVE=1 (CI
# does) to fail instead of building an IPA without it.
native_flags=""
start_phase "编译Rust原生安装库"
if bash "$project_root/scripts/build_native_install.sh"; then
  native_flags="$(cat "$project_root/build/native/link-flags.txt")"
elif [ "${IPADN_REQUIRE_NATIVE:-0}" = "1" ]; then
  echo 'Native installation library build failed.' >&2
  exit 1
else
  echo 'warning: native installation library not built; native installation will be unavailable.' >&2
fi
finish_phase
start_phase "解析Xcode依赖"
xcodebuild -resolvePackageDependencies -project "$project_root/iPadn.xcodeproj" -scheme iPadn
finish_phase
version_args=()
if [ -n "${IPAZS_BUILD_VERSION:-}" ]; then
  version_args+=("MARKETING_VERSION=${IPAZS_BUILD_VERSION}")
  echo "Building ipazs version ${IPAZS_BUILD_VERSION}"
fi
if [ -n "${IPAZS_BUILD_NUMBER:-}" ]; then
  version_args+=("CURRENT_PROJECT_VERSION=${IPAZS_BUILD_NUMBER}")
  echo "Building ipazs build ${IPAZS_BUILD_NUMBER}"
fi
start_phase "编译iOS应用"
xcodebuild -project "$project_root/iPadn.xcodeproj" -scheme iPadn -configuration Release \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  -derivedDataPath "$project_root/build/DerivedData" CODE_SIGNING_ALLOWED=NO \
  "${version_args[@]}" IPADN_MACPKG_LDFLAGS="$macpkg_flags" IPADN_NATIVE_LDFLAGS="$native_flags" build
finish_phase
package_root="$project_root/build/Export"
start_phase "组装IPA"
mkdir -p "$package_root/Payload"
if [ -d "$package_root/Payload/ipazs.app" ]; then
  rm -r "$package_root/Payload/ipazs.app"
fi
# Keep Xcode's internal product name unchanged; publish the app bundle in IPA as ipazs.app.
cp -R "$project_root/build/DerivedData/Build/Products/Release-iphoneos/iPadn.app" "$package_root/Payload/ipazs.app"
if [ -n "$macpkg_flags" ]; then
  # GPL-2.0 Unicorn and MIT ipatool are linked into the executable.
  cp "$project_root/build/macpkg/Unicorn-GPL-2.0.txt" "$project_root/build/macpkg/ipatool-MIT.txt" \
    "$package_root/Payload/ipazs.app/" 2>/dev/null || true
fi
if [ -n "$native_flags" ]; then
  # MIT idevice is linked into the executable.
  cp "$project_root/build/native/idevice-MIT.txt" "$package_root/Payload/ipazs.app/" 2>/dev/null || true
fi
ditto -c -k --keepParent "$package_root/Payload" "$project_root/build/ipazs-unsigned.ipa"
echo "Created $project_root/build/ipazs-unsigned.ipa (requires your signing tool before installation)."
finish_phase
# xcodebuild 在 BUILD SUCCEEDED 后可能因 appintents 训练处理器等辅助子进程返回非零，
# 配合 set -o pipefail 会把整管道判失败；IPA 已成功产出，此处显式以 0 退出。
exit 0
