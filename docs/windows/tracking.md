---
type: Reference
title: 창 수집과 상태 조정
description: 앱 등록, 창 식별, 탭 병합, 부재 확인과 스냅샷 발행의 입력·판정·반영 계약.
tags: [windows, tracking, actions]
sources:
  - id: tracker
    resource: taskbar 저장소의 Platform/AppTracking/AppTracker.swift 및 WindowSeatReconciler.swift
    title: 창 목록과 물리 창 식별
  - id: inventory
    resource: taskbar 저장소의 Platform/AppTracking/AppWindowInventory.swift
    title: 앱·창의 상태와 스냅샷 생성
  - id: eligibility
    resource: taskbar 저장소의 Platform/CoreGraphics/DockWindowEligibilityPolicy.swift
    title: 작업표시줄 창의 포함 조건
  - id: tabs
    resource: taskbar 저장소의 Platform/AppTracking/TabFoldDecision.swift
    title: 탭 병합과 중복 항목 제거 판단
  - id: absence
    resource: taskbar 저장소의 Platform/AppTracking/AbsentSeatReleaseDecision.swift
    title: 사라진 창의 추가 확인
  - id: runtime
    resource: taskbar 저장소의 App/Composition/AppComposition.swift
    title: 창 스냅샷 소비와 동작 실행
  - id: actions
    resource: taskbar 저장소의 Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift
    title: 클릭 의도에 따른 동작 선택
  - id: subscription
    resource: taskbar 저장소의 Platform/AppTracking/WindowSubscriptionLedger.swift
    title: 창 요소별 알림 구독과 재시도
  - id: refresh
    resource: taskbar 저장소의 Platform/AppTracking/PeriodicReconcileSkipDecision.swift, CGSnapshotReuseDecision.swift 및 ScanProbeGateDecision.swift
    title: 주기적 조회 생략과 CG 결과 재사용 조건
  - id: cg
    resource: taskbar 저장소의 Platform/AppTracking/CGWindowSnapshot.swift
    title: CG 전체 목록과 화면 표시 목록
  - id: admission
    resource: taskbar 저장소의 Platform/AppTracking/ScanAdmissionDecision.swift, ProcessLiveness.swift 및 Core/Support/AppFallbackChipDecision.swift
    title: 앱 등록 검증과 창 없는 앱 대표 선택
  - id: observer
    resource: taskbar 저장소의 Platform/AppTracking/AppWindowObserver.swift
    title: AX 알림 등록과 실행 시간 제한
  - id: finder
    resource: taskbar 저장소의 Platform/Finder/FinderWindowRules.swift
    title: Finder 창의 별도 포함 조건
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/AppTrackerPeriodicBatchTests.swift, DiagnosticsTests.swift, AppTrackerDisplayAttributionTests.swift, TabFoldDecisionTests.swift, AppTrackerAbsentSeatTests.swift, WindowSubscriptionLedgerTests.swift 및 CGSnapshotReuseDecisionTests.swift
    title: 비동기 수집과 탭 판단 회귀 테스트
---

# 창 수집과 상태 조정

`AppTracker`가 실행 중인 앱의 창 목록을 수집하고 `DockSnapshot`으로 제공.
`AppRuntime`은 이 스냅샷을 받아 [작업표시줄](/docs/taskbar/overview.md) 표시와 사용자 동작에 사용.[^tracker][^runtime]
이 문서의 물리 창은 여러 AX 탭 후보를 작업표시줄 항목 하나로 유지하는 실행 중 식별 단위.
실제 앱은 `WindowSeatReconciler`에서 한 번의 조회 결과를 기존 물리 창과 대조.
WindowLab은 별도로 `WindowIdentityEngine`·`LifecycleTransitionEngine` 사용.
두 경로의 연결 위치는 [아키텍처](/docs/development/architecture.md) 참조.

## 수집·판정·반영

1. `NSWorkspace`와 AX 알림 또는 타이머에서 대상 프로세스 선택.
2. AX 창 목록과 CG 창 정보를 수집하고 적격 창 필터 적용.
3. AX 조회에 성공하면 `WindowSeatReconciler`에서 기존 물리 창과 비교하여 유지·대표 탭 교체·새 창 등록·제거 판단.
4. 변경된 목록을 `DockSnapshot`으로 발행하고 `AppRuntime`에서 표시·동작 상태 조정.[^tracker][^runtime]

수집 대상에 없는 앱을 추가하는 판단과 이미 추적 중인 창을 유지하는 판단은 별도.
AX 목록 읽기 실패를 창 제거 근거로 사용하지 않음.
비동기 조회 결과가 도착해도 당시 프로세스가 현재 프로세스와 다르면 반영하지 않음.[^tracker]

## 수집 경로

