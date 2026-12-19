#!/usr/bin/env bash
# 기본 실행은 로컬 패키지 생성. --notarize는 앱과 DMG를 Apple에 제출해 공증.
# TASKBAR_SPARKLE_ACCOUNT와 TASKBAR_SPARKLE_FEED_URL을 함께 지정하면
# 공개 패키지에 해당 계정의 공개 키를 넣고 최종 DMG의 업데이트 서명을 출력.
set -euo pipefail
# 호출 환경의 umask와 무관하게 다른 계정에서도 앱·설치 파일을 읽고 실행하도록 생성.
umask 022

notarize=false
if [[ ${1:-} == --notarize ]]; then notarize=true; shift; fi
[[ $# -le 1 && ${1:-} != -* ]] || { echo "usage: $0 [--notarize] [output-directory]" >&2; exit 2; }
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="${1:-$ROOT/dist}"
DD="$ROOT/build/ReleaseDD"
ENTITLEMENTS="$ROOT/Resources/Taskbar.entitlements"
IDENTITY="${TASKBAR_SIGNING_IDENTITY:--}"
APP_ID=io.github.kimchanhyung98.taskbar
TEST_LOG="$DD/taskbar-package-tests.log"
BUILD_LOG="$DD/taskbar-package-build.log"

# shellcheck source=Scripts/lib/release_binary.sh
source "$ROOT/Scripts/lib/release_binary.sh"

# 검증 실패 메시지를 출력하고 패키징 중단.
die() { echo "error: $*" >&2; exit 1; }
# 빌드된 번들의 메타데이터를 기준으로 결과물 이름과 식별자 검증.
plist_value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }
# 아키텍처별 UUID를 정렬해 실행 파일과 dSYM의 동일 빌드 여부 비교.
uuids() { xcrun dwarfdump --uuid "$1" | awk '/^UUID:/ { print $2, $3 }' | sort; }

timestamp=--timestamp=none
notary_profile="${TASKBAR_NOTARY_PROFILE:-}"
sparkle_account="${TASKBAR_SPARKLE_ACCOUNT:-}"
sparkle_feed="${TASKBAR_SPARKLE_FEED_URL:-}"
sparkle_key_file="${TASKBAR_SPARKLE_PRIVATE_KEY_FILE:-}"
release_version="${TASKBAR_RELEASE_VERSION:-}"
release_build="${TASKBAR_RELEASE_BUILD:-}"
# 태그 빌드만 버전과 빌드 번호를 함께 지정. 평소 로컬 빌드는 프로젝트 설정 사용.
if [[ -n "$release_version" || -n "$release_build" ]]; then
  [[ "$release_version" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.[1-9][0-9]*)?$ && "$release_build" =~ ^[1-9][0-9]*$ ]] || die "set a version X.Y.Z or X.Y.Z-beta.N and a positive release build together"
fi
if [[ "$notarize" == true ]]; then
  identity_pattern='^Developer ID Application: .+ \(([A-Z0-9]{10})\)$'
  [[ "$IDENTITY" =~ $identity_pattern ]] || die "--notarize requires a Developer ID Application name in TASKBAR_SIGNING_IDENTITY"
  team_id="${BASH_REMATCH[1]}"
  [[ -n "$notary_profile" ]] || die "--notarize requires TASKBAR_NOTARY_PROFILE"
  identities="$(security find-identity -v -p codesigning)"
  grep -Fq "\"$IDENTITY\"" <<<"$identities" || die "Developer ID Application identity unavailable"
  timestamp=--timestamp
fi
if [[ -n "$sparkle_account" || -n "$sparkle_feed" || -n "$sparkle_key_file" ]]; then
  [[ "$notarize" == true && -n "$sparkle_account" ]] || die "Sparkle packaging requires --notarize and TASKBAR_SPARKLE_ACCOUNT"
  [[ -z "$sparkle_key_file" || -f "$sparkle_key_file" ]] || die "Sparkle private key file is missing"
  python3 - "$sparkle_feed" <<'PYFEED' || die "TASKBAR_SPARKLE_FEED_URL must be a valid HTTPS feed URL"
import sys
from urllib.parse import urlsplit

url = sys.argv[1]
parts = urlsplit(url)
sys.exit(not (parts.scheme == "https" and parts.hostname and not any(c.isspace() for c in url)))
PYFEED
fi

