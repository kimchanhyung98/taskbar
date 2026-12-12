---
type: Reference
title: 아키텍처
description: 실제 앱의 구성 요소와 창 관찰·사용자 동작·화면 표시의 연결 구조.
tags: [architecture, components]
sources:
  - id: composition
    resource: taskbar 저장소의 App/Entry/TaskbarApp.swift, AppDelegate.swift, App/Composition/AppComposition.swift, SettingsCoordinator.swift 및 Core/Support/TaskbarPerDisplaySeed.swift
    title: 앱 구성 루트와 실행 상태
  - id: observation
    resource: taskbar 저장소의 Platform/AppTracking/AppTracker.swift, WindowSeatReconciler.swift 및 Core/Model/DockSnapshot.swift
    title: 창 목록 발행과 공통 스냅샷
  - id: projection
    resource: taskbar 저장소의 UI/ReadModel/StripItem.swift 및 App/Scenes/StripProjection.swift
    title: 창 목록의 표시 모델 변환
  - id: panels
    resource: taskbar 저장소의 App/Entry/TaskbarScreenOrchestrator.swift 및 App/Entry/PanelCoordinator.swift
    title: 디스플레이별 패널 구성
  - id: actions
    resource: taskbar 저장소의 App/Composition/IntentPipeline/IntentPipeline.swift, Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift 및 Platform/Accessibility/PlatformActionExecutor.swift, AccessibilityWindowActionExecutor.swift
    title: 동작 계획과 OS 실행
  - id: lab
    resource: taskbar 저장소의 Tools/WindowLab/Pipeline/ObservationPipeline.swift
    title: WindowLab 관찰 파이프라인
  - id: state-contracts
    resource: taskbar 저장소의 Core/Model/WindowModels.swift 및 App/Composition/RunningApplicationStore.swift
    title: 창·실행·예상 상태의 분리
  - id: membership
    resource: taskbar 저장소의 App/Composition/KeptAppStore.swift
    title: 앱 소속의 공통 변경 경계
  - id: feedback-tests
    resource: taskbar 저장소의 Tests/Unit/FeedbackTickPolicyTests.swift
    title: 피드백 상태와 타이머 수명 테스트
---

# 아키텍처

AppKit 패널에 SwiftUI 콘텐츠를 표시하는 macOS 앱.
`TaskbarEntry.main()`이 상속 환경을 정리하고 지원하지 않는 저장 언어를 이전한 뒤 `TaskbarApp.main()` 호출.
SwiftUI 앱 초기화 전에 언어 설정을 반영해 선택 표시와 실제 번역을 일치시키는 순서.[^composition]
`AppDelegate`가 서비스·스토어·권한 흐름을 연결하고 `AppRuntime`이 창 목록과 동작 실행 상태를 관리.[^composition]
사용자 기능은 [제품 범위](/docs/product/overview.md), 창 식별 규칙은 [창 추적](/docs/windows/tracking.md) 참조.

## 디렉토리와 책임

| 경로 | 책임 | 대표 구성 요소 |
|---|---|---|
| `App/Entry/` | 앱 시작, 상태 메뉴, 설정 창, 패널 수명 | `AppDelegate`, `TaskbarScreenOrchestrator`, `PanelCoordinator` |
| `App/Composition/` | 서비스 연결, 저장 상태, 동작 실행 조정 | `AppRuntime`, `AppSettingsStore`, `KeptAppStore` |
| `App/Scenes/` | SwiftUI 화면과 표시용 데이터 구성 | `DockStripView`, `StartMenuView`, `SettingsWindowView`, `StripProjection` |
| `UI/ReadModel/` | 창 기록을 카드 단위로 변환 | `StripItem` |
| `Platform/AppTracking/` | 앱·창 관찰, 물리 창과 탭 대조, 창 목록 발행 | `AppTracker`, `AppWindowObserver`, `WindowSeatReconciler` |
| `Platform/Accessibility/` | AX 창 읽기·탐색·제어, Dock 배지 조회 | `AXWindowReader`, `AXElementCache`, `PlatformActionExecutor`, `AccessibilityWindowActionExecutor` |
| `Platform/CoreGraphics/` | CG 창 정보, 디스플레이, 전체 화면·입력 감지 | `DisplayIdentity`, `FullscreenIntentMonitor` |
| `Platform/Finder/` | Finder 창 연동 | `FinderSource`, `FinderNewWindowOpener` |
| `Platform/Permissions/` | 권한 판단·안내·복구 | `PermissionService`, `PermissionRecoveryCoordinator` |
| `Core/Model/` | 창 식별자·기록·스냅샷·동작 계약 | `WindowID`, `WindowRecord`, `DockSnapshot` |
| `Core/Support/` | 기능별 계산·판단과 지원 도구 | `*Decision`, `*Filter`, 파일·표시 헬퍼 |
| `Core/Lifecycle/ActionPlanning/` | 창 상태에 따른 동작 계획 | `LifecycleActionPlanner` |
| `Core/Identity/`, `Core/Lifecycle/Transitions/`, `Core/Placement/` | WindowLab에서 사용하는 식별·전이·배치 엔진 | `WindowIdentityEngine`, `LifecycleTransitionEngine`, `PlacementEngine` |
| `Tools/WindowLab/` | 창 진단·관찰 시나리오 재생 도구 | `ObservationPipeline`, JSON 시나리오 |