| 입력 | 역할 |
|---|---|
| `NSWorkspace` 알림 | 앱 실행·활성화·종료·숨김 변경 감지 |
| Accessibility 창 목록과 알림 | 창 제목·크기·최소화·포커스 상태 수집 |
| Core Graphics 창 목록 | 창 존재·화면 표시·창 계층·화면 귀속 보완 |
| 앞쪽 앱의 주기적 조회 | 0.5초 간격으로 알림이 빠진 탭·창 상태 확인 |
| 전체 목록 조정 | 5초 간격으로 종료된 프로세스·기존 창·추가 앱 확인 |

실제 조회와 반영 시점은 OS 응답 및 진행 중인 조회에 따라 달라짐.[^tracker]
[손쉬운 사용 권한](/docs/system/permissions.md)이 있어야 주기적 창 조회 진행.[^tracker]

이벤트·앞쪽 앱 조회·주기 배치의 기본 AX 경로는 백그라운드에서 수행.
한 프로세스에 진행 중인 조회가 있으면 새 이벤트를 후속 조회 하나로 합침.
주기적 전체 조회도 해당 프로세스를 건너뛰어 중복 작업 방지.
결과 반영 전에 프로세스 신원과 변경 세대를 확인하여 오래된 결과 제외.[^tracker][^tests]

## 시작과 앱 등록

시작 순서는 workspace 알림 등록 → 화면 변경 알림 등록 → 화면 표 수집 → 실행 앱 초기 조사 예약 → 타이머 시작.
추가 앱 스캔은 시작 후 0.5초·1초·2초·4초에도 예약.
초기 조사는 백그라운드에서 후보별로 수행하며 기본 AX messaging timeout은 0.1초.
초기 조사 결과를 기다리는 동안 추가 스캔은 중복 시작하지 않음.
`DOCK_SEED_AX_TIMEOUT_MS=0`이면 초기 조사의 시간 제한만 해제하며 백그라운드 실행은 유지.[^tracker]

| 등록 경로 | 조건과 처리 |
|---|---|
| 시작 시 초기 조사 | 자기 앱을 제외한 `.regular` 앱 중 적격 창이 있거나 창이 없음을 확인한 앱 등록 |
| 시작 시 Finder | 적격 창이 없거나 AX 읽기가 실패해도 앱 슬롯 등록 |
| 일반 앱 실행 알림 | 실행 후 0.2초·0.5초·1초·2초에 등록 재시도 예약 |
| Finder 실행 알림 | 이전 Finder PID 슬롯 정리 후 새 PID 등록, 백그라운드 창 조회 예약 |
| 앱 활성화 알림 | 미등록 `.regular` 앱을 등록하고 백그라운드 창 조회 예약 |
| 추가 앱 스캔 | 미등록·미종료 `.regular` 앱을 조사하고 적격 창이 있거나 창이 없음을 확인했을 때 등록 |

초기 조사·실행 재시도·추가 스캔은 공통 등록 경로에서 후보의 AX 목록을 한 번 읽음.
실행 재시도와 추가 스캔은 0.1초 messaging timeout 사용.
이미 등록된 앱의 실행 재시도와 활성화 직후 조회도 백그라운드에서 수행하며 `DOCK_EVENT_AX_ASYNC=0`에서도 이 초기 조회 경로는 유지.
등록 결과는 프로세스 생존·조회 가능 여부를 확인한 뒤 `.regular` 여부 → 종료 여부 → 이미 등록됨 → 프로세스 신원 → 읽기 성공 → 창 목록 순서로 검증.
AX 목록이 비어 있으면 창 없는 일반 앱으로 등록하고, 비어 있지 않으면 적격 창이 하나 이상 있어야 등록.
AX 읽기 실패는 빈 목록으로 간주하지 않으며 다음 조사까지 등록 보류.
신원 일치는 PID·bundle ID·프로세스 시작 시각의 초·마이크로초가 모두 같을 때만 성립.
시작 시각을 얻지 못한 신원은 일치로 간주하지 않음.
등록에 사용한 적격 창 목록은 첫 조정에도 재사용.
스캔의 AX 조회가 1초를 넘으면 같은 회차의 CG 목록 대신 백그라운드에서 새 CG 목록 수집.[^tracker][^admission]

등록된 앱의 마지막 창이 사라져도 `.regular`이면 앱 슬롯 유지.
창이 없고 현재 정책이 `.regular`가 아닌 앱은 제거.
정책을 읽지 못한 앱, Finder, 창이 있는 앱, 신원이 바뀐 앱은 이 제거 경로에서 제외.
마지막 창 소멸 뒤 정책 재확인은 0.2초·0.5초·1초·2초·5초를 차례로 기다리는 방식.
추가 스캔의 60초 전체 점검에서도 창 없는 비일반 앱 정리.[^tracker]
프로세스 생존은 `kill(pid, 0)`에서 `ESRCH`가 나온 경우만 종료로 판단.
권한 부족 등 다른 오류는 살아 있을 가능성을 유지.
시작 시각은 `sysctl(KERN_PROC_PID)`의 `p_starttime` 사용.
Finder도 종료 알림이나 주기적인 프로세스 생존 확인에서 종료가 확인되면 앱 슬롯과 창 목록 제거.
재시작하면 새 PID로 다시 등록하며, 고정 아이콘은 실행 상태와 별도로 유지.[^tracker][^admission]

