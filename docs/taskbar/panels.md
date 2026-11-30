---
type: Reference
title: 패널과 자동숨김
description: 화면별 패널의 소유·표시·닫기, 자동숨김과 드래그 깨우기 및 레이아웃 수명 계약.
tags: [taskbar, panels, autohide, lifecycle]
sources:
  - id: orchestrator
    resource: taskbar 저장소의 App/Entry/TaskbarScreenOrchestrator.swift
    title: 화면별 단위와 공용 입력·레이아웃 소유
  - id: coordinator
    resource: taskbar 저장소의 App/Entry/PanelCoordinator.swift
    title: 패널 초기화와 해제
  - id: setup
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+PanelSetup.swift 및 Core/Support/DockLiquidGlassConfiguration.swift
    title: 패널 생성·설정·표시 순서
  - id: spaces
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Spaces.swift
    title: 상주 패널과 겹침 패널의 Space 연결
  - id: visibility-state
    resource: taskbar 저장소의 App/Composition/PanelVisibilityState.swift 및 App/Composition/AppSettingsStore.swift
    title: 숨김 이유와 자동숨김 억제 조건
  - id: visibility
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Visibility.swift
    title: 포인터 감시와 숨김·깨우기 실행
  - id: drawer
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Drawer.swift
    title: 서랍 표시·닫기·내부 드래그 수명
  - id: popups
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Popups.swift 및 Core/Support/StackFanGeometry.swift
    title: 폴더·Shelf·휴지통 팝업 세션
  - id: external-spring
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+ExternalDragSpring.swift 및 Core/Support/ExternalDragSpringLoad.swift
    title: 외부 앱 드래그의 서랍 자동 열기
  - id: tooltip
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Tooltip.swift 및 App/Scenes/DockStripView+Hover.swift
    title: 툴팁 표시 자격과 종료
  - id: layout
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Layout.swift
    title: 목표 프레임과 크기 조절 수명
  - id: host
    resource: taskbar 저장소의 App/Entry/NonConstrainingPanel.swift
    title: 수동 호스트·패널 계약과 레이아웃 세션
  - id: geometry
    resource: taskbar 저장소의 App/Composition/PanelGeometry.swift
    title: 화면 경계와 팝업 기준 위치
  - id: hover-throttle
    resource: taskbar 저장소의 Core/Support/HoverPollThrottle.swift 및 Core/Support/DebugSwitch.swift
    title: 공용 포인터 감시의 호출 제한
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/AppSettingsStoreTests.swift 및 ManualPanelHostTests.swift 및 NonConstrainingPanelTests.swift 및 PanelGeometryTests.swift 및 ExternalDragSpringLoadTests.swift 및 HoverPollThrottleTests.swift
    title: 상태·기하·호스트·드래그 회귀 테스트
---

# 패널과 자동숨김

작업표시줄 본체, 서랍 버튼, 서랍, 파일 팝업과 툴팁을 서로 다른 창으로 관리하는 수명 명세.[^coordinator]
패널의 존재, 논리적 열림, 실제 화면 표시를 구분하며, 숨겨진 호스트는 재사용 가능.[^drawer][^tooltip]
화면별 단위의 수와 귀속은 [화면 배치](/docs/windows/displays.md), 전체 화면 감지·전환·Space 복구는 [전체 화면](/docs/windows/fullscreen.md)에서 정의.

## 소유와 패널 종류

`TaskbarScreenOrchestrator`가 화면별 `PanelCoordinator`를 소유.[^orchestrator]
각 단위는 자체 패널, 숨김 이유, 서랍·팝업 세션과 지연 타이머를 소유.[^coordinator]
드래그 컨트롤러, 드래그 운반 패널, 포인터 감시, 메뉴 추적, 전체 화면 입력 감시와 overlay Space는 프로세스 단위로 공유.[^orchestrator]

