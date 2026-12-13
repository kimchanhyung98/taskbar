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
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+PanelSetup.swift 및 App/Scenes/DockGlassBackdrop.swift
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
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+StartMenu.swift
    title: 시작 메뉴 표시·닫기·내부 드래그 수명


  - id: tooltip
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Tooltip.swift 및 App/Scenes/ChipView.swift
    title: 툴팁 표시 자격과 종료
  - id: preview
    resource: taskbar 저장소의 App/Composition/WindowPreviewSession.swift, App/Entry/PanelCoordinator+WindowPreview.swift, WindowPreviewPanel.swift 및 Platform/AppTracking/WindowPreviewCapture.swift
    title: 공유 미리보기 세션과 캡처·표시·창 동작
  - id: preview-action
    resource: taskbar 저장소의 App/Composition/AppComposition.swift, App/Scenes/WindowTitleTooltip.swift, Platform/Accessibility/PlatformActionExecutor.swift 및 AccessibilityWindowActionExecutor.swift
    title: 미리보기의 조작 대상 확인과 실행
  - id: preview-tests
    resource: taskbar 저장소의 Tests/Unit/WindowPreviewSessionTests.swift, WindowPreviewCaptureTests.swift 및 WindowPreviewPanelTests.swift
    title: 미리보기 수명·프레임·버튼 회귀 테스트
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
    resource: taskbar 저장소의 Tests/Unit/PanelVisibilityStateTests.swift, ManualPanelHostTests.swift, NonConstrainingPanelTests.swift, PanelGeometryTests.swift, StartMenuInteractionTests.swift 및 HoverPollThrottleTests.swift
    title: 상태·기하·호스트·드래그 회귀 테스트
---

# 패널과 자동숨김

시작 버튼을 포함한 단일 작업표시줄 본체와 별도 시작 메뉴·툴팁·미리보기의 수명 명세.[^coordinator][^preview]
시작 메뉴의 열림은 패널 표시 상태로 판단하고, 툴팁의 숨겨진 호스트는 재사용.[^drawer][^tooltip]
화면별 단위의 수와 귀속은 [화면 배치](/docs/windows/displays.md), 전체 화면 감지·전환·Space 복구는 [전체 화면](/docs/windows/fullscreen.md)에서 정의.

## 소유와 패널 종류

`TaskbarScreenOrchestrator`가 화면별 `PanelCoordinator`를 소유.[^orchestrator]
각 단위는 자체 패널, 숨김 이유, 시작 메뉴 상태와 지연 타이머를 소유.[^coordinator]
내부 드래그 컨트롤러, 포인터 감시, 메뉴 추적, 전체 화면 입력 감시와 overlay Space는 프로세스 단위로 공유.[^orchestrator]

| 종류 | 소유와 수명 | 입력 계약 |
|---|---|---|
| 작업표시줄 본체 | 단위 시작 시 생성, 단위 해제 시 종료 | 고정·작업·시작 버튼·메뉴 입력 수신 |
| 시작 메뉴 패널 | 열 때 생성하고 닫을 때 해제 | 검색·키보드·앱 선택·고정 순서 |
| 툴팁 패널 | 최초 표시 때 생성, 닫은 뒤 재사용 | 마우스 입력 무시 |
| 창 미리보기 패널 | 모든 화면이 한 패널·세션 공유, 종료 시 이미지·콘텐츠 해제 | 본문 열기, 닫기, 묶음 창 이동 |

종류별 생성·재사용·입력 계약은 패널 설정과 각 표시 경로에서 적용.[^setup][^drawer][^tooltip]
미리보기는 공유 조정자가 패널을 소유하며 화면별 조정자는 표시 중인 패널을 약하게 참조.[^orchestrator][^preview]

## 활성화·레벨·Space