앱 경로의 근거는 구성 루트와 각 소비 지점.[^composition][^observation][^projection][^panels][^actions]
WindowLab 엔진 연결의 근거는 별도 관찰 파이프라인.[^lab]
디렉토리 구분은 소스 책임 구분이며, 각각이 독립 Swift 패키지라는 의미는 아님.

## 창 관찰에서 표시까지

```mermaid
flowchart TD
    OS[NSWorkspace · Accessibility · CoreGraphics] --> Tracker[AppTracker]
    Tracker --> Snapshot[DockSnapshot]
    Snapshot --> Runtime[AppRuntime]
    Runtime --> Items[StripItem]
    Items --> Projection[StripProjection]
    Stores[고정 앱 · 시작 메뉴 · 순서 · 설정 스토어] --> Projection
    Projection --> Strip[DockStripView]
    Orchestrator[TaskbarScreenOrchestrator] --> Panel[화면별 PanelCoordinator]
    Panel --> Strip
```

`AppTracker`가 관측 결과를 모으고 `WindowSeatReconciler`가 앱별로 기존 창과 새 관측을 대조해 창 순서·탭 이력을 갱신.[^observation]
`AppTracker`는 결과를 `WindowID`별 기록과 표시 순서로 구성한 `DockSnapshot`으로 발행.[^observation]
`AppRuntime.start(settingsStore:)`가 `AppTracker.snapshot`을 직접 구독.[^composition]
`StripItem`은 같은 탭 그룹을 카드 단위로 묶고, `StripProjection`은 고정 앱·화면 조건을 반영.[^projection]
표시를 위한 분류·필터는 원본 창 목록과 구분.

## 사용자 동작에서 OS 실행까지

1. 카드 동작을 `AppRuntime`의 `toggle`, `activate`, `minimize` 등으로 전달.[^composition]
2. `LifecycleActionPlanner`에서 즉시 요청 또는 전면 확인 계획 생성.
   `IntentPipeline`이 필요한 비동기 조회와 현재 창 대조 후 `PlatformActionRequest` 확정.[^actions]
3. `PlatformActionExecutor`가 창·앱 단위 요청을 구분하고 AX 창 조작은 `AccessibilityWindowActionExecutor`에 전달.[^actions]
4. 실행 식별자가 유효한 결과만 반영하고, 후속 창 스냅샷으로 대기·성공·실패 상태 조정.[^actions]

낙관적 표시 상태는 창 스냅샷과 별도 보관.
실제 관찰 결과나 만료 조건에 따라 정리하며, 사용자 동작 계획에도 반영.[^composition]

## 화면·공유 상태

`TaskbarScreenOrchestrator`가 설정에 맞춰 하나 또는 화면별 `PanelCoordinator` 생성.
각 `PanelCoordinator`는 해당 작업표시줄·시작 메뉴·팝업·툴팁·표시 상태 관리.
전역 입력 감지와 드래그 조정은 오케스트레이터에서 공유.[^panels]
화면 연결 변경과 전체 화면 조건은 [화면 배치](/docs/windows/displays.md) 참조.

`KeptAppStore`는 기존 작업표시줄 보존 메뉴를 연결.
시작 메뉴는 고정 스토어에 직접 명령을 전달하며 두 고정 목록은 독립.
설정·순서 등은 각각의 스토어에서 관리.[^composition]
저장 대상은 [로컬 저장과 복원](/docs/system/storage.md), 통신 경로는 [외부 연동](/docs/system/integrations.md) 참조.

## 앱과 WindowLab의 경계

실제 앱은 `AppTracker → AppRuntime` 경로로 창 목록 처리.[^composition]
`WindowIdentityEngine → LifecycleTransitionEngine → PlacementEngine` 연결은 `Tools/WindowLab/Pipeline/ObservationPipeline.swift`에 존재.[^lab]
따라서 해당 엔진의 시나리오 통과만으로 실제 앱의 창 추적 동작을 검증했다고 판단할 수 없음.
`LifecycleActionPlanner`는 실제 앱의 동작 계획에서도 사용.[^actions]