| 종류 | 소유와 수명 | 입력 계약 |
|---|---|---|
| 작업표시줄 본체 | 단위 시작 시 생성, 단위 해제 시 종료 | 카드·메뉴·크기 조절 입력 수신 |
| 선택적 배경 패널 | 본체와 같은 표시 수명 | 마우스 입력 무시 |
| 서랍 버튼 패널 | 본체와 함께 생성·표시 | 서랍 토글과 앱 드롭 수신 |
| 서랍 패널 | 처음 준비한 호스트를 열기마다 재사용 | 앱 조작과 드롭 수신 |
| 폴더·Shelf·휴지통 팝업 | 활성 세션별 생성·종료 | 표시 내용별 클릭·탐색 수신 |
| 툴팁 패널 | 최초 표시 때 생성, 닫은 뒤 재사용 | 마우스 입력 무시 |
| 임시 팝업 보조 창 | 예비 팝업 또는 부채꼴 열기 동안 사용 | 세션 단계에 맞춰 회수 |

종류별 생성·재사용·입력 계약은 패널 설정과 각 표시 경로에서 적용.[^setup][^drawer][^popups][^tooltip]
폴더의 목록 보기는 독립 팝업 창 대신 `NSMenu` 추적 사용.[^popups]
크기 조절 커서는 해당 단위가 소유하고 단위 해제 시 함께 제거.[^coordinator]

## 활성화·레벨·Space

일반 패널은 테두리 없는 `.nonactivatingPanel`로 생성.[^setup]
패널 표시 자체는 앱 활성화를 요청하지 않으며 `orderFrontRegardless()`로 앞으로 배치.[^setup][^drawer]
기본 레벨은 `.floating`이며, 앱 비활성화만으로 자동 숨김 처리하지 않음.[^setup]
마우스로 패널 창 자체를 이동할 수 없으며 좌표는 조정자가 결정.[^setup]

| 상황 | 레벨과 순서 |
|---|---|
| 본체 표시 | 배경을 본체 아래에 배치 |
| 본체 숨김 | 본체를 먼저 내리고 배경 제거 |
| 외부 앱 드래그가 열린 서랍 위에 있음 | 서랍을 `.statusBar`로 상승 |
| 상승한 서랍을 닫음 | `.floating`으로 복귀 |
| 드래그 운반 창 | 상승한 서랍보다 한 레벨 위 |
| 툴팁 표시 | 열린 서랍 이상, 종료 중인 팝업과 겹치면 그보다 한 레벨 위 |

본체·배경의 표시·숨김 순서는 공통 수명 계획 적용.[^setup]
레벨 변경 뒤 보이는 서랍은 overlay Space에 다시 연결.[^external-spring]
외부 드롭을 마쳐도 열린 서랍의 상승 레벨은 닫기까지 유지.[^external-spring]
진단용 레벨 재정의는 본체·배경·서랍 버튼에만 적용.[^setup]
운반 창과 툴팁의 상대 레벨은 공통 패널 계약과 툴팁 표시 경로에서 적용.[^host][^tooltip]

공통 Space 동작은 `.canJoinAllSpaces`, `.stationary`, `.ignoresCycle`, `.fullScreenAuxiliary` 조합.[^host]
표시한 상주 패널과 겹침 패널은 사용 가능한 overlay Space에 연결.[^spaces]
전체 화면에서 숨길지 여부는 Space 참여 속성과 별도로 [전체 화면 상태](/docs/windows/fullscreen.md)에 따라 결정.

## 초기 표시와 상호 배제

단위 시작 시 본체와 서랍 버튼의 숨겨진 상태에서 콘텐츠를 배치하고 목표 프레임을 계산한 뒤 표시.[^setup]
그다음 상주 패널 연결, 서랍 호스트 예열, 예비 팝업 준비와 저장소·설정 구독 수행.[^coordinator]
서랍 호스트는 시작 1초 뒤 아직 없을 때만 예열하며, 예열 자체로 서랍을 열지 않음.[^drawer]
예비 팝업은 빈 콘텐츠의 작은 창으로 미리 준비하고, 사용한 뒤 다음 예비 창 준비.[^popups]

서랍을 열면 같은 단위의 파일 팝업 닫기.[^drawer]
파일 팝업을 열면 같은 단위의 서랍과 기존 활성 팝업 닫기.[^popups]
서랍 또는 팝업을 여는 단위는 다른 단위의 서랍·팝업·툴팁을 닫도록 요청.[^orchestrator]
툴팁을 여는 경우에는 다른 단위의 툴팁만 닫도록 요청.[^orchestrator]
닫기 애니메이션 중인 이전 팝업은 새 활성 팝업과 잠시 공존 가능.[^popups]