일반 패널은 테두리 없는 `.nonactivatingPanel`로 생성.[^setup]
본체는 `orderFrontRegardless()`로 표시하고 시작 메뉴는 입력 가능한 키 패널로 표시.[^setup][^drawer]
기본 레벨은 `.floating`이며, 앱 비활성화만으로 자동 숨김 처리하지 않음.[^setup]
마우스로 패널 창 자체를 이동할 수 없으며 좌표는 조정자가 결정.[^setup]

본체는 단일 패널에 배경과 모든 버튼을 포함.
별도 배경·운반 창은 없음.
진단용 레벨 재정의는 본체와 시작 메뉴에 적용.
툴팁은 본체 이상 레벨로 표시하고 마우스 입력은 받지 않음.[^setup][^tooltip]

공통 Space 동작은 `.canJoinAllSpaces`, `.stationary`, `.ignoresCycle`, `.fullScreenAuxiliary` 조합.[^host]
표시한 상주 패널과 겹침 패널은 사용 가능한 overlay Space에 연결.[^spaces]
전체 화면에서 숨길지 여부는 Space 참여 속성과 별도로 [전체 화면 상태](/docs/windows/fullscreen.md)에 따라 결정.

## 초기 표시와 상호 배제

단위 시작 시 숨겨진 본체에 콘텐츠를 배치하고 화면 전체 폭의 프레임 확정.[^setup]
저장소·설정 구독과 전체 화면 관찰을 연결하고 해당 화면의 전체 화면 여부를 확인한 뒤 표시 가능한 본체만 표시.
이후 상주 패널 연결 수행.
시작 메뉴는 실제 열기 때 생성.[^coordinator]

시작 메뉴를 여는 단위는 다른 단위의 시작 메뉴·툴팁을 닫도록 요청.[^orchestrator]
툴팁을 여는 경우에는 다른 단위의 툴팁만 닫도록 요청.[^orchestrator]

## 표시 상태의 결정

`PanelVisibilityState`는 숨김 이유 집합과 자동숨김 억제 집합을 별도로 유지.[^visibility-state]
숨김 이유가 하나도 없을 때만 본체와 시작 버튼을 논리적으로 표시.[^visibility-state]

| 숨김 이유 | 의미 | 해제 책임 |
|---|---|---|
| `fullscreen` | 전체 화면으로 확인된 상태 | 전체 화면 조정 |
| `fullscreenTransitionPending` | 전체 화면 전환 확인 대기 | 전체 화면 의도 트랜잭션 |
| `edgeAutoHide` | 포인터 이탈 뒤 자동숨김 | 깨우기·설정·억제 상태 조정 |

