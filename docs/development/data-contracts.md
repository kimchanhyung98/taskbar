---
type: Reference
title: 공통 데이터 계약
description: 창 원본·표시 카드·사용자 요청·관찰 이벤트의 필드와 식별자·좌표·수명 규칙.
tags: [data, models, identity]
sources:
  - id: model
    resource: taskbar 저장소의 Core/Model/Identifiers.swift, WindowModels.swift 및 DockSnapshot.swift
    title: 공통 창 모델
  - id: read-model
    resource: taskbar 저장소의 UI/ReadModel/StripItem.swift 및 App/Scenes/StripProjection.swift 및 DockStripView+Projection.swift
    title: 표시 데이터와 슬롯 식별자
  - id: actions
    resource: taskbar 저장소의 Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift 및 Core/Model/SystemBoundaryModels.swift
    title: 사용자 의도와 OS 요청
  - id: decisions
    resource: taskbar 저장소의 Core/Model/Decisions.swift 및 Tools/WindowLab/Pipeline/ObservationPipeline.swift
    title: 관찰 파이프라인의 중간 결과
  - id: runtime
    resource: taskbar 저장소의 App/Composition/AppComposition.swift 및 RunningApplicationStore.swift
    title: 상태 소유권과 동시성
  - id: display
    resource: taskbar 저장소의 Platform/CoreGraphics/DisplayIdentity.swift 및 Core/Support/WindowDisplayMove.swift
    title: 좌표계와 디스플레이 식별
  - id: tracker
    resource: taskbar 저장소의 Platform/AppTracking/AppTracker.swift
    title: 실제 발행 창과 데스크톱 상태
---

# 공통 데이터 계약

앱의 창 원본, 표시용 카드, 사용자 요청, WindowLab 관찰 모델의 공통 명세.
저장 형식은 [로컬 저장과 복원](/docs/system/storage.md), 시간·예외 판단은 각 기능 문서에서 관리.
아래 Swift 타입은 메모리 계약이며, 별도 명시 없는 JSON 직렬화 형식이나 DB 스키마가 아님.[^model][^read-model]

## 식별자

| 식별자 | 타입·단위 | 용도·수명 |
|---|---|---|
| `WindowID` | `rawValue: String` | 창 기록·동작 요청·스냅샷 사전의 키 |
| `AppID` | `rawValue: String` | 창의 앱 그룹 식별 |
| `pid` | `Int32` | 현재 OS 프로세스 식별 |
| `cgWindowID` | `UInt32?` | 현재 WindowServer 창 번호 |
| `groupID` | `String` | 원시 창 여러 개를 한 카드로 묶는 안정 식별자 |
| `bundleIdentifier` | `String?` | 앱 보존·분류·사용자 순서의 앱 키 |
| `displayUUID` | `String?` | 디스플레이 귀속 키 |

`WindowID`와 `AppID`는 `Hashable`, `Codable`, `Sendable` 준수.[^model]
CG 창 번호와 PID는 재사용 가능한 실행 시점 값.
앱 실행 세대는 PID와 프로세스 시작 시각을 함께 사용.[^runtime]
카드의 안정 ID를 현재 대표 탭의 CG 창 번호로 바꾸지 않는 구조.[^read-model]
디스플레이 UUID와 현재 `CGDirectDisplayID`도 별개.[^display]

식별자 문자열의 생성·보존·교체 조건은 [창 추적](/docs/windows/tracking.md) 참조.
일반 앱의 보존 설정은 bundle ID 기준이며, 창 ID를 다음 실행까지 저장하는 계약 없음.[^runtime]

## 창 원본 `WindowRecord`

| 필드 | 타입 | 값·기본값 |
|---|---|---|
| `id` | `WindowID` | 창 레코드 키 |
| `appID` | `AppID` | 앱 그룹 키 |
| `pid` | `Int32` | 소유 프로세스 |
| `bundleIdentifier` | `String?` | 조회 불가 시 `nil` |
| `title` | `String` | 표시 전 원본 제목 |
| `bounds` | `CGRect?` | 창 프레임, 조회 불가 시 `nil` |
| `status` | `WindowStatus` | 현재 관찰 상태 |
| `cgWindowID` | `CGWindowID?` | 기본값 `nil` |
| `isOnDesktop` | `Bool` | 기본값 `false` |
| `groupID` | `String` | 생성자 입력이 빈 문자열이면 `id.rawValue` 사용 |
| `displayUUID` | `String?` | 기본값 `nil` |