## CG 입력의 의미

`AppTrackerCGWindowSnapshot`은 `CGWindowListCopyWindowInfo(.optionAll)` 결과를 변환.
`allWindowIDs`라는 이름의 집합은 실제로 layer 0 창만 포함.
PID별 ID 집합·alpha·프레임도 같은 layer 0 후보에서 수집.
layer가 0 미만인 ID는 별도 제외 집합에 저장.
layer가 양수인 창은 이 존재 집합에 포함하지 않음.[^cg]

전체 목록의 `onScreenWindowIDs`는 `kCGWindowIsOnscreen = true`인 layer 0 ID.
캐시 비교용 화면 표시 탐침은 `.optionOnScreenOnly + .excludeDesktopElements`의 layer 0 ID.
두 집합은 조회 조건이 다르므로 서로 대신 비교하지 않음.
전체 CG 목록 읽기 실패는 빈 집합들과 `captureFailed = true`로 표현.[^cg]
화면 표시 탐침의 실패는 `nil`이며, 성공한 빈 집합과 구분.
조회 실패 때는 마지막으로 확인한 화면 표시 집합을 유지하며 앱 추적 중지 시 초기화.[^tracker][^cg]

## 비동기 결과의 반영 조건

진행 중 조회에는 고유 요청 token, PID 변경 세대, 프로세스 신원, 이벤트 출처, 예정된 부재 확인 목록 저장.
같은 PID의 이벤트 폭주는 가장 최근 출처를 후속 조회 하나에 저장.
다른 PID의 조회는 독립 진행 가능.
주기 배치는 선택한 PID를 하나의 백그라운드 작업에서 순차 조회하고 결과를 묶어 반영.[^tracker]

반영 시 요청 token 불일치는 CG 캐시를 갱신하기 전에 폐기.
token이 맞으면 진행 표시를 제거한 뒤 변경 세대와 프로세스 신원 재검증.
검증 실패 결과는 창 상태에 반영하지 않고 필요한 후속 조회 진행.
최소화·최소화 해제·소멸 이벤트는 변경 세대를 증가시켜 이전 읽기의 덮어쓰기 차단.[^tracker][^tests]

초기 조사·스캔·실행 재시도와 예약된 알림·타이머는 실행 수명 세대도 확인.
추적 중지 때 세대를 바꾸므로 이전 실행에서 도착한 결과나 예약이 새 창 목록을 만들지 못함.
프로세스 종료 때는 진행 중 token·후속 조회·변경 세대를 제거하여 같은 PID로 시작한 새 프로세스와 분리.[^tracker][^tests]

## 조회 생략과 결과 재사용

5초 조정 주기마다 모든 앱의 AX 목록을 무조건 다시 읽지는 않음.
관찰자가 정상이며 모든 창의 알림 구독이 완료되고 이벤트·CG 창 집합에 변화가 없을 때만 해당 앱 조회 생략 가능.
부재 확인이 켜져 있으면 직전 전체 조회와 비교해 물리 창의 화면 표시 여부가 바뀐 경우에도 재조회.
마지막 전체 읽기가 실패했거나 부재 확인 중이거나 직전 결과가 변했으면 다시 읽기.
조용한 앱도 마지막 성공한 전체 읽기에서 30초가 지나면 다시 읽는 조건 적용.[^refresh]
생략 불가 우선순위는 CG 실패 → 성공한 읽기 없음 → 30초 경과 → 관찰자 비활성 → 구독 미완료 → AX 읽기 실패 → 이벤트 발생 → CG 집합 변경 → 물리 창의 화면 표시 집합 변경 → 부재 시간 측정 중 → 한 번도 비최소화로 관찰되지 않은 창 → 직전 조정 변화.
생략한 회차에는 물리 창·부재 시계·탭 후보 상태를 진행시키지 않음.[^refresh]

이벤트 조회의 CG 전체 목록은 유효한 캐시와 새 화면 표시 목록을 비교하여 재사용.
캐시 나이 2초 이상, 관련 이벤트 발생, 부재 확인 진행, 관찰자 부재 등에서는 새 목록 수집.
이 나이는 작업 준비 시점의 판단값이며 백그라운드 AX 응답 시간까지 포함한 완료 시각 보장이 아님.[^refresh]
탐침은 전체 CG 목록보다 먼저 수집하여 같은 시점의 캐시 쌍 구성.
현재 탐침이나 캐시에 저장된 탐침이 없으면 전체 목록을 새로 수집.
탐침 실패도 새 수집 결과와 함께 저장하여 실패 이전의 탐침 쌍을 재사용하지 않음.
이전 캐시의 음수 layer 집합과 이번 AX ID가 겹치면 탐침이 같아도 새 전체 목록 수집.
부재 확인 요청을 포함한 조회와 5초 주기 배치는 CG 전체 목록 새로 수집.[^refresh][^tracker]

