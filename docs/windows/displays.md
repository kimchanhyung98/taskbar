---
type: Reference
title: 화면 배치와 창 이동
description: 작업표시줄의 화면 선택, 화면별 작업 분리, 창 이동과 겹침 방지 조건.
tags: [displays, placement, windows]
sources:
  - id: placement
    resource: taskbar 저장소의 Core/Support/TaskbarScreenPlacement.swift
    title: 화면 배치 모드와 메뉴 조건
  - id: seed
    resource: taskbar 저장소의 Core/Support/TaskbarPerDisplaySeed.swift, App/Composition/AppSettingsStore.swift 및 TaskbarTheme.swift
    title: 테마별 화면 배치와 이전 버전의 자동 선택 예약
  - id: orchestration
    resource: taskbar 저장소의 App/Entry/TaskbarScreenOrchestrator.swift
    title: 화면별 패널 구성
  - id: attribution
    resource: taskbar 저장소의 Core/Support/WindowDisplayAttribution.swift, StripDisplayFilter.swift, App/Scenes/DockStripView+Projection.swift, Platform/AppTracking/AppTracker.swift 및 WindowSeatReconciler.swift
    title: 창의 화면 귀속과 목록 필터
  - id: move
    resource: taskbar 저장소의 App/Composition/AppComposition.swift, Core/Support/WindowDisplayMove.swift, Platform/Accessibility/AccessibilityWindowActionExecutor.swift 및 PlatformActionExecutor.swift
    title: 화면 간 창 이동과 최소화 해제 후 위치 보정
  - id: desktop-filter
    resource: taskbar 저장소의 Core/Support/StripDisplayFilter.swift, App/Composition/AppComposition.swift 및 Platform/CoreGraphics/FullscreenIntentMonitor.swift
    title: 데스크톱 필터와 Space 소속 조회
  - id: topology
    resource: taskbar 저장소의 App/Composition/DisplayTopologyStore.swift, Core/Support/TaskbarDisplaySet.swift 및 Platform/CoreGraphics/DisplayIdentity.swift
    title: 공유 화면 표와 화면별 패널 구성
  - id: seed-controller
    resource: taskbar 저장소의 Core/Support/TaskbarPerDisplaySeedController.swift
    title: 화면 UUID 확인 재시도
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/TaskbarScreenPlacementTests.swift, TaskbarPerDisplaySeedControllerTests.swift, StripDisplayFilterTests.swift, AppTrackerDisplayAttributionTests.swift, WindowDisplayMoveTests.swift, WindowLiftAvoidanceTests.swift, WindowLiftAvoidanceTests+Session.swift 및 WindowLiftCGWindowProbeTests.swift
    title: 화면 배치와 이동의 회귀 조건
  - id: avoidance
    resource: taskbar 저장소의 Core/Support/WindowLiftAvoidance.swift, WindowLiftAvoidance+Session.swift 및 WindowLiftAvoidance+Restoration.swift
    title: 겹침 판정과 조정 세션의 상태 전이·복원
  - id: lift-controller
    resource: taskbar 저장소의 App/Composition/WindowLiftAvoidanceController.swift, WindowLiftAvoidanceController+Accessibility.swift, App/Entry/PanelCoordinator.swift, Platform/CoreGraphics/WindowLiftCGWindowProbe.swift, DockWindowEligibilityPolicy.swift 및 Platform/Accessibility/WindowLiftFrameWriter.swift
    title: 화면별 후보 수집과 AX 검증·쓰기·복원
  - id: panel
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Visibility.swift 및 PanelCoordinator.swift
    title: 고정 화면 해석과 포인터에 따른 화면 전환
---

# 화면 배치와 창 이동

작업표시줄 위치는 화면 UUID로 관리.
여러 화면에서 창 목록과 앱 설정을 공유하고, 화면별 패널과 표시 여부는 개별 관리.[^placement][^orchestration]

## 화면 변경의 처리 순서

1. `TaskbarScreenOrchestrator`가 연결 화면의 UUID·프레임·주 화면을 한 번 수집.
2. `DisplayTopologyStore`에 같은 스냅샷을 전달하여 창 추적과 화면별 목록에서 공유.
3. 선택한 배치 모드로 필요한 `PanelCoordinator` 집합 계산.
4. 기존 화면의 패널은 재사용하고 추가·분리된 화면의 패널만 생성·해제.[^orchestration][^topology]

한 화면 모드는 설정을 따르는 패널 하나로 구성.
모든 화면 모드는 식별된 UUID마다 고정 패널 생성.
물리 화면이 0개이면 모든 패널 해제.
화면이 있지만 UUID를 하나도 얻지 못하면 설정을 따르는 단일 패널 구성 사용.[^topology]

화면 UUID는 `NSScreenNumber`의 CG display ID로 `CGDisplayCreateUUIDFromDisplayID` 호출 후 문자열 변환.
UUID를 얻지 못한 화면은 귀속 표와 다중 화면 패널 키 목록에서 제외.
스냅샷은 물리 화면 수와 식별된 UUID 수를 별도로 보관.
화면 표는 UUID·전체 프레임·사용 가능 프레임과 주 화면 UUID로 구성.[^topology]

AX·CG 프레임은 왼쪽 위 원점인 Quartz 전역 좌표 사용.
AppKit 프레임은 아래쪽 원점이므로 `y = 첫 화면.frame.maxY - 원래 frame.maxY`로 변환.
x·너비·높이는 그대로 유지.
주 화면 UUID는 `NSScreen.screens.first`에서만 선택.
첫 화면의 UUID를 읽지 못하면 뒤 화면을 주 화면으로 대신 지정하지 않음.[^topology]

