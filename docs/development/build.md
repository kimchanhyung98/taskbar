---
type: Reference
title: 빌드와 리소스 구성
description: Xcode 타깃·의존성·번들·현지화·서명·패키징의 재구성 계약과 실행 제한.
tags: [build, resources, packaging]
sources:
  - id: project
    resource: taskbar 저장소의 Taskbar.xcodeproj/project.pbxproj 및 xcshareddata/xcschemes
    title: 빌드 타깃·설정·스킴
  - id: package
    resource: taskbar 저장소의 Taskbar.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved 및 package-lock.json
    title: 의존성 잠금
  - id: resources
    resource: taskbar 저장소의 Resources, App/TungstenEdge-Bridging-Header.h 및 App/Scenes/DockGlassBackdrop.swift
    title: 번들 리소스와 브리지
  - id: localization
    resource: taskbar 저장소의 Scripts/check_localization.py 및 Core/Support/AppLanguageOption.swift
    title: 카탈로그 검사·언어 선택 계약
  - id: commands
    resource: taskbar 저장소의 Makefile, .github/workflows/ci.yml 및 .swift-format
    title: 로컬·CI 빌드 규칙
  - id: packaging
    resource: taskbar 저장소의 Scripts/package_release.sh, install_local_release.sh, verify_release_hashes.sh 및 lib/release_binary.sh
    title: 기존 배포 스크립트의 입력·출력
  - id: policy
    resource: 오너가 지정한 taskbar 프로젝트 방침
    title: 앱 실행·문서·릴리스 제약
---

# 빌드와 리소스 구성

현재 Xcode 프로젝트의 재구성 명세.
프로젝트·스킴·앱 표시 이름은 `Taskbar`이며, 번들·설정·로그 식별자를 포크 전용으로 분리한 상태.[^policy][^project][^resources]
현재 식별자 기록은 새 릴리스 버전이나 배포 방식의 제안이 아님.

## 빌드 단위

| 타깃 | 종류 | 산출물 | 기본 식별자 |
|---|---|---|---|
| `Taskbar` | macOS 앱 | `Taskbar.app` | Release: `io.github.kimchanhyung98.taskbar`, Debug: `.debug` 접미사 |
| `TaskbarTests` | XCTest 번들 | `TaskbarTests.xctest` | `io.github.kimchanhyung98.taskbar.tests` |
| `window-lab` | 명령행 도구 | `window-lab` | `io.github.kimchanhyung98.taskbar.windowlab` |

앱과 검사 스킴은 `Taskbar`.
CLI 실행 스크립트는 `window-lab` 스킴으로 빌드 요청.
저장소의 공유 스킴 파일은 앱 스킴 한 개.
CLI 재구성 시 Xcode 자동 스킴 또는 `window-lab` 타깃을 연결한 스킴 필요.
앱 스킴의 TestAction은 Debug 검사 타깃 사용.
Launch·Analyze는 Debug, Profile·Archive는 Release 사용.[^project]
검사 타깃은 앱에 빌드 의존성이 있으나 `TEST_HOST`를 지정하지 않는 독립 검사 번들.
컴파일·단위 테스트와 GUI 앱 실행을 구분.[^project]

타깃별 소스 포함·제외 목록은 [타깃별 소스 구성](/docs/development/targets.md) 참조.
앱 진입점과 CLI의 `main.swift`를 같은 타깃에 넣지 않는 구성.[^project]

## 공통 컴파일 설정

| 설정 | 값 |
|---|---|
| SDK | `macosx` |
| 최소 실행 OS | `MACOSX_DEPLOYMENT_TARGET=12.0` |
| Swift 언어 모드 | `SWIFT_VERSION=5.0` |
| 동시성 검사 | `SWIFT_STRICT_CONCURRENCY=targeted` |
| C 언어 | `GCC_C_LANGUAGE_STANDARD=gnu17` |
| Objective-C | ARC·모듈 사용 |
| 가용성 경고 | `CLANG_WARN_UNGUARDED_AVAILABILITY=YES_AGGRESSIVE` |
| Debug | `DEBUG`, testability 활성화, DWARF |
| Release | whole-module 컴파일, `-O`, dSYM, assertion 비활성화 |