미등록 앱 스캔은 CG 실패·60초 전체 점검·workspace 이벤트를 먼저 재조회 사유로 적용.
그 밖에는 CG 창이 없는 앱을 건너뜀.
같은 신원·같은 CG 집합에서 적격 창 없음이 확인된 앱만 결과 메모로 생략.
읽기 실패는 적격 창 없음으로 메모하지 않음.[^refresh]

## 포함 조건

실제 창 후보마다 아래 순서로 적격 여부 판정.[^eligibility]

1. CG 음수 layer 집합에 속한 창 제외.
2. 현재 빌드의 `TaskbarIdentity.bundleID`와 alpha가 정확히 0인 창 제외.
3. Feishu bundle ID이면 일반 메타데이터 정책을 통과시키고 마지막 role 검사로 이동.
4. 시스템 bundle·앱 이름·실행 파일·창 제목 제외 규칙 적용.
5. activation policy와 제목·크기 조건 검사.
6. Finder 특수 규칙 또는 일반 AX 메인 창 규칙 적용.

시스템 bundle 제외값은 `com.apple.notificationcenterui`, `com.apple.controlcenter`.
앱 이름 제외값은 `Notification Center`, `Control Center`.
창 제목에서 앞뒤 공백을 제거한 뒤 영어 또는 중국어의 ‘알림 센터’와 일치하면 제외한다.
실행 경로에 `.appex/`, `ThemeWidgetControlViewService.xpc`, `ChronoCore.framework/Support/chronod`, `DockHelper.xpc`, `com.apple.dock.extra.xpc`, `ControlCenterHelper.xpc`가 있으면 제외.[^eligibility]

| 앱 정책 | 일반 메타데이터 통과 조건 |
|---|---|
| `.prohibited` | 항상 제외 |
| `.accessory` | 비어 있지 않은 제목과 최소 80×40pt 프레임 |
| `.regular`이며 제목 있음 | 제목 조건 통과 |
| `.regular`이며 제목 없음 | `AXStandardWindow` subrole과 최소 80×40pt 프레임 |

일반 AX 메인 창은 role이 `AXWindow`이고 subrole이 `AXStandardWindow`인 창.
subrole이 없으면 최소 80×40pt인 `AXWindow`도 허용.
다른 role·subrole은 제외.
Feishu 대상 bundle ID는 `com.electron.lark`, `com.feishu.app`, `com.bytedance.lark`이며 같은 메인 창 검사 적용.[^eligibility]

Finder는 위 메타데이터 검사를 통과한 뒤 최소 40×40pt와 비어 있지 않은 제목 요구.
제목을 소문자로 바꾼 뒤 영어 또는 중국어의 Finder 앱 이름과 일치하면 제외한다.
Finder만 최소화된 `AXWindow`·`AXDialog` 조합을 추가 허용.[^finder]

새 앱의 AX 목록이 비어 있지 않아도 적격 창이 없으면 추가 스캔에서 추적 대상으로 등록하지 않음.[^tracker][^eligibility]

실행 중인 Finder는 창이 없는 동안에도 내부 추적 슬롯 유지.
창 없는 Finder의 작업 영역 항목은 고정 여부와 관계없이 표시하지 않음.
다른 앱의 창이 모두 닫히면 앱 단위 대체 항목 표시 여부를 별도로 판단.
앱 실행 상태와 창 존재 여부는 서로 다른 값으로 관리.[^tracker]

## 식별 단위

| 값 | 의미 |
|---|---|
| 프로세스 ID와 시작 시각 | 프로세스 재사용을 구분하는 신원 |
| `WindowEntry.token` | 한 물리 창의 안정적인 식별값 |
| `WindowEntry.cgWindowID` | 현재 활성 탭 또는 동작 대상의 CG 창 ID |
| 실제 창의 `WindowRecord.id` | 현재 동작 대상 식별값인 `cgw-<CG ID>` |
| 실제 창의 `WindowRecord.groupID` | 물리 창의 token을 전달하는 표시 그룹 식별값 |
| 앱 단위 항목의 `id`·`groupID` | `app-*` 형식의 동일한 값으로 독립 그룹 구성 |
| `DockSnapshot.orderedWindowIDs` | 수집된 창의 순서 |

원시 창 ID와 표시 항목의 안정적인 식별값을 분리.
탭 전환으로 CG 창 ID가 바뀌어도 같은 물리 창이면 token 유지.
실제 닫힌 창의 ID는 탭 이력에서 제거하여 ID 재사용에 따른 잘못된 병합 방지.[^tracker]