타입은 `Hashable`, `Sendable` 준수.
`id`, `appID`, `pid`, `bundleIdentifier`는 생성 후 고정.
제목·프레임·상태·CG 번호·그룹·화면 귀속은 가변 필드.[^model]
제목 정리·축약은 표시 단계에서 수행하며 원본 제목을 덮어쓰지 않는 계약.[^read-model]
실제 창의 `isOnDesktop`은 최소화되지 않고 앱이 숨겨지지 않았는지로 계산.
현재 Space에 보이는지와 별개이며 앱 대체 항목에서는 앞쪽 PID 여부 사용.[^tracker]

### 상태 열거형

| 저장 문자열 | 의미 |
|---|---|
| `active` | 포커스된 창 |
| `inactive` | 포커스되지 않은 일반 창 |
| `minimized` | 최소화 상태 |
| `hidden` | 앱 숨김에 따른 숨김 상태 |
| `closedPending` | 닫힘 확인 대기 상태 |
| `disappeared` | 소멸 상태 |

`WindowStatus`는 문자열 기반 `Hashable`, `Codable`, `Sendable` 열거형.[^model]
전체 enum과 실제 `AppTracker` 발행 상태를 구분.
WindowLab의 닫힘 전이와 실제 앱 수집기의 부재 판정도 별도 계약.[^decisions]

### 공통 스냅샷 `DockSnapshot`

| 필드 | 타입 | 역할 |
|---|---|---|
| `windows` | `[WindowID: WindowRecord]` | ID별 현재 창 원본 |
| `orderedWindowIDs` | `[WindowID]` | 원본 목록의 표시 순서 |

빈 값은 두 컨테이너가 모두 빈 `DockSnapshot.empty`.
타입은 `Equatable`, `Sendable` 준수.[^model]
표시 변환은 순서 배열을 먼저 순회하고 사전에 없는 ID는 제외.
사전에만 존재하고 순서 배열에 없는 창도 표시 변환에서 제외.[^read-model]

## 예상 상태 `OptimisticWindowState`

| 필드 | 타입 | 역할 |
|---|---|---|
| `status` | `WindowStatus` | 사용자 요청 직후 예상하는 상태 |
| `createdAt` | `Date` | 생성 시각 |
| `focusHandoffGrace` | `Bool` | 포커스 전환 중 형제 창 관찰에 대한 유예, 기본값 `false` |
| `systemPredicted` | `Bool` | 사용자 요청이 아닌 시스템 포커스 인계 추론, 기본값 `false` |

`AppRuntime`에서 `WindowID.rawValue`를 키로 관리.
원본 스냅샷과 별도 보관하며, 예상 상태가 앱의 실제 전면 여부를 덮어쓰지 않음.[^runtime][^actions]
활성화·최소화·숨김에 사용하며 닫기·종료에는 예상 소멸 카드를 만들지 않음.[^runtime]
형제 창에 의한 대체 유예 상수는 1.5초.
전체 만료·실제 상태 일치·시스템 추론 반증·연속 클릭 조건은 [작업 실행](/docs/taskbar/interaction.md) 참조.[^model]

## 표시 카드 `StripItem`

입력은 비어 있지 않은 `[WindowRecord]`와 같은 앱의 카드 수.
한 카드의 구성원은 같은 안정 그룹에 속한 창.
그룹 구성 순서는 원본 순서 배열에서 처음 등장한 위치 유지.[^read-model]

대표 창 선택 순서:

1. `active`인 첫 구성원 선택.
2. 없으면 `minimized`·`hidden`이 아닌 첫 구성원 선택.
3. 없으면 CG 창 번호가 가장 작은 구성원 선택.

CG 번호가 없는 구성원은 마지막 비교값으로 취급.
카드 ID는 첫 구성원의 `groupID` 사용.[^read-model]

| 필드 | 타입 | 계산·의미 |
|---|---|---|
| `id` | `String` | 안정 그룹 ID |
| `actionWindowID` | `String` | 현재 대표 창의 원본 ID |
| `memberWindowIDs` | `[String]` | 모든 구성원의 원본 ID |
| `title` | `String` | 대표 창 제목 |
| `status` | `String` | 대표 창 상태의 `rawValue` |
| `appID` | `String` | 대표 창 앱 ID |
| `bundleIdentifier` | `String?` | 대표 창 bundle ID |
| `sameAppCardCount` | `Int` | 화면별 필터 이전의 같은 앱 카드 수 |
| `showsTitle` | `Bool` | `sameAppCardCount >= 2` |
| `isAppLevelFallback` | `Bool` | 그룹 ID의 `app-` 접두사 여부 |
| `canMinimize`, `canClose` | `Bool` | 앱 대체 카드이면 `false` |
| `canHide` | `Bool` | `true` |
| `isOnDesktop` | `Bool` | 대표 창 값 |
| `cgWindowID`, `bounds`, `pid`, `displayUUID` | 원본과 같은 타입 | 대표 창 값 |

