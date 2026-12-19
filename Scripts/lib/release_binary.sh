# shellcheck shell=bash
# 패키징·로컬 설치에서 공유하는 함수만 정의. 파일 로드 시 빌드·서명 실행 없음.
# Release는 CLANG_COVERAGE_MAPPING=NO로 빌드하고 스테이징 사본의 심볼 제거 후 다시 서명.
# 일반 build는 설치 후처리를 실행하지 않으므로 최종 실행 파일을 직접 검증.
# 호출자가 fn || die 형태를 사용하면 set -e가 비활성화되므로 각 명령의 종료 상태 확인.

# 검사 직후 볼륨이 사용 중인 경우(EBUSY)에만 재시도하고 강제 분리는 하지 않는다.
detach_release_dmg() {
  local mount_path="$1" attempt status
  for attempt in 1 2 3 4 5; do
    if hdiutil detach "$mount_path"; then
      return 0
    else
      status=$?
    fi
    if [[ "$status" -ne 16 || "$attempt" -eq 5 ]]; then return "$status"; fi
    sleep "$attempt" || return 1
  done
}

# 디버그 맵·로컬·Swift 심볼 제거. LC_UUID는 보존해 dSYM 매칭 유지, 기존 서명은 무효화.
strip_release_binary() {
  local binary="$1" log status=0
  log="$(mktemp "${TMPDIR:-/tmp}/taskbar-strip.XXXXXX")" || return 1
  xcrun strip -T -x -S "$binary" 2>"$log" || status=$?
  grep -v 'will invalidate the code signature' "$log" >&2 || true
  rm -f "$log"
  if [[ "$status" -ne 0 ]]; then
    printf 'strip failed (exit %s): %s\n' "$status" "$binary" >&2
    return 1
  fi
}