새 token 형식은 `tabgrp-<pid>-s<증가 일련번호>`.
`WindowEntry`는 제목·AX 프레임·최소화·포커스·생성 시각·이전 탭 ID 집합·화면 UUID·화면 고정 기한·부재 확인 상태 보유.
`everSeenVisible`은 실제 화면 표시 여부가 아니라 AX에서 `isMinimized = false`를 한 번이라도 읽었는지 의미.
앱 숨김 중 읽은 비최소화 창도 이 값이 참이 될 수 있음.[^tracker]

## 기존 물리 창 조정: Pass A

비교용 프레임 키는 PID와 반올림한 x·y·너비·높이의 결합.
기존 순서를 유지하며 각 물리 창을 한 번씩 방문.
이번 회차에서 사용한 AX CG ID는 다른 물리 창에 중복 배정하지 않음.[^tracker]

| 기존 대표 ID X의 상태 | 우선 처리 |
|---|---|
| 적격 AX 목록에 X 있음 | 같은 token으로 X의 속성 갱신 |
| X 프레임이 달라지고 원래 프레임에 미사용 후보 Y 있음 | Y가 다른 좌석으로 추적 중이지 않고 화면 이동 고정 중이 아니면 Y가 기존 token 승계하고 X는 분리 후보 |
| X가 AX에 없고 기존 프레임의 물리 창이 정확히 하나 | 같은 프레임의 미사용·미등록 Y가 있으면 Y가 token 승계 |
| 교체 불가이며 CG 조회 실패, 소멸 기록 없음 | 기존 물리 창과 이력 유지 |
| 교체 불가이며 X가 CG layer 0에 남아 있고 소멸 기록 없음 | 최소화·숨김·탭 병합·부재 확인 순서로 유지 여부 판정 |
| 성공한 CG 집합에 X가 없거나 소멸 기록 있음 | `leftCGList`로 제거 |

X가 AX에 없는 대표 교체는 X를 이전 탭 이력에 추가하되 소멸 기록이 있는 X는 제외.
X가 다른 위치로 분리된 경우에는 X를 기존 물리 창의 탭 이력에 추가하지 않음.
CG 조회가 성공하면 각 유지·교체 결과의 이전 탭 이력을 현재 CG ID 집합과 교집합 처리.
CG 조회가 실패하면 현재 대표 ID만 이력에서 빼고 나머지는 유지.
새 대표 Y에 창 알림 구독 등록.[^tracker]
동일 CG ID의 제목 읽기 실패는 이전 제목을 유지하지만 성공한 빈 제목은 빈 값으로 변경.
새 대표로 교체하면 이전 제목을 상속하지 않음.
AX 프레임 읽기 실패는 새 bounds를 `nil`로 반영하며 이전 프레임을 자동 상속하지 않음.
최소화 속성 읽기 실패는 `AXWindowSnapshot.isMinimized`의 기본값 `false`를 사용.[^tracker]

최소화·앱 숨김 창은 기본 유지하며 아래 중복 후보 정리 조건만 예외 적용.
그 밖의 AX 부재 창은 먼저 탭 병합 판정.
화면에 보이지 않고, 현재 CG 프레임 또는 저장 AX 프레임이 AX에 있는 비최소화 형제 창의 프레임 키와 같으면 별도 물리 창 제거.
소유자가 하나면 제거한 CG ID를 그 창의 이전 탭 이력에 추가.
소유자가 여러 개여도 중복 물리 창은 제거하되 특정 소유자 이력에는 추가하지 않음.
병합 불가일 때만 추가 부재 확인 적용.[^tracker][^tabs]

## 남은 후보 조정: Pass B

최소화된 미등록 창 후보는 아래 순서로 기존 물리 창의 백그라운드 탭인지 판단.[^tabs]

1. 이전에 해당 물리 창의 활성 탭이었던 이력 확인.
2. 이전 수집에서 CG에는 있고 AX에는 없던 탭 후보 확인.
3. 기존 물리 창과 위치·크기 일치 여부 확인.
4. 화면 밖 후보와 최소화된 물리 창의 크기 일치 여부 확인.

이력·그림자 탭·프레임·크기 순서를 바꾸지 않음.
그림자 탭 근거는 배치된 물리 창이 하나 이상일 때만 사용.
마지막 크기 비교는 너비 차이와 높이 차이가 각각 3pt 미만인 경우.
CG 조회 실패로 화면 표시 여부를 모르면 크기만으로 병합하지 않음.
각 단계의 소유자가 하나이면 해당 이력 학습.
소유자가 여러 개이면 목록에서는 접되 소유자 이력 학습 생략.[^tabs]

병합 근거가 없으면 별도 물리 창으로 등록.
최소화되지 않은 독립 창은 위치가 겹쳐도 별도 등록.
탭 이력은 실행 세션에 속하며 앱 재시작 후 영속 복원하지 않음.[^tabs][^tracker]