닫기는 모든 `memberWindowIDs`를 대상으로 실행.
이 배열은 표시 모델에 입력된 창만 포함.
실제 추적기는 자리별 현재 창을 발행하므로 모든 네이티브 탭이 동시에 포함된다는 보장 없음.[^tracker]
표시·활성화·최소화·숨김의 대상은 `actionWindowID`.
안정 카드 ID와 AX 동작 대상 ID를 혼용하지 않는 계약.[^read-model]
메뉴에서 실제 제공하는 동작은 추가 조건을 적용하므로 `canHide=true`만으로 모든 메뉴에 숨기기 항목이 생기는 것은 아님.

## 슬롯 `StripEntry`

| case | 페이로드 | `id` |
|---|---|---|
| `window` | `StripItem` | 카드 ID |
| `messagingApp` | `bundleID: String`, `mainWindow: StripItem?` | `msg-app-{bundleID}` |
| `keptApp` | `bundleID: String` | `app-{bundleID}` |
| `pinnedFolder` | `path: String` | `folder-{path}` |
| `shelf` | 없음 | `shelf` |
| `trash` | 없음 | `trash` |
| `divider` | `id: String` | 전달한 고유 ID |
| `externalDropGhost` | `key: String` | `extghost-{key}` |

왼쪽 고정 앱은 주 창 유무가 바뀌어도 같은 슬롯 ID 유지.
일반 보존 앱의 종료 아이콘은 앱 대체 카드와 같은 `app-` ID 사용.[^read-model]
외부 드롭 빈자리는 순서 저장·프레임 보고·메뉴·제스처 대상에서 제외.
빈자리 삽입 시점은 순서 계산과 화면별 필터 이후.[^read-model]

## 화면별 결과 `StripProjection`

| 필드 | 타입 | 역할 |
|---|---|---|
| `drawerBundleIDs` | `[String]` | `drawerStore.bundleIDs`의 원본 서랍 소속 |
| `messagingAbsorbedIDs` | `Set<String>` | 왼쪽 고정 영역으로 흡수한 카드 |
| `trashAbsorbedIDs` | `Set<WindowID>` | 휴지통 슬롯으로 흡수한 Finder 창 |
| `otherDisplayIDs` | `Set<String>` | 다른 화면으로 분류한 카드 |
| `snapshotItems` | `[StripItem]` | 표시 분류 이전 카드 |
| `snapshotBundleIDs`, `hiddenBundleIDs` | `Set<String>` | 스냅샷 앱·숨긴 앱 집합 |
| `messaging`, `liveNatural` | `[StripEntry]` | 왼쪽 고정 영역·일반 영역의 기본 슬롯 |
| `liveOrderIDs` | `[String]` | 일반 영역 순서 입력 |
| `appKeyByChipID` | `[String: String]` | 카드에서 앱 블록 키로의 대응 |
| `labelTitleByChipID` | `[String: String]` | 해당 화면에서 축약한 제목 |
| `entries` | `[StripEntry]` | 해당 화면의 최종 슬롯 |
| `layoutKeys` | `[StripLayoutKey]` | 레이아웃 갱신 판단용 키 |
| `messagingIDs` | `[String]` | 왼쪽 고정 영역 ID |
| `draggingID` | `String?` | 현재 드래그 카드 |
| `badgeEntryIDByBundle` | `[String: String]` | 일반 영역 앱별 배지 표시 카드 |
| `frontWindowChipIDs` | `Set<String>` | 전면 창 표시 대상 카드 |

앞의 네 필드는 빈 컨테이너가 기본값.
나머지는 투영 계산 때 제공하는 값.[^read-model]
실제 서랍 표시 집합은 보존 또는 실행 중인 앱으로 별도 계산.
`hasRealWindow`는 필터 이전 `snapshotItems` 확인.
`liveChipIDs`는 최종 슬롯의 실제 창만 반환.
`liveEntryIDs`는 최종 슬롯의 앱 대체 카드·종료 아이콘도 포함.[^read-model]
이 세 조회의 범위를 합치면 드래그 자리 비우기·앱 실행 여부 판단이 달라지는 구조.

## 사용자 의도와 OS 요청

`UserIntent`는 `WindowID`를 가진 `toggle`, `activate`, `minimize`, `hide`, `close`, `quit`, `newWindow`의 합 타입.
`UserIntentAction`은 같은 이름의 문자열 열거형.[^actions]