# 두 아키텍처 모두 커버리지 계측과 불필요한 심볼이 없는지 검사.
verify_release_binary() {
  local binary="$1" archs arch sizes symbols counts defined stabs swift named unknown bytes

  [[ -f "$binary" ]] || { printf 'release binary not found: %s\n' "$binary" >&2; return 1; }
  archs="$(lipo -archs "$binary")" || { printf 'lipo could not read %s\n' "$binary" >&2; return 1; }
  if [[ " $archs " != *' arm64 '* || " $archs " != *' x86_64 '* ]]; then
    printf 'release binary must contain arm64 and x86_64, has: %s\n' "${archs:-<none>}" >&2
    return 1
  fi

  for arch in $archs; do
    sizes="$(size -m -arch "$arch" "$binary")" || { printf 'size failed on %s (%s)\n' "$binary" "$arch" >&2; return 1; }
    # 해석하지 못한 출력을 계측 없음으로 오판하지 않도록 기본 세그먼트 확인.
    [[ "$sizes" == *'Segment __TEXT'* ]] || { printf 'unexpected size output for %s\n' "$arch" >&2; return 1; }
    if [[ "$sizes" == *'__LLVM_COV'* || "$sizes" == *'__llvm_prf_'* ]]; then
      printf '%s carries code-coverage instrumentation - build with CLANG_COVERAGE_MAPPING=NO\n' "$arch" >&2
      return 1
    fi

    # nm 출력은 stab·정의된 심볼·미정의 심볼로 분류. 모르는 형식은 검증 실패 처리.
    # strip이 남기는 OPT stab, 익명화 표시, Objective-C 메서드·런타임 메타데이터만 허용.
    symbols="$(nm -ap -arch "$arch" "$binary")" || { printf 'nm failed on %s (%s)\n' "$binary" "$arch" >&2; return 1; }
    counts="$(awk '
      $2 == "-" && NF >= 5 { if ($5 != "OPT") stabs++; next }
      NF >= 3 && $1 ~ /^[0-9a-f]+$/ && $2 ~ /^[A-Za-z]$/ {
        defined++
        if ($3 ~ /^_\$[sS]/) swift++
        else if ($2 ~ /^[a-z]$/ && $3 !~ /^(<redacted|[-+]\[|_OBJC_)/) named++
        next
      }
      NF >= 2 && $1 == "U" { next }
      { unknown++ }
      END { print defined + 0, stabs + 0, swift + 0, named + 0, unknown + 0 }
    ' <<<"$symbols")" || { printf 'could not parse nm output for %s\n' "$arch" >&2; return 1; }
    read -r defined stabs swift named unknown <<<"$counts"
    if ! [[ "$defined" =~ ^[0-9]+$ && "$stabs" =~ ^[0-9]+$ && "$swift" =~ ^[0-9]+$ && "$named" =~ ^[0-9]+$ && "$unknown" =~ ^[0-9]+$ ]]; then
      printf 'could not parse nm output for %s\n' "$arch" >&2
      return 1
    fi
    if [[ "$unknown" -ne 0 || "$defined" -eq 0 ]]; then
      printf 'unexpected nm output for %s (%s unrecognised lines, %s defined symbols)\n' "$arch" "$unknown" "$defined" >&2
      return 1
    fi
    if [[ "$stabs" -ne 0 || "$swift" -ne 0 || "$named" -ne 0 ]]; then
      printf '%s symbol table is not stripped (debug stabs=%s, Swift symbols=%s, named locals=%s)\n' \
        "$arch" "$stabs" "$swift" "$named" >&2
      return 1
    fi
  done

  bytes="$(stat -f %z "$binary")" || return 1
  printf '    release binary: %s bytes, archs=%s, no coverage instrumentation, symbols stripped\n' "$bytes" "$archs"
}

# 스테이징한 앱의 Sparkle 실행 파일부터 바깥 번들 순으로 서명.
sign_release_app() {
  local app="$1" identity="$2" entitlements="$3" timestamp="${4:---timestamp=none}"
  local signing_options=runtime
  # ad hoc 서명에는 Team ID가 없어 library validation으로 자체 framework도 로드 불가.
  if [[ "$identity" == - ]]; then signing_options=0; fi
  local framework="$app/Contents/Frameworks/Sparkle.framework"
  local version="$framework/Versions/Current" nested signed_entitlements app_details framework_details app_team framework_team
  [[ -d "$framework" ]] || { echo "Sparkle.framework가 없습니다." >&2; return 1; }
  # 샌드박스 앱용 XPC 서비스와 이를 가리키는 링크를 함께 제거.
  rm -rf "$version/XPCServices" "$framework/XPCServices" || return 1
  for nested in "$version/Updater.app" "$version/Autoupdate" "$framework"; do
    [[ -e "$nested" ]] || { printf 'Sparkle 실행 파일이 없습니다: %s\n' "$nested" >&2; return 1; }
    codesign --force --sign "$identity" --options "$signing_options" "$timestamp" "$nested" || return 1
  done
  codesign --force --sign "$identity" --options "$signing_options" "$timestamp" --entitlements "$entitlements" "$app" || return 1
  codesign --verify --deep --strict "$app" || return 1
  app_details="$(codesign -dvvv "$app" 2>&1)" || return 1
  framework_details="$(codesign -dvvv "$framework" 2>&1)" || return 1
  app_team="$(sed -n 's/^TeamIdentifier=//p' <<<"$app_details")"
  framework_team="$(sed -n 's/^TeamIdentifier=//p' <<<"$framework_details")"
  [[ -n "$app_team" && "$app_team" == "$framework_team" ]] || { echo "앱과 Sparkle의 Team ID가 다릅니다." >&2; return 1; }
  if [[ "$identity" != - ]]; then
    grep -Eq '^CodeDirectory .*flags=[^ ]*runtime' <<<"$app_details" || { echo "앱 서명에 hardened runtime이 없습니다." >&2; return 1; }
  fi
  signed_entitlements="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)" || return 1
  if ! python3 -c 'import plistlib, sys; sys.exit(plistlib.loads(sys.stdin.buffer.read()).get("com.apple.security.automation.apple-events") is not True)' <<<"$signed_entitlements"; then
    echo "서명에 Finder 자동화 권한이 없습니다." >&2
    return 1
  fi
}