패널 재구성 전 진행 중 레이아웃 세션 종료.
필요한 키 배열이 기존과 같으면 패널 교체 생략.
남은 키는 기존 coordinator를 재사용하고 제거할 키는 전체 화면 입력 전달 해제 후 teardown.
전체 화면 입력 감시와 배지 수집의 패널 기준도 새 패널 집합으로 갱신.
권한 복구로 orchestrator를 중단할 때는 드래그 취소·이동용 패널 닫기·입력 감시 해제 후 모든 패널 해제.[^orchestration]

## 화면 배치 모드

| 배치 | 동작 |
|---|---|
| 포인터 따라가기 | 다른 화면의 하단에 포인터를 두면 작업표시줄 이동 |
| 주 디스플레이 | 메뉴 막대가 있는 첫 화면에 작업표시줄 하나 표시 |
| 화면 고정 | 선택한 UUID의 화면 하나에 표시 |
| 모든 화면 | 연결된 화면마다 작업표시줄 표시 |

모든 화면의 창 버튼 표시 범위는 배치와 별도로 저장.
메뉴의 다중 화면 항목은 모든 화면 배치와 아래 범위를 함께 선택.[^placement][^seed]

| 표시 범위 | 동작 |
|---|---|
| 모든 작업표시줄 | 각 화면에 같은 창 목록 표시 |
| 주 작업표시줄과 소속 화면 | 주 화면에는 전체 목록, 다른 화면에는 해당 화면의 창 표시 |
| 소속 화면 | 해당 화면의 창만 표시 |

포인터에 따른 화면 이동은 포인터 따라가기 모드에만 적용.
주 디스플레이는 `NSScreen.screens.first` 사용.
화면 고정 중 해당 UUID가 없어도 같은 첫 화면으로 임시 이동.
연결 화면이 없으면 대상 화면 없음.
고정한 화면을 다시 연결하면 저장된 UUID로 복귀.[^placement][^panel]

포인터가 다른 화면의 아래 4pt 영역에 진입하면 0.35초 전환 타이머 시작.
타이머 완료 시 포인터가 대상 화면 안에 있고 기존 패널과 다른 화면인지 재확인.
같은 대상 화면에 대한 대기 타이머는 중복 생성하지 않음.
이미 대기 중인 같은 화면에서는 아래 4pt 영역을 벗어나도 화면 안에 머물면 타이머 유지.
전환 때 제목 툴팁을 닫고 대상 화면에 패널 배치.
주 디스플레이·화면 고정·다중 화면의 고정 단위는 이 전환 타이머를 시작하지 않음.[^panel]

화면 선택 메뉴는 화면이 하나이고 포인터 따라가기 모드이면 숨김.
주 디스플레이·화면 고정·모든 화면 모드는 화면이 하나만 남아도 메뉴 유지.[^placement]

신규 설치에는 추천 테마를 적용해 주 화면에 표시.
Windows 10·11 테마를 적용하면 모든 화면에 같은 목록 표시.
기존 설치의 미저장 화면 모드는 포인터 따라가기이며, 저장된 사용자 선택은 테마를 다시 적용하기 전까지 유지.[^seed]

현재 앱 시작 경로는 다중 화면 초기 선택 대기를 새로 등록하지 않음.
이전 버전이 저장한 대기 표시는 호환 처리만 유지.
평가 우선순위는 대기 아님 → 무동작, 저장된 선택 있음 → 대기 소비, 식별된 화면 2개 이상 → 화면별 모드, 그 밖 → 대기 유지.
사용자가 현재와 같은 모드를 선택해도 대기를 먼저 소비하여 이후 자동 전환 방지.[^seed]

두 화면 이상 연결됐지만 일부 UUID가 누락되면 0.5초·2초 후 최대 두 번 재확인.
첫 재조회에서 모든 UUID를 확인하면 두 번째 예약 취소.
초기 선택이 끝났거나 저장된 화면 모드가 있어도 재조회하며, 사용자 선택은 유지.
재조회 결과가 달라지면 같은 스냅샷으로 패널 집합·위치·입력 감시 대상을 갱신.
새 화면 변경이나 감시 종료 후 도착한 이전 재조회 결과는 폐기.
두 번 모두 확인하지 못해도 무한 재시도하지 않으며, 초기 선택 대기 상태였다면 그 상태를 유지.[^seed-controller][^orchestration]

## 저장값과 실행 상태

| 구분 | 유지 범위 |
|---|---|
| `io.github.kimchanhyung98.taskbar.taskbarScreen.mode` | 선택한 배치 모드를 `UserDefaults`에 저장 |
| `io.github.kimchanhyung98.taskbar.taskbarScreen.buttonScope` | 모든 화면에서 창 버튼을 표시할 범위 저장 |
| `io.github.kimchanhyung98.taskbar.taskbarScreen.pinned` | 고정 화면의 UUID·표시 이름 저장 |
| `io.github.kimchanhyung98.taskbar.taskbarScreen.perDisplaySeedPending` | 이전 버전의 화면별 배치 예약 여부. 새 설치에서는 생성하지 않음 |
| `DisplayTopologyStore` | 현재 연결 화면의 표를 실행 중 메모리에 보관 |
| 창의 `displayUUID`·앱의 마지막 창 화면 | 창 추적 세션의 메모리에 보관 |