# 공개 산출물의 서명자는 포크 운영자가 지정한 Developer ID여야 함.
verify_identity() {
  local target="$1" runtime="$2" details requirement
  details="$(codesign -dvvv "$target" 2>&1)"
  grep -Fxq "Authority=$IDENTITY" <<<"$details" || die "signing authority mismatch: $target"
  grep -Fxq "TeamIdentifier=$team_id" <<<"$details" || die "signing team mismatch: $target"
  grep -q '^Timestamp=.' <<<"$details" || die "secure timestamp missing: $target"
  if [[ "$runtime" == true ]]; then
    grep -Eq '^CodeDirectory .*flags=[^ ]*runtime' <<<"$details" || die "hardened runtime missing: $target"
  fi
  requirement="$(codesign -d -r- "$target" 2>&1)"
  [[ "$requirement" == *'designated =>'* && "$requirement" != *cdhash* ]] || die "unstable designated requirement: $target"
}

# Apple의 공증 응답이 Accepted일 때만 다음 패키징 단계 진행.
notarize_file() {
  local target="$1" submission receipt id attempt
  submission="$DD/taskbar-notary-$(basename "$target")-submit.json"
  receipt="$DD/taskbar-notary-$(basename "$target")-result.json"
  for attempt in 1 2 3; do
    if xcrun notarytool submit "$target" --keychain-profile "$notary_profile" --output-format json >"$submission"; then
      break
    fi
    [[ "$attempt" -lt 3 ]] || die "notarization upload failed after 3 attempts: $target"
    echo "Notarization upload attempt $attempt failed; retrying" >&2
  done
  id="$(plutil -extract id raw -o - "$submission")"
  [[ -n "$id" ]] || die "notarization returned no submission id: $target"
  echo "Notarization submission ID: $id"
  if ! xcrun notarytool wait "$id" --keychain-profile "$notary_profile" --output-format json >"$receipt"; then
    cat "$receipt" >&2
    die "notarization wait failed (submission $id)"
  fi
  if [[ "$(plutil -extract status raw -o - "$receipt")" != Accepted ]]; then
    cat "$receipt" >&2
    die "notarization did not return Accepted: $target"
  fi
}

mkdir -p "$DD" "$DIST"
DIST="$(cd "$DIST" && pwd)"
xcode_args=(-project "$ROOT/Taskbar.xcodeproj" -scheme Taskbar -derivedDataPath "$DD"
  -clonedSourcePackagesDirPath "$ROOT/build/DerivedData/SourcePackages"
  -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO)
release_args=("${xcode_args[@]}")
if [[ -n "$release_version" ]]; then
  release_args+=(MARKETING_VERSION="${release_version%%-*}" CURRENT_PROJECT_VERSION="$release_build")
fi

python3 "$ROOT/Scripts/check_localization.py"
python3 "$ROOT/Scripts/check_debug_switches.py"
echo "==> Debug tests ($TEST_LOG)"
if ! xcodebuild test "${xcode_args[@]}" -configuration Debug -destination 'platform=macOS' >"$TEST_LOG" 2>&1; then
  tail -n 25 "$TEST_LOG" >&2
  die "unit tests failed: $TEST_LOG"
fi
python3 "$ROOT/Scripts/check_availability_warnings.py" "$TEST_LOG"
grep -E 'Executed [1-9][0-9]* tests?, with 0 failures' "$TEST_LOG" | tail -n 1

echo "==> Universal Release build ($BUILD_LOG)"
if ! xcodebuild "${release_args[@]}" -configuration Release -destination 'generic/platform=macOS' \
  ARCHS="x86_64 arm64" ONLY_ACTIVE_ARCH=NO CLANG_COVERAGE_MAPPING=NO clean build >"$BUILD_LOG" 2>&1; then
  tail -n 25 "$BUILD_LOG" >&2
  die "release build failed: $BUILD_LOG"
fi
python3 "$ROOT/Scripts/check_availability_warnings.py" "$BUILD_LOG"

PRODUCTS="$DD/Build/Products/Release"
BUILT_APP="$PRODUCTS/Taskbar.app"
DSYM="$PRODUCTS/Taskbar.app.dSYM"
BUNDLE_VERSION="$(plist_value "$BUILT_APP/Contents/Info.plist" CFBundleShortVersionString)"
VERSION="${release_version:-$BUNDLE_VERSION}"
BUILD="$(plist_value "$BUILT_APP/Contents/Info.plist" CFBundleVersion)"
[[ "$VERSION" =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.[1-9][0-9]*)?$ && "$BUILD" =~ ^[1-9][0-9]*$ ]] || die "unexpected version $VERSION ($BUILD)"
[[ "$BUNDLE_VERSION" == "${VERSION%%-*}" ]] || die "bundle and release version mismatch"
release_channel=stable
if [[ "$VERSION" == *-beta.* ]]; then release_channel=beta; fi
[[ "$(plist_value "$BUILT_APP/Contents/Info.plist" CFBundleIdentifier)" == "$APP_ID" ]] || die "unexpected app identifier"
[[ -d "$DSYM" ]] || die "missing debug symbols: $DSYM"