## 표시 상태의 결정

`PanelVisibilityState`는 숨김 이유 집합과 자동숨김 억제 집합을 별도로 유지.[^visibility-state]
숨김 이유가 하나도 없을 때만 본체와 서랍 버튼을 논리적으로 표시.[^visibility-state]

| 숨김 이유 | 의미 | 해제 책임 |
|---|---|---|
| `fullscreen` | 전체 화면으로 확인된 상태 | 전체 화면 조정 |
| `fullscreenTransitionPending` | 전체 화면 전환 확인 대기 | 전체 화면 의도 트랜잭션 |
| `edgeAutoHide` | 포인터 이탈 뒤 자동숨김 | 깨우기·설정·억제 상태 조정 |

자동숨김 해제만으로 전체 화면 숨김 이유를 제거하지 않음.[^visibility-state]
전체 화면 종료 뒤에도 `edgeAutoHide`가 남으면 숨김 유지.[^visibility-state]
같은 논리 표시 상태의 반복 적용은 창 순서 변경 없이 종료.[^visibility]
표시 전환 시 본체·버튼을 앞으로 배치하고 필요한 Space 연결 복구.[^visibility]
숨김 전환 시 파일 팝업과 툴팁을 닫고 본체·버튼 제거.[^visibility]
전체 화면 숨김의 서랍 종료 및 즉시 정리 조건은 [전체 화면](/docs/windows/fullscreen.md) 참조.
단위 중 하나라도 논리적으로 표시 중이면 공용 배지 저장소에 작업표시줄 표시 상태 전달.[^orchestrator]

## 자동숨김 억제

| 억제 이유 | 활성 조건 | 해제 조건 |
|---|---|---|
| `dragging` | 공용 내부 드래그 payload 존재 | payload 제거 |
| `drawerOpen` | 해당 단위의 서랍이 논리적으로 열림 | 서랍 닫기 시작 |
| `folderPopupOpen` | 해당 단위의 활성 팝업 세션 존재 | 활성 세션 닫기 시작 |
| `taskbarMenuOpen` | 작업표시줄 메뉴 또는 앱의 메뉴 추적 중 | 메뉴 추적 깊이가 0으로 복귀 |
| `interactiveResize` | 높이 조절 세션의 대상 단위 | 마지막 배치 반영 뒤 세션 종료 |
| `interactiveLabelWidth` | 제목 폭 조절 세션의 대상 단위 | 마지막 배치 반영 뒤 세션 종료 |

억제 조건의 생산자는 서랍·팝업·드래그·메뉴·레이아웃 수명 담당자.[^drawer][^popups][^orchestrator]
억제가 하나라도 있으면 `edgeAutoHide`를 제거하고 숨김·깨우기 타이머 억제.[^visibility-state][^visibility]
이미 자동으로 숨긴 상태에서 상태 메뉴를 열어도 억제가 작업표시줄을 다시 표시.[^visibility-state][^tests]
전체 화면 숨김과 전환 대기는 억제 여부와 무관하게 유지.[^visibility-state]
공용 내부 드래그와 메뉴 억제는 모든 단위에 전달.[^orchestrator][^drawer]
크기 조절은 배치를 모든 단위에 반영하되, 선택한 한 단위만 자동숨김 해제.[^orchestrator][^tests]

## 자동숨김과 깨우기 상태 전이

작업표시줄 지연 설정은 **다시 나타나는 대기 시간**이며, 포인터 이탈 뒤 숨김은 고정 0.2초.[^visibility-state]
설정 저장과 macOS Dock의 별도 자동숨김은 [설정](/docs/system/settings.md) 참조.

| 설정값 | 포인터 이탈 | 하단 포인터 깨우기 |
|---|---|---|
| `-1` | 자동숨김하지 않음 | 타이머 사용하지 않음 |
| 유한 지연값 | 조건 충족 뒤 0.2초 대기 | 설정한 시간 대기 |
| `999` | 조건 충족 뒤 0.2초 대기 | 포인터로 깨우지 않음 |