## 상태 소유자와 변경 경계

| 상태 | 소유자 | 소비자·변경 경계 |
|---|---|---|
| 수집한 앱·창 목록 | `AppTracker` | `DockSnapshot`으로 발행 |
| UI가 읽는 최신 스냅샷 | `AppRuntime` | 스냅샷 구독에서 갱신 |
| 실행·숨김 앱 집합 | `RunningApplicationStore` | 창 없는 고정 앱의 표시에도 사용 |
| 사용자 동작의 예상 상태 | `AppRuntime` | 동작 요청 시 기록, 관찰 결과와 조정 |
| 동작 대기·결과 | `IntentPipeline` | 중복 요청 판단과 표시 피드백 |
| 보존·시작 메뉴 | 각 스토어 | 시작 메뉴 고정은 `DrawerStore`, 작업표시줄 보존은 `KeptAppStore`로 전달 |
| 화면별 표시 목록 | `StripProjection` | 공통 창 목록과 앱 설정의 표시용 계산 |
| 패널 인스턴스·표시 상태 | `TaskbarScreenOrchestrator`, `PanelCoordinator` | 디스플레이 구성과 표시 수명 관리 |

창 목록·표시·패널 상태를 한 저장소로 합치지 않는 구조.[^composition][^observation][^projection][^panels]
프로세스가 실행 중이어도 적격 창이 없을 수 있으므로 실행 집합은 창 스냅샷과 별도 유지.[^state-contracts]
앱 소속 변경에서 위치와 보존을 함께 바꾸는 시점은 사용자 명령 종류에 따라 결정.[^membership]

## 실행 수명과 비동기 작업

`AppRuntime`과 앱 구성의 UI 상태는 `@MainActor`에서 관리.
AX 동작 실행은 `userInitiated` 우선순위의 별도 병렬 `DispatchQueue` 사용.
토글의 전면 확인은 별도 Task에서 읽고 메인 액터에서 최신 창·입력 상태와 대조.
후속 실행 결과와 포커스 예측은 주 실행 컨텍스트에서 같은 RequestID가 유효할 때만 반영.[^composition][^actions]

`AppRuntime.start(settingsStore:)`는 구독이 이미 있으면 중복 시작을 생략.
`stop()`은 창 추적·스냅샷 구독·데스크톱 필터·화면 이동 요청·피드백 타이머·제목 보류 타이머를 중단.
진행 중 전면 확인 계획·보류한 창 동작·앱 실행 대기 세션도 정리.
실행 식별자와 피드백·예상 상태를 초기화해 이전 결과가 재시작 뒤 반영되지 않게 처리.[^composition]

피드백 타이머는 런타임이 실행 중이고 피드백 또는 예상 상태가 있을 때만 유지.
상태가 비면 타이머 종료.
이미 중단한 런타임에 늦은 결과가 도착해도 타이머를 다시 시작하지 않는 조건 적용.[^composition][^feedback-tests]

## 프로세스 시작 순서

1. `TaskbarEntry`에서 환경을 정리하고 CLI 명령을 분기.
   GUI 실행은 자동 구성·언어 이전 후 SwiftUI 앱 초기화로 진행.
2. `AppDelegate`의 첫 저장 프로퍼티에서 설치 이력 판정에 필요한 기존 defaults 캡처.
3. 각 저장소·공유 서비스 구성.
4. `applicationDidFinishLaunching`에서 로그 출력과 진단 공유 상태 연결.
5. 신규 설치에 추천 테마·첫 테마 선택을 적용하고 설치된 시스템 앱 런처를 초기 고정.
6. 외관 설정 구독 연결.
7. 설치 위치 분류 후 정상 위치의 손쉬운 사용 권한을 비동기로 읽기.
   임시 사본은 조회 생략.
8. 임시 복사본이 아니면 알려진 Debug·Release bundle ID의 다른 인스턴스 종료 요청.
   별도 Task에서 그 종료를 기다린 뒤 다른 빌드와 현재 빌드의 Dock 복원 저널 처리.
   다른 빌드의 복원 실패 기록은 실행 중인 프로세스가 없어도 다시 확인하며, 실패하면 새 Dock 쓰기 차단.
   손쉬운 사용 권한이 있고 작업표시줄이 켜져 있을 때만 저장한 Dock 숨김 요청 재적용.
   권한을 기다리는 동안에는 기존 설정을 복원하고 최초 승인 후 요청을 한 번 적용.
