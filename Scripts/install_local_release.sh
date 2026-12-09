#!/usr/bin/env bash
# 인증서가 지정되면 해당 인증서로, 지정되지 않으면 ad hoc으로 서명한 Release 앱 설치.
set -euo pipefail

[[ $# -le 1 ]] || { echo "usage: $0 [install-directory]" >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
INSTALL_DIR="$(cd "${1:-/Applications}" && pwd -P)"
DEST="$INSTALL_DIR/Taskbar.app"
APP_ID="io.github.kimchanhyung98.taskbar"
DD="$ROOT/build/LocalReleaseDD"
BUILD_LOG="$DD/taskbar-install-build.log"

# shellcheck source=Scripts/lib/release_binary.sh
source "$ROOT/Scripts/lib/release_binary.sh"

# 대상 경로의 앱 식별자·심볼릭 링크·실행 상태를 확인해 다른 앱과 실행 중인 앱 보호.
check_destination() {
  [[ -e "$DEST" || -L "$DEST" ]] || return 0
  local bundle_id executable running
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DEST/Contents/Info.plist" 2>/dev/null || true)"
  if [[ -L "$DEST" || "$bundle_id" != "$APP_ID" ]]; then
    echo "다른 앱 또는 링크가 이미 있습니다. 설치 디렉터리를 지정하세요. $DEST" >&2
    return 1
  fi
  executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$DEST/Contents/Info.plist")"
  running="$(python3 - "$DEST/Contents/MacOS/$executable" <<'PY'
import ctypes
import os
import subprocess
import sys

library = ctypes.CDLL('/usr/lib/libproc.dylib')
library.proc_pidpath.argtypes = [ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32]
library.proc_pidpath.restype = ctypes.c_int
target = os.path.realpath(sys.argv[1])
for pid in subprocess.check_output(['/bin/ps', '-axo', 'pid=']).split():
    path = ctypes.create_string_buffer(4096)
    if library.proc_pidpath(int(pid), path, len(path)) > 0 and os.path.realpath(os.fsdecode(path.value)) == target:
        print(int(pid))
PY
)"
  if [[ -n "$running" ]]; then
    echo "$DEST 종료 후 다시 설치하세요." >&2
    return 1
  fi
}

check_destination
mkdir -p "$DD"
echo "==> Universal Release build ($BUILD_LOG)"
if ! xcodebuild -project "$ROOT/Taskbar.xcodeproj" -scheme Taskbar -configuration Release \
    -derivedDataPath "$DD" -destination 'generic/platform=macOS' \
    -clonedSourcePackagesDirPath "$ROOT/build/DerivedData/SourcePackages" -onlyUsePackageVersionsFromResolvedFile \
    ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO CLANG_COVERAGE_MAPPING=NO CODE_SIGNING_ALLOWED=NO \
    build >"$BUILD_LOG" 2>&1; then
  tail -n 25 "$BUILD_LOG" >&2
  exit 1
fi

stage="$(mktemp -d "$INSTALL_DIR/.taskbar-install.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Taskbar.app"
ditto "$DD/Build/Products/Release/Taskbar.app" "$app"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == "$APP_ID" ]]
cp "$ROOT/LICENSE" "$ROOT/TRADEMARK.md" "$app/Contents/Resources/"
install -m 644 "$ROOT/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
strip_release_binary "$app/Contents/MacOS/Taskbar"
verify_release_binary "$app/Contents/MacOS/Taskbar"
sign_release_app "$app" "${TASKBAR_SIGNING_IDENTITY:--}" "$ROOT/Resources/Taskbar.entitlements"

check_destination
# 같은 볼륨에 만든 완성본을 설치. 새 파일만 부분적으로 덮어쓰면 이전 번들 서명이 깨짐.
xcrun swift - "$app" "$DEST" <<'SWIFT'
import Foundation
let manager = FileManager.default
let staged = URL(fileURLWithPath: CommandLine.arguments[1])
let destination = URL(fileURLWithPath: CommandLine.arguments[2])
if manager.fileExists(atPath: destination.path) {
    _ = try manager.replaceItemAt(destination, withItemAt: staged, options: .usingNewMetadataOnly)
} else {
    try manager.moveItem(at: staged, to: destination)
}
SWIFT
codesign --verify --deep --strict "$DEST"
echo "설치 경로 $DEST"