그림자 탭 집합은 직전 성공 회차의 값을 Pass B 입력으로 사용.
회차 종료 시 이전 집합을 해당 PID의 CG ID와 교집합 처리.
이번 AX에서 비최소화로 관찰된 ID는 집합에서 제거.
CG에는 있지만 적격 AX와 현재 물리 창 순서에 없는 ID는 집합에 추가.
CG 조회가 실패했거나 적격 AX가 비었는데 CG에는 창이 남아 있으면 집합 갱신 전체 생략.[^tracker]

## 알림 구독

`WindowSubscriptionLedger`는 CG 창 ID뿐 아니라 AX 요소 인스턴스도 추적.
같은 CG ID가 새 AX 요소로 돌아오면 즉시 새 구독으로 교체.
이전 요소에서 늦게 도착한 소멸 알림은 새 구독을 제거하지 않음.[^subscription]

구독 대상은 소멸·최소화·최소화 해제·제목 변경.
앱 요소에는 창 생성·포커스 창 변경 알림 별도 등록.
`AXObserverCreate` 성공 시 main run loop의 default mode에 관찰 소스 추가.
권한 없음이나 생성 실패로 관찰자가 없으면 주기적 조회 생략 불허.[^observer][^refresh]
성공과 지원하지 않는 알림을 구분하여 기록하고, 실패·미완료 알림은 재시도.
재시도 간격은 1초·5초·15초·60초이며 이후 60초 반복.
무효가 된 요소는 같은 요소로 재시도하지 않고 새 요소를 기다림.[^subscription]

등록 순서는 소멸 → 최소화 → 최소화 해제 → 제목 변경.
성공·이미 등록됨은 `done`, 알림 미지원은 `unsupported`, 다른 실패는 `failed`.
첫 두 항목은 중요 알림으로 취급하여 최초 등록 중 `cannotComplete`가 발생해도 시도.
그 뒤 항목은 같은 최초 시도의 timeout 이후 생략.
재시도는 첫 호출 이후 경과 시간이 0.05초를 넘거나 timeout이 발생하면 중단.[^observer][^subscription]

한 메인 큐 flush에서 재시도 후보 하나만 실행.
후보 우선순위는 예약 시각 → PID → CG ID의 오름차순.
실행 직전에 기존 AX 요소와 구독 상태가 여전히 같은지 재검증.
성공한 CG 수집 후에는 CG ID·현재 물리 창 ID·적격 AX ID의 합집합 밖 구독 제거.[^tracker][^subscription]

## 읽기 실패와 사라진 창

AX 읽기 실패는 창 목록이 비었다는 뜻으로 취급하지 않음.
실패한 수집에서는 기존 물리 창, 탭 후보와 첫 숨김 확인 기록 유지.
부재 확인 요청은 발송할 때 횟수와 다음 조회 시각을 갱신하므로 AX 읽기 실패로 확인을 실행하지 못해도 대기 간격 유지.[^tracker][^tests]
성공한 빈 AX 목록도 CG에 남은 창을 즉시 닫힌 창으로 보지 않음.
CG 전체 수집 실패도 창이 사라졌다는 근거로 사용하지 않음.
AX에 없는 기존 창은 소멸 기록이 없으면 유지하고, 이전 탭 이력·탭 후보·AX 요소 캐시의 CG 교집합 정리 생략.
조회 생략 상태를 제거하여 다음 회차에 다시 확인하며 마지막 화면 표시 집합 유지.
이때 성공한 AX 읽기의 제목·최소화 등 확인된 속성과 새 후보는 계속 반영.
이후 CG가 정상적인 빈 목록을 반환하면 기존 제거 규칙 적용.[^tracker][^cg][^tests]

최소화·앱 숨김·다른 Space 이동만으로 창 제거하지 않음.
소멸 알림이 없는 창은 구독 중인 AX 요소가 무효인지와 Space 소속을 추가 확인.
비동기 이벤트 조회와 부재 확인이 모두 켜진 경우에만 실행.
같은 창·구독 인스턴스에 대해 2~10초 간격으로 숨겨진 상태를 두 번 확인해야 제거.
AX 요소가 살아 있거나 상태를 읽지 못했거나 다른 Space에 속하면 유지.[^absence]
확인 사이에 창이 다시 나타나거나 최소화·숨김 이벤트가 발생하면 이전 확인 근거 초기화.
원시 AX 목록에 아직 있거나 CG에서 화면에 보이는 창, 구독 요소가 없는 창은 이 제거 경로의 후보에서 제외.[^tests]

추가 확인의 요소 상태는 `kAXMinimized` 읽기 성공이면 살아 있음, `invalidUIElement`이면 무효, 나머지 오류면 알 수 없음.
무효 요소이면서 Space 목록이 비어 있거나 현재 Space 집합의 부분집합인 경우만 숨김 근거 인정.
Space 조회 실패와 현재 Space 외 소속은 유지 근거.
근거의 물리 창 token·현재 CG ID·구독 instance ID가 모두 일치해야 사용.
첫 근거는 시각 기록, 2초 미만 재확인은 첫 근거 유지, 10초 초과 재확인은 첫 근거 교체.
유효한 두 번째 근거가 2~10초 범위이면 제거.[^absence]