9. 정상 설치본은 작업표시줄이 켜져 있을 때만 전역 단축키 등록 시도.
   이후 작업표시줄 활성화 여부와 관계없이 상태 메뉴 준비.
   업데이트 서비스는 Release 빌드에서만 시작.
10. 권한 복구 조정 객체에 위치·권한 전달.

순서의 기준은 앱 구성 루트.[^composition]
설치 이력 캡처는 저장소 생성자가 defaults를 쓰기 전 실행하는 계약.
새 설치의 화면 배치는 추천 테마의 주 화면이며 연결 화면 수와 무관.
이전 버전이 남긴 다중 화면 초기 선택 예약만 호환 처리.
저장된 선택이 있으면 예약을 소비하고 화면이 부족하면 보류.
임시 복사본은 다른 인스턴스 종료·Dock 세션·단축키 등록·업데이트 시작을 생략.
다른 인스턴스가 종료 요청 후 3초에도 남아 있으면 강제 종료하는 현재 동작.
Dock 세션은 최대 5초 동안 이전 인스턴스 종료를 기다리고 실패하면 새 쓰기를 차단.[^composition]
Debug는 별도 번들 ID를 사용.
실제 실행에서는 사용 중인 앱·권한·설정을 보호하며 컴파일 검증과 구분.
세부 시작 분기는 [권한과 복구](/docs/system/permissions.md) 참조.

## 작업표시줄 시작 순서

권한 조정 객체가 시작을 허용하고 작업표시줄이 켜져 있으면 아래 순서 적용.[^composition]
일시 정지 상태로 실행하면 단축키를 해제하고 사용자가 다시 켤 때까지 패널 생성 보류.

1. 연결된 화면 표를 갱신하고 `RunningApplicationStore` 시작.
2. 최근 앱 표시 개수·기록 여부와 Windows 10의 자주 쓰는 앱 표시 조건을 `RecentAppStore`에 연결하고 실행·활성화 감시 시작.
3. 설치 앱 카탈로그 감시 시작.
4. `AppRuntime` 시작.
5. 실행 앱 집합·배지 강조 설정·시스템 동작 줄이기 설정을 배지 저장소에 연결.
6. 공통 저장소를 주입한 `TaskbarScreenOrchestrator` 생성.
7. 크기 조절 세션과 작업표시줄 문맥 메뉴 콜백 연결.
8. 오케스트레이터의 화면별 패널을 시작하고 표시 중인 앱 목록을 배지 저장소에 전달.[^panels]
9. 창 피하기 컨트롤러 구성 및 설정 구독 연결.
10. 배지 감시 시작.
11. Dock 세션 준비가 끝나고 권한·활성화 조건이 유지되면 첫 실행 안내 필요 여부 확인.

배지 대상 구독은 배지 감시 시작 전에 연결하는 계약.[^composition]
`@Published` 콜백에서는 전달된 새 값을 사용.
발행 중 저장소를 다시 읽으면 변경 전 값일 수 있는 조건 적용.[^composition]
첫 실행 안내는 패널 표시 이후에만 시작.
안내 선택과 영구 저장은 [입력과 첫 실행](/docs/system/input.md) 참조.

## 중단·권한 복구·종료

| 경계 | 정리·복원 순서 |
|---|---|
| 사용자 일시 정지 | 설정 창을 유지하고 단축키·환영 창·패널·감시 중단, Dock 복원과 권한이 있는 경우 창 위치 복원 |
| 권한 상실 중단 | 설정·환영 창 → 창 조정 설정·배지 구독 → 패널과 전용 Space → 배지 → 최근 설정 구독·최근 앱 감시 → 설치 카탈로그 → 창 런타임 → 실행 앱 감시 정리, 시스템 Dock 복원 시작 |
| 권한 복귀 | 보존한 창 피하기 정보를 이용한 복원 시도 후 컨트롤러 해제, 같은 번들의 새 인스턴스 실행 요청 |
| 종료 요청 | 시작 권한 조회 취소, 단축키 입력 중단, 권한 복구 작업 취소, Dock 복원과 비동기 권한 재확인 후 가능한 창 복원 대기 |
| 최종 종료 | 문제 로그 저장, 진단 기록기·단축키·권한 복구·창 조정 중단, 전용 Space 해제, 최근 설정 구독·최근 앱 감시·설치 카탈로그·창 런타임 중단 |