`999`는 억제에 의한 표시까지 차단하는 값이 아니며, 메뉴·서랍 등의 억제는 계속 적용.[^visibility-state]
표시 중이며 다른 숨김 이유와 억제가 없고 포인터가 상호작용 영역 밖일 때 숨김 타이머 시작.[^visibility]
대기 중 포인터가 영역 안으로 돌아오면 숨김 타이머 취소.[^visibility]
타이머가 끝나면 같은 조건을 다시 확인한 뒤 `edgeAutoHide` 추가.[^visibility]
자동숨김 상태에서 유한 깨우기 설정이고 다른 숨김 이유와 억제가 없을 때만 깨우기 타이머 허용.[^visibility-state]
일반 깨우기는 해당 화면의 하단 4pt 영역 진입으로 시작.[^coordinator][^visibility]
대기 중 하단 영역을 벗어나면 취소하며, 완료 시 포인터 위치와 현재 상태를 다시 검사.[^visibility]
깨우기 완료는 `edgeAutoHide`만 제거한 뒤 전체 표시 상태 재평가.[^visibility]
숨김·깨우기 타이머는 `.common` 모드로 등록하여 메뉴·드래그 추적 중에도 실행 가능.[^visibility]

상호작용 영역은 본체·서랍 버튼의 전체 창 프레임, 열린 서랍의 표시 영역, 활성 파일 팝업의 실제 입력 영역.[^visibility]
서랍·격자 팝업의 투명 바깥 여백은 표시 영역에 포함하지 않음.[^geometry][^popups]
유한 깨우기 설정에서는 현재 단위 화면의 하단 영역도 숨김 억제 영역으로 취급.[^visibility-state][^visibility]
따라서 깨운 뒤 포인터가 하단에 남아 있으면 0.2초 숨김과 반복 충돌하지 않음.[^tests]
`999`에서는 하단 영역만으로 숨김을 막지 않음.[^visibility-state]

## 공용 포인터 감시와 화면 이동

로컬·전역 감시가 이동 및 왼쪽·오른쪽·기타 버튼 드래그 이벤트를 수신.[^orchestrator]
기본 감시 최적화는 다중 화면의 포인터 따라가기, 자동숨김 또는 하단 추적 진단이 필요할 때만 감시 설치.[^orchestrator][^hover-throttle]
호출은 1/30초 간격 기준으로 합치며, 첫 이벤트는 즉시 처리.[^orchestrator][^hover-throttle]
간격 안의 연속 이벤트는 마지막 위치를 읽을 후속 호출 하나만 예약.[^hover-throttle]
따라서 마지막 이벤트가 하단 진입이어도 다음 움직임 없이 깨우기 판단 수행.[^hover-throttle]

메뉴 추적 깊이의 첫 진입에서 모든 단위에 메뉴 억제 적용.[^orchestrator]
기본 경로는 메뉴 추적 동안 이벤트 감시를 떼고 `.common` 모드의 30Hz 위치 확인으로 전환.[^orchestrator][^hover-throttle]
중첩 메뉴가 모두 닫힌 뒤 타이머를 멈추고 필요한 이벤트 감시 복원.[^orchestrator]
감시 제거 시 화면 이동 대기와 깨우기 대기를 함께 취소.[^orchestrator]

포인터 따라가기 모드에서 다른 화면의 하단에 진입하면 화면 이동 대기 시작.[^visibility]
0.35초 뒤에도 같은 대상 화면에 있으면 그 화면으로 즉시 이동.[^coordinator][^visibility]
이미 대상 화면의 이동 대기를 시작했다면 포인터가 그 화면 안에서 하단을 벗어나도 이동 가능.[^visibility]
이동 후 깨우기는 하단 영역이 아닌 대상 화면 안에 남아 있는지를 검사.[^visibility]
고정 화면 단위는 다른 화면 포인터로 자신의 깨우기 타이머를 시작하지 않음.[^visibility]
화면 선택·해제·재연결 규칙은 [화면 배치](/docs/windows/displays.md) 참조.

## 드래그 중 깨우기와 서랍 자동 열기

외부 드래그도 공용 dragged 이벤트 감시를 통해 하단 깨우기 조건 재평가.[^orchestrator][^visibility]
외부 드래그 자체는 내부 `dragging` 억제로 등록하지 않으며, 하단 깨우기에는 설정 지연과 전체 화면 조건 적용.[^drawer][^external-spring][^visibility]
서랍 버튼·서랍의 외부 드롭 수신기가 유효 앱 번들을 감지하면 별도 자동 열기 상태기계 사용.[^external-spring]
등록 가능한 앱과 삽입 위치는 [서랍](/docs/apps/drawer.md) 참조.

