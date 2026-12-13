---
type: Reference
title: 권한과 복구
description: 손쉬운 사용 권한, 설치 위치, Finder 자동화와 입력 관찰의 적용 조건 및 복구 흐름.
tags: [permissions, accessibility, recovery]
sources:
  - id: project-rules
    resource: 오너가 지정한 taskbar 프로젝트 방침
    title: 실행과 서명 제약
  - id: permission-decision
    resource: taskbar 저장소의 Platform/Permissions/AccessibilityPermissionDecision.swift
    title: 설치 위치와 권한 상실 판정
  - id: permission-model
    resource: taskbar 저장소의 Platform/Permissions/AccessibilityPermissionModel.swift 및 PermissionService.swift
    title: 권한 조회와 초기 안내
  - id: permission-recovery
    resource: taskbar 저장소의 Platform/Permissions/PermissionRecoveryMachine.swift 및 PermissionRecoveryCoordinator.swift
    title: 실행 중 권한 복구
  - id: permission-view
    resource: taskbar 저장소의 App/Scenes/PermissionOnboardingView.swift
    title: 현재 앱 경로와 권한 설정 안내
  - id: finder-permission
    resource: taskbar 저장소의 Platform/Finder/FinderNewWindowOpener.swift
    title: Finder 자동화 요청
  - id: event-monitors
    resource: taskbar 저장소의 Platform/CoreGraphics/FullscreenIntentMonitor.swift
    title: 전체 화면 전환 의도 관찰
  - id: screen-recording
    resource: taskbar 저장소의 Platform/AppTracking/WindowPreviewCapture.swift, App/Composition/WindowPreviewSession.swift 및 App/Scenes/TaskbarSettingsView.swift
    title: 미리보기 권한 조회와 명시적 요청
  - id: app-entry
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift
    title: 권한과 앱 실행 연결
  - id: lift-controller
    resource: taskbar 저장소의 App/Composition/WindowLiftAvoidanceController.swift
    title: 권한 회복·앱 종료 시 창 복원
  - id: permission-tests
    resource: taskbar 저장소의 Tests/Unit/PermissionOnboardingTests.swift
    title: 설치 위치, 권한 상실과 복구 순서 테스트
---

# 권한과 복구

다른 앱의 창을 읽고 조작하는 데 손쉬운 사용 권한 필요.
권한 확인 결과와 설치 위치에 따라 작업표시줄 시작 또는 안내 창 표시.[^permission-model][^permission-recovery]

현재 체크아웃의 실행은 [개발·검증](/docs/development/verification.md)의 번들 ID·서명 조건 충족이 전제.
Debug·Release는 별도 번들 ID를 사용하며 각각의 권한 상태를 확인.[^project-rules]

## 권한별 사용 범위

| 권한·시스템 기능 | 사용 범위 | 진입 조건 |
|---|---|---|
| 손쉬운 사용 | 창 목록·상태 조회, 창 전환·최소화·위치 조정, 브라우저 메뉴 명령 | 런타임 시작 전 및 브라우저 명령 진입 시 확인 |
| Finder 자동화 | Apple Events로 Finder 새 창 열기 | 시스템 자동화 정책에 따라 실행·실패 |
| 전역 입력 이벤트 관찰 | 전체 화면 전환 의도 파악 | 전체 화면 전환 예측 활성화 |
| 화면 기록 | 보이는 창 카드의 썸네일·선택한 창의 라이브 프레임 | macOS 14 이상, 미리보기 활성화와 권한 허용 |

