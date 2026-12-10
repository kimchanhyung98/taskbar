#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Taskbar"
CLI_NAME="window-lab"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
PROJECT_PATH="$ROOT/Taskbar.xcodeproj"
DERIVED_DATA_DIR="$ROOT/build/DerivedData"
BUILD_LOG="$ROOT/build/taskbar-debug-build.log"
APP_BUNDLE="$DERIVED_DATA_DIR/Build/Products/Debug/$APP_NAME.app"
APP_EXECUTABLE="$APP_BUNDLE/Contents/MacOS/$APP_NAME"
DEBUG_BUNDLE_ID="io.github.kimchanhyung98.taskbar.debug"
RESET_SETTINGS_ARG="--reset-taskbar-settings"
INSTALLED_APP="/Applications/Taskbar.app"

# 명시한 인증서가 없을 때만 로컬 키체인의 유일한 유효 인증서를 선택.
debug_signing_identity() {
  if [[ -n "${TASKBAR_SIGNING_IDENTITY:-}" ]]; then
    printf '%s\n' "$TASKBAR_SIGNING_IDENTITY"
    return
  fi
  local identities
  identities="$(/usr/bin/security find-identity -v -p codesigning |
    /usr/bin/awk '/^[[:space:]]*[0-9]+\)/ { print $2 }')" || return 1
  if [[ "$identities" == *$'\n'* ]]; then
    echo "유효한 코드 서명 인증서가 여러 개입니다. TASKBAR_SIGNING_IDENTITY에 이름이나 SHA-1을 지정하세요." >&2
    return 1
  fi
  printf '%s\n' "${identities:--}"
}

# 지정한 식별자로 Debug 앱을 빌드하고 번들 ID·서명 유지 여부 검증.
build_app() {
  local identity="$1"
  if [[ "$identity" == "-" ]]; then
    echo "Debug 앱을 ad hoc으로 서명합니다. 재빌드 후 macOS가 권한을 다시 요청할 수 있습니다." >&2
  fi
  # 서명 없이 컴파일한 이전 산출물이 있으면 Xcode가 범용 실행 파일을 다시 만들도록 함.
  rm -f "$APP_EXECUTABLE"
  mkdir -p "$ROOT/build"
  if ! xcodebuild -project "$PROJECT_PATH" -scheme "$APP_NAME" -configuration Debug \
    -derivedDataPath "$DERIVED_DATA_DIR" CODE_SIGN_IDENTITY="$identity" OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
    build >"$BUILD_LOG" 2>&1; then
    echo "Debug 빌드 실패. $BUILD_LOG" >&2
    return 1
  fi
  local bundle_id
  bundle_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_BUNDLE/Contents/Info.plist")"
  if [[ "$bundle_id" != "$DEBUG_BUNDLE_ID" ]]; then
    echo "예상한 Debug 번들 ID는 $DEBUG_BUNDLE_ID 입니다. 빌드된 ID는 $bundle_id 입니다." >&2
    return 1
  fi
  /usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"
  if [[ "$identity" != "-" ]]; then
    local requirement
    requirement="$(/usr/bin/codesign -d -r- "$APP_BUNDLE" 2>&1)"
    if [[ "$requirement" != *"designated =>"* || "$requirement" == *cdhash* ]]; then
      echo "Debug 앱의 서명 식별 조건이 재빌드 후에도 유지되는지 확인하세요." >&2
      return 1
    fi
  fi
}

# 현재 소스의 WindowLab을 빌드한 뒤 전달받은 인자로 실행.
run_cli() {
  mkdir -p "$ROOT/build"
  xcodebuild -project "$PROJECT_PATH" -scheme "$CLI_NAME" -configuration Debug -derivedDataPath "$DERIVED_DATA_DIR" build >"$BUILD_LOG" 2>&1
  "$DERIVED_DATA_DIR/Build/Products/Debug/$CLI_NAME" "$@"
}

# 상대경로로 실행했어도 실제 실행 파일의 정규 경로로 비교.
pids_for_executable() {
  python3 - "$1" <<'PY'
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
}