고정 화면의 이름은 표시용이며 화면 매칭에는 UUID 사용.
이름이 같은 연결 화면은 두 번째부터 `(2)`, `(3)` 순번을 붙여 메뉴에서 구분.
다른 배치로 전환해도 마지막 고정 화면 선택과 창 버튼 표시 범위는 보존.
이전 `allScreensPerDisplay` 저장값은 `allScreens`로 이전하고, 표시 범위가 미설정인 경우에만 `owningDisplay` 저장.
알 수 없는 모드 저장값은 덮어쓰지 않고 포인터 따라가기로 실행.
고정 모드인데 화면 선택 정보가 없거나 잘못된 경우에는 포인터 따라가기로 수정하여 저장.[^placement][^seed]

## 화면별 작업 목록

창의 위치·면적을 기준으로 소속 화면 결정.
유효 프레임은 유한한 좌표와 양수 너비·높이 필요.
연결 화면 순서로 겹침 면적이 창 면적의 50% 이상인 첫 화면 선택.
그런 화면이 없으면 양수 겹침 면적이 가장 큰 화면 선택.
최대 면적 동률은 먼저 나온 화면 유지.
어떤 화면과도 겹치지 않거나 입력이 무효이면 귀속 미상 `nil` 반환.[^attribution][^avoidance]
최소화하거나 앱을 숨긴 창은 마지막으로 보였던 화면에 유지.
화면 안에서의 미세한 위치 변화는 화면 귀속 변경으로 취급하지 않음.[^attribution]

정상 AX 읽기에서 창이 보이면 현재 창 프레임으로 귀속 갱신.
여기서 보임은 AX `isMinimized = false`이면서 앱 숨김이 아닌 상태.
현재 Space의 CG 화면 표시 여부를 추가 조건으로 사용하지 않음.
주기적 CG 보완 경로는 같은 새 화면을 두 번 연속 관측한 뒤 귀속 갱신.
화면 배치 변경 시에는 저장된 창 프레임으로 다시 계산하며 해당 과정에서 AX를 새로 읽지 않음.[^attribution]

CG 보완은 5초 조정 때 모든 비최소화·비숨김 물리 창을 대상으로 수행.
추가 화면 변경 알림이 없어도 주기 조회에서 UUID 재확인 결과가 반영된 공용 화면 표를 사용.
화면 UUID만 갱신하며 탭 매칭에 사용하는 저장 AX 프레임과 조회 생략 상태는 변경하지 않음.
연속 두 번의 새 귀속이 다르거나 중간 회차가 조건을 충족하지 않으면 첫 관측부터 다시 시작.
CG 조회 실패·전체 좌표 누락·화면 표 변경·접근성 권한 상실·추적 중단 시 이전 회차의 후보를 모두 제거.
화면 고정 기한 중인 창은 CG 보완과 화면 구성 변경 재계산에서 제외.
AX·CG 프레임으로 새 UUID를 얻지 못하면 기존 귀속 유지.[^attribution]

| 항목 | 화면별 목록의 표시 위치 |
|---|---|
| 창 | 해당 창의 소속 화면 |
| 위치를 알 수 없거나 분리된 화면의 창 | 메뉴 막대가 있는 주 화면 |
| 일반 작업 영역의 실행 중이지만 창이 없는 앱 | 마지막 창의 화면, 정보가 없으면 주 화면 |
| 실행 중이 아닌 일반 고정 앱 | 모든 화면 |

화면별 필터는 화면 UUID와 창 버튼 표시 범위로 결정.
모든 작업표시줄 범위와 단일 패널은 필터 없음.
주 작업표시줄과 소속 화면 범위에서는 주 화면만 전체 목록을 표시하고 나머지는 소속 화면으로 필터링.
주 화면 UUID를 읽지 못하면 연결된 UUID를 정렬한 첫 값을 대체 기준으로 사용.
연결 UUID가 하나도 없으면 귀속 불명 항목은 고정 패널에 표시되지 않음.
앱의 마지막 창 화면은 현재 물리 창 순서에서 UUID가 있는 첫 창으로 갱신.
창이 모두 없어지면 이 세션 값을 유지하여 창 없는 앱의 귀속에 사용.[^attribution]

화면별 필터는 공통 순서를 계산한 다음 적용.
다른 화면에서 보이지 않는 항목도 공유 순서 정보에 유지.[^attribution]

기존 설치의 미저장 범위는 모든 데스크톱.
새 설치와 세 테마의 명시적 적용은 현재 데스크톱만 표시.
현재 데스크톱만 선택하면 화면 필터 뒤에 Space 필터 적용.
소속 화면과 Space를 모두 확인한 창 중 해당 화면의 현재 Space에 없는 창만 숨김.
Space 조회 실패·빈 소속 목록·화면 정보 미상은 숨김 근거로 사용하지 않음.
고정 앱과 창 없는 앱에는 Space 필터를 적용하지 않으며 공유 순서도 유지.[^desktop-filter]

최소화·앱 숨김 상태인 창은 같은 화면에서 마지막으로 확인한 Space 유지.
이 상태로 다른 화면에 드롭하면 대상 화면의 드롭 당시 Space를 임시 기록.
창이 복원되거나 사라지면 임시 이동 기록 제거.
대상 Space를 읽지 못한 이동은 창을 숨기지 않음.
모든 데스크톱 표시로 전환한 동안에도 계속 최소화·숨김 상태인 창의 소속 기록은 보존.[^desktop-filter]

필터는 창 목록·설정·화면 구성·활성 Space·추적 창의 CG 가시성 변화에 반응.
Space 조회는 직렬 백그라운드 큐에서 수행하고 결과가 달라질 때만 표시 목록 갱신.[^desktop-filter]

## 화면 사이의 드래그