| 외부 드래그 상황 | 처리 |
|---|---|
| 닫힌 서랍 버튼 위에 진입 | 0.4초 열기 대기 |
| 열기 전 버튼 이탈 | 열기 취소 |
| 열린 서랍이나 버튼 위에 있음 | 닫기 취소, 서랍 유지 |
| 두 영역을 모두 이탈 | 0.35초 닫기 대기 |
| 닫기 전 어느 영역으로든 복귀 | 닫기 취소 |
| 드롭 수락 | 두 타이머와 hover 상태 초기화, 현재 열림 상태 유지 |

반복 hover 통지는 타이머를 새로 만들지 않으며, 취소 뒤 도착한 타이머도 현재 armed 상태로 차단.[^external-spring]
타이머 완료 시 현재 영역과 논리 열림 상태를 다시 확인.[^external-spring]
내부 payload가 존재하면 외부 hover 경로는 처리하지 않음.[^external-spring]
두 드래그 경로는 같은 열기·닫기 타이머 슬롯을 사용.[^drawer][^external-spring]

내부 자동 열기는 작업 영역 또는 왼쪽 고정에서 시작한 드래그에 적용.[^drawer]
서랍에서 시작한 드래그와 폴더 드래그는 해당 자동 열기의 시작 조건에 포함하지 않음.[^drawer]
내부 드래그도 버튼 체류 0.4초, 두 영역 이탈 0.35초를 사용하며 완료 시 현재 포인터를 재검사.[^drawer]
내부 드래그 종료 시 자동으로 열었던 서랍에 해당 앱이 들어 있지 않으면 서랍 닫기.[^drawer]
해당 앱이 서랍에 들어 있으면 열린 상태 유지.[^drawer]

## 서랍의 열림과 닫기 수명

서랍 열기는 논리 상태를 먼저 설정하고 자동숨김 억제 적용.[^drawer]
호스트는 재사용하며, 화면의 격자 수용 한도가 바뀐 경우 루트 뷰 교체.[^drawer]
첫 표시 전에 콘텐츠를 측정하고 목표 프레임 확정.[^drawer]
측정값이 아직 유효하지 않으면 마지막 유효 크기를 사용하고, 표시 뒤 비동기 재측정.[^drawer]
위치는 애니메이션 중인 서랍 버튼의 현재 프레임 대신 확정한 목표 프레임 기준.[^drawer]

앱 기본 동작의 닫기 요청은 0.05초 뒤 실행.[^drawer]
요청 당시 토큰이 같고 서랍이 여전히 열려 있으며 내부 드래그가 없을 때만 닫기.[^drawer]
기본 동작별 닫기 여부와 바깥 클릭 판정은 [서랍](/docs/apps/drawer.md) 참조.
내부 드래그가 진행 중이면 일반 바깥 클릭 처리로 서랍을 닫지 않음.[^drawer]
작업표시줄의 투명 영역을 통과한 전역 누름에는 로컬 놓기 이벤트가 없으므로 바 클릭 대기를 시작하지 않음.[^drawer]

닫기 시작 시 논리 상태·억제·마우스 감시·누름 대기를 즉시 해제.[^drawer]
실제 창 제거는 닫기 효과 완료 뒤 수행하며, 그 사이 재개방했으면 이전 완료 콜백의 창 제거 차단.[^drawer]
정상 닫기 완료 후 다음 열기는 격자의 위쪽부터 시작.[^drawer]
즉시 닫기는 같은 상태 정리 뒤 효과 대기 없이 창 제거.[^drawer]

## 파일 팝업의 세션과 닫기