한 조회에서 추가 확인은 최대 4개이며 가장 이른 예정 시각 순서.
일반 재확인 간격은 발송 횟수에 따라 2초·5초·15초·60초이며 이후 60초 반복.
첫 숨김 근거를 얻으면 다음 확인은 2초 후로 당김.
다음 확인까지 5초 미만이면 별도 타이머 예약하고 그보다 길면 주기 조회에서 확인.[^tracker][^absence]

탭 병합 실패로 생긴 중복 후보의 정리는 별도 조건 적용.
AX에서 한 번도 비최소화로 읽힌 적이 없고 AX 부재가 10초 이상이어야 함.
CG에 남아 있으며 이번 AX 적격 창이 있고 기존 형제 물리 창 중 AX에 있는 창도 하나 이상이어야 함.
다섯 조건을 모두 충족할 때만 중복 후보 제거.
제거 뒤 AX에 있는 물리 창이 정확히 하나이면 해당 CG ID를 그 창의 이력에 추가.[^tracker][^tabs]

## 이벤트와 발행 상태

소멸 알림은 즉시 목록을 직접 삭제하는 대신 3초 소멸 기록을 남기고 새 조회 예약.
해당 CG ID를 모든 이전 탭 이력·그림자 집합·AX 캐시에서 제거.
최소화 알림은 해당 창의 최소화 참·포커스 거짓을 즉시 반영.
최소화 해제 알림은 최소화 거짓만 즉시 반영.
생성·포커스·제목 변경은 새 조회 예약.
앱 숨김·해제는 앱의 숨김 값을 바꾸고 스냅샷 재구성.[^tracker]

실제 창의 상태 우선순위는 앱 숨김 `.hidden` → 창 최소화 `.minimized` → 포커스 창이면서 앞쪽 PID이면 `.active` → 나머지 `.inactive`.
실제 창의 `isOnDesktop`은 `!isMinimized && !app.isHidden`이며 현재 Space의 CG 표시 여부와 다름.
앱 단위 항목은 숨김이면 `.hidden`, 그 밖에는 `.inactive`.
앱 단위 항목의 `isOnDesktop`만 앞쪽 PID 여부 사용.[^tracker]

같은 bundle ID의 프로세스는 창 없는 앱 대표 항목 하나로 결합.
그룹 중 창을 가진 프로세스가 하나라도 있으면 앱 단위 항목 생략.
대표는 앞쪽 프로세스를 우선하고 없으면 등록 순서상 마지막 프로세스 사용.
bundle ID가 없으면 PID마다 별도 `app-unbundled-<pid>` 생성.
bundle ID가 있으면 `app-<bundle ID>` 사용.[^admission]

물리 창 변경 서명은 순서·CG ID·token·제목·최소화·포커스·화면 UUID 포함.
프레임 좌표·탭 이력·부재 확인값 자체는 서명에서 제외.
따라서 좌표 변화만으로 전체 작업표시줄을 다시 발행하지 않음.
`AppWindowInventory`가 앱·창 순서와 숨김·최소화·포커스 상태를 `DockSnapshot`으로 변환.[^inventory]
재구성한 `DockSnapshot`도 이전 값과 다를 때만 `@Published` 값 교체.[^tracker][^tests]

목록 내용이 같아도 추적 창의 CG 화면 표시 여부가 바뀌면 별도 가시성 알림 발행.
목록에 없는 창만 바뀐 경우에는 알림 생략.
CG 조회 실패는 마지막 가시성 집합을 유지.
데스크톱 필터는 이 알림으로 Space 소속을 다시 확인하며 창 목록의 상태 값은 그대로 사용.[^tracker][^runtime]

## 작업 실행과의 연결

창 스냅샷과 직전 사용자 동작의 예상 상태를 동작 계획에 전달.
`LifecycleActionPlanner`는 창 목록을 직접 변경하지 않고 실행 요청 생성.[^actions]

`IntentPipeline`에서 선택한 동작을 `PlatformActionExecutor`로 전달.
실제 OS 결과와 새 스냅샷으로 예상 상태 조정.[^runtime]
핸들 선택·AX 캐시·실제 명령·실패값·timeout은 [Accessibility 실행](/docs/windows/accessibility.md) 참조.

클릭·메뉴·연속 입력의 판단은 [작업 조작](/docs/taskbar/interaction.md), 드래그는 [순서와 드래그](/docs/taskbar/ordering.md) 참조.

## 저장 경계