설정값의 기준은 Xcode 프로젝트.[^project]
최소 실행 OS와 빌드 SDK를 구분.
현재 CI는 macOS 26에서 Xcode 26을 선택하며 macOS 26 API의 가용성 분기 검사 수행.[^commands]
macOS 12 실제 실행 호환성은 컴파일 경고 검사만으로 확정 불가.

작업표시줄은 Swift/AppKit의 시각 효과 배경을 사용하며 별도 Objective-C 브리지 헤더는 없음.[^resources]
앱 런타임 라이브러리 검색 경로는 `@executable_path/../Frameworks`.
검사 번들은 여기에 `@loader_path/../Frameworks` 추가.[^project]

## 의존성

| 의존성 | 범위 | 고정 기준 |
|---|---|---|
| Sparkle | 앱 업데이트 프레임워크 | SPM 최소 `2.9.6`, 다음 major 전까지 허용 |
| Sparkle 잠금 | 현재 체크아웃 | `2.9.6`, revision `ac2def288cbff5cfc7df3ffef6abdf45b72bcb0a` |
| Husky | 개발용 Git 훅 | npm 요구 `^9.1.7`, 실제 설치는 `package-lock.json` 기준 |

Sparkle만 앱 타깃의 별도 패키지 프레임워크로 링크.
AppKit·SwiftUI·Combine·ApplicationServices·CoreGraphics 등은 OS SDK 모듈.[^project][^package]
npm 패키지는 앱 런타임에 포함하지 않음.[^commands]
새 의존성 추가에는 명확한 필요 근거가 필요한 프로젝트 규칙 적용.[^policy]

