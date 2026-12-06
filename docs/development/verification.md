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
    resource: taskbar 저장소의 macos-dock-cc-v2.xcodeproj/project.pbxproj
    title: 앱·실험 도구·테스트 빌드 설정
  - id: contract-tests
    resource: taskbar 저장소의 Tests/Unit/AppTrackerPeriodicBatchTests.swift, AppMembershipInvariantTests.swift, FileMoverTests.swift, WindowDisplayMoveTests.swift 및 PermissionOnboardingTests.swift
    title: 도메인별 회귀 테스트
---

# 개발과 검증

현재 빌드·검사 진입점은 `Makefile`과 `Scripts/build_and_run.sh`.[^makefile][^runner]
앱 실행에는 번들 ID·서명·기존 앱 종료 조건 적용.[^policy]
기능별 소스 연결은 [아키텍처](/docs/development/architecture.md) 참조.

## 환경

- 앱 최소 실행 대상은 macOS 12.0.[^xcode]
- CI 빌드 환경은 macOS 26과 Xcode 26.[^ci]
- macOS 26 SDK API를 포함하므로 최소 실행 OS와 빌드 SDK 구분 필요.[^ci]
- Xcode 프로젝트는 `macos-dock-cc-v2.xcodeproj`.[^makefile]
- 앱·검사 스킴은 `macos-dock-cc-v2`.[^makefile]
- `npm` 의존성은 개발용 Git 훅 관리에 사용.[^makefile]

`make init`은 npm 패키지·Git 훅 설치와 Swift 패키지 확인 수행.[^makefile]

## 기본 명령

| 명령 | 수행 내용 |
|---|---|
| `make lint` | 현지화 키·번역 카탈로그, 디버그 스위치 등록 검사 |
| `make test` | 서명 없는 단위 테스트와 macOS 가용성 경고 검사 |
| `make check` | lint·format-check·test 순서로 실행 |
| `make build` | 서명 없는 앱 컴파일 확인 |
| `make format FILES="경로.swift"` | 지정한 Swift 파일에 `.swift-format` 적용 |
| `make format-check` | 전체 Swift 소스 포맷 검사. `FILES="경로.swift"`로 대상 지정 가능 |

기본 Derived Data 경로는 `build/DerivedData`.
단위 테스트 로그는 `build/xcodebuild-test.log`.[^makefile]
테스트 대상이 0개인 필터 실행은 해당 기능의 검증 근거가 아님.

`make test`는 `xcodebuild test` 명령 실행 후 Python 가용성 경고 검사 수행.
Bash의 `pipefail`로 테스트 명령·로그 저장의 실패 전달.[^makefile]

## 앱 실행 전제 조건

현재 번들 ID는 `com.caye.macosdockcc.v2`이며, 프로젝트 규칙상 이 ID를 사용하는 동안 앱 실행 금지.[^xcode][^policy]
아래 절차는 별도 앱 식별과 서명 조건이 갖춰진 뒤에만 적용.

1. `/Applications/Taskbar.app` 종료.[^policy]
2. 실행 중인 이 프로젝트 앱 종료.[^policy]
3. 변경 코드 빌드 및 서명 상태 확인.[^policy]
4. 앱 재실행.[^policy]

핫 리로드 없음.[^policy]
`make build` 산출물을 `open`으로 직접 실행하지 않음.[^policy]
`./Scripts/build_and_run.sh run`은 빌드·서명·실행 경로지만, 현재의 실행 금지 조건을 해제하지 않음.[^runner][^policy]
스크립트의 `--debug` 분기는 빌드 후 LLDB를 실행하며 별도 재서명 단계를 호출하지 않음.[^runner]

## 진단 경로

| 모드 | 역할 |
|---|---|
| `--logs` | 앱 실행과 프로세스 로그 스트리밍 |
| `--telemetry` | 앱 실행과 로컬 로그 서브시스템 스트리밍 |
| `--launch-trace` | 앱 실행 추적을 `/tmp/launch-trace.log`에 기록 |
| `--verify` | 빌드·서명·실행 후 프로세스 존재 확인 |
| `--lab-replay` | WindowLab 관찰 시나리오 재생 |
| `--lab-placement` | WindowLab 배치 시나리오 재생 |
| `--lab-transition` | WindowLab 상태 전이 시나리오 재생 |

모드 정의의 근거는 실행 스크립트.[^runner]
`--telemetry`는 여기서 로컬 로그 명령의 이름.[^runner]
`--verify`의 성공은 실제 창 전환·다중 화면 동작 검증과 별개.[^runner]
WindowLab과 실제 앱의 연결 차이는 [아키텍처](/docs/development/architecture.md) 참조.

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
| Unit tests | `xcodebuild test` |
| Cross-version conformance check | `python3 Scripts/check_availability_warnings.py build/xcodebuild-test.log` |

CI의 단위 테스트 단계는 파이프라인 실패를 전달하고 전체 `TEST SUCCEEDED` 표식 확인.[^ci]
`TEST_RUNNER_CI`로 CI 환경값을 테스트 프로세스에 전달해 기존 화면 갱신 의존 테스트의 제외 조건 적용.[^ci]
CI에 서명·공증·배포 단계 없음.[^ci]
태그 생성·릴리스는 버전 제안 뒤 오너의 명시적 승인 필요.[^policy]

## 도메인별 검증 경계

| 변경 영역 | 관련 테스트 예 | 단위 테스트가 확인하는 범위 | 실제 환경에서 별도 확인할 내용 |
|---|---|---|---|
| 창 목록 수집 | `AppTrackerPeriodicBatchTests` | PID별 수집, 오래된 결과 제외, 읽기 실패 시 기존 상태 유지 | 대상 앱의 실제 AX 응답과 창 수명 |
| 앱 보존·배치 | `AppMembershipInvariantTests` | 공개 명령 조합 뒤 소속·저장 불변 조건 | 실제 드래그 위치와 메뉴 선택 |
| 파일 이동 | `FileMoverTests` | 같은 볼륨 이동, 복사 확정, 충돌·부분 실패 처리 | 사용자 볼륨·권한·Finder 연동 |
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
현재 번들 ID의 실행 제한 때문에 GUI 확인을 수행할 수 없을 때는 자동 검사 결과만 보고.
실행 제한을 우회하거나 다른 앱의 권한을 재사용하지 않음.[^policy]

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
[^xcode]: [Xcode 프로젝트](/macos-dock-cc-v2.xcodeproj/project.pbxproj).
[^contract-tests]: [창 목록 테스트](/Tests/Unit/AppTrackerPeriodicBatchTests.swift), [소속 불변 조건](/Tests/Unit/AppMembershipInvariantTests.swift), [파일 이동 테스트](/Tests/Unit/FileMoverTests.swift), [화면 이동 테스트](/Tests/Unit/WindowDisplayMoveTests.swift), [권한 전이 테스트](/Tests/Unit/PermissionOnboardingTests.swift).