손쉬운 사용과 Finder 자동화는 서로 다른 확인 경로.[^permission-model][^finder-permission]
전체 화면 전환 의도는 별도 입력 모니터에서 관찰.[^event-monitors]
브라우저 새 탭·비공개 창은 손쉬운 사용 권한이 없으면 아무 명령도 보내지 않음.
[실행 조건](/docs/windows/accessibility.md#브라우저-메뉴-명령) 참조.
화면 기록 권한은 손쉬운 사용과 독립이며, 없어도 창 목록·이미지 없는 미리보기 카드를 사용할 수 있음.[^screen-recording]

## 미리보기 화면 기록 권한

- macOS 14 이상에서 설정 → 작업표시줄 → 창 미리보기 표시를 켜면 화면 기록 권한 상태 표시.
- 화면 진입·앱 활성화에서는 기존 권한만 확인하며 토글·호버에서 권한을 요청하지 않음.
- 화면 기록 허용 버튼을 누르면 권한을 다시 확인하고, 권한이 없을 때만 `CGRequestScreenCaptureAccess()` 호출.
- 권한이 없을 때는 시스템 설정 버튼을 표시.
- 같은 화면에서 한 번 요청한 뒤에는 허용 버튼을 숨김.
- 권한이 확인되지 않으면 시스템 설정에서 Taskbar를 허용하고, 허용 후에도 썸네일이 없으면 앱을 다시 실행하도록 안내.
- 시스템 설정 열기에 실패하면 개인정보 보호 및 보안 → 화면 기록 경로 표시.[^screen-recording]

캡처 시작과 단발 캡처 전후에 권한 확인.
라이브 중에는 새 프레임이 없어도 초당 한 번 확인.
최소화·숨김 창의 정지 이미지나 묶음의 정지 이미지를 표시하는 동안에도 초당 한 번 확인.
화면 기록 권한 상실을 감지하면 모든 이미지를 폐기하고 아이콘과 제목으로 전환.
권한을 유지한 채 창 하나의 캡처만 중단되면 현재 페이지의 다른 유효한 창의 이미지는 유지.
macOS 12·13에서는 권한 요청 버튼 없이 아이콘·제목·닫기 버튼 카드 사용.
자세한 수명과 검증 경계는 [창 미리보기](/docs/taskbar/panels.md#창-미리보기) 참조.[^screen-recording]

## 설치 위치

설치 위치는 표준화한 번들 URL로 판정.
경로 요소에 `AppTranslocation`이 있으면 가장 먼저 임시 실행 위치로 판정.
그다음 `/Applications`·`~/Applications` 내부를 설치 위치로 인정.
그 밖의 위치에서 볼륨 읽기 전용 값이 true이면 임시 실행 위치로 판정.
해당 상태에서는 Applications로 이동하는 안내만 표시.[^permission-decision][^permission-recovery]
정상 위치의 최초 신뢰 조회는 별도 직렬 큐에서 비동기로 수행.
임시 위치는 신뢰 조회 없이 이동 안내로 진행하며 시작 로그의 trusted 값은 false로 기록.[^app-entry]

- 손쉬운 사용 권한 요청과 폴링 생략.
- 다른 인스턴스 종료·전역 단축키 등록·자동 업데이트 시작 생략.[^app-entry]
- 이동 후 안정된 위치의 앱을 다시 실행해야 정상 시작 가능.[^permission-decision]

그 밖의 쓰기 가능한 위치도 권한 요청 허용 대상.
볼륨 정보를 읽지 못해 nil이면 `other`로 허용하며 읽기 전용으로 추정하지 않음.[^permission-decision]
개발 산출물 실행은 별도로 프로젝트의 서명 규칙 적용.[^project-rules]

## 최초 권한 부여

정상 설치 위치에서 권한이 없으면 안내 창과 시스템 권한 요청 표시.
한 번의 안내 과정에서 시스템 요청은 한 번만 실행.[^permission-model]

1. 안내 창에서 손쉬운 사용 설정 열기.
2. 시스템 설정에서 실행할 앱의 권한 켜기.
3. 앱으로 돌아와 권한 확인 결과 확인.

권한 대기는 1초 주기로 확인하며 앱 활성화 시에도 다시 확인.
8초 이상 기다리면 추가 문제 해결 안내 표시.
타이머는 main run loop common mode, tolerance 0.1초.
신뢰 조회는 `PermissionService.queryTrust()`의 전용 직렬 큐에서 수행.
진행 중인 조회가 있으면 활성화·버튼·타이머 요청은 같은 Task를 공유.
시작 즉시 한 번 확인하며 최초 폴링 기준 시각은 유지.
허용 확인 시 타이머를 중단하고 성공 콜백을 모델에서 제거한 뒤 한 번 호출.
같은 모델에서 시스템 요청과 성공 알림은 각각 최대 한 번.
중지한 모델은 다시 시작하지 않으며 취소 뒤 도착한 응답은 상태·콜백에 반영하지 않음.[^permission-model]
이 대기 시간은 기존 권한 기록이 손상됐다는 판정이 아님.[^permission-decision]
최초 권한을 받으면 현재 프로세스에서 앱 실행과 권한 감시를 시작.
Taskbar가 일시 정지 상태이면 작업표시줄·전역 단축키는 중단 상태를 유지하고, 다시 켤 때 권한을 재확인.[^permission-recovery][^app-entry]
지연 안내에서는 실행 중인 앱의 번들 경로를 표시.
시스템 설정의 더하기 버튼으로 해당 사본을 선택하고 권한을 켜도록 안내.[^permission-view]
지연 상태에 처음 진입하면 안내 창 크기도 갱신.[^permission-recovery]

## 실행 중 권한 상실

한 번의 실패 판정으로 작업표시줄을 즉시 종료하지 않음.
연속 두 번 이상 권한 없음이 관측되고 첫 관측 이후 5초 이상이면 상실 확정.[^permission-decision]

1. 첫 실패 관측 시 창 조정용 스냅샷 동결.
2. 상실 확정 시 패널·스토어 중단, 시스템 Dock 복원 시작과 복구 안내 표시.
   시스템 권한 요청은 사용자가 설정 열기를 선택할 때만 실행.
3. 권한 회복 후 조정했던 창의 복원 시도.
4. 전역 단축키 해제 후 새 앱 인스턴스 실행.
5. 새 인스턴스 실행 성공 시 기존 프로세스 종료.[^permission-recovery]

새 인스턴스 실행 실패 시 기존 프로세스 유지와 재시도 안내 표시.
이전 복구 과정에서 늦게 도착한 결과는 현재 복구 단계에 반영하지 않음.[^permission-recovery]

런타임 감시는 5초 주기, tolerance 1초, main run loop common mode 타이머 사용.
실제 신뢰 조회는 대기 모델과 같은 `PermissionService.queryTrust()` 직렬 큐에서 수행하며 결과는 MainActor에서 적용.
앱 활성화 시 즉시 확인은 현재 대기 모델에 전달하며 런타임 감시의 추가 조회는 아님.
이전 조회가 진행 중이면 새 요청은 대기열에 넣지 않고 생략.
따라서 5초마다 결과가 반드시 도착하거나 상실 후 정확히 5초에 중단된다는 보장은 없음.[^app-entry]

창 회피 컨트롤러도 탐색 전 신뢰 상태를 확인.
불확실하면 쓰기·조회 결과 반영을 멈추고 세션과 미완료 복원 기록 보존.
이 자체 확인은 복구 상태를 `uncertain`으로만 바꾸며 상실 확정의 표본 수나 경과 시간에는 포함하지 않음.
자체 확인이 동결을 요청하면 진행 중인 감시 표본은 무효화.
이후 새로 시작한 정상 표본만 동결 해제에 사용.
다음 런타임 감시에서 권한이 정상으로 확인되면 동결 해제.
상실이 확정되면 기존 복구 절차 수행.[^permission-recovery]

신뢰 판정에는 벽시계 대신 `systemUptime` 사용.
정상 결과를 받으면 실패 횟수와 최초 실패 시각 모두 초기화.
실패 시 첫 시각은 유지하고 누적 횟수만 증가.
시간 역행 입력의 경과 시간은 0 이상으로 제한.[^permission-decision]

## Finder 자동화

Finder 재열기 경로에서는 사용자 상호작용과 자동화 동의 요청을 막고 `kAEReopenApplication` 이벤트를 전송.
응답 대기 시간이 지나도 Finder가 처리할 수 있으므로 시간 초과 시에는 추가 열기 요청을 보내지 않음.
명시적으로 실패하거나 재열기 경로를 사용하지 않으면 Finder 설정의 대상 폴더 또는 홈 폴더 열기.
이 함수와 호출자는 새 창 생성 여부를 별도로 확인하지 않음.[^finder-permission]
자동화 권한 설명과 Apple Events entitlement는 이 기능에 맞게 유지.
폴더 내용 미리보기용 권한 확인·요청과 진단 상태 수집은 제공하지 않음.[^finder-permission]
상세 실패·대체 동작은 [창 제어](/docs/windows/accessibility.md) 참조.

## 입력 관찰과 한계

전체 화면 전환 예측은 왼쪽 클릭, 키 누름과 제스처 이벤트에서 관련 전환 의도만 판별.
설정 해제 시 해당 모니터 중단.[^event-monitors][^app-entry]
대상 전환과 관찰 조건은 [전체 화면](/docs/windows/fullscreen.md) 참조.

이벤트 탭 생성 실패나 반복 비활성화는 오류 로그에 기록.
반복 비활성화의 재시작 한도를 넘으면 해당 탭은 중단 상태 유지.[^event-monitors]
이 경로는 별도 사용자 경고 창을 보장하지 않으므로 설정의 켜짐 상태만으로 실제 관찰 성공을 판단할 수 없음.[^event-monitors]

## 구성 요소와 상태 전이

| 구성 요소 | 역할 |
|---|---|
| `PermissionService` | AX 신뢰 상태 조회, 시스템 요청, 볼륨 읽기 전용 여부 조회 |
| `AccessibilityPermissionModel` | 한 번의 권한 대기 과정과 안내 단계 관리 |
| `PermissionLossDetector` | 일시적 조회 실패와 지속된 권한 상실 구분 |
| `PermissionWatchdogGate` | 겹친 조회 차단과 중단된 감시 세대의 결과 폐기 |
| `PermissionRecoveryMachine` | 현재 상태에서 허용할 작업 순서 결정 |
| `PermissionRecoveryCoordinator` | 상태 전이 결과를 앱의 실제 작업으로 연결 |

각 구성 요소는 시스템 경계와 상태 판단을 분리.[^permission-model][^permission-decision][^permission-recovery]
권한 대기 과정마다 새 모델과 세대 번호 생성.
일회성 요청·성공 콜백 상태가 다음 복구 요청을 막지 않도록 이전 모델 재사용 금지.[^permission-recovery]

### 상태와 허용 이벤트

`idle`에서 시작하며 대기 과정 번호 `episodeCounter`는 0부터 증가.
아래 전이에 해당하지 않는 상태·이벤트 조합은 부수효과 없이 무시.[^permission-recovery]

| 현재 상태 | 입력·조건 | 다음 상태 | 순서가 있는 주요 부수효과 |
|---|---|---|---|
| `idle` | launched, 임시 위치 | `transientShell(location)` | regular 활성화 정책→안내 |
| `idle` | launched, 정상 위치·허용 | `running` | accessory→앱 시작→감시 시작 |
| `idle` | launched, 정상 위치·미허용 | `onboarding(new episode)` | regular→안내→최초 권한 모델→시스템 요청 |
| `running` | uncertain | `uncertain` | 창 조정 스냅샷 동결 |
| `uncertain` | stable | `running` | 스냅샷 동결 해제 |
| `running`·`uncertain` | lost | `suspended(new episode)` | 감시 중단→동결→런타임 중단→Dock 복원 시작→regular→안내→복구 권한 모델 |
| `onboarding` | 같은 episode의 grantObserved | `running` | 권한 모델 중단→안내 닫기→accessory→앱 시작→감시 시작 |
| `suspended` | 같은 episode의 grantObserved | `restoringWindows` | 권한 모델 중단→안내 갱신→창 복원 |
| `restoringWindows` | 같은 episode의 windowsRestored | `relaunching` | 안내 갱신→단축키 해제→새 인스턴스 실행 |
| `relaunching` | 같은 episode의 relaunchSucceeded | 유지 | 현재 프로세스 종료 요청 |
| `relaunching` | 같은 episode의 relaunchFailed | `relaunchFailed(message)` | 단축키 재등록 시도→오류 안내 |
| `relaunchFailed` | retryRequested | `relaunching`, 같은 episode | 안내 갱신→단축키 해제→새 인스턴스 실행 |
| `onboarding` | openSettingsRequested | 유지 | 시스템 설정 열기 |
| `suspended` | openSettingsRequested | 유지 | 현재 모델의 일회성 시스템 권한 요청→설정 열기 |
| `onboarding`·`suspended` | recheckRequested | 유지 | 현재 모델 비동기 권한 확인 |
| 모든 비종료 상태 | quitRequested | `terminating` | 감시 중단→복구 작업 취소→권한 모델 중단→프로세스 종료 요청 |
| 모든 비종료 상태 | terminationRequested | `terminating` | 감시 중단→복구 작업 취소→권한 모델 중단 |
| `terminating` | 모든 이벤트 | 유지 | 모두 무시 |

`transientShell`은 종료 외에는 정상 런타임으로 이동하지 않는 상태.
재실행 성공의 의미는 `NSWorkspace.openApplication` 완료에 오류가 없다는 뜻.
새 프로세스의 패널 표시·권한 재확인 성공까지 응답으로 검증하지 않음.[^app-entry][^permission-recovery]

### 비동기 결과의 수명

- 감시 start와 stop마다 별도 generation 증가와 진행 중 표시 초기화.
- beginProbe는 감시가 중지됐거나 기존 조회가 진행 중이면 거부하고, 허용 시 현재 generation 반환.
- completeProbe는 generation 일치와 진행 중 상태를 모두 요구.
- 오래된 완료는 새 조회의 진행 중 표시도 해제하지 않음.
- 권한 episode를 시작할 때 이전 구독·모델·성공 콜백 해제 후 새 모델 생성.
- 복원·재실행 작업 시작 시 이전 `Task` 취소.
- 복원·재실행 Task 시작 전과 await 완료 후 취소 여부를 확인하고, 완료 이벤트에는 episode 일치 조건도 적용.
- 효과 실행 중 다시 들어온 이벤트는 pendingEvents에 넣어 현재 부수효과 묶음 다음 처리.
- 앱 시작의 권한 조회 Task도 종료 요청 시 취소하여 뒤늦은 시작 차단.[^permission-recovery][^app-entry]

### 런타임 중단과 복구 대상

상실 확정 시 설정 창과 초기 안내 창 닫기.
배지 문맥과 최근 앱 설정의 구독 해제.
패널·배지·최근 앱 감시·설치 카탈로그·런타임·실행 앱 스토어 중단.
창 조정 컨트롤러는 복원용 상태를 남기고 권한 회복까지 대기.
시스템 Dock은 AX 권한과 관계없이 앱이 소유한 설정부터 비동기로 복원하며 종료와 겹치면 같은 복원 작업을 공유.[^app-entry]

권한 회복 후 `restoreAndStopForPermissionRecovery()`를 기다린 다음 컨트롤러 제거.
권한 복구와 종료가 겹치면 두 경로 모두 같은 미완료 창 쓰기를 기다린 뒤 복원 단계로 이동.[^lift-controller]
복원 완료 이벤트에는 창별 성공 여부가 별도 전달되지 않으므로 모든 창의 원래 크기 복원을 뜻하지 않음.
새 실행은 같은 `Bundle.main.bundleURL`, `createsNewApplicationInstance=true`, `activates=true` 사용.
실패 시 런타임 재개 대신 실패 안내에 머물며 사용자 재시도 대기.[^app-entry][^permission-recovery]

재실행 실패 시 단축키 등록 결과는 복구 상태기에 다시 전달하지 않음.
따라서 실패 안내 상태에서 전역 단축키가 반드시 동작한다는 보장은 없음.
단축키 등록 수명은 [입력과 초기 안내](/docs/system/input.md), 이벤트 탭 실패 처리는 [전체 화면](/docs/windows/fullscreen.md) 참조.[^app-entry]

## 테스트가 확인하는 계약

- 읽기 전용 위치·App Translocation에서는 반복 폴링·시스템 권한 요청·앱 시작 생략.
- 최초 성공 시 자동 재실행 없이 한 번만 앱 시작.
- 단일 실패는 오랜 시간이 지나도 상실로 확정하지 않음.
- 정상 판정 후 실패 횟수와 기준 시각 초기화.
- 복구는 창 복원 다음 단축키 해제·재실행 순서.
- 실패한 재실행은 기존 인스턴스를 종료하지 않음.
- 이전 세대·중복 완료와 종료 이후 결과는 무시.
- 느린 권한 조회는 메인 스레드를 점유하지 않으며 중복 요청은 같은 조회 사용.
- 런타임 복구의 시스템 요청은 설정 열기 동작에만 연결.
- 예약된 창 복원·재실행은 종료 요청 후 시작하지 않음.
- 지연 안내의 창 크기는 해당 상태에 진입할 때 한 번 갱신.[^permission-tests]

위 항목은 주입한 권한 조회와 순수 상태 전이 테스트의 범위.
실제 macOS 권한 데이터베이스·서명 변경·창 복원 성공의 보장은 별도 실행 확인 필요.
실행 조건은 [개발 검증](/docs/development/verification.md) 참조.

[^project-rules]: 오너가 지정한 taskbar 프로젝트 방침.
[^permission-decision]: [AccessibilityPermissionDecision](/Platform/Permissions/AccessibilityPermissionDecision.swift).
[^permission-model]: [AccessibilityPermissionModel](/Platform/Permissions/AccessibilityPermissionModel.swift), [PermissionService](/Platform/Permissions/PermissionService.swift).
[^permission-recovery]: [PermissionRecoveryMachine](/Platform/Permissions/PermissionRecoveryMachine.swift), [PermissionRecoveryCoordinator](/Platform/Permissions/PermissionRecoveryCoordinator.swift).
[^permission-view]: [PermissionOnboardingView](/App/Scenes/PermissionOnboardingView.swift).
[^finder-permission]: [FinderNewWindowOpener](/Platform/Finder/FinderNewWindowOpener.swift), [권한 설명](/Resources/InfoPlist.xcstrings).
[^event-monitors]: [FullscreenIntentMonitor](/Platform/CoreGraphics/FullscreenIntentMonitor.swift).
[^screen-recording]: [창 캡처](/Platform/AppTracking/WindowPreviewCapture.swift), [미리보기 세션](/App/Composition/WindowPreviewSession.swift), [작업표시줄 설정](/App/Scenes/TaskbarSettingsView.swift).
[^app-entry]: [AppDelegate](/App/Entry/AppDelegate.swift).
[^lift-controller]: [WindowLiftAvoidanceController](/App/Composition/WindowLiftAvoidanceController.swift).
[^permission-tests]: [PermissionOnboardingTests](/Tests/Unit/PermissionOnboardingTests.swift).