활성 팝업은 세션 ID, 콘텐츠, 출발 영역, 표시 방식과 기준 카드 좌표를 보유.[^popups]
같은 콘텐츠를 다시 누르면 닫고, 다른 콘텐츠를 누르면 새 세션 시작.[^popups]
최근 닫은 동일 콘텐츠는 0.1초 동안 다시 열지 않으며, 다른 콘텐츠는 이 제한을 공유하지 않음.[^popups]
세션 ID가 맞지 않는 닫기·크기 갱신 콜백은 현재 세션에 적용하지 않음.[^popups]
폴더 표시 방식과 내용 로딩은 [폴더](/docs/files/folders.md), Shelf와 휴지통 동작은 각 파일 문서에서 정의.

격자·부채꼴 팝업은 준비한 창에 콘텐츠를 붙이고, 고정 폴더는 실제 렌더 시작 뒤 표시.[^popups]
렌더 시작 신호가 오지 않으면 0.15초 후 같은 활성 세션인지 확인하고 표시.[^popups]
부채꼴은 펼치는 동안 보조 클릭 수신 창을 사용하고, 도착 후 보조 창을 제거하며 항목 입력 활성화.[^popups]
격자 바깥 클릭 판정은 표시 영역, 부채꼴은 실제 항목 영역 기준.[^popups]
일반 클릭은 기준 카드 주변을 팝업 바깥 닫기에서 제외하여 카드의 토글 처리에 위임.[^popups]
오른쪽·Control 클릭은 기준 카드 예외 없이 팝업 밖에서 닫기.[^popups]

닫기 시작 시 활성 세션·억제·마우스 감시를 해제하고 진행 중 프레임 갱신 중단.[^popups]
휴지통 세션은 닫기 시작 시 열린 목록도 비움.[^popups]
목록 방식은 `NSMenu.cancelTracking()`으로 종료.[^popups]
즉시 닫기, 표시 전 종료 또는 동작 줄이기 설정에서는 팝업 창을 바로 회수.[^popups]
일반 종료 중인 창은 입력을 무시하며, 이전 종료 세션은 새 종료 세션을 두기 전에 회수.[^popups]
종료 효과가 끝나지 않아도 1초 후 같은 종료 세션을 강제 회수.[^popups]
회수 시 창 숨김·콘텐츠 분리·창 닫기와 호스트 참조 해제 수행.[^popups]

## 툴팁의 표시와 종료

작업표시줄 hover가 표현형 설정이고 레이아웃 조절 중이 아닐 때 이름 툴팁 요청 생성.[^tooltip]
실제 표시값은 앱 이름, 폴더 이름, 휴지통 이름 또는 Shelf 이름·보관 개수.[^tooltip]
구분선과 외부 드롭 자리 표시에는 이름 툴팁 없음.[^tooltip]
내부 드래그 hover 억제, 외부 드롭 hover 또는 앱 드롭 자리 표시 중에는 hover 대상을 만들지 않음.[^tooltip]
기존 툴팁이 있으면 내부 드래그 시작 때 닫고 같은 항목의 즉시 재표시 억제.[^drawer]

유효한 요청은 별도 진입 지연 없이 표시.[^tooltip]
기준 좌표가 비어 있거나 콘텐츠 크기가 유효하지 않으면 표시하지 않음.[^tooltip]
기준 좌표의 중심이 현재 작업표시줄 화면 밖이면 오래된 좌표로 보고 해당 표시 중단.[^tooltip]
호스트와 창은 재사용하고 이름이 바뀔 때 콘텐츠와 크기를 다시 계산.[^tooltip]
다른 항목으로 이동하면 새 요청으로 교체하며, 좁은 카드 사이 간격은 hover 해석에 따라 연결.[^tooltip]
항목 이탈 후 포인터가 본체·버튼·열린 서랍 안에 남으면 0.09초 유예 후 닫기.[^coordinator][^tooltip]
해당 영역 밖으로 나가면 즉시 닫기.[^tooltip]
표시 중에만 0.1초 간격 감시를 가동하여 놓친 이탈을 정리.[^tooltip]

로컬·전역 마우스 누름은 툴팁을 닫고 같은 항목을 떠날 때까지 재표시 억제.[^tooltip]
고정 폴더의 기준 카드 안 왼쪽 누름은 예외이며, 실제 팝업 표시 시 이름 툴팁 닫기.[^tooltip]
폴더 팝업을 정상 닫을 때 포인터가 같은 기준 카드에 남아 있으면 저장한 이름 요청 복원 가능.[^tooltip]
툴팁 종료 시 이탈 유예·감시 타이머·마우스 감시를 제거하고 창만 숨겨 재사용.[^tooltip]