진단 전송은 사용자 동의 뒤 Foundation으로 PostHog Capture v1 호출. Debug·개발 버전의 테스트 토큰 조건과 전송 필드는 [외부 연동](/docs/system/integrations.md#진단-전송) 참조.

## 앱 번들

| 항목 | 현재 값 |
|---|---|
| 버전·빌드 | `0.19.0` / `60` |
| Info.plist | `Resources/Info.plist`, 자동 생성 비활성화 |
| 개발 언어 | `en` |
| 실행 파일 | `$(EXECUTABLE_NAME)` |
| bundle ID | `$(PRODUCT_BUNDLE_IDENTIFIER)` |
| 기본 이름·표시 이름 | `Taskbar` |
| 현지화 표시 이름 | 모든 지원 언어에서 `Taskbar` |
| 앱 아이콘 | asset 이름 `AppIcon` |
| principal class | `NSApplication` |
| 라이선스 표시 | GPL-3.0-or-later, 앱 리소스의 LICENSE 안내 |

버전값은 Debug·Release 앱과 CLI 설정에서 관리.
Info.plist의 짧은 버전과 빌드는 빌드 변수로 치환.[^project][^resources]
검사 타깃은 Info.plist 자동 생성.[^project]

앱 Copy Bundle Resources의 여섯 항목:

- `Resources/Assets.xcassets`.
- `Resources/AppIcon.icon`.
- `Resources/Localizable.xcstrings`.
- `Resources/InfoPlist.xcstrings`.
- `LICENSE`.
- `TRADEMARK.md`.

아이콘·이미지 원본은 리소스 파일이 필요.
문서에는 시각 디자인 세부를 싣지 않는 프로젝트 규칙 적용.[^policy][^resources]

작업표시줄 고정·작업·시작 메뉴 고정의 내부 드래그는 각각 `io.github.kimchanhyung98.taskbar.reorder.pin`, `.reorder.task`, `.start-menu-pin` UTI를 내보냄.
화면 기록 사용 목적은 `NSScreenCaptureUsageDescription`에 정의하며 실제 권한 상태와 별개.[^resources]

Apple Events 안내는 `NSAppleEventsUsageDescription`에 정의.
현재 entitlement 파일은 `Resources/Taskbar.entitlements`.
활성 entitlement는 `com.apple.security.automation.apple-events=true`이며 App Sandbox 설정 없음.[^resources]
이 entitlement와 실제 Finder Automation·Accessibility 권한 승인은 별개.[^policy]

Sparkle feed·공개키·자동 검사 기본값은 [외부 연동](/docs/system/integrations.md)에서 관리.
기본 번들에는 피드·공개키가 없으며, 유효한 배포 설정을 넣기 전에는 업데이터가 시작되지 않음.[^resources]

## 현지화

기본 문자열 카탈로그는 영어 원문을 키로 사용.
새 사용자 표시 문구는 카탈로그와 각 언어 번역에 함께 등록.[^policy][^localization]

지원 코드 3개:

```text
en ko ja
```

`Localizable.xcstrings`의 현재 항목 수는 현지화 검사 출력으로 확인.
`InfoPlist.xcstrings`의 현재 항목은 표시 이름·이름·Apple Events·화면 기록 안내의 4개.[^resources]
지원 언어는 카탈로그·Xcode `knownRegions`·`AppLanguageOption`·검사 스크립트의 `LANGUAGES`를 함께 맞추는 계약.[^localization]
동작별 언어 선택·재시작 처리·저장값은 [설정](/docs/system/settings.md) 참조.

검사 규칙:

1. `App/`, `Core/`, `Platform/`, `UI/`에서 사용자 문자열 키 수집.
2. 사용 키와 카탈로그 키의 누락·미사용 차이 검사.
3. 영어·한국어·일본어의 번역값과 정확한 지원 언어 집합 검사.
4. 원문·번역의 형식 지정자와 순서 비교.
5. Info.plist 현지화 키·언어 검사.
6. 한국어·일본어에 영어 원문이 남았는지 검사. 앱 이름·OS 이름·`OK` 등 공통 표기 제외.

SwiftUI의 `alert` 제목도 사용자 문자열 키 수집에 포함.

Debug 설정창에서 여는 개발 콘솔 `App/Scenes/ContentView.swift`는 문자열 수집 예외.[^localization]
실행 연결은 [타깃별 소스 구성](/docs/development/targets.md) 참조.
검사 통과를 위해 원문 키·번역 placeholder의 타입과 순서를 유지.
번역 문구의 자연스러움은 자동 키 검사와 별도 검토 대상.

## 로컬 환경 재구성

전제 조건은 macOS, Xcode와 선택된 Command Line Tools, npm.
`NSGlassEffectView`를 직접 참조하므로 해당 타입이 있는 macOS 26 SDK 필요.[^resources]
현재 CI와 같은 빌드 환경은 Xcode 26.[^commands]

1. Xcode 프로젝트·리소스·잠금 파일 배치.
2. `make init`으로 npm 의존성·Git 훅 설치 및 Swift 패키지 확인.
3. `make lint` 실행.
4. `make build`로 서명 없는 컴파일 확인.
5. `make test`로 단위 테스트·가용성 경고 확인.

`make init`의 npm 캐시는 `/tmp/taskbar-npm-cache`.
서명 없는 빌드·테스트는 `build/VerificationDerivedData` 사용.
개발 앱은 `build/DerivedData`에 따로 빌드해 검증 과정에서 실행용 번들을 변경하지 않음.
기본 검사 로그는 `build/xcodebuild-test.log`.[^commands]
명령별 세부 조건은 [개발과 검증](/docs/development/verification.md) 참조.

Debug와 Release는 별도 번들 ID 사용. 앱 실행·설치는 컴파일 검사와 구분하며, 실행 중인 설치본과 사용자의 설정·권한을 보호해야 함.[^policy]

## 기존 패키징 스크립트의 계약

taskbar의 릴리스 방식은 미정.
아래는 현재 패키징 스크립트의 동작 설명. 앱·프로젝트 이름은 Taskbar로 변경했으며, 다운로드 서버와 배포 산출물 규칙은 별도 배포 준비 작업 대상.[^policy][^packaging]

| 스크립트 | 입력·출력·영향 |
|---|---|
| `package_release.sh` | Developer ID·공증 프로필·Sparkle 서명 키 필요, 서명·공증한 zip·dmg와 검증 정보 생성 |
| `install_local_release.sh` | Release universal 빌드·서명 후 `/Applications/Taskbar.app` 교체, 실행 중 대상 프로세스 종료 |
| `verify_release_hashes.sh VERSION` | 로컬 `dist`와 `.app`·`.cn` 다운로드 서버의 파일 해시 비교, 실제 네트워크 요청 |
| `lib/release_binary.sh` | 배포 바이너리 strip과 두 아키텍처·coverage·심볼 검사 |

패키징 단계:

1. 서명 인증서·공증 프로필·프로젝트 설정 사전 확인.
2. 현지화·디버그 스위치·단위 테스트·가용성 검사.
3. `ARCHS="x86_64 arm64"`, `ONLY_ACTIVE_ARCH=NO`, `CLANG_COVERAGE_MAPPING=NO`로 Release 빌드.
4. 임시 배포 사본 구성 및 GPL 라이선스 포함.
5. 주 실행 파일의 디버그·로컬·Swift 심볼 strip.
6. 두 아키텍처와 coverage 계측 부재 확인.
7. 비샌드박스용 Sparkle 구성에서 XPCServices 제거.
8. Sparkle Updater·Autoupdate부터 framework·앱 순서로 서명.
9. 앱에 hardened runtime·timestamp·Apple Events entitlement 적용.
10. 앱 공증 완료 후 staple·서명·권한·버전·업데이트 설정 확인.
11. DMG 작성·서명·공증·staple.
12. 최종 산출물·해시·업데이트 서명 생성.

스크립트는 임시 staging 결과의 검증 후 배포 디렉토리 반영.[^packaging]
공증 프로필 기본값은 `tungsten-edge-notary`.
인증서·공증 자격·업데이트 개인키는 저장소 문서에서 복구할 수 없는 외부 입력.[^packaging]
현재 공개키가 있어도 같은 키로 서명할 개인키를 재생성할 수 없음.
실제 배포에는 별도 운영 결정과 자격 구성이 필요한 상태.[^policy]

태그·릴리스 전 버전 제안과 오너의 명시적 승인 필수.[^policy]
문서·컴파일 검증을 이유로 설치·패키징·업로드 스크립트를 자동 실행하지 않는 절차.

[^project]: [Xcode 프로젝트](/Taskbar.xcodeproj/project.pbxproj), [앱 스킴](/Taskbar.xcodeproj/xcshareddata/xcschemes/Taskbar.xcscheme).
[^package]: [SPM 잠금](/Taskbar.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved), [npm 명세](/package.json), [npm 잠금](/package-lock.json).
[^resources]: [Info.plist](/Resources/Info.plist), [entitlement](/Resources/Taskbar.entitlements), [리소스](/Resources), [번역](/Resources/Localizable.xcstrings), [번들 번역](/Resources/InfoPlist.xcstrings), [브리지](/App/Scenes/DockGlassBackdrop.swift), [macOS 26 타입 사용](/App/Scenes/DockGlassBackdrop.swift).
[^localization]: [현지화 검사](/Scripts/check_localization.py), [언어 선택](/Core/Support/AppLanguageOption.swift).
[^commands]: [Makefile](/Makefile), [CI](/.github/workflows/ci.yml), [포맷 설정](/.swift-format).
[^packaging]: [패키징](/Scripts/package_release.sh), [로컬 설치](/Scripts/install_local_release.sh), [배포 해시 검사](/Scripts/verify_release_hashes.sh), [바이너리 검사](/Scripts/lib/release_binary.sh).
[^policy]: 오너가 지정한 taskbar 프로젝트 방침.