`PlatformActionRequest`의 필드는 `kind: ActionKind`, `windowID: WindowID?`.
`ActionKind` 값은 `activateWindow`, `minimizeWindow`, `closeWindow`, `hideApp`, `quitApp`, `newWindow`.[^actions]
직접 의도는 같은 목적의 OS 요청으로 변환.
`toggle`만 원본 상태·예상 상태·현재 앱 전면 여부를 함께 판단.[^actions]
실제 AX 호출의 성공·실패 계약은 [손쉬운 사용과 창 제어](/docs/windows/accessibility.md) 참조.

## WindowLab 관찰·중간 결과

`SystemObservation`은 `Hashable`, `Sendable` 값.[^actions]

| 필드 | 타입 | 값 |
|---|---|---|
| `timestamp` | `Date` | 관찰 시각 |
| `kind` | `ObservationKind` | `appeared`, `disappeared`, `titleChanged`, `unchanged`, `minimized`, `restored`, `hidden`, `unhidden` |
| `source` | `ObservationSource` | `coreGraphics`, `accessibility`, `appWindowInventory` |
| `pid` | `Int32` | 관찰 프로세스 |
| `bundleIdentifier`, `title`, `appName` | `String?` | 조회값 |
| `cgWindowID` | `UInt32?` | 관찰 창 번호 |
| `bounds` | `CGRect?` | 관찰 프레임 |
| `isMinimized`, `isFocusedWindow` | `Bool` | 관찰 상태 |
| `isInventoryDegraded` | `Bool` | 불완전 목록 표시, 기본값 `false` |

| 중간 결과 | 필드 |
|---|---|
| `IdentityDecision` | `kind: knownWindow/newWindow/ambiguous`, `windowID`, `confidence: high/medium/low`, `reason: String` |
| `LifecycleDecision` | `windowID`, `newStatus: WindowStatus`, `requests: [PlatformActionRequest]`, `observedAt: Date` |
| `PlacementResult` | `orderedWindowIDs: [WindowID]` |
| `StateUpdate` | `windowID`, `windowRecord: WindowRecord?`, `orderedWindowIDs: [WindowID]` |

필드와 enum의 기준은 공통 모델.[^decisions]
시나리오 JSON은 이 Swift 구조체를 그대로 직렬화한 형식이 아님.
실행 명령·입력 스키마·규칙 우선순위는 [WindowLab](/docs/development/window-lab.md) 참조.

## 좌표와 상태 소유권

AX·CG 창 프레임은 주 화면 위쪽 기준 좌표.
AppKit 화면·포인터 좌표는 아래쪽 기준.
다중 화면에서는 음수 좌표 허용.[^display]
좌표 변환과 화면 귀속 규칙은 [화면 배치](/docs/windows/displays.md) 참조.
크기·위치 계산의 단위는 point이며 픽셀 배율을 직접 곱하지 않음.[^display]

`AppTracker`는 창 원본의 수집·발행 경계.
`AppRuntime`은 최신 스냅샷·예상 상태·실행 피드백 소유.
`RunningApplicationStore`는 실행·숨김 bundle ID 집합을 별도 소유.
`StripProjection`은 입력으로부터 계산한 화면별 결과이며 영구 저장 대상이 아님.[^runtime][^read-model]
UI 상태 갱신은 주 실행 컨텍스트, AX 실행은 별도 작업 큐 사용.[^runtime]

[^model]: [식별자](/Core/Model/Identifiers.swift), [창 모델](/Core/Model/WindowModels.swift), [스냅샷](/Core/Model/DockSnapshot.swift).
[^read-model]: [카드 모델](/UI/ReadModel/StripItem.swift), [투영 모델](/App/Scenes/StripProjection.swift), [투영 계산](/App/Scenes/DockStripView+Projection.swift).
[^actions]: [사용자 의도·계획](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift), [OS 경계 모델](/Core/Model/SystemBoundaryModels.swift).
[^decisions]: [판단 결과](/Core/Model/Decisions.swift), [WindowLab 파이프라인](/Tools/WindowLab/Pipeline/ObservationPipeline.swift).
[^runtime]: [AppRuntime](/App/Composition/AppComposition.swift), [실행 앱 상태](/App/Composition/RunningApplicationStore.swift).
[^display]: [디스플레이 식별](/Platform/CoreGraphics/DisplayIdentity.swift), [화면 이동 계산](/Core/Support/WindowDisplayMove.swift).
[^tracker]: [창 목록 발행](/Platform/AppTracking/AppTracker.swift).