stem="Taskbar-$VERSION"
files=("$stem.dmg" "$stem.app.dSYM.zip" "$stem.sha256")
if [[ -n "$sparkle_account" ]]; then files+=("$stem.release.json"); fi
for name in "${files[@]}"; do
  if [[ -e "$DIST/$name" || -L "$DIST/$name" ]]; then
    die "$DIST/$name already exists; choose another output directory"
  fi
done

work="$(mktemp -d "$DIST/.taskbar-package.XXXXXX")"
# 검증 중단 또는 같은 버전의 동시 실행 시 이번 실행에서 연결한 파일만 되돌림.
complete=false
dmg_mounted=false
cleanup() {
  if [[ "$dmg_mounted" == true ]]; then
    detach_release_dmg "$work/check-dmg" >/dev/null || return 1
  fi
  if [[ "$complete" != true ]]; then
    for name in "${files[@]}"; do
      if [[ "$work/$name" -ef "$DIST/$name" ]]; then rm -f "$DIST/$name"; fi
    done
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

app="$work/stage/Taskbar.app"
sparkle_artifact="$ROOT/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle"
mkdir -p "$work/stage" "$work/dmg-stage" "$work/check-dmg"
ditto "$BUILT_APP" "$app"
plutil -replace TaskbarReleaseVersion -string "$VERSION" "$app/Contents/Info.plist"
plutil -replace TaskbarReleaseChannel -string "$release_channel" "$app/Contents/Info.plist"
install -m 644 "$sparkle_artifact/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
if [[ -n "$sparkle_account" ]]; then
  sparkle_bin="$sparkle_artifact/bin"
  # -p는 이미 저장된 공개 키만 조회. 키 생성 및 기본 Keychain 계정 사용 금지.
  public_key="$("$sparkle_bin/generate_keys" --account "$sparkle_account" -p)" || die "Sparkle account has no existing key"
  [[ "$public_key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "Sparkle account returned an invalid Ed25519 public key"
  if [[ -n "${TASKBAR_SPARKLE_PUBLIC_KEY:-}" ]]; then
    [[ "$public_key" == "$TASKBAR_SPARKLE_PUBLIC_KEY" ]] || die "Sparkle private/public key mismatch"
  fi
  sparkle_sign_args=(--account "$sparkle_account")
  if [[ -n "$sparkle_key_file" ]]; then
    # CI에서 서명 도구의 키체인 확인 창 방지. 공개 키를 조회한 계정과 같은 개인 키인지 대조.
    (umask 077; "$sparkle_bin/generate_keys" --account "$sparkle_account" -x "$work/check-key")
    python3 - "$sparkle_key_file" "$work/check-key" <<'PYKEY' || die "Sparkle key file differs from the selected account"
import base64
import pathlib
import sys
keys = [base64.b64decode(pathlib.Path(path).read_bytes().strip(), validate=True) for path in sys.argv[1:]]
sys.exit(keys[0] != keys[1])
PYKEY
    rm "$work/check-key"
    sparkle_sign_args=(--ed-key-file "$sparkle_key_file")
  fi
  plutil -replace SUFeedURL -string "$sparkle_feed" "$app/Contents/Info.plist"
  plutil -replace SUPublicEDKey -string "$public_key" "$app/Contents/Info.plist"
fi
strip_release_binary "$app/Contents/MacOS/Taskbar"
sign_release_app "$app" "$IDENTITY" "$ENTITLEMENTS" "$timestamp"

# 스테이징 사본과 압축 해제 사본에 동일한 서명·번들·실행 파일 검증 적용.
verify_app() {
  local candidate="$1" info="$1/Contents/Info.plist"
  codesign --verify --deep --strict "$candidate"
  [[ "$(plist_value "$info" CFBundleIdentifier)" == "$APP_ID" ]] || die "unexpected bundle identifier"
  [[ "$(plist_value "$info" CFBundleExecutable)" == "Taskbar" ]] || die "unexpected executable name"
  [[ "$(plist_value "$info" CFBundleShortVersionString)" == "$BUNDLE_VERSION" ]] || die "version mismatch"
  [[ "$(plist_value "$info" CFBundleVersion)" == "$BUILD" ]] || die "build number mismatch"
  [[ "$(plist_value "$info" TaskbarReleaseVersion)" == "$VERSION" ]] || die "release version mismatch"
  [[ "$(plist_value "$info" TaskbarReleaseChannel)" == "$release_channel" ]] || die "release channel mismatch"
  verify_release_binary "$candidate/Contents/MacOS/Taskbar"
  local notice updater="$candidate/Contents/Frameworks/Sparkle.framework/Versions/Current/Updater.app"
  for notice in LICENSE TRADEMARK.md; do
    cmp "$ROOT/$notice" "$candidate/Contents/Resources/$notice"
  done
  cmp "$sparkle_artifact/LICENSE" "$candidate/Contents/Resources/Sparkle-LICENSE.txt"
  if [[ "$notarize" == true ]]; then
    verify_identity "$candidate" true
    verify_identity "$updater" true
  fi
  if [[ -n "$sparkle_account" ]]; then
    [[ "$(plist_value "$info" SUFeedURL)" == "$sparkle_feed" ]] || die "Sparkle feed mismatch"
    [[ "$(plist_value "$info" SUPublicEDKey)" == "$public_key" ]] || die "Sparkle public key mismatch"
  fi
}

verify_app "$app"
app_uuids="$(uuids "$app/Contents/MacOS/Taskbar")"
dsym_uuids="$(uuids "$DSYM")"
[[ -n "$app_uuids" && "$app_uuids" == "$dsym_uuids" ]] || die "debug symbols do not match the executable"

if [[ "$notarize" == true ]]; then
  ditto -c -k --keepParent "$app" "$work/notarization.zip"
  notarize_file "$work/notarization.zip"
  xcrun stapler staple "$app"
fi

ditto "$app" "$work/dmg-stage/Taskbar.app"
ln -s /Applications "$work/dmg-stage/Applications"
hdiutil create -volname Taskbar -srcfolder "$work/dmg-stage" -format UDZO "$work/$stem.dmg" >/dev/null
codesign --force --sign "$IDENTITY" "$timestamp" "$work/$stem.dmg"
if [[ "$notarize" == true ]]; then
  verify_identity "$work/$stem.dmg" false
  notarize_file "$work/$stem.dmg"
  xcrun stapler staple "$work/$stem.dmg"
  xcrun stapler validate "$work/$stem.dmg"
  spctl --assess --type open --context context:primary-signature --verbose=4 "$work/$stem.dmg"
fi
codesign --verify --strict "$work/$stem.dmg"
hdiutil verify "$work/$stem.dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$work/check-dmg" "$work/$stem.dmg" >/dev/null
dmg_mounted=true
verify_app "$work/check-dmg/Taskbar.app"
if [[ "$notarize" == true ]]; then
  xcrun stapler validate "$work/check-dmg/Taskbar.app"
  spctl --assess --type execute --verbose=4 "$work/check-dmg/Taskbar.app"
fi
if ! detach_release_dmg "$work/check-dmg" >/dev/null; then
  # 아직 마운트된 경로를 삭제하거나 종료 시 다시 분리하지 않는다.
  trap - EXIT
  die "could not detach $work/check-dmg"
fi
dmg_mounted=false

ditto -c -k --sequesterRsrc --keepParent "$DSYM" "$work/$stem.app.dSYM.zip"
(cd "$work" && shasum -a 256 "$stem.dmg" "$stem.app.dSYM.zip" >"$stem.sha256")
"$ROOT/Scripts/verify_release_hashes.sh" "$VERSION" "$work"

if [[ -n "$sparkle_account" ]]; then
  signature="$("$sparkle_bin/sign_update" "${sparkle_sign_args[@]}" -p "$work/$stem.dmg")"
  "$sparkle_bin/sign_update" "${sparkle_sign_args[@]}" --verify "$work/$stem.dmg" "$signature"
  printf 'sparkle:edSignature="%s" length="%s"\n' "$signature" "$(stat -f %z "$work/$stem.dmg")"
  python3 "$ROOT/Scripts/release_feed.py" manifest --version "$VERSION" --build "$BUILD" \
    --archive "$work/$stem.dmg" --minimum-system-version "$(plist_value "$app/Contents/Info.plist" LSMinimumSystemVersion)" \
    --public-key "$public_key" --signature "$signature" --output "$work/$stem.release.json"
fi

# 기존 일반 파일과 심볼릭 링크 모두 보존. 모든 아카이브가 준비된 후 검증 목록을 마지막으로 공개.
python3 - "$work" "$DIST" "${files[@]}" <<'PYLINK'
import os
import sys

staging, destination, *files = sys.argv[1:]
for filename in files:
    os.link(os.path.join(staging, filename), os.path.join(destination, filename))
PYLINK
complete=true
printf '==> %s\n' "$DIST/$stem.sha256"