다중 화면 모드에서 창 항목을 다른 화면의 작업표시줄로 드래그하면 해당 화면으로 창 이동 요청.
창을 맨 앞으로 가져오지 않고 위치·크기 변경.
가능한 경우 원래 크기와 이전 화면의 사용 가능 영역에 대한 상대 위치 유지.
대상 화면에 들어가지 않는 크기는 사용 가능 영역 안으로 축소.[^move]

화면 귀속을 먼저 반영하고 OS의 실제 창 위치를 다시 읽어 이동 결과 확인.
표시 중인 창의 이동에 실패하면 이전 위치로 복구를 시도하고 화면 귀속을 되돌림.
AX 창 핸들을 얻을 수 없는 항목은 대상 화면에 귀속을 유지하고, 창이 다시 보일 때 위치로 재판단.[^move]

## 창 이동의 계산과 결과

요청 입력은 드래그 항목의 물리 창 token·PID·CG ID·화면 UUID와 대상 화면 UUID.
`app-*`는 실제 창 이동 함수의 대상에서 제외.
현재 스냅샷에서 token이 같은 최신 창의 PID와 CG ID를 찾고, 없으면 드래그 시작 시 값 사용.
대상 UUID가 현재 화면 표에 없거나 현재 물리 창의 귀속을 갱신할 수 없으면 중단.[^move]

- 같은 창의 연속 이동은 앞선 AX 쓰기와 복원 호출이 끝난 뒤 실행.
- 대기 중 새 요청으로 교체된 이동은 건너뛰고, 마지막 요청의 결과만 화면 귀속에 반영.
- 서로 다른 창의 이동은 독립적으로 실행.[^move]

원본 화면은 핸들 획득 뒤 AX에서 읽은 창 프레임과 각 화면이 겹치는 면적으로 판정.
판정할 수 없으면 최신 스냅샷의 화면 UUID를 사용하고, 이 값도 없으면 드래그 항목의 UUID 사용.
표시 중인 창의 이동이 실패하면 이 원본 화면으로 귀속을 복구.
핸들 조회와 원본 프레임 읽기의 messaging timeout은 각각 0.1초.[^move]

1. 목표 너비를 `min(창 너비, 대상 사용 가능 너비)`로 계산.
2. 목표 높이를 `min(창 높이, 대상 사용 가능 높이)`로 계산.
3. 원본 화면이 있으면 원본 사용 가능 영역의 왼쪽 위 기준 편차를 대상에 적용.
4. 원본 화면이 없으면 목표 크기의 창을 대상 사용 가능 영역 중앙에 배치.
5. 목표 원점을 사용 가능 영역 안으로 제한.
6. x·y만 반올림하고 너비·높이는 그대로 유지.[^move]

`setFrame`은 messaging timeout 0.1초·검증 허용 오차 8pt로 실행.
이 호출의 즉시 복구 옵션은 지정하지 않음.
프레임 쓰기가 실패값을 반환해도 현재 프레임을 다시 읽고 대상 화면 귀속이면 이동 성공 처리.
대상에 도착하지 못하면 원래 크기와 위치로 복원 시도.
쓰기 도중 들어온 새 이동 요청은 복원 호출이 끝난 뒤 처리.
프레임 API의 실패 이유와 확인 방식은 [Accessibility 실행](/docs/windows/accessibility.md) 참조.[^move]

| 귀속 고정 상태 | 해제 조건 |
|---|---|
| `.brief` | 설정한 시각부터 1.5초 후 정상 AX·CG 갱신 허용 |
| `.untilVisible` | AX에서 비최소화·비숨김이며 유효 화면 UUID를 얻을 때 해제 |
| `.none` | 즉시 정상 갱신 허용 |

이동 시작과 성공 확인 시점에 각각 `.brief`를 설정하므로 성공 확인 뒤에도 1.5초 보호.
핸들 또는 프레임을 못 얻으면 `.untilVisible`로 전환.
실패 후 창이 마지막 CG 화면 표시 집합에 있으면 이전 UUID·`.none` 적용.
실패 후 화면에 없으면 목표 UUID·`.untilVisible` 적용.
이미 제거된 물리 창이면 귀속 변경 생략.
창 없는 앱 이동은 같은 bundle ID의 모든 추적 PID에 마지막 화면 UUID 기록.[^move][^attribution]

| 이동 단계·상황 | 처리 |
|---|---|
| 드래그 중 활성 탭 변경 | 현재 스냅샷에서 같은 물리 창 token의 최신 CG ID 탐색 |
| 원래 화면 정보 없음 | 대상 화면의 사용 가능 영역 중앙에 배치 |
| OS가 요청 좌표를 조금 보정 | 정확한 픽셀 일치 대신 대상 화면에 도착했는지 확인 |
| 성공한 이동 직후 | 1.5초간 이전 위치를 읽은 결과로 화면 귀속이 되돌아가지 않도록 유지 |
| 창 없는 앱 항목 이동 | 같은 앱의 마지막 창 화면을 변경하며 실제 창 이동은 생략 |
| 항목이 이미 제거됨 | 더 이상 창 귀속을 변경하지 않음 |

화면 이동 자체는 창 활성화나 Space 전환을 요청하지 않음.
실제 창 프레임 쓰기 실패 시 원래 프레임 복원도 OS 응답에 따라 실패할 수 있음.[^move][^attribution]

## 최소화 해제 후 위치 보정

