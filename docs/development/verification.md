---
type: Playbook
title: 개발과 검증
description: 로컬 빌드·검사 명령과 앱 실행 전제 조건, 변경 검증 범위.
tags: [development, testing]
sources:
  - id: policy
    resource: 오너가 지정한 taskbar 프로젝트 방침
    title: 변경·실행·릴리스 규칙
  - id: makefile
    resource: taskbar 저장소의 Makefile
    title: 로컬 검사와 빌드 명령
  - id: ci
    resource: taskbar 저장소의 .github/workflows/ci.yml
    title: CI 검사 환경과 단계
  - id: runner
    resource: taskbar 저장소의 Scripts/build_and_run.sh
    title: 빌드·서명·실행 스크립트
  - id: xcode
    resource: taskbar 저장소의 Taskbar.xcodeproj/project.pbxproj
    title: 앱·실험 도구·테스트 빌드 설정
  - id: contract-tests
    resource: taskbar 저장소의 Tests/Unit/AppTrackerPeriodicBatchTests.swift, TaskbarPinOrderTests.swift, WindowDisplayMoveTests.swift 및 PermissionOnboardingTests.swift
    title: 도메인별 회귀 테스트
---

# 개발과 검증

현재 빌드·검사 진입점은 `Makefile`과 `Scripts/build_and_run.sh`.[^makefile][^runner]
앱 실행에는 번들 ID·서명·기존 앱 종료 조건 적용.[^policy]
기능별 소스 연결은 [아키텍처](/docs/development/architecture.md) 참조.

## 환경

- 앱 최소 실행 대상은 macOS 12.0.[^xcode]
- CI 빌드 환경은 Intel 기반 macOS 15 러너(`macos-15-intel`)와 Xcode 26.[^ci]
- 빌드 SDK와 최소 실행 OS는 별도 기준이며, CI에서 macOS 버전 호환성 경고 검사.[^ci][^xcode]
- Xcode 프로젝트는 `Taskbar.xcodeproj`.[^makefile]
- 앱·검사 스킴은 `Taskbar`.[^makefile]
- `npm` 의존성은 개발용 Git 훅 관리에 사용.[^makefile]

`make init`은 npm 패키지·Git 훅 설치와 Swift 패키지 확인 수행.[^makefile]

## 기본 명령

| 명령 | 수행 내용 |
|---|---|
| `make lint` | 현지화 키·번역 카탈로그, 디버그 스위치 등록과 배포 도구 검사 |
| `make test` | 서명 없는 단위 테스트와 macOS 가용성 경고 검사 |
| `make check` | lint·format-check·test 순서로 실행 |
| `make build` | 서명 없는 앱 컴파일 확인 |
| `make format FILES="경로.swift"` | 지정한 Swift 파일에 `.swift-format` 적용 |
| `make format-check` | 전체 Swift 소스 포맷 검사. `FILES="경로.swift"`로 대상 지정 가능 |

서명 없는 빌드와 단위 테스트의 Derived Data 경로는 `build/VerificationDerivedData`.
단위 테스트 로그는 `build/xcodebuild-test.log`.[^makefile]
테스트 대상이 0개인 필터 실행은 해당 기능의 검증 근거가 아님.

`make test`는 `xcodebuild test` 명령 실행 후 Python 가용성 경고 검사 수행.
Bash의 `pipefail`로 테스트 명령·로그 저장의 실패 전달.[^makefile]

## 앱 실행 전제 조건

Release 번들 ID는 `io.github.kimchanhyung98.taskbar`, Debug는 `.debug` 접미사 사용.[^xcode]
아래 실행·설치 절차는 사용 중인 앱·설정·권한을 보호할 수 있는 조건에서 적용.[^policy]

1. `/Applications/Taskbar.app`이 실행 중이면 먼저 종료.
2. 저장소 루트에서 `make run` 실행.
3. Debug 번들 ID `io.github.kimchanhyung98.taskbar.debug`를 사용하는 개발 앱에서 검증.[^xcode][^runner]
4. 창 추적·전환을 확인하려면 macOS의 손쉬운 사용 설정에서 개발 앱의 허용 상태 확인.

개발 앱은 `build/DerivedData/Build/Products/Debug/Taskbar.app`에 생성.
코드 변경 후 `make run`으로 다시 빌드·실행.
핫 리로드 없음.
스크립트는 같은 경로의 이전 개발 앱에 정상 종료를 요청하고 최대 5초 대기.
종료되지 않으면 강제 종료하지 않고 빌드 중단.
설치된 Release 앱의 실행 여부는 빌드 전후에 확인하며 실행 중이면 개발 앱을 열지 않음.[^runner]