정리 경계의 기준은 `AppDelegate` 콜백.[^composition]
최초 권한 조회 중이거나 임시 사본이면 즉시 종료 응답.
그 외에는 `.terminateLater`로 Dock 세션 복원 대기.
창 피하기 컨트롤러가 있으면 캐시와 관계없이 현재 권한을 비동기로 재확인하고 가능한 창 복원도 함께 대기.
권한이 없으면 AX 창 복원만 생략하며 Dock 복원 결과까지 받은 뒤 종료 허가 응답.[^composition]
권한 복구용 새 인스턴스 요청은 `createsNewApplicationInstance=true` 사용.
오래된 복구 요청·종료 중 재실행 차단은 권한 상태기계의 세대 조건 적용.[^composition]
OS 프레임 복원 성공까지 보장하는 의미는 아니며 실제 AX 결과에 종속.

패널 수명은 [패널과 자동 숨김](/docs/taskbar/panels.md), 모델 필드는 [공통 데이터 계약](/docs/development/data-contracts.md) 참조.

## 기능 변경의 연결 지점

| 변경하려는 동작 | 우선 확인할 경계 | 함께 확인할 문서 |
|---|---|---|
| 창 포함·식별·소멸 판단 | `AppTracker`, AX/CG 조회와 순수 판단 타입 | [창 추적](/docs/windows/tracking.md) |
| 클릭·연속 입력 | `LifecycleActionPlanner`, `AppRuntime`, 실행기 | [작업 실행](/docs/taskbar/interaction.md) |
| 카드 순서·드래그 | 표시 구성, 순서 스토어, 드래그 조정 | [순서와 드래그](/docs/taskbar/ordering.md) |
| 앱 고정·시작 메뉴 소속 | `KeptAppStore`와 각 스토어 | [앱 보존과 배치](/docs/apps/membership.md) |
| 화면 구성·전체 화면 | 오케스트레이터와 화면별 조정 객체 | [화면 배치](/docs/windows/displays.md), [전체 화면](/docs/windows/fullscreen.md) |
| 설정·권한·외부 요청 | 설정 조정 객체, 권한 상태 전이, 전송 서비스 | [시스템 문서](/docs/system/index.md) |

변경 지점은 현재 객체 간 연결을 기준으로 한 안내.[^composition][^actions][^projection][^panels][^membership]
WindowLab 전용 엔진 수정으로 실제 앱의 같은 이름 동작이 자동 변경되는 구조는 아님.[^lab]

## 확인 범위

`FeedbackTickPolicyTests`는 실행·중단 상태와 남은 피드백 조합에 따른 타이머 유지 조건 확인.
같은 파일의 피드백 수명 테스트는 늦은 이전 요청 결과 차단, 표시 만료와 실행 수명 분리, 상태 정정·시각 유지·제거 확인.[^feedback-tests]
관련 기능별 테스트와 실제 OS 확인의 경계는 [개발과 검증](/docs/development/verification.md) 참조.

[^composition]: [앱 진입점](/App/Entry/TaskbarApp.swift), [앱 구성 루트](/App/Entry/AppDelegate.swift), [AppRuntime](/App/Composition/AppComposition.swift), [설정 조정](/App/Composition/SettingsCoordinator.swift), [화면별 배치 초기화](/Core/Support/TaskbarPerDisplaySeed.swift).
[^observation]: [AppTracker](/Platform/AppTracking/AppTracker.swift), [창과 탭 대조](/Platform/AppTracking/WindowSeatReconciler.swift), [DockSnapshot](/Core/Model/DockSnapshot.swift).
[^projection]: [StripItem](/UI/ReadModel/StripItem.swift), [StripProjection](/App/Scenes/StripProjection.swift).
[^panels]: [화면 오케스트레이터](/App/Entry/TaskbarScreenOrchestrator.swift), [패널 조정](/App/Entry/PanelCoordinator.swift).
[^actions]: [IntentPipeline](/App/Composition/IntentPipeline/IntentPipeline.swift), [동작 계획](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift), [실행 요청 처리](/Platform/Accessibility/PlatformActionExecutor.swift), [AX 창 제어](/Platform/Accessibility/AccessibilityWindowActionExecutor.swift).
[^lab]: [WindowLab 관찰 파이프라인](/Tools/WindowLab/Pipeline/ObservationPipeline.swift).
[^state-contracts]: [창 상태 모델](/Core/Model/WindowModels.swift), [실행 앱 상태](/App/Composition/RunningApplicationStore.swift).
[^membership]: [앱 소속 조정](/App/Composition/KeptAppStore.swift).
[^feedback-tests]: [피드백·타이머 수명 테스트](/Tests/Unit/FeedbackTickPolicyTests.swift).