# 설치된 Release 앱이 실행 중이면 개발 앱과의 동시 실행 중단.
check_installed_app() {
  [[ -d "$INSTALLED_APP" ]] || return 0
  local executable pids
  executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$INSTALLED_APP/Contents/Info.plist")"
  pids="$(pids_for_executable "$INSTALLED_APP/Contents/MacOS/$executable")"
  if [[ -n "$pids" ]]; then
    echo "$INSTALLED_APP 종료 후 다시 실행하세요." >&2
    return 1
  fi
}

# 같은 경로의 개발 앱에만 정상 종료 요청. 종료 콜백이 끝나지 않으면 빌드 중단.
stop_previous_build() {
  local pids attempt
  pids="$(pids_for_executable "$APP_EXECUTABLE")"
  [[ -n "$pids" ]] || return 0

  # NSRunningApplication에 정상 종료를 요청해 앱의 종료 콜백을 실행.
  /usr/bin/osascript -l JavaScript - "$APP_EXECUTABLE" <<'JXA'
ObjC.import("AppKit");
function run(argv) {
  const applications = $.NSWorkspace.sharedWorkspace.runningApplications;
  for (let i = 0; i < applications.count; i++) {
    const app = applications.objectAtIndex(i);
    if (ObjC.unwrap(app.executableURL.path) === argv[0]) app.terminate;
  }
}
JXA
  for ((attempt = 0; attempt < 25; attempt++)); do
    pids="$(pids_for_executable "$APP_EXECUTABLE")"
    [[ -z "$pids" ]] && return 0
    sleep 0.2
  done
  echo "이전 개발 앱이 5초 안에 종료되지 않았습니다. $APP_EXECUTABLE" >&2
  return 1
}

# 서명 설정 확인 후 이전 개발 앱을 종료하고 새 실행 파일 준비.
prepare_app() {
  local identity
  identity="$(debug_signing_identity)"
  check_installed_app
  stop_previous_build
  build_app "$identity"
  check_installed_app
}

# 현재 테마의 기본값을 재현하도록 개발 앱에 설정 재설정 인자를 전달.
open_app() {
  /usr/bin/open "$APP_BUNDLE" --args "$RESET_SETTINGS_ARG"
}

# 정확한 개발 실행 파일 경로의 프로세스가 나타나는지 제한 시간 동안 확인.
wait_for_app() {
  local pids attempt
  for ((attempt = 0; attempt < 20; attempt++)); do
    pids="$(pids_for_executable "$APP_EXECUTABLE")"
    [[ -n "$pids" ]] && return 0
    sleep 0.2
  done
  echo "실행한 개발 앱을 찾을 수 없습니다. $APP_EXECUTABLE" >&2
  return 1
}

case "$MODE" in
  run)
    prepare_app
    open_app
    ;;
  --debug|debug)
    prepare_app
    lldb -- "$APP_EXECUTABLE" "$RESET_SETTINGS_ARG"
    ;;
  --logs|logs)
    prepare_app
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    prepare_app
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"io.github.kimchanhyung98.taskbar\" OR subsystem == \"$DEBUG_BUNDLE_ID\""
    ;;
  --launch-trace|launch-trace)
    prepare_app
    DOCK_LAUNCH_TRACE=1 "$APP_EXECUTABLE" "$RESET_SETTINGS_ARG" > /tmp/launch-trace.log 2>&1 &
    wait_for_app
    echo "launch trace: /tmp/launch-trace.log"
    ;;
  --verify|verify)
    prepare_app
    open_app
    wait_for_app
    ;;
  --lab|lab)
    run_cli "${@:2}"
    ;;
  --lab-minimize|lab-minimize)
    run_cli minimizeRestore "${@:2}"
    ;;
  --lab-close|lab-close)
    run_cli closeTarget "${@:2}"
    ;;
  --lab-replay|lab-replay)
    run_cli replay "${2:-minimize-restore-replay}"
    ;;
  --lab-placement|lab-placement)
    run_cli placementReplay "${2:-placement-permanent-hold-replay}"
    ;;
  --lab-transition|lab-transition)
    run_cli transitionReplay "${2:-focused-active-replay}"
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--launch-trace|--verify|--lab|--lab-minimize|--lab-close|--lab-replay [scenario-name]|--lab-placement [scenario-name]|--lab-transition [scenario-name]]" >&2
    exit 2
    ;;
esac