창 목록·물리 창 token·대표 탭·AX 요소 캐시·알림 구독·부재 확인은 실행 중 메모리 상태.
추적 중단 시 타이머·관찰자·창 목록·CG 캐시·마지막 가시성·등록 재시도 상태를 정리하고 빈 스냅샷 발행.
예약된 비일반 앱 정리와 부재 확인도 취소.[^tracker]
창의 현재 CG ID를 재실행 후 복구하기 위한 영속 식별값으로 사용하지 않음.[^tracker]

고정 앱과 정렬 선택의 저장은 창 수집과 별도 스토어 책임.
[앱 소속](/docs/apps/membership.md)과 [로컬 저장](/docs/system/storage.md)에서 저장 단위 확인.
화면 귀속은 [화면 배치](/docs/windows/displays.md), 패널 숨김은 [전체 화면](/docs/windows/fullscreen.md)에서 처리.

## 관련 테스트의 의미

| 테스트 | 고정하는 조건 |
|---|---|
| `AppTrackerPeriodicBatchTests` | 프로세스별 단일 조회, 진행 중 조회 제외, 세대 변경 결과 폐기, 실패 시 상태 유지 |
| `AppTrackerLifecycleTests` | 초기 등록의 단일 백그라운드 읽기, 중지 후 예약·결과·캐시 반영 차단, 재사용 PID 보호 |
| `AppTrackerDisplayAttributionTests` | 겹친 창의 독립성, 탭 분리 시 기존 token 유지, 연속된 CG 관측과 화면 배치 변경 |
| `TabFoldDecisionTests` | 이력·그림자 탭·크기 조건과 독립 창 보존 |
| `AppTrackerAbsentSeatTests` | 실제 AppTracker 연결에서 두 번 확인, 재등장 초기화, 다른 Space와 구독 세대 보호 |
| `WindowSubscriptionLedgerTests` | 새 AX 요소 재구독, 늦은 소멸 알림 제외, 실패 재시도와 지원하지 않는 알림 구분 |
| `CGSnapshotReuseDecisionTests` | 캐시 나이·이벤트·부재 상태·화면 표시 목록 변화에 따른 재수집 |

위 테스트는 입력을 고정한 회귀 테스트이며 실제 앱의 AX 응답 자체를 보장하지 않음.[^tests]
실제 앱별 창 전환은 [개발·검증 절차](/docs/development/verification.md)에 따른 실행 확인 대상.

[^tracker]: [AppTracker](/Platform/AppTracking/AppTracker.swift), [WindowSeatReconciler](/Platform/AppTracking/WindowSeatReconciler.swift).
[^inventory]: [AppWindowInventory](/Platform/AppTracking/AppWindowInventory.swift).
[^eligibility]: [DockWindowEligibilityPolicy](/Platform/CoreGraphics/DockWindowEligibilityPolicy.swift).
[^tabs]: [TabFoldDecision](/Platform/AppTracking/TabFoldDecision.swift).
[^absence]: [AbsentSeatReleaseDecision](/Platform/AppTracking/AbsentSeatReleaseDecision.swift).
[^runtime]: [AppComposition](/App/Composition/AppComposition.swift).
[^actions]: [LifecycleActionPlanner](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift).
[^subscription]: [WindowSubscriptionLedger](/Platform/AppTracking/WindowSubscriptionLedger.swift).
[^refresh]: [PeriodicReconcileSkipDecision](/Platform/AppTracking/PeriodicReconcileSkipDecision.swift), [CGSnapshotReuseDecision](/Platform/AppTracking/CGSnapshotReuseDecision.swift), [ScanProbeGateDecision](/Platform/AppTracking/ScanProbeGateDecision.swift).
[^cg]: [CGWindowSnapshot](/Platform/AppTracking/CGWindowSnapshot.swift).
[^admission]: [ScanAdmissionDecision](/Platform/AppTracking/ScanAdmissionDecision.swift), [ProcessLiveness](/Platform/AppTracking/ProcessLiveness.swift), [AppFallbackChipDecision](/Core/Support/AppFallbackChipDecision.swift).
[^observer]: [AppWindowObserver](/Platform/AppTracking/AppWindowObserver.swift).
[^finder]: [FinderWindowRules](/Platform/Finder/FinderWindowRules.swift).
[^tests]: [AppTrackerPeriodicBatchTests](/Tests/Unit/AppTrackerPeriodicBatchTests.swift), [TabFoldDecisionTests](/Tests/Unit/TabFoldDecisionTests.swift), [AppTrackerAbsentSeatTests](/Tests/Unit/AppTrackerAbsentSeatTests.swift), [WindowSubscriptionLedgerTests](/Tests/Unit/WindowSubscriptionLedgerTests.swift), [CGSnapshotReuseDecisionTests](/Tests/Unit/CGSnapshotReuseDecisionTests.swift), [AppTrackerLifecycleTests](/Tests/Unit/DiagnosticsTests.swift), [AppTrackerDisplayAttributionTests](/Tests/Unit/AppTrackerDisplayAttributionTests.swift).