- Taskbar에서 최소화한 창을 복원하면 같은 PID와 CG 창 번호로 실제 창 위치를 다시 확인.[^move]
- 연결된 모든 화면과 겹치는 면적이 0일 때만 주 화면의 사용 가능 영역 가운데로 이동.
- 메뉴 막대·Dock·작업표시줄 뒤에 가려져도 화면에 일부라도 걸쳐 있으면 위치 유지.
- 창 크기는 그대로 두고, 화면보다 큰 방향은 사용 가능 영역의 왼쪽 또는 위쪽에 맞춤.
- 전체 화면 창, 화면 정보가 불완전한 경우, 사용자가 다른 화면으로 이동 중인 창은 보정하지 않음.
- [겹침 방지](#창과-작업표시줄의-겹침-방지) 설정과 독립적으로 복원 시점에만 처리.[^move]

## 창과 작업표시줄의 겹침 방지

설정이 켜져 있고 작업표시줄이 항상 표시되는 동안, 보이는 작업표시줄 위로 대상 창의 아래쪽 경계 조정.
실제 실행자는 공유 `WindowLiftAvoidanceController`이며 각 패널에서 현재 유효한 화면 문맥 수집.
패널이 논리적으로 표시 중이고 `visibilityState.isVisible`이며 자동 숨김을 사용하지 않을 때만 문맥 제공.
활성 앱만 새 조정 대상이며 `.regular`·`.accessory` 정책 허용.[^lift-controller]
화면의 사용 가능 영역을 채운 창과 일정 크기 이상으로 하단에 붙은 분할 창이 대상.
분할 창은 하단 외에도 위·왼쪽·오른쪽 중 한 경계에 맞닿아 있어야 함.
세 테마 모두 최대화·분할 창 조정은 켜고 일반 창 조정은 끔.
두 옵션은 독립적이며 최대화·분할 창 조정을 꺼도 해당 창을 일반 창으로 다시 분류하지 않음.[^seed][^avoidance]
일반 창도 작업표시줄과 실제로 겹치고 해당 화면에 면적의 절반 이상이 걸친 경우만 대상.
일반 창은 전체 폭 작업표시줄의 가로 범위와 양수 폭으로 겹쳐야 함.
최대화·분할 창의 화면 가장자리 기준은 유지.
왼쪽 버튼을 누르고 있으면 새 조정을 시작하지 않으며, 이동·크기 변경이 끝난 뒤 안정성 검증을 거쳐 높이만 줄임.

분할 창의 최소 너비는 사용 가능 영역 너비의 25%에서 허용 오차를 뺀 값.
최소 높이는 사용 가능 영역 높이의 30%.
너비와 경계 일치의 기본 허용 오차는 12pt.
조정은 위쪽·왼쪽·너비를 유지하고 아래쪽 경계를 작업표시줄 위로 이동하는 방식.
시스템 Dock이 이미 확보한 사용 가능 영역도 유지.[^avoidance]

화면 전체 채움 판정은 네 경계가 사용 가능 영역과 각각 12pt 이내인 경우.
대상 화면과의 겹침 면적이 창 면적의 50% 이상이어야 함.
분할 창은 사용 가능 영역의 좌·우·위 경계를 12pt 넘게 벗어나면 제외.
목표 아래 경계는 AppKit 좌표에서 `max(현재 아래 경계, 사용 가능 아래 경계, 작업표시줄 위 경계 + 2pt)`.
현재보다 2pt 넘게 올라가고 위 경계 아래로 2pt 넘는 높이를 남길 때만 조정 생성.
목표 프레임은 x·너비·위 경계를 유지하고 높이만 줄인 값.[^avoidance]

## 겹침 방지의 수집과 검증

CG 화면 표시 목록을 한 번 읽고 화면마다 앞쪽 순서로 후보 수집.
후보는 layer 0, 자기 앱 아님, alpha 양수, 대상 화면과 교차 조건 필요.
일반 창 옵션을 끄면 화면마다 아래 조건을 만족하는 첫 창만 수집.
최소 크기는 80×40pt이며 화면 너비의 70%를 넘어야 함.
분할 창 조정이 켜져 있으면 하단 분할 창과 관리 중인 창은 70% 기준에서 제외.
일반 창 옵션을 켜면 크기 하한 없이 관리 중인 창과 조정 조건에 맞는 창을 뒤쪽까지 수집.
기존 세션의 관찰값부터 반영한 뒤 화면 순서대로 새 후보를 확인하고 첫 조정 요청에서 탐색 종료.[^avoidance][^lift-controller]

관리 세션·억제 프레임·복구 작업이 없으면 전체 CG 조회 타이머 주기 1초.
하나라도 있으면 타이머 주기 0.2초.
관리 중인 창만 읽는 별도 CG 확인 주기는 0.05초.
창 ID를 모아 한 번 조회하고 화면 표시 상태와 PID가 모두 일치한 프레임만 반영.
창 ID 재사용이나 닫힌 창은 제외.
관리 세션이나 억제 프레임이 있으면 0.2초 전체 조회마다 해당 창 ID만 따로 조회해 창이 아직 있는지 확인.
이 확인은 다른 Space·최소화·숨김 창도 있는 창으로 판정하고, 같은 창 ID라도 PID가 다르면 닫힌 창으로 판정.
확인 조회가 실패하면 세션을 정리하지 않고, 조회 결과가 비어 있으면 대상 창이 모두 닫힌 것으로 판정.
조회를 시작한 뒤 관리하기 시작한 창은 이번 결과로 정리하지 않고 다음 전체 조회에서 확인.[^lift-controller]
유휴 상태에서만 활성 앱 변경과 포커스 창의 위치·크기 변경으로 추가 조회 요청.
조회 중 들어온 이벤트는 후속 조회 하나로 합치고 이벤트에 따른 조회 시작 사이에는 최소 0.2초 유지.
복원 작업 중에는 전체 조회와 개별 창 확인을 모두 보류.[^avoidance][^lift-controller]

후보의 안정성 확인 시점은 시작 기준 0초·0.1초·0.25초.
첫 시점만으로는 안정 판정하지 않고 뒤 확인을 요구.
각 시점에 CG 프레임 → CG ID 핸들 → AX role·전체 화면·최소화·프레임·크기 쓰기 가능 여부 확인.
최초 CG·확인 CG·확인 AX 프레임 세 쌍이 모두 각각 2pt 이내여야 통과.
AX messaging timeout은 0.1초.
일반 창은 하위 역할이 `AXStandardWindow`이면 허용하고, 하위 역할을 읽지 못한 경우에만 80×40pt 이상인지 확인.
검증 중 새 클릭이 생기거나 왼쪽 버튼이 눌리면 일반 창 쓰기 취소.[^lift-controller]

핸들·role·프레임·쓰기 가능 여부 조회 실패와 위치 변화는 일시적 검증 실패.
role이 `AXWindow`가 아니거나 크기 쓰기 불가이면 지원 불가.
전체 화면·최소화는 마지막 확인까지 기다려도 참이면 지원 불가.
쓰기 직전에도 화면 문맥·활성 PID·작업 세대가 같은지 재확인.[^lift-controller]

일반 창의 적용 후 비교 허용 오차는 0.5pt.
실제 드래그와 프레임 변경을 함께 확인하면 관리 해제.
드래그 없이 앱이 다른 프레임을 적용하면 반복 조정을 보류.
버튼을 눌렀다 놓았어도 프레임이 같으면 관리 유지.[^avoidance][^lift-controller]

## 겹침 방지의 상태 전이

키는 `(pid, cgWindowID)`이며 `idle`, `writing`, `lifted`, `abandoned` 네 상태 사용.
상태에는 원본 프레임·조정 프레임·작업 세대·최신 관찰 세대·재조정 횟수·앱과의 재시도 회차 보관.
이전 세대의 관찰과 완료 결과는 최신 상태를 덮어쓰지 못함.
새 전체 조회를 시작할 때 관리 중이거나 조정을 보류한 창의 관찰 세대만 유지.[^avoidance][^lift-controller]
안정성 검증 단계의 `writing`은 외부 프레임 CG 관찰만으로 즉시 정리하지 않고 해당 AX 검증 결과 대기.

| 상태·입력 | 결과 |
|---|---|
| `idle`에서 적격 창 확인 | `writing`, 목표 쓰기 요청 |
| `writing` 중 같은 관리 경로 관찰 | 관찰 세대만 갱신 |
| 현재 쓰기의 결과가 목표에서 2pt 이내 | `lifted`, 완료 시각 저장 |
| 쓰기 실패·목표 불일치 | `abandoned` |
| `lifted` 후 1초 이내 원래 최대화 프레임 재등장 | 재조정 1회 허용 |
| 같은 재조정 한도 소진 | `abandoned` |
| 완료 후 1초가 지나 적격 원래 프레임 재등장 | 새 조정 세션 시작 |
| `abandoned` 후 1초 초과, 재시도 회차 2 미만 | 회차 증가 후 재개 |
| 외부 프레임·창 소멸 확인 | 관리 세션 정리 |

현재 프레임 분류 우선순위는 목표 → 원본 → 관리 중간 경로 → 외부.
목표·원본 비교 허용 오차는 2pt.
관리 중간 경로는 x·너비·위 경계가 원본에서 각각 2pt 이내이고 아래 경계가 원본과 목표 사이인 프레임.
이 범위 밖의 변경은 사용 중인 외부 프레임으로 보존.[^avoidance]

외부 프레임을 거쳐 1초 이내 원본으로 돌아온 경우도 앱의 반복 원복 회차에 포함.
반복 회차 2에 도달하면 외부 프레임으로 상태가 초기화될 때까지 재조정 중단.
조정을 보류한 최대화 창이 원본 화면을 벗어나 다른 화면에서 다시 최대화되면, 보류 당시의 사용자 조작 분류와 관계없이 새 화면에서 조정 재개.
원본의 면적 절반 이상이 현재 화면에 남아 있으면 같은 화면으로 보고 기존 보류 규칙 유지.
조정 상태에서 1초 넘게 안정된 목표·관리 경로를 관찰하면 반복 회차 초기화.
한 창의 이전 쓰기를 취소하면 해당 쓰기가 끝날 때까지 새 쓰기 대기.[^avoidance]

## 겹침 방지의 쓰기·복구

AX 위치를 다시 쓰지 않고 Quartz 원점을 유지한 `setSize`로 아래 경계 조정.
최대화·분할 창의 기본 조정은 0.5초·초당 30회 일정의 크기 변화.
일반 창과 애니메이션을 사용하지 않는 경로는 한 번의 크기 쓰기.
각 쓰기에 예상 현재 프레임 적용.
확인 오차는 일반 창 0.5pt, 나머지 창 2pt.
프레임 읽기 불일치가 이미 목표이면 성공 처리.
마지막 확인 프레임 또는 관리 중간 경로이면 현재 프레임부터 계속 진행.
0.5초 조정 시간 안에서 원본으로 돌아왔으면 한 번만 재조정.
외부 프레임이면 현재 값을 보존하며 중단.
조정 시간 이후 관리 경로에서 멈추면 1/30초 간격으로 최종 쓰기 최대 3회 재시도.
최종 재시도에 실패하면 현재 관리 프레임이 그대로인지 확인한 뒤 원본 복구 시도.[^avoidance][^lift-controller]

앱이 앞쪽에서 내려가면 다른 PID의 진행 중 쓰기 취소.
화면 문맥 변경·기능 중단 시 쓰기를 취소하고 관리 프레임을 복구 대기 목록에 이동.
새 복구는 취소한 쓰기 완료를 기다린 뒤 수행.
저장한 프로세스 시작 시각이 바뀌었거나 창이 CG에서 사라졌으면 복구 생략.
창이 사라졌는지는 복구 대상 창 ID만 조회해 확인하며, 조회에 실패하면 사라진 창으로 보지 않음.[^lift-controller]

최대화·분할 창은 현재 프레임이 목표 또는 관리 중간 경로인 경우 원본 프레임으로 복구.
일반 창은 쓰기 완료가 확인된 프레임에서 0.5pt 이내일 때만 원래 크기 복원.
크기 쓰기 성공 뒤 확인 읽기만 실패하면 요청값을 보존하고, 후속 관찰이나 복원 직전 AX 읽기에서 일치할 때 적용 확인.
수락된 크기 변경의 150ms 반영 대기는 취소로 단축하지 않으며, 확인되지 않은 요청도 같은 복원 경로로 전달.
이미 원본이면 복구 불필요.
외부 프레임이면 사용자가 바꾼 현재 위치·크기 보존.
일반 창 복원은 왼쪽 버튼 해제를 기다리고 새 클릭 여부도 확인.
적용 중이던 쓰기를 취소했으면 완료 결과까지 확인한 뒤 복원.
핸들·프레임을 읽지 못한 창은 0.1초·0.5초·2초 간격으로 최대 세 번 재시도하고 대기 기록 유지.
실패한 창을 같은 복원에서 무한 재시도하지 않음.
일반 창 조정과 복원은 AX 프레임·크기 변경 가능 여부를 읽은 뒤, 실제 쓰기 직전에도 취소와 새 마우스 입력을 확인.
정상 종료에서 권한 재확인이 성공하면 동결을 해제하고 취소한 쓰기와 복원 작업, 마우스 해제 대기까지 완료한 뒤 진행.
취소된 개별 쓰기의 롤백도 현재 프레임이 원본이면 생략하고 마지막 시도값일 때만 복원.
현재 프레임을 읽지 못했거나 다른 값이면 덮어쓰지 않음.[^avoidance][^lift-controller]

## 사용자의 크기 복원

관리하지 않는 일반 창의 프레임이 0.5초 이상 안정되면 사용자 프레임으로 기억.
조정 완료 이후 발생한 두 번 클릭을 최대 1.5초 동안 복원 의도로 인정.
클릭 위치는 조정 창 안이면서 상단 100pt 영역이어야 함.
최대화·분할 창이 원래 프레임으로 돌아온 시점에 이 입력과 저장한 사용자 프레임이 있으면 사용자 크기로 복원.
확인된 사용자 프레임이 없으면 이 특수 복원 생략.
애니메이션을 켜면 0.25초 동안 위치와 크기를 함께 조정하고 이후 목표 프레임 쓰기는 최대 3회, 시도 간격은 50ms.
애니메이션을 끄면 복원 시도마다 목표 프레임을 한 번만 요청.[^avoidance][^lift-controller]
마지막 확인 프레임과 실제 요청한 프레임을 기록하고, AX 크기 쓰기만 적용된 부분 결과도 재개 가능.
복원 중 관찰값이 이 기록과 맞지 않으면 시작·목표 사이의 위치라도 외부 변경으로 보존.[^avoidance]
AX 호출·재시도 시간 때문에 설정한 애니메이션 시간이 전체 처리의 엄격한 상한은 아님.[^avoidance]

클릭 감지는 이벤트 수신용 별도 권한 대신 CG 왼쪽 mouse-down 누적 수와 현재 포인터 위치 사용.
두 클릭 판정 간격은 시스템 double-click 간격에 관리 창 확인 주기 0.05초를 더한 값.
사용자 프레임·관리 세션·억제·복구 대기는 영속 설정으로 저장하지 않음.[^avoidance]

자동 숨김 사용 중이거나 패널이 숨겨진 화면에는 겹침 방지 문맥을 제공하지 않음.
권한 상실과 창 복원 절차는 [권한과 복구](/docs/system/permissions.md) 참조.[^avoidance]

## 전체 화면과의 경계

전체 화면 여부는 패널별로 판단하며, 해당 화면의 패널만 숨김.
포커스 창이 다른 화면에 있다는 사실만으로 현재 화면의 패널을 표시하지 않음.
판정·입력 예측·전환 후 확인은 [전체 화면](/docs/windows/fullscreen.md) 참조.
화면별 패널 생성·공유 상태 구조는 [아키텍처](/docs/development/architecture.md) 참조.
창의 식별과 상태 보존은 [창 추적](/docs/windows/tracking.md) 참조.

## 관련 테스트의 의미

| 테스트 | 고정하는 조건 |
|---|---|
| `TaskbarScreenPlacementTests` | 고정 화면 재연결, 주 화면 대체, 모드별 메뉴 표시 |
| `TaskbarPerDisplaySeedControllerTests` | UUID 확인 재시도 최대 두 번, 이전 세대 폐기, 사용자 선택 보호 |
| `StripDisplayFilterTests` | 창 없는 앱·알 수 없는 화면·실행 항목의 표시 위치 |
| `TaskbarDesktopFilterTests` | 현재 Space 필터, 소속 미상·최소화·숨김·화면 드롭의 처리 |
| `AppTrackerDisplayAttributionTests` | 최소화·숨김 시 화면 유지, CG 연속 관측과 후보 초기화, 이동 중 이전 읽기 무시 |
| `WindowDisplayMoveTests` | 상대 위치·축소·대상 화면 도착 판정, 복원 시 일부 노출과 화면 이탈 구분 |
| `WindowLiftAvoidanceTests` | 최대화·분할·일반 창 구분, 아래 경계 조정, 부분 복원·외부 변경·마우스 해제 대기, 다른 화면에서 다시 최대화한 창의 보류 해제 |
| `WindowLiftCGWindowProbeTests` | 여러 창의 단일 조회, 원시 CG ID 배열, PID·표시 상태 확인과 조회 실패, 화면 밖 창의 생존 판정과 빈 결과·조회 실패의 구분 |

겹침 방지 테스트는 세 프레임의 2pt 안정 비교, 이전 세대 무시, 재조정 1회, 반복 회차 2 제한도 검증.
관리 경로와 외부 변경의 구분, 실패한 쓰기의 소유 프레임만 복구, 1초·0.2초·0.05초 조회 간격도 고정.
생존 조회를 시작한 뒤 관리하기 시작한 창은 그 조회 결과로 정리하지 않는 조건도 검증.
사용자 크기 기억과 최근 상단 두 번 클릭의 복원 조건은 별도 입력으로 검증.[^tests]

위 테스트는 주입한 화면·창 정보로 계산과 반영 조건 검증.[^tests]
실제 화면 연결·Spaces·다른 앱의 창 이동은 [실행 검증](/docs/development/verification.md) 대상.

[^placement]: [TaskbarScreenPlacement](/Core/Support/TaskbarScreenPlacement.swift).
[^seed]: [TaskbarPerDisplaySeed](/Core/Support/TaskbarPerDisplaySeed.swift), [AppSettingsStore](/App/Composition/AppSettingsStore.swift), [테마 기본값](/App/Composition/TaskbarTheme.swift).
[^orchestration]: [TaskbarScreenOrchestrator](/App/Entry/TaskbarScreenOrchestrator.swift).
[^attribution]: [화면 귀속 판정](/Core/Support/WindowDisplayAttribution.swift), [StripDisplayFilter](/Core/Support/StripDisplayFilter.swift), [작업표시줄 표시 구성](/App/Scenes/DockStripView+Projection.swift), [AppTracker](/Platform/AppTracking/AppTracker.swift), [AX 창 단위 갱신](/Platform/AppTracking/WindowSeatReconciler.swift).
[^move]: [AppComposition](/App/Composition/AppComposition.swift), [WindowDisplayMove](/Core/Support/WindowDisplayMove.swift), [창 복원](/Platform/Accessibility/AccessibilityWindowActionExecutor.swift), [위치 보정](/Platform/Accessibility/PlatformActionExecutor.swift).
[^desktop-filter]: [TaskbarDesktopFilter](/Core/Support/StripDisplayFilter.swift), [AppComposition](/App/Composition/AppComposition.swift), [Space 소속 조회](/Platform/CoreGraphics/FullscreenIntentMonitor.swift).
[^avoidance]: [겹침 판정](/Core/Support/WindowLiftAvoidance.swift), [세션 상태 전이](/Core/Support/WindowLiftAvoidance+Session.swift), [애니메이션과 복원](/Core/Support/WindowLiftAvoidance+Restoration.swift).
[^lift-controller]: [WindowLiftAvoidanceController](/App/Composition/WindowLiftAvoidanceController.swift), [AX 검증과 복원](/App/Composition/WindowLiftAvoidanceController+Accessibility.swift), [WindowLiftCGWindowProbe](/Platform/CoreGraphics/WindowLiftCGWindowProbe.swift), [AX 창 역할 판정](/Platform/CoreGraphics/DockWindowEligibilityPolicy.swift), [WindowLiftFrameWriter](/Platform/Accessibility/WindowLiftFrameWriter.swift), [PanelCoordinator](/App/Entry/PanelCoordinator.swift).
[^topology]: [DisplayTopologyStore](/App/Composition/DisplayTopologyStore.swift), [TaskbarDisplaySet](/Core/Support/TaskbarDisplaySet.swift), [DisplayIdentity](/Platform/CoreGraphics/DisplayIdentity.swift).
[^panel]: [PanelCoordinator+Visibility](/App/Entry/PanelCoordinator+Visibility.swift), [PanelCoordinator](/App/Entry/PanelCoordinator.swift).
[^seed-controller]: [TaskbarPerDisplaySeedController](/Core/Support/TaskbarPerDisplaySeedController.swift).
[^tests]: [TaskbarScreenPlacementTests](/Tests/Unit/TaskbarScreenPlacementTests.swift), [TaskbarPerDisplaySeedControllerTests](/Tests/Unit/TaskbarPerDisplaySeedControllerTests.swift), [StripDisplayFilterTests](/Tests/Unit/StripDisplayFilterTests.swift), [AppTrackerDisplayAttributionTests](/Tests/Unit/AppTrackerDisplayAttributionTests.swift), [WindowDisplayMoveTests](/Tests/Unit/WindowDisplayMoveTests.swift), [WindowLiftAvoidanceTests](/Tests/Unit/WindowLiftAvoidanceTests.swift), [조정 세션 전이 테스트](/Tests/Unit/WindowLiftAvoidanceTests+Session.swift), [WindowLiftCGWindowProbeTests](/Tests/Unit/WindowLiftCGWindowProbeTests.swift).