## 좌표·크기와 레이아웃 수명

본체와 버튼의 하단 기준은 화면 전체 `frame`이며 macOS Dock으로 줄어든 `visibleFrame`을 사용하지 않음.[^geometry]
따라서 macOS Dock 위치·표시 변화만으로 본체 하단 기준이 이동하지 않음.[^geometry][^tests]
서랍·격자 팝업은 기준 카드 위로 확장하고, 위쪽 수용량은 메뉴 막대와 safe area 중 더 낮은 경계 기준.[^geometry]
팝업은 실제 표시 영역을 화면에 맞추며 투명 여백은 화면 경계를 넘을 수 있음.[^geometry]
툴팁도 기준 카드 위에 배치하되 화면 좌우와 위쪽 사용 가능 영역에 맞춰 조정.[^geometry]

`NonConstrainingPanel`은 AppKit의 추가 화면 제약 없이 요청한 프레임을 사용.[^host]
외부 접근성 쓰기로 패널의 위치·크기를 변경할 수 없도록 해당 두 속성의 쓰기 차단.[^host]
`ManualPanelHost`는 일반 `NSView` 아래에 호스팅 뷰를 두어 콘텐츠 자연 크기가 창을 직접 변경하지 않게 함.[^host]
콘텐츠 측정값은 호스팅 뷰에서 읽고, 창 크기 결정은 조정자가 수행.[^host]
재배치는 이전 목표 프레임과 새 목표를 비교하며, 진행 중인 창의 중간 좌표로 중복 변경을 판단하지 않음.[^layout]
본체 목표 프레임이 바뀌면 이전 좌표를 쓰는 파일 팝업과 툴팁 종료.[^layout]

높이와 제목 폭 변경은 공용 `TaskbarLayoutSession` 한 개로 직렬화.[^host][^orchestrator]
새 세션 시작 전 기존 세션의 마지막 배치를 반영하고 종료.[^host]
이전 세션 토큰의 종료·업데이트는 후속 세션에 적용하지 않음.[^host][^orchestrator]
높이 조절은 시작한 단위, 제목 폭 조절은 설정 창 화면 우선으로 깨울 단위 선택.[^orchestrator]
대상이 없으면 포인터 화면, 그다음 첫 단위 사용.[^host]

레이아웃 변경 시작 시 내부 드래그 취소, 툴팁 종료, 파일 팝업 즉시 종료와 서랍 닫기 수행.[^layout]
진행 중 프레임 효과를 끝내고 이후 변경은 콘텐츠를 동기 측정하여 애니메이션 없이 반영.[^layout]
세션 이전에 대기열에 들어온 배치 통지는 세대가 다르면 폐기.[^host]
세션 중 변경을 종료 뒤 일반 설정 변경으로 다시 재생하지 않음.[^host][^tests]
종료는 마지막 프레임 반영 뒤 해당 단위의 자동숨김 억제 해제.[^orchestrator][^host]
화면 연결·해제, 표시 모드 변경과 권한 상실도 진행 중 세션 종료 경계.[^orchestrator]

## 해제와 검증 경계

화면 구성이 바뀌면 공용 드래그와 레이아웃 세션을 종료하고 필요한 화면 단위만 유지·생성.[^orchestrator]
남은 단위는 이전 팝업·툴팁 좌표를 폐기하고 화면 기준으로 다시 배치.[^layout]
권한 상실 시 공용 감시와 운반 창을 먼저 정리하고 모든 단위 해제.[^orchestrator]
단위 해제는 중복 호출 가능하며, 진행 중 조절·전체 화면 의도·서랍·팝업·툴팁과 지연을 정리.[^coordinator]
콘텐츠 뷰를 분리한 뒤 패널을 닫아 뷰가 소유한 입력 감시도 해제.[^coordinator]
권한 복구는 같은 조정자를 재개하는 경로가 아닌 [권한 복구](/docs/system/permissions.md)의 프로세스 재시작 경로 사용.[^coordinator]