자동숨김 해제만으로 전체 화면 숨김 이유를 제거하지 않음.[^visibility-state]
전체 화면 종료 뒤에도 `edgeAutoHide`가 남으면 숨김 유지.[^visibility-state]
같은 논리 표시 상태의 반복 적용은 창 순서 변경 없이 종료.[^visibility]
표시 전환 시 본체를 앞으로 배치하고 필요한 Space 연결 복구.[^visibility]
숨김 전환 시 시작 메뉴·툴팁·미리보기를 닫고 본체는 `orderOut`으로 숨겨 재사용.[^visibility]
전체 화면 숨김의 시작 메뉴 종료 및 즉시 정리 조건은 [전체 화면](/docs/windows/fullscreen.md) 참조.
공용 배지 저장소에 논리적으로 보이는 표면 ID 집합을 전달.
각 표면은 최종 표시 앱 목록도 등록하며 실행 앱 집합과 대조해 조회 대상 계산.[^orchestrator]
[배지 조회 대상과 표시 위치](/docs/apps/membership.md#조회-대상과-표시-위치) 참조.

## 자동숨김 억제

| 억제 이유 | 활성 조건 | 해제 조건 |
|---|---|---|
| `dragging` | 공용 내부 드래그 payload 존재 | payload 제거 |
| `startMenu` | 해당 단위의 시작 메뉴가 논리적으로 열림 | 시작 메뉴 닫기 시작 |
| `windowPreview` | 미리보기 대기·표시 중인 화면 | 세션 종료 또는 다른 화면으로 소유권 이동 |
| `taskbarMenuOpen` | 작업표시줄 메뉴 또는 앱의 메뉴 추적 중 | 메뉴 추적 깊이가 0으로 복귀 |
| `interactiveResize` | 높이 조절 세션의 대상 단위 | 마지막 배치 반영 뒤 세션 종료 |
| `interactiveLabelWidth` | 제목 폭 조절 세션의 대상 단위 | 마지막 배치 반영 뒤 세션 종료 |

억제 조건의 생산자는 시작 메뉴·드래그·메뉴·레이아웃 수명 담당자.[^drawer][^orchestrator]
억제가 하나라도 있으면 `edgeAutoHide`를 제거하고 숨김·깨우기 타이머 억제.[^visibility-state][^visibility]
이미 자동으로 숨긴 상태에서 상태 메뉴를 열어도 억제가 작업표시줄을 다시 표시.[^visibility-state][^tests]
전체 화면 숨김과 전환 대기는 억제 여부와 무관하게 유지.[^visibility-state]
공용 내부 드래그와 메뉴 억제는 모든 단위에 전달.[^orchestrator][^drawer]
크기 조절은 배치를 모든 단위에 반영하되, 선택한 한 단위만 자동숨김 해제.[^orchestrator][^tests]

## 자동숨김과 깨우기 상태 전이

작업표시줄 지연 설정은 다시 나타나는 대기 시간이며, 포인터 이탈 뒤 숨김은 고정 0.2초.[^visibility-state]
설정 저장과 macOS Dock의 별도 자동숨김은 [설정](/docs/system/settings.md) 참조.

| 설정값 | 포인터 이탈 | 하단 포인터 깨우기 |
|---|---|---|
| `-1` | 자동숨김하지 않음 | 타이머 사용하지 않음 |
| 유한 지연값 | 조건 충족 뒤 0.2초 대기 | 설정한 시간 대기 |
| `999` | 조건 충족 뒤 0.2초 대기 | 포인터로 깨우지 않음 |

`999`는 억제에 의한 표시까지 차단하는 값이 아니며, 메뉴·시작 메뉴 등의 억제는 계속 적용.[^visibility-state]
표시 중이며 다른 숨김 이유와 억제가 없고 포인터가 상호작용 영역 밖일 때 숨김 타이머 시작.[^visibility]
대기 중 포인터가 영역 안으로 돌아오면 숨김 타이머 취소.[^visibility]
타이머가 끝나면 같은 조건을 다시 확인한 뒤 `edgeAutoHide` 추가.[^visibility]
자동숨김 상태에서 유한 깨우기 설정이고 다른 숨김 이유와 억제가 없을 때만 깨우기 타이머 허용.[^visibility-state]
일반 깨우기는 해당 화면의 하단 4pt 영역 진입으로 시작.[^coordinator][^visibility]
대기 중 하단 영역을 벗어나면 취소하며, 완료 시 포인터 위치와 현재 상태를 다시 검사.[^visibility]
깨우기 완료는 `edgeAutoHide`만 제거한 뒤 전체 표시 상태 재평가.[^visibility]
숨김·깨우기 타이머는 `.common` 모드로 등록하여 메뉴·드래그 추적 중에도 실행 가능.[^visibility]

상호작용 영역은 시작 버튼을 포함한 본체와 열린 시작 메뉴의 전체 패널 프레임.[^visibility]
유한 깨우기 설정에서는 현재 단위 화면의 하단 영역도 숨김 억제 영역으로 취급.[^visibility-state][^visibility]
따라서 깨운 뒤 포인터가 하단에 남아 있으면 0.2초 숨김과 반복 충돌하지 않음.[^tests]
`999`에서는 하단 영역만으로 숨김을 막지 않음.[^visibility-state]

깨우기 지연을 변경하면 예약된 깨우기를 취소하고 현재 표시 상태와 공용 포인터 감시 조건을 다시 계산.[^layout]

## 공용 포인터 감시와 화면 이동

로컬·전역 감시가 이동 및 왼쪽·오른쪽·기타 버튼 드래그 이벤트를 수신.[^orchestrator]
기본 감시 최적화는 다중 화면의 포인터 따라가기, 자동숨김 또는 하단 추적 진단이 필요할 때만 감시 설치.[^orchestrator][^hover-throttle]
호출은 1/30초 간격 기준으로 합치며, 첫 이벤트는 즉시 처리.[^orchestrator][^hover-throttle]
간격 안의 연속 이벤트는 마지막 위치를 읽을 후속 호출 하나만 예약.[^hover-throttle]
따라서 마지막 이벤트가 하단 진입이어도 다음 움직임 없이 깨우기 판단 수행.[^hover-throttle]

메뉴 추적 깊이의 첫 진입에서 모든 단위에 메뉴 억제 적용.[^orchestrator]
메뉴 추적 중에는 기존 화면 이동·깨우기 예약을 유지한 채 이벤트 감시만 분리.
포인터 감시가 필요한 경우 `.common` 모드의 30Hz 위치 확인으로 전환.[^orchestrator][^hover-throttle]
중첩 메뉴가 모두 닫힌 뒤 타이머를 멈추고 필요한 이벤트 감시 복원.[^orchestrator]
포인터 감시가 더 이상 필요하지 않으면 화면 이동 대기와 깨우기 대기도 함께 취소.[^orchestrator]

포인터 따라가기 모드에서 다른 화면의 하단에 진입하면 화면 이동 대기 시작.[^visibility]
0.35초 뒤에도 같은 대상 화면에 있으면 그 화면으로 즉시 이동.[^coordinator][^visibility]
이미 대상 화면의 이동 대기를 시작했다면 포인터가 그 화면 안에서 하단을 벗어나도 이동 가능.[^visibility]
이동 후 깨우기는 하단 영역이 아닌 대상 화면 안에 남아 있는지를 검사.[^visibility]
깨우기는 배치 모드와 관계없이 패널이 실제 놓인 화면에서만 예약.
화면 이동 직후 예약한 깨우기는 하단을 벗어나도 유지하며, 일반 하단 감시가 같은 화면의 이 예약을 교체하지 않음.
같은 화면에 일반 하단 예약이 먼저 있었다면 화면 이동용 예약으로 교체 가능.[^visibility]
화면 선택·해제·재연결 규칙은 [화면 배치](/docs/windows/displays.md) 참조.

## 드래그 중 깨우기와 시작 메뉴 수명

외부 드래그 중에는 공용 포인터 감시로 하단 깨우기 조건을 재평가하며 시작 메뉴는 자동으로 열지 않음.[^orchestrator][^visibility]

시작 메뉴는 열 때 새 검색 상태·키 패널·호스팅 뷰를 만들고 `makeKeyAndOrderFront`로 표시.
검색 필드는 같은 키 창에 연결된 경우에만 비동기로 첫 응답자 설정.
열기 전에 해당 단위의 자동숨김을 억제하고 다른 화면의 메뉴·툴팁 종료 요청.[^drawer]

메뉴 내부와 시작 버튼의 일반 클릭 외에는 바깥 누름으로 닫기.
닫을 때 클릭 관찰자를 제거하고 콘텐츠를 분리한 뒤 패널을 닫고 자동숨김 억제 해제.
앱 실행 수락·Escape·전체 화면·권한 상실도 같은 종료 경로 사용.
세부 키보드·IME·닫기 계약은 [시작 메뉴](/docs/apps/start-menu.md) 참조.[^drawer]

## 툴팁의 표시와 종료

제목을 숨겼거나 잘렸거나 배지 문자열이 있는 작업 위에서는 전체 제목 툴팁 요청 생성.
고정 실행 아이콘에는 앱 이름·배지의 시스템 도움말 사용.[^tooltip]
내부 드래그 중이거나 시작 메뉴·작업표시줄 메뉴가 열려 있으면 요청 무시.
요청의 보이는 앵커와 본체 프레임 안에 포인터가 있을 때만 패널 표시.
다른 작업으로 이동하면 요청을 교체하고, 같은 바 안에서 이탈할 때는 0.09초 유예 후 닫기.
표시 중에는 0.1초 감시로 놓친 이탈을 정리.
로컬·전역 마우스 누름은 툴팁을 닫고 같은 항목을 떠날 때까지 재표시 억제.[^tooltip]
툴팁 종료 시 이탈 유예·감시 타이머·마우스 감시를 제거하고 창만 숨겨 재사용.[^tooltip]

## 창 미리보기

작업표시줄 설정에서 창 미리보기를 켜면 제목이 잘리지 않은 작업에도 미리보기 요청 생성.
표시 당시 슬롯·대표 창 ID·CG 창 번호·PID가 현재 목록과 일치할 때만 대상 유지.
실행 전에는 런타임과 접근성 실행 경로에서 대상을 다시 확인하고 프로세스 시작 시각도 대조.[^preview-action]

- 일반 창은 첫 진입 0.4초 뒤 정지 이미지, 0.8초 뒤 갱신 이미지, 1.4초 뒤 라이브 캡처 시작.
  이미 미리보기가 열린 상태에서 다른 카드로 옮기면 첫 캡처의 0.4초 대기를 생략.
  시각은 진입 시점 기준이며 늦은 첫 로딩 뒤에는 이미 지난 갱신 단계를 건너뛸 수 있음.
- 최소화한 창과 숨긴 앱의 창은 창 번호와 소유 PID를 확인하고 정지 이미지만 한 번 캡처.
  미리보기가 열린 동안 선택한 창을 최소화하거나 앱을 숨기면 라이브를 중단하고 정지 이미지로 전환.
  창을 복원하거나 앱 숨김을 해제하면 새 이미지부터 다시 캡처하고 라이브로 전환.
- 모든 화면이 실행 중 캡처 하나와 최신 대기 대상 하나를 공유.
  취소를 무시한 이전 호출이 끝나기 전에는 다음 캡처를 시작하지 않음.
- 캡처가 늦어지면 현재 대상 진입 2초 뒤 이미지 없는 카드를 먼저 표시.
  실행 중 캡처는 유지하며 현재 대상의 이미지가 도착하면 교체.
- 같은 대상의 제목·앵커 변경은 대기 시간을 다시 시작하지 않으며 콘텐츠와 버튼을 재사용.
  다른 대표 창·PID·화면·배율은 새 요청으로 처리.
- 이미지가 표시된 연속 탐색과 대체 카드에서는 포인터 이탈을 0.2초 유예.
  패널 재진입은 종료 예약 취소.
  첫 이미지 대기 중 이탈은 즉시 종료.
- 캡처 실패·권한 없음·macOS 12·13에서는 아이콘·제목·닫기 버튼 카드 사용.
  머무는 동안 실패한 캡처를 반복하지 않음.[^preview]

썸네일은 긴 변을 최대 256pt로 제한하며 라이브 갱신 설정은 초당 5프레임.
화면·오디오는 별도 저장하지 않으며 현재 페이지의 창 이미지와 최대 한 개의 대기 라이브 프레임만 유지.
가로 카드형은 선택한 창의 첫 이미지 다음에 나머지 보이는 창을 순차 캡처.
선택한 창의 다음 갱신 시각이 지났으면 추가 보조 캡처보다 그 갱신을 우선.
라이브 전환 전에 아직 시도하지 않은 보조 창을 순차 캡처하며, 이미지를 표시한 동안에는 다음 캡처가 대기 중이어도 권한 철회를 확인.
이미 시작한 OS 캡처는 반환까지 기다리며, 아직 이미지가 없는 카드는 포인터를 올려 직접 선택 가능.
창 목록이 바뀌면 사라진 카드의 이미지를 해제하고 새로 보이는 창을 캡처하되 선택한 창은 유지.
제목만 바뀌면 캡처를 다시 시작하지 않음.
라이브 캡처는 선택한 창 하나에서만 실행.
선택한 창의 정지 이미지 캡처나 라이브 갱신이 실패하면 해당 카드만 아이콘과 제목으로 전환.
현재 페이지의 다른 유효한 창은 정지 이미지를 유지하며, 화면 기록 권한을 잃으면 모든 이미지를 폐기.[^preview]

카드 크기는 캡처 이미지의 가로세로 비율에 맞추고, 이미지가 없으면 관측한 창 크기를 사용.
둘 다 없으면 264×192pt를 사용.
화면 여유 공간 안에서 제목과 버튼을 위한 너비를 확보하고, 가로 카드형은 카드 하단을 나란히 배치.
포인터가 패널 위에 있고 표시 중인 창 목록이 같으면 카드 크기는 유지하고 새 이미지만 비율을 보존해 가운데 배치.
카드의 최소 표시 영역도 확보할 수 없으면 제목 툴팁 경로 사용.[^preview][^geometry]

패널 상단에 제목과 빨간 닫기 버튼을 표시.
본문 클릭은 대상 창을 활성화하고 닫기 버튼은 그 창만 닫음.
창 없는 일반 앱의 닫기 버튼은 앱 종료이며 Finder와 Taskbar에는 표시하지 않음.
실행 직전 AX 창 수가 0인지 확인하며, 새 창·제외된 보조 창이 있거나 조회에 실패하면 종료하지 않음.[^preview-action]
같은 앱의 창 묶음은 가로 카드형과 단일 카드형 중 선택하며 기본값은 가로 카드형.
가로 카드형은 화면 폭에 맞춰 최대 3개 창을 표시하고, 포인터가 올라간 카드를 선택.
한 페이지에 모두 표시할 수 없으면 아래 이전·다음 버튼으로 페이지를 전환.
마지막 페이지에서도 이전·다음 버튼의 위치를 유지.
단일 카드형은 아래 탐색 버튼으로 창 하나씩 전환.
유리 배경 설정과 macOS의 투명도 줄이기를 반영하며, 키 창을 빼앗지 않고 첫 클릭을 수신.
바깥 클릭·Escape·미리보기 해제나 배치 방식 변경·접근성 권한 상실·화면 재배치·단위 해제 시 세션과 표시 정리.[^preview][^tooltip][^layout]

세션 테스트는 가상 시간과 캡처 소스, 캡처 테스트는 주입 대상과 프레임, 패널 테스트는 AppKit 버튼·뷰 수명을 검증.
실제 ScreenCaptureKit 권한 부여·철회와 외부 앱 창 조작은 이 검사만으로 검증되지 않음.[^preview-tests]

## 좌표·크기와 레이아웃 수명

본체와 버튼의 하단 기준은 화면 전체 `frame`이며 macOS Dock으로 줄어든 `visibleFrame`을 사용하지 않음.[^geometry]
따라서 macOS Dock 위치·표시 변화만으로 본체 하단 기준이 이동하지 않음.[^geometry][^tests]
시작 메뉴는 배율 100%에서 추천·Windows 10이 640×650pt, Windows 11이 600×650pt. 배율을 적용한 뒤 현재 화면 `visibleFrame`의 작업표시줄 위 공간으로 제한.[^drawer]
툴팁도 기준 카드 위에 배치하되 화면 좌우와 위쪽 사용 가능 영역에 맞춰 조정.[^geometry]

`NonConstrainingPanel`은 AppKit의 추가 화면 제약 없이 요청한 프레임을 사용.[^host]
외부 접근성 쓰기로 패널의 위치·크기를 변경할 수 없도록 해당 두 속성의 쓰기 차단.[^host]
`ManualPanelHost`는 일반 `NSView` 아래에 호스팅 뷰를 두어 콘텐츠 자연 크기가 창을 직접 변경하지 않게 함.[^host]
콘텐츠 측정값은 호스팅 뷰에서 읽고, 창 크기 결정은 조정자가 수행.[^host]
본체는 화면의 물리 원점·전체 폭과 설정 높이를 사용.
현재 프레임이 달라질 때만 `setFrame`으로 동기 적용하고 열린 시작 메뉴도 다시 배치.[^layout]
본체 목표 프레임이 바뀌면 이전 좌표를 쓰는 툴팁 종료.[^layout]

높이와 제목 폭 변경은 공용 `TaskbarLayoutSession` 한 개로 직렬화.[^host][^orchestrator]
새 세션 시작 전 기존 세션의 마지막 배치를 반영하고 종료.[^host]
이전 세션 토큰의 종료·업데이트는 후속 세션에 적용하지 않음.[^host][^orchestrator]
높이·제목 폭 조절 모두 설정 창 화면을 우선으로 깨울 단위 선택.[^orchestrator]
대상이 없으면 포인터 화면, 그다음 첫 단위 사용.[^host]

레이아웃 변경 시작 시 내부 드래그 취소와 툴팁 종료 수행.
높이 편집 동안 창 회피는 편집 시작 높이를 기준으로 판단.
설정 적용·마지막 배치는 애니메이션 없는 공용 세션에서 처리하고, 종료된 토큰의 늦은 콜백은 거절.[^layout][^host]

종료는 마지막 프레임 반영 뒤 해당 단위의 자동숨김 억제 해제.[^orchestrator][^host]
화면 연결·해제, 표시 모드 변경과 권한 상실도 진행 중 세션 종료 경계.[^orchestrator]

## 해제와 검증 경계

화면 구성이 바뀌면 공용 드래그와 레이아웃 세션을 종료하고 필요한 화면 단위만 유지·생성.[^orchestrator]
남은 단위는 이전 팝업·툴팁 좌표를 폐기하고 화면 기준으로 다시 배치.[^layout]
권한 상실 시 공용 감시·드래그·레이아웃 세션을 먼저 정리하고 모든 단위 해제.[^orchestrator]
단위 해제는 중복 호출 가능하며, 진행 중 조절·전체 화면 의도·시작 메뉴·팝업·툴팁과 지연을 정리.[^coordinator]
콘텐츠 뷰를 분리한 뒤 패널을 닫아 뷰가 소유한 입력 감시도 해제.[^coordinator]
권한 복구는 같은 조정자를 재개하는 경로가 아닌 [권한 복구](/docs/system/permissions.md)의 프로세스 재시작 경로 사용.[^coordinator]

| 확인 계약 | 관련 회귀 테스트 |
|---|---|
| 여러 숨김 이유 중 하나만 해제해도 나머지가 있으면 숨김 유지 | `PanelVisibilityStateTests` |
| 메뉴 억제가 이미 숨긴 본체를 깨우고 유한 지연만 하단 체류로 숨김 억제 | `PanelVisibilityStateTests` |
| 첫 포인터 이벤트 즉시 처리, 연속 이벤트 후속 호출은 하나만 예약 | `HoverPollThrottleTests` |
| 시작 버튼·메뉴 안팎 클릭, IME·키보드·화면 경계 | `StartMenuInteractionTests` |
| 콘텐츠 크기 변경만으로 패널이 커지지 않으며 콘텐츠 분리 시 창 연결 해제 | `ManualPanelHostTests` |
| 이전 레이아웃 토큰·대기 통지가 새 세션에 영향을 주지 않음 | `ManualPanelHostTests` |
| 외부 AX 위치·크기 쓰기와 화면 자동 제약이 목표 프레임을 변경하지 않음 | `NonConstrainingPanelTests` |
| macOS Dock 변화와 비영점 화면 좌표에서도 하단·팝업 기준 유지 | `PanelGeometryTests` |

각 테스트는 위의 순수 판단·호스트 계약을 검사하며, 실제 OS의 Space·이벤트 순서 전체를 보장하는 것은 아님.[^tests]
실제 화면 전환과 외부 드래그 확인 범위는 [검증 기준](/docs/development/verification.md) 참조.

[^orchestrator]: [TaskbarScreenOrchestrator.swift](/App/Entry/TaskbarScreenOrchestrator.swift).
[^coordinator]: [PanelCoordinator.swift](/App/Entry/PanelCoordinator.swift).
[^setup]: [PanelCoordinator+PanelSetup.swift](/App/Entry/PanelCoordinator+PanelSetup.swift), [DockGlassBackdrop.swift](/App/Scenes/DockGlassBackdrop.swift).
[^spaces]: [PanelCoordinator+Spaces.swift](/App/Entry/PanelCoordinator+Spaces.swift).
[^visibility-state]: [PanelVisibilityState.swift](/App/Composition/PanelVisibilityState.swift), [AppSettingsStore.swift](/App/Composition/AppSettingsStore.swift).
[^visibility]: [PanelCoordinator+Visibility.swift](/App/Entry/PanelCoordinator+Visibility.swift).
[^drawer]: [PanelCoordinator+StartMenu.swift](/App/Entry/PanelCoordinator+StartMenu.swift).
[^tooltip]: [PanelCoordinator+Tooltip.swift](/App/Entry/PanelCoordinator+Tooltip.swift), [ChipView.swift](/App/Scenes/ChipView.swift).
[^preview]: [WindowPreviewSession.swift](/App/Composition/WindowPreviewSession.swift), [PanelCoordinator+WindowPreview.swift](/App/Entry/PanelCoordinator+WindowPreview.swift), [WindowPreviewPanel.swift](/App/Entry/WindowPreviewPanel.swift), [WindowPreviewCapture.swift](/Platform/AppTracking/WindowPreviewCapture.swift).
[^preview-action]: [AppComposition.swift](/App/Composition/AppComposition.swift), [WindowTitleTooltip.swift](/App/Scenes/WindowTitleTooltip.swift), [PlatformActionExecutor.swift](/Platform/Accessibility/PlatformActionExecutor.swift), [AccessibilityWindowActionExecutor.swift](/Platform/Accessibility/AccessibilityWindowActionExecutor.swift).
[^preview-tests]: [WindowPreviewSessionTests.swift](/Tests/Unit/WindowPreviewSessionTests.swift), [WindowPreviewCaptureTests.swift](/Tests/Unit/WindowPreviewCaptureTests.swift), [WindowPreviewPanelTests.swift](/Tests/Unit/WindowPreviewPanelTests.swift).
[^layout]: [PanelCoordinator+Layout.swift](/App/Entry/PanelCoordinator+Layout.swift).
[^host]: [NonConstrainingPanel.swift](/App/Entry/NonConstrainingPanel.swift).
[^geometry]: [PanelGeometry.swift](/App/Composition/PanelGeometry.swift).
[^hover-throttle]: [HoverPollThrottle.swift](/Core/Support/HoverPollThrottle.swift), [DebugSwitch.swift](/Core/Support/DebugSwitch.swift).
[^tests]: [PanelVisibilityStateTests.swift](/Tests/Unit/PanelVisibilityStateTests.swift), [ManualPanelHostTests.swift](/Tests/Unit/ManualPanelHostTests.swift), [NonConstrainingPanelTests.swift](/Tests/Unit/NonConstrainingPanelTests.swift), [PanelGeometryTests.swift](/Tests/Unit/PanelGeometryTests.swift), [StartMenuInteractionTests.swift](/Tests/Unit/StartMenuInteractionTests.swift), [HoverPollThrottleTests.swift](/Tests/Unit/HoverPollThrottleTests.swift).
