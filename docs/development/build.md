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
    resource: taskbar 저장소의 Resources 및 App/Scenes/DockGlassBackdrop.swift
    title: 번들 리소스와 배경 구현
  - id: localization
    resource: taskbar 저장소의 Scripts/check_localization.py, Scripts/tests/test_release_localization.py 및 Core/Support/AppLanguageOption.swift
    title: 카탈로그 검사·언어 선택 계약
  - id: startup
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift 및 App/Composition/SettingsCoordinator.swift
    title: 이전 인스턴스 종료와 단축키·Dock 설정 복원 순서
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
CI는 Intel 기반 macOS 15 러너에 설치된 최신 Xcode 26을 선택해 빌드 로그의 API 가용성 경고를 검사.[^commands]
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

진단 전송은 사용자 동의 뒤 Foundation으로 PostHog Capture v1 호출.
Debug·개발 버전의 테스트 토큰 조건과 전송 필드는 [외부 연동](/docs/system/integrations.md#진단-전송) 참조.

## 앱 번들

| 항목 | 현재 값 |
|---|---|
| 프로젝트 기본 버전·빌드 | `1.0.0` / `62` |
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
패키징·로컬 Release 설치 스크립트는 앱 서명에 `Resources/Taskbar.entitlements`를 적용하고 `com.apple.security.automation.apple-events=true`를 확인.[^packaging]
이 파일에 App Sandbox 설정은 없으며 Xcode 앱 타깃에는 `CODE_SIGN_ENTITLEMENTS` 지정 없음.[^resources][^project]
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
4. 소스 키를 기준으로 영어를 포함한 각 번역의 서식 인자 번호·타입과 사용 횟수 비교.
5. `Info.plist`의 `CFBundleDisplayName`·`CFBundleName`·`*UsageDescription` 키가 `InfoPlist.xcstrings`에 있는지 확인하고 언어별 번역 검사.
6. 한국어·일본어에 영어 원문이 남았는지 검사.
   앱 이름·OS 이름·`OK` 등 공통 표기 제외.

SwiftUI의 `alert` 제목도 사용자 문자열 키 수집에 포함.

Debug 설정 창에서 여는 개발 콘솔(`App/Scenes/ContentView.swift`)의 UI 문구도 현지화 검사에 포함.[^localization]
실행 연결은 [타깃별 소스 구성](/docs/development/targets.md) 참조.
번역에서 인자 순서를 바꾸려면 모든 인자에 위치를 지정한다.
예를 들어 `%@ %d`는 `%2$d %1$@`로 바꿀 수 있다.
`%%`는 인자 번호를 사용하지 않으며 원문과 같은 횟수로 유지한다.
번역 문구의 자연스러움은 자동 키 검사와 별도 검토 대상.

## 로컬 환경 재구성

전제 조건은 macOS, Xcode와 선택된 Command Line Tools, npm.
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

Debug와 Release는 별도 번들 ID 사용.
설치본이나 쓰기 가능한 DerivedData의 Debug 앱을 실행하면 기존 Debug·Release Taskbar에 정상 종료를 요청하며, 3초 뒤에도 남은 인스턴스는 강제 종료한다.
단축키 등록은 이전 앱의 종료를 기다리지 않는다.
점유 충돌이 발생한 조합은 이전 인스턴스가 모두 종료된 뒤 단축키가 활성 상태이면 다시 등록한다.[^startup]
Dock 세션은 이전 인스턴스의 종료를 최대 5초간 기다린 뒤 다른 빌드와 현재 빌드 순서로 복원 기록을 처리한다.[^startup]
실행 중인 이전 앱이 없어도 두 빌드의 저장소를 확인하므로 복원 실패 후 재실행할 때도 남은 기록을 재시도한다.
다른 빌드의 복원에 실패하면 새 Dock 쓰기를 막아 숨겨진 상태가 원래 값으로 저장되지 않도록 한다.
앱 실행·설치는 컴파일 검사와 구분하며, 실행 중인 설치본과 사용자의 설정·권한을 보호해야 함.[^policy]

## 패키징 스크립트의 계약

공개 배포 자동화와 Apple·GitHub 사전 조건은 [배포](/docs/development/release.md) 참조.
기본 로컬 패키징과 공개 서명·공증을 구분.[^packaging]

| 스크립트 | 입력·출력·영향 |
|---|---|
| `package_release.sh [--notarize] [출력 디렉터리]` | 기본은 ad hoc 로컬 DMG·dSYM ZIP·SHA-256 생성. `--notarize`는 명시한 Developer ID·공증 프로필 필요 |
| `install_local_release.sh [설치 디렉터리]` | 기본 `/Applications`에 Release 앱 설치. 다른 앱·심볼릭 링크·실행 중인 대상 앱이면 중단 |
| `verify_release_hashes.sh VERSION [디렉터리]` | 지정한 버전의 로컬 DMG·dSYM 두 파일을 해시 목록과 비교. 네트워크 요청 없음 |
| `lib/release_binary.sh` | 바이너리 strip, 두 아키텍처·coverage·심볼, Sparkle 내부부터 앱까지 서명·권한 검사 |

패키징 단계:

1. `TASKBAR_RELEASE_VERSION`과 `TASKBAR_RELEASE_BUILD`를 함께 지정하면 해당 버전·양의 빌드 번호 사용.
   생략하면 프로젝트 설정 사용.
   번들의 `CFBundleShortVersionString`에는 숫자 버전만 기록하고 `TaskbarReleaseVersion`·파일명·피드에는 베타 접미사까지 유지.
2. 현지화·디버그 스위치·단위 테스트·가용성 검사.
3. `ARCHS="x86_64 arm64"`, `ONLY_ACTIVE_ARCH=NO`, `CLANG_COVERAGE_MAPPING=NO`로 Release 빌드.
4. 임시 사본에서 심볼 제거 후 Sparkle Updater·Autoupdate → framework → 앱 순서로 서명.
5. 앱과 framework의 Team ID 일치와 Apple Events entitlement 확인.
   인증서 서명에는 hardened runtime 필수.
6. 두 아키텍처·coverage 계측 부재·심볼·버전·번들 식별자·dSYM UUID 확인.
   앱 리소스의 `LICENSE`·`TRADEMARK.md`는 저장소 원본과, `Sparkle-LICENSE.txt`는 빌드에 사용한 Sparkle 라이선스와 비교.
7. `--notarize`일 때 앱 공증·staple 후 DMG 공증·staple·Gatekeeper 검사.
8. 최종 DMG를 읽기 전용으로 마운트해 `verify_app`으로 앱 번들을 검사.
   공증 패키지는 내부 앱의 공증 티켓과 Gatekeeper 검사도 수행.
   DMG에는 앱과 Applications 바로가기만 두고 라이선스 문서는 앱 리소스에 보존.
   마운트 해제 후 DMG·dSYM ZIP의 해시 목록을 만들고 결과를 출력 디렉터리에 추가.[^packaging]

`TASKBAR_SIGNING_IDENTITY`가 없으면 ad hoc 서명 사용.
ad hoc 서명은 자체 framework 로드를 위해 hardened runtime을 끄며, 인증서 서명은 기존 보호 유지.
공증에는 Developer ID Application 이름과 `TASKBAR_NOTARY_PROFILE`이 필요하며 기본 인증서·공증 프로필을 가정하지 않음.
Sparkle 배포 패키지는 `--notarize`, 기존 키체인 계정 `TASKBAR_SPARKLE_ACCOUNT`, HTTPS 주소 `TASKBAR_SPARKLE_FEED_URL`을 함께 지정.
서명 전에 번들에 피드와 공개키를 넣고, 최종 DMG의 업데이트 서명과 `.release.json`을 생성.
선택적인 `TASKBAR_SPARKLE_PRIVATE_KEY_FILE`은 지정한 계정과 같은 키인지 검사.[^packaging]

기존 산출물은 덮어쓰지 않으며 같은 버전 파일이 있으면 다른 출력 디렉터리가 필요.
로컬 설치도 대상 앱을 강제 종료하지 않으며, 검증한 임시 사본을 같은 볼륨에서 교체.
개인키·인증서·공증 자격은 저장소 문서에서 복구할 수 없는 외부 입력.[^packaging]

태그·릴리스 전 버전 제안과 오너의 명시적 승인 필수.[^policy]
컴파일 검사, 로컬 패키징, 실제 Developer ID 서명·공증·공개 다운로드·업데이트 설치를 각각 구분.

[^project]: [Xcode 프로젝트](/Taskbar.xcodeproj/project.pbxproj), [앱 스킴](/Taskbar.xcodeproj/xcshareddata/xcschemes/Taskbar.xcscheme).
[^package]: [SPM 잠금](/Taskbar.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved), [npm 명세](/package.json), [npm 잠금](/package-lock.json).
[^resources]: [Info.plist](/Resources/Info.plist), [entitlement](/Resources/Taskbar.entitlements), [리소스](/Resources), [번역](/Resources/Localizable.xcstrings), [번들 번역](/Resources/InfoPlist.xcstrings), [배경 구현](/App/Scenes/DockGlassBackdrop.swift).
[^localization]: [현지화 검사](/Scripts/check_localization.py), [현지화 회귀 검사](/Scripts/tests/test_release_localization.py), [언어 선택](/Core/Support/AppLanguageOption.swift).
[^startup]: [인스턴스 종료·단축키 등록](/App/Entry/AppDelegate.swift), [Dock 세션 시작](/App/Composition/SettingsCoordinator.swift).
[^commands]: [Makefile](/Makefile), [CI](/.github/workflows/ci.yml), [포맷 설정](/.swift-format).
[^packaging]: [패키징](/Scripts/package_release.sh), [로컬 설치](/Scripts/install_local_release.sh), [배포 해시 검사](/Scripts/verify_release_hashes.sh), [바이너리 검사](/Scripts/lib/release_binary.sh).
[^policy]: 오너가 지정한 taskbar 프로젝트 방침.