| 확인 계약 | 관련 회귀 테스트 |
|---|---|
| 여러 숨김 이유 중 하나만 해제해도 나머지가 있으면 숨김 유지 | `AppSettingsStoreTests` |
| 메뉴 억제가 이미 숨긴 본체를 깨우고 유한 지연만 하단 체류로 숨김 억제 | `AppSettingsStoreTests` |
| 첫 포인터 이벤트 즉시 처리, 연속 이벤트 후속 호출은 하나만 예약 | `HoverPollThrottleTests` |
| 외부 드래그 이탈·복귀·드롭이 오래된 열기·닫기 실행을 차단 | `ExternalDragSpringLoadTests` |
| 콘텐츠 크기 변경만으로 패널이 커지지 않으며 콘텐츠 분리 시 창 연결 해제 | `ManualPanelHostTests` |
| 이전 레이아웃 토큰·대기 통지가 새 세션에 영향을 주지 않음 | `ManualPanelHostTests` |
| 외부 AX 위치·크기 쓰기와 화면 자동 제약이 목표 프레임을 변경하지 않음 | `NonConstrainingPanelTests` |
| macOS Dock 변화와 비영점 화면 좌표에서도 하단·팝업 기준 유지 | `PanelGeometryTests` |

각 테스트는 위의 순수 판단·호스트 계약을 검사하며, 실제 OS의 Space·이벤트 순서 전체를 보장하는 것은 아님.[^tests]
실제 화면 전환과 외부 드래그 확인 범위는 [검증 기준](/docs/development/verification.md) 참조.

[^orchestrator]: [TaskbarScreenOrchestrator.swift](/App/Entry/TaskbarScreenOrchestrator.swift).
[^coordinator]: [PanelCoordinator.swift](/App/Entry/PanelCoordinator.swift).
[^setup]: [PanelCoordinator+PanelSetup.swift](/App/Entry/PanelCoordinator+PanelSetup.swift), [DockLiquidGlassConfiguration.swift](/Core/Support/DockLiquidGlassConfiguration.swift).
[^spaces]: [PanelCoordinator+Spaces.swift](/App/Entry/PanelCoordinator+Spaces.swift).
[^visibility-state]: [PanelVisibilityState.swift](/App/Composition/PanelVisibilityState.swift), [AppSettingsStore.swift](/App/Composition/AppSettingsStore.swift).
[^visibility]: [PanelCoordinator+Visibility.swift](/App/Entry/PanelCoordinator+Visibility.swift).
[^drawer]: [PanelCoordinator+Drawer.swift](/App/Entry/PanelCoordinator+Drawer.swift).
[^popups]: [PanelCoordinator+Popups.swift](/App/Entry/PanelCoordinator+Popups.swift), [StackFanGeometry.swift](/Core/Support/StackFanGeometry.swift).
[^external-spring]: [PanelCoordinator+ExternalDragSpring.swift](/App/Entry/PanelCoordinator+ExternalDragSpring.swift), [ExternalDragSpringLoad.swift](/Core/Support/ExternalDragSpringLoad.swift).
[^tooltip]: [PanelCoordinator+Tooltip.swift](/App/Entry/PanelCoordinator+Tooltip.swift), [DockStripView+Hover.swift](/App/Scenes/DockStripView+Hover.swift).
[^layout]: [PanelCoordinator+Layout.swift](/App/Entry/PanelCoordinator+Layout.swift).
[^host]: [NonConstrainingPanel.swift](/App/Entry/NonConstrainingPanel.swift).
[^geometry]: [PanelGeometry.swift](/App/Composition/PanelGeometry.swift).
[^hover-throttle]: [HoverPollThrottle.swift](/Core/Support/HoverPollThrottle.swift), [DebugSwitch.swift](/Core/Support/DebugSwitch.swift).
[^tests]: [AppSettingsStoreTests.swift](/Tests/Unit/AppSettingsStoreTests.swift), [ManualPanelHostTests.swift](/Tests/Unit/ManualPanelHostTests.swift), [NonConstrainingPanelTests.swift](/Tests/Unit/NonConstrainingPanelTests.swift), [PanelGeometryTests.swift](/Tests/Unit/PanelGeometryTests.swift), [ExternalDragSpringLoadTests.swift](/Tests/Unit/ExternalDragSpringLoadTests.swift), [HoverPollThrottleTests.swift](/Tests/Unit/HoverPollThrottleTests.swift).