`make run`과 Xcode의 Run은 개발 앱에 `--reset-taskbar-settings`를 전달.
첫 실행 테마 선택이 끝난 앱은 선택한 테마의 기본값을 복원하고 시작 메뉴의 고정 앱과 순서를 macOS Dock에서 다시 읽음.
최초 테마 선택이 대기 중이면 안내 창에서 선택.
`~/.config/taskbar/settings.json`이 있으면 이 초기화를 생략하고 [자동 구성 적용 규칙](/docs/system/configuration.md#시작-시-구성-파일-자동-적용)을 따름.
파일이 잘못되어도 기존 설정을 지우지 않음.
서명 없는 컴파일 전용 `make build` 산출물은 직접 실행하지 않음.[^runner][^makefile]
Debug와 Release는 각각 별도 환경설정 도메인 사용.[^xcode]

`make run`은 `TASKBAR_SIGNING_IDENTITY`에 지정한 코드 서명 이름 또는 해시를 우선 사용.
지정한 값이 없고 유효한 서명 ID가 하나면 해당 ID를 선택.
여러 개면 명시적으로 선택해야 함.
유효한 ID가 없으면 경고를 표시하고 ad hoc 서명 사용.
Debug 번들 ID와 서명을 검증한 뒤 실행.
인증서를 사용한 빌드는 재빌드 뒤에도 유지되는 서명 식별 조건인지 확인.
`--debug`도 같은 빌드·서명 검증을 거친 뒤 LLDB로 실행.[^runner]

## 진단 경로

| 모드 | 역할 |
|---|---|
| `--logs` | 앱 실행과 프로세스 로그 스트리밍 |
| `--telemetry` | 앱 실행 후 Debug·Release 번들 ID의 로컬 로그 서브시스템 스트리밍 |
| `--launch-trace` | 앱 실행 추적을 `/tmp/launch-trace.log`에 기록 |
| `--verify` | 빌드·서명·실행 후 프로세스 존재 확인 |
| `--lab` | WindowLab에 인자를 그대로 전달. 인자가 없으면 현재 창을 관측 |
| `--lab-minimize`, `--lab-close` | 선택한 실제 창을 최소화·복원하거나 닫음 |
| `--lab-replay`, `--lab-placement`, `--lab-transition` | 관찰·배치·상태 전이 시나리오를 각각 재생 |

모드 정의의 근거는 실행 스크립트.[^runner]
`--telemetry`는 여기서 로컬 로그 명령의 이름.[^runner]
`--verify`의 성공은 실제 창 전환·다중 화면 동작 검증과 별개.[^runner]
실제 창을 조작하는 명령과 JSON 재생 명령의 인자·기본값은 [WindowLab](/docs/development/window-lab.md#명령과-부작용) 참조.

## 변경 검증

- 창 추적·손쉬운 사용·식별·수명·권한·전체 화면 변경 전에 관련 테스트 기준선 확인.[^policy]
- 버그 수정과 동작 변경에는 해당 판단을 검증하는 집중 회귀 테스트 추가.[^policy]
- 수정한 Swift 파일 포맷 후 lint·테스트 실행.[^policy]
- 사용자 동작 변경 시 README와 해당 `docs` 페이지 갱신.[^policy]
- OS 창 동작은 실행 가능한 환경에서 실제 앱으로 별도 확인 필요.
- 로컬 검사 결과와 CI 결과, 앱 실행 검증 결과를 구분.

CI는 `main` push와 `main` 대상 PR에서 아래 개별 검사 단계 실행.[^ci]

| CI 단계 | 실행 명령 |
|---|---|
| Swift format check | `make format-check` |
| Localization catalog check | `python3 Scripts/check_localization.py` |
| Debug-switch registry check | `python3 Scripts/check_debug_switches.py` |
| Release logic tests | `python3 -m unittest discover -s Scripts/tests -p 'test_release_*.py'` |
| Unit tests | `xcodebuild test` |
| Cross-version conformance check | `python3 Scripts/check_availability_warnings.py build/xcodebuild-test.log` |

CI의 단위 테스트 단계는 `build/DerivedData`를 사용하며 파이프라인 실패를 전달하고 전체 `TEST SUCCEEDED` 표식 확인.[^ci]
CI 여부만으로 테스트를 제외하지 않음.
WindowServer의 클릭 대상 검사는 화면 없음·잠금·디스플레이 절전·비콘솔 세션에서만 건너뜀.
세부 조건은 아래 도메인별 검증 경계의 `ManualPanelHostTests` 참조.
일반 CI에는 서명·공증·배포 단계 없음.
별도 [Release 워크플로](/docs/development/release.md)는 태그 또는 수동 요청으로 실행.[^ci]
태그 생성·릴리스는 버전 제안 뒤 오너의 명시적 승인 필요.[^policy]

## 도메인별 검증 경계

| 변경 영역 | 관련 테스트 예 | 단위 테스트가 확인하는 범위 | 실제 환경에서 별도 확인할 내용 |
|---|---|---|---|
| 창 목록 수집 | `AppTrackerPeriodicBatchTests` | PID별 수집, 오래된 결과 제외, 읽기 실패 시 기존 상태 유지 | 대상 앱의 실제 AX 응답과 창 수명 |
| 앱 보존·배치 | `KeptAppStoreTests`, `TaskbarPinOrderTests` | 고정·해제·재정렬, 저장 형식 이전, 고정·작업 순서의 독립 복원 | 실제 드래그 위치와 메뉴 선택 |
| 작업표시줄 모서리 | [ManualPanelHostTests](/Tests/Unit/ManualPanelHostTests.swift) | 투명도 설정 100에서 실제 배경을 오프스크린으로 그려 중앙의 알파가 0보다 크고 네 모서리의 알파가 중앙과 일치하는지 확인 | WindowServer가 아래쪽 두 모서리의 클릭 대상으로 패널을 선택하는지 확인. 화면 없음·잠금·디스플레이 절전·비콘솔 세션에서는 이 검사만 건너뜀 |
| Dock 알림 배지 | `BadgeStoreTests`, `WindowTitleTooltipTests` | 표시 중인 실행 앱 순회, 앱 종료·목록 변경 시 이전 결과 폐기, 배지 크기와 아이콘 기준 위치 | 실제 Dock 배지가 생기거나 지워질 때 여러 화면의 아이콘·툴팁 갱신 |
| 브라우저 메뉴 | `BrowserMenuCommandTests` | 지원 번들 식별, 브라우저별 단축키 판별, 비활성·중복 항목 제외 | 실행 중인 브라우저의 PID·AX 메뉴 항목 확인, 해당 앱에서 실제 새 탭·비공개 창이 열리는지 확인 |
| 데스크톱별 창 표시 | `TaskbarDesktopFilterTests`, `StripProjectionTests`, `AppTrackerDisplayAttributionTests` | 창의 소속·CG 표시 변경, 최소화·숨김 창의 모니터 이동과 복원, 고정 앱과 작업 순서 보존 | 실제 데스크톱 전환, Mission Control에서 창만 옮기기, 두 모니터 사이에 최소화·숨김 창 드래그 |
| 일반 창의 겹침 방지 | `WindowLiftAvoidanceTests` | 최대화·분할 창과 독립된 설정, 실제 겹침 판정, 사용자 크기 변경 보존 | 드래그를 마친 실제 창의 높이 조정과 옵션을 끌 때의 복원 |
| 주 디스플레이 | `TaskbarScreenPlacementTests` | 주 화면 순서 변경·분리·재연결 시 단일 패널의 대상 선택 | macOS에서 주 모니터를 바꿀 때 실제 작업표시줄 이동 |
| Dock 설정 복원 | `NativeDockRestoreTests`, `SettingsCoordinatorTests` | 원래 값·키 부재 복원, 외부 변경 보존, 중단 후 재시도, 명시한 지연 재적용 | 실제 Dock의 종료 복원과 다음 실행 시 설정 적용 |
| 첫 실행과 테마 전환 | `WelcomeGuideDecisionTests`, `AppSettingsStoreTests`, `SettingsCoordinatorTests`, `RecentAppStoreTests` | 최초 선택 대기 상태 복원, 기존 개별 설정 유지, 추천 설정·Windows 10·Windows 11의 기본값, 단축키 복원 실패 처리, 고정·최근 앱 보존과 별도 전체 초기화에서의 Dock 고정 복원 | 첫 실행에서 추천 설정 적용·닫기, Windows 선택 후 초기화 확인·취소, 설정에서 테마 전환·복원 확인, 언어별 확인 창과 화면 배치 |
| 고정·시작 메뉴 | `KeptAppStoreTests`, `StartMenuCatalogTests`, `StartMenuInteractionTests` | 고정 목록·앱 수집·검색 선택, Windows 10·11 메뉴의 기본 크기·배율·화면 내 배치 | 두 스타일의 실제 표시와 스크롤, 포커스와 실행 대상 |
| 창 작업 정렬 | `TaskOrderReconciliationTests` | 5초 이내에 돌아온 창의 자리 보존과 중간 갱신 없이 5초를 초과한 순위의 만료, 앱 안팎의 드래그, 같은 부팅에서 두 순서의 독립 복원 | 여러 모니터 사이에서 창 하나를 끌었을 때 해당 창만 이동하는지 |
| 진단 요약 공유 | [집계 테스트](/Tests/Unit/TelemetryRecorderTests.swift), [전송 테스트](/Tests/Unit/PostHogTelemetryTransportTests.swift), [로컬 문제 로그 테스트](/Tests/Unit/IssueLogTests.swift) | 격리 저장소·가상 시계·`URLProtocol` 대역으로 동의 전 파일·세션 생성 차단, 철회 후 취소·폐기, 일별 중복 억제·총횟수, 허용 필드, 대기열·재시도 상한 확인 | 공용 PostHog 프로젝트의 실제 수신과 대시보드 표시는 별도 확인 대상 |
| 화면 이동 | `WindowDisplayMoveTests` | 화면 기준 좌표·크기 계산과 목표 화면 판정 | OS가 실제 창 위치 쓰기를 허용하는지 |
| 권한 복구 | `PermissionOnboardingTests` | 설치 위치·권한 변화·오래된 결과·재실행 상태 전이 | 시스템 권한 UI와 서명·TCC 상태 |

표의 자동 확인 범위는 해당 테스트 본문에서 사용하는 입력·대역·검증값 기준.[^contract-tests]
테스트 파일에 OS API import가 있어도 실제 사용자 환경을 전부 검증하는 것은 아님.
화면별 상세 계약은 각 기능 문서의 구성 요소·테스트 절 참조.

## 확인 결과의 해석

1. lint 결과에서 현지화·디버그 등록 오류 여부 확인.[^makefile]
2. 테스트 로그에서 실행 개수와 실패 개수 확인.[^makefile]
3. 가용성 경고 검사 결과 확인.[^makefile]
4. GUI 동작을 확인한 경우 실행한 앱의 경로·번들 ID·서명과 확인 기능 구분.[^policy]

컴파일 성공은 앱 실행 성공과 별개.
단위 테스트 성공은 실제 창 전환·입력 이벤트·권한 UI 성공과 별개.
`--verify`는 프로세스 존재 확인이며 각 기능의 실행 확인을 대신하지 않음.[^runner]
GUI 확인을 수행하지 않았으면 자동 검사 결과와 구분해 보고.
권한 안내 화면 확인은 실제 창 전환·다중 화면·TCC 권한 동작의 검증과 구분.[^policy]

## 문서 변경 검증

문서 경로는 저장소 루트 기준으로 연결.[^policy]
도메인 디렉토리의 `index.md`에서 해당 기능 문서로 이동 가능해야 함.
문서를 이동하거나 분리하면 본문 링크·도메인 목차·루트 목차를 함께 갱신.
설명과 출처 각주가 다른 코드 경로를 가리키지 않는지 확인.

문서 자체의 작성·수정·검증 시각 메타데이터는 기록하지 않음.
메타데이터 구조 검사와 실제 문서 내용의 코드 대조는 별도 검사.
저장소 절대 링크는 OKF 번들 기준 경로와 다르므로 실제 저장소 경로로 링크 존재 여부 확인 필요.
문서 작성 기준은 [문서 안내](/docs/README.md) 참조.

[^policy]: 오너가 지정한 taskbar 프로젝트 방침.
[^makefile]: [Makefile](/Makefile).
[^ci]: [CI 정의](/.github/workflows/ci.yml).
[^runner]: [실행 스크립트](/Scripts/build_and_run.sh).
[^xcode]: [Xcode 프로젝트](/Taskbar.xcodeproj/project.pbxproj).
[^contract-tests]: [창 목록 테스트](/Tests/Unit/AppTrackerPeriodicBatchTests.swift), [소속 불변 조건](/Tests/Unit/TaskbarPinOrderTests.swift), [화면 이동 테스트](/Tests/Unit/WindowDisplayMoveTests.swift), [권한 전이 테스트](/Tests/Unit/PermissionOnboardingTests.swift).
