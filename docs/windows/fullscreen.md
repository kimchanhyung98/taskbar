---
type: Reference
title: 전체 화면과 전환 예측
description: 화면별 전체 화면 판정, 입력 예측과 확인 상태 전이, 비동기 결과 폐기 및 Space 소속 복구 계약.
tags: [windows, fullscreen, spaces]
sources:
  - id: coordinator
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Fullscreen.swift
    title: 전체 화면 관찰과 패널별 전환 처리
  - id: lifecycle
    resource: taskbar 저장소의 App/Entry/PanelCoordinator.swift
    title: 패널 상태 소유권과 해제
  - id: classification
    resource: taskbar 저장소의 Platform/CoreGraphics/FullscreenWindowClassifier.swift
    title: 전체 화면·일반 창·다른 화면 분류
  - id: cg-probe
    resource: taskbar 저장소의 Platform/CoreGraphics/WindowLiftCGWindowProbe.swift
    title: 동기 전체 화면 확인에 사용하는 CG 창 후보
  - id: intent
    resource: taskbar 저장소의 Platform/CoreGraphics/FullscreenIntentDecision.swift
    title: 입력 조건·캐시 세대·Space 방향·입력 전달 판단
  - id: monitor
    resource: taskbar 저장소의 Platform/CoreGraphics/FullscreenIntentMonitor.swift
    title: 이벤트 탭과 AX 캐시 및 Space 정보 수집
  - id: visibility
    resource: taskbar 저장소의 App/Composition/PanelVisibilityState.swift
    title: 숨김 사유와 확인 유지 및 복구 판단
  - id: orchestration
    resource: taskbar 저장소의 App/Entry/TaskbarScreenOrchestrator.swift
    title: 모니터·overlay Space 공유와 화면별 요청 전달
  - id: settings
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift
    title: 전체 화면 예측 설정과 저장
  - id: switches
    resource: taskbar 저장소의 Core/Support/DebugSwitch.swift
    title: 전체 화면 관련 실행 환경 스위치
  - id: spaces
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Spaces.swift, PanelCoordinator+StartMenu.swift, PanelCoordinator+Tooltip.swift 및 PanelCoordinator+WindowPreview.swift
    title: 패널의 Space 소속 복구와 고정 요청
  - id: overlay-host
    resource: taskbar 저장소의 Platform/CoreGraphics/OverlaySpaceHost.swift
    title: 전용 overlay Space 생성·고정·읽기 확인·해제
  - id: panel-behavior
    resource: taskbar 저장소의 App/Entry/NonConstrainingPanel.swift
    title: 일반 패널의 Space 참여 속성
  - id: termination
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift
    title: 종료 시 overlay Space 해제
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/FullscreenClassificationTests.swift, FullscreenIntentDecisionTests.swift, PanelVisibilityStateTests.swift 및 AppSettingsStoreTests.swift
    title: 전체 화면 분류·입력·전환 상태의 회귀 조건
---

# 전체 화면과 전환 예측

전체 화면으로 판정된 화면의 작업표시줄 숨김.
입력 예측은 실제 전환 확인 전에 패널을 숨기는 보조 경로이며, 설정을 꺼도 기본 전체 화면 감지는 유지.[^coordinator][^orchestration]
화면별 작업 목록과 창 이동은 [화면 배치](/docs/windows/displays.md), 공통 창 수집은 [창 추적](/docs/windows/tracking.md) 참조.

## 구성 요소와 상태 소유권

| 구성 요소 | 입력과 출력 |
|---|---|
| `FullscreenIntentMonitor` | 전역 입력·AX 알림·Space 배치 → 창 진입 요청, 방향·화면 UUID, 문맥 변경 |
| `FullscreenIntentDecision` | 입력과 캐시 → 조건에 맞는 창 진입 요청 또는 없음 |
| `FullscreenWindowClassifier` | 역할·전체 화면 속성·프레임·계층·대상 화면 → `fullscreen`, `windowed`, `notOnThisScreen` |
| `PanelCoordinator` | 해당 화면의 관측·요청 → 숨김 상태·타이머·패널 표시 반영 |
| `OverlaySpaceHost` | 패널 창 번호 → 전용 Space 소속 요청과 읽기 확인 |

프로세스당 입력 모니터와 overlay Space 호스트 하나 공유.
패널별로 창 예측·Space 예측·확인 유지·AX 조회 세대와 타이머 보유.[^orchestration][^lifecycle]

| 상태 | 의미와 전이 |
|---|---|
| `fullscreen` | 실제 전체 화면 확인으로 추가하며 일반 창 최종 판정으로 제거 |
| `fullscreenTransitionPending` | 예측 시작 시 추가하며 같은 세대 확정 시 `fullscreen`으로 교체 |
| `edgeAutoHide` | 자동 숨김의 별도 사유이며 전체 화면 예측 취소로 제거하지 않음 |
| `FullscreenSpaceHold` | 이미 확인한 전체 화면 숨김을 최종 판정까지 유지하는 기록이며 새 숨김 사유는 아님 |

숨김 사유가 하나라도 남으면 논리적으로 숨김.
확정·취소는 저장된 대기 세대와 요청 세대가 같을 때만 성공.
취소는 대기 사유만 제거하며 확인된 전체 화면·자동 숨김 사유 보존.
전체 화면 또는 예측 대기 중에는 가장자리 깨우기·유휴 숨김 타이머 시작 금지.[^visibility]

## 관측 시작과 결과 적용 순서

패널 시작과 배치 변경 뒤 화면 번호·Quartz 프레임을 이전 값과 비교.
화면이 바뀌면 이전 AX 조회·오버레이 감시·확인 유지·입력 예측을 취소하고 새 화면의 CG·Space 판정을 적용한 뒤 AX로 보완.
같은 좌표에 다른 물리 화면이 연결되어도 화면 번호 변경으로 다시 판정.[^coordinator][^visibility][^lifecycle]

1. Space 변경 알림에서 툴팁을 닫고 확인 유지 시작 여부 판단.
2. 해당 패널 화면의 CG 창 목록을 동기 조회하고 `space-cg` 결과 적용 시도.
3. CG 결과가 false이거나 적용 후 창 예측 기록이 없으면 비동기 AX 조회 시작.
4. Space 소속 복구 조건 확인.[^coordinator]

앱 활성화에서는 알림에 담긴 PID를 기록하고 확인 유지 시작 여부 판단.
기존 창 예측과 PID·화면이 다르면 예측 취소 후 해당 PID로 AX 조회.
초기 PID는 실행 중 앱 중 `isActive`인 앱에서 선택.
이미 `fullscreen`으로 숨긴 패널만 5초 주기·0.5초 허용 오차의 AX 재확인 대상.[^coordinator]

판정 적용의 우선순위는 다음과 같음.

1. Space 예측 진행 중이면 해당 예측의 확정·최종 부정 처리 우선.
2. 확인 유지 기록이 있으면 세대 일치와 최종 확인 여부 검사.
3. 창 예측 진행 중이면 요청 문맥이 맞는 true만 확정하며 false는 무시.
4. 위 제한이 없으면 true로 `fullscreen` 추가, false로 제거.
5. 적용된 true에서는 시작 메뉴·창 제목 툴팁 닫기.
6. 적용된 결과의 출처·판정·숨김 사유 기록 후 패널 표시 조정.[^coordinator]

## CG와 AX의 수집 계약

CG는 화면에 표시 중인 창 목록에서 바탕화면 요소와 자체 PID 제외.
목록 순서대로 계층 0·화면 교차·너비가 화면의 70% 초과·너비 80pt 이상·높이 40pt 이상·불투명도 0 초과인 첫 창 선택.
불투명도 조회값이 없으면 1로 처리.
선택 창의 x·y·너비·높이가 화면과 각각 8pt 미만 차이면 true이며, 후보가 없으면 false.
앞쪽 큰 일반 창을 건너뛰고 뒤쪽 전체 화면 창을 다시 찾는 방식은 아님.[^cg-probe][^coordinator]

AX는 대상 PID의 포커스 창 조회.
PID나 포커스 창이 없으면 `windowed` 반환.
앱·창 AX 메시지 제한 시간은 각각 0.5초이며 조회 전체의 단일 제한 시간은 아님.
역할·`AXFullScreen`·프레임을 읽고, AX 전체 화면이 아닐 때만 CG 창 번호와 계층 조회.
`AXFullScreen` 조회 실패는 false로 처리.[^coordinator]

대상 화면 프레임은 주 화면 기준 높이에서 AppKit의 위쪽 좌표를 뺀 CG 좌표로 변환.
창 프레임·버튼 프레임·CG 입력 위치 비교는 이 좌표계 사용.
포인터의 화면 선택은 `NSEvent.mouseLocation`과 AppKit 화면 프레임 사용.[^monitor][^coordinator][^intent]

각 비동기 전체 화면 조회는 `fullscreenProbeGeneration` 증가 후 그 값을 캡처.
응답 시 현재 조회 세대가 다르거나 권한 중단 상태이거나 패널 화면 프레임이 달라졌으면 판정 전체 폐기.
예측 시작·취소와 새로운 확인 유지 생성도 조회 세대를 증가시켜 앞선 조회 무효화.
조회 세대와 예측·확인 유지 세대는 서로 다른 검증값.[^coordinator]

## 전체 화면 분류

아래 표를 위에서부터 적용.[^classification]

| 관측 조건 | 결과 |
|---|---|
| 역할이 `AXWindow`가 아니거나 역할 조회 불가 | `windowed` |
| `AXFullScreen=true`, 프레임 없음 | `fullscreen` |
| `AXFullScreen=true`, 창 면적의 50% 이상이 대상 화면과 겹침 | `fullscreen` |
| `AXFullScreen=true`, 위 면적 조건 불충족 | `notOnThisScreen` |
| AX 전체 화면 아님, x·y·너비·높이 차이가 모두 8pt 미만, 알려진 계층이 0 미만 | `windowed` |
| AX 전체 화면 아님, 위 프레임 조건 충족, 계층이 0 이상 또는 조회 불가 | `fullscreen` |
| AX 전체 화면 아님, 프레임 조건 불충족, 창 면적의 50% 이상이 대상 화면과 겹침 | `windowed` |
| AX 전체 화면 아님, 프레임 존재, 위 면적 조건 불충족 | `notOnThisScreen` |
| AX 전체 화면 아님, 프레임 없음 | `windowed` |

면적 귀속은 창 면적이 양수이고 교차 영역이 비어 있지 않을 때만 성립.
기준은 화면 면적의 절반이 아닌 창 자체 면적의 절반.
실제 Split View의 반쪽 창은 AX 전체 화면 속성이 있으면 전체 화면으로 판정.
일반 데스크톱의 반쪽 분할 창은 전체 화면으로 판정하지 않음.
AX 전체 화면 속성은 계층 0 미만 조건보다 우선하지만 `AXWindow` 역할 조건보다 우선하지 않음.[^classification]

`notOnThisScreen`은 해당 패널 화면의 일반 데스크톱을 뜻하지 않음.
기본 동작은 패널 화면 UUID로 SkyLight의 현재 Space를 조회하여 `type == 4`이면 true, 그 외 false로 변환.
Space 정보를 읽지 못한 중간 조회는 상태 변경 없이 종료.
확인 유지 또는 Space 예측의 최종 조회에서만 정보 부재 시 해당 화면의 CG 결과로 마무리.
`DOCK_FULLSCREEN_SLS_VERDICT=0`에서는 이 보완 없이 `notOnThisScreen`을 false로 변환.[^coordinator][^switches]

## 입력용 포커스 창 캐시

창 예측 캐시는 판정용 AX 조회와 별도 관리.
활성 앱 변경 시 관찰 세대·캐시 세대 증가, 기존 캐시 삭제, 이전 AX 관찰 해제.
새 앱의 포커스 변경·창 생성 알림과 현재 창의 이동·크기 변경·소멸 알림 구독.
알림 등록·해제의 AX 호출은 전용 직렬 큐에서 수행하며 콜백은 메인 런루프에서 처리.[^monitor]

캐시 조회는 백그라운드에서 수행하며 앱·창·버튼의 AX 메시지 제한 시간 각각 0.1초와 각 속성 조회 `maxAttempts: 1` 사용.
`AXWindow` 역할·CG 창 번호·창 프레임·교차하는 화면·`AXFullScreenButton`·버튼 프레임 중 하나라도 없으면 캐시 없음.
창과 교차 면적이 가장 큰 화면을 캐시 화면으로 선택.
전체 화면 여부는 공통 분류기에 계층 미상으로 전달한 결과 사용.
버튼 활성 여부 조회 실패는 비활성으로 처리.[^monitor]

캐시에는 세대·PID·창 번호·버튼 프레임·창 프레임·화면 프레임·작업표시줄 화면 목록·전체 화면 여부·버튼 활성 여부 저장.
작업표시줄 화면 목록만 바뀌면 기존 캐시의 목록을 갱신하며 캐시 세대는 유지.[^monitor][^intent]

| 알림 | 캐시와 진행 중 창 예측 처리 |
|---|---|
| 활성 앱 변경 | 관찰·캐시 세대 증가와 캐시 삭제, 다른 PID의 창 예측 취소 |
| 포커스 창 변경 | 캐시 세대 증가와 삭제, 창 예측 취소 |
| 창 생성 | 캐시 세대 증가와 삭제, 이 알림만으로 창 예측 취소하지 않음 |
| 창 이동·크기 변경 | 캐시 세대 증가와 삭제, 새 조회 요청 |
| 창 소멸 | 캐시 세대 증가와 삭제, 대상 창 번호가 같거나 미상이면 창 예측 취소 |

각 AX 알림에서 캐시 갱신 요청.
동시에 하나의 조회만 진행하며 진행 중 추가 요청은 후속 조회 하나로 합침.
완료 토큰이 현재 활성 토큰과 다르면 무시.
완료 시 모니터 실행 중·관찰 세대 일치·캐시 세대 일치·활성 PID 일치를 모두 만족할 때만 결과 반영.
유효한 조회 실패는 캐시와 포커스 창 관찰 삭제.
후속 조회가 필요하면 완료된 요청의 PID가 아닌 현재 활성 PID로 다시 시작.[^monitor][^intent][^coordinator]

## 창 진입 입력과 전달

녹색 버튼·`Control-Command-F` 공통 조건은 캐시 존재·버튼 활성·아직 전체 화면 아님·캐시 화면에 작업표시줄 존재.
출력 요청은 입력 출처·캐시 세대·PID·포커스 창 번호·화면 프레임으로 구성.[^intent]

| 입력 | 추가 조건 |
|---|---|
| 녹색 버튼 | 왼쪽 버튼 누름 위치가 버튼 프레임 안이며 정규화한 수식키 없음 |
| `Control-Command-F` | 키 코드 3, 반복 입력 아님, 정규화한 수식키가 정확히 Control·Command |

창 진입의 수식키 집합은 Command·Control·Option·Shift·Fn·Help·NumericPad.
Caps Lock과 위 집합 밖 플래그는 무시.
따라서 Option 클릭·Fn 추가 단축키는 예측하지 않음.[^intent]

이벤트 탭은 별도 스레드의 세션 앞단에 설치하고 원래 이벤트를 그대로 반환.
탭 콜백에서는 AX·SkyLight 조회 없이 잠금으로 보호한 캐시 읽기.
창 진입과 방향키 예측은 메인 큐에 작업을 보내고 완료까지 최대 150ms 동기 대기.
150ms 시점에 아직 대기 중인 작업은 취소하여 늦은 숨김 실행 방지.
이미 실행 중인 작업은 취소하지 않으며 이벤트 스레드만 대기 종료.
완료·취소된 전달 작업의 재실행 금지.[^monitor][^intent]

메인 큐 수락 시 모니터 실행 중·활성 PID 일치·현재 캐시 존재를 확인.
요청의 캐시 세대·PID·창 번호·화면 프레임이 현재 캐시와 모두 같아야 전달.
요청은 모든 패널에 방송하되 각 패널에서 화면 프레임과 마지막 활성 PID 일치 여부를 다시 검사.[^monitor][^intent][^orchestration]

## 창 진입 예측 상태 전이

시작 조건은 예측 라우팅 활성·기존 창 예측 없음·요청 화면 일치·요청 PID 일치.
새 예측 세대와 조회 세대를 만들고 PID·창 번호·화면을 창 예측 기록에 저장.
대기 사유 추가 후 가장자리 타이머 취소, 드래그 취소, 시작 메뉴·툴팁 즉시 닫기.
해당 패널 묶음을 즉시 숨기고 논리적 숨김 알림 전달.[^coordinator]

true 판정은 예상 예측 세대·PID·화면이 기록과 일치해야 확정 가능.
추가로 그 PID가 현재 실제 활성 앱이고 패널 화면이 같아야 함.
대기 상태의 세대까지 일치하면 대기 사유를 `fullscreen`으로 바꾸고 창 예측 기록·제한 타이머 삭제.
진행 중 false 판정만으로는 창 예측 취소하지 않음.[^coordinator][^visibility]

1.2초 대기 타이머 만료 시 같은 세대의 창 예측 취소.
활성 PID 변경·포커스 창 변경·해당 창 소멸·패널 화면 변경·라우팅 해제도 취소 원인.
다른 창 번호의 소멸은 취소 원인이 아님.
취소 시 기록·타이머 삭제, 조회 세대 증가, 남은 숨김 사유에 따라 표시 재계산.[^coordinator]

## Space 배치와 이동 입력

Space 배치는 화면 배열 순서가 아닌 디스플레이 UUID로 화면과 연결.
각 화면에서 좌우 순서의 Space ID 배열·전체 화면 ID 집합·현재 Space ID 저장.
ID는 `ManagedSpaceID` 우선, 없으면 `id64` 사용.
작업표시줄 유무와 관계없이 모든 연결 화면에서 조회를 시도하고 UUID와 Space 배치를 읽은 화면만 저장.[^monitor]

모니터 시작·화면 변경·Space 변경에서 배치 갱신.
Space 변경에서는 쓸기 상태를 초기화하고 즉시 및 0.6초 후 배치를 다시 읽기.
자연스러운 스크롤 설정도 배치 갱신 시 읽으며 값 부재·잘못된 타입이면 켜기로 처리.
현재 Space가 전체 화면이거나 순서에 없거나 이동 방향에 이웃이 없으면 진입 예측 불가.
현재 Space가 일반 데스크톱이고 바로 이웃한 Space가 전체 화면일 때만 해당 방향 허용.[^monitor][^intent]

| 입력 | 화면 선택과 조건 |
|---|---|
| `Control-Left`·`Control-Right` | 반복 아님, 키 코드 123·124, 사용자 수식키가 Control만 존재 |
| 방향키 화면 선택 | 해당 방향의 전체 화면 이웃을 가진 화면만 후보이며 유일 후보 우선 |
| 방향키 복수 후보 | 포인터가 포함된 후보 우선이며 없으면 첫 후보 |
| 세 손가락 이상 가로 쓸기 | 포인터가 위치한 화면의 해당 방향 이웃 검사 |

방향키의 사용자 수식키는 Command·Control·Option·Shift·Help만 포함.
물리 방향키의 Fn·NumericPad 플래그는 무시.
방향키 판정은 포커스 창 AX 캐시와 독립이며 키 입력 처리에서 창 진입 단축키보다 먼저 수행.[^intent][^monitor]

전체 화면 Space가 이웃한 화면이 하나도 없으면 쓸기 이벤트를 메인 큐로 전달하지 않음.
후보가 있으면 이벤트를 복사하여 메인 큐에서 `NSEvent`로 변환 후 진행 중 터치의 정규화 좌표 평균 사용.
메인 큐 처리가 진행 중이면 추가 제스처 전달 합침.
터치 정보가 없는 샘플은 무시하며 손을 뗀 것으로 초기화하지 않음.
유효 샘플의 터치가 3개 미만이면 상태 초기화.
이전 유효 샘플로부터 0.4초 초과이면 상태 초기화 후 새 기준점 설정.
첫 유효 샘플은 기준점만 저장하고, 이후 가로 변화 절댓값이 0.05 초과이면서 세로 변화 절댓값보다 클 때 한 번만 방향 출력.
자연스러운 스크롤이 켜져 있으면 음수 가로 변화는 오른쪽 Space, 꺼져 있으면 왼쪽 Space.
한 묶음에서 방향 출력 후에는 방향이 바뀌어도 추가 출력 없음.[^monitor][^intent]

쓸기 방향 출력 시 포인터 화면의 이웃 조건이 닫혀 있으면 배치를 한 번 즉시 다시 읽고 재검사.
다시 읽어도 조건이 닫혀 있거나 화면을 찾지 못하면 요청 없음.
별도의 지연 재시도로 같은 쓸기 요청을 뒤늦게 보내지 않음.[^monitor]

모니터가 선택한 UUID의 패널을 우선 사용.
화면별 Space를 사용하고 해당 패널이 없으면 요청 처리 없음.
공유 Space에서만 포인터가 있는 패널, 그것도 없으면 첫 패널로 요청 전달.
패널이 하나도 없으면 요청 처리 없음.[^orchestration]

## Space 진입 예측 상태 전이

시작 조건은 라우팅 활성·창 예측 없음·Space 예측 없음·권한 중단 아님·확인된 `fullscreen` 없음.
새 예측·조회 세대와 대기 사유 생성 후 즉시 논리적 숨김 처리.
0.15초 페이드 완료에서는 전체 입력 세대와 권한 상태를 검사.
같은 입력 세대의 전체 화면 또는 전환 대기 상태이면 패널을 숨기며, 확정 과정에서 Space 예측 기록이 삭제됐어도 숨김 유지.
일반 표시 상태로 돌아왔으면 alpha만 복원하고 다른 숨김 이유가 남아 있으면 패널을 숨김.[^coordinator]

true 관측은 현재 Space 예측 세대와 대기 상태 세대가 같으면 즉시 확정.
확정 시 대기를 `fullscreen`으로 바꾸고 Space 예측 기록·제한·최종 확인 타이머 모두 삭제.
중간 false는 무시하며 `space-cg`에서 나온 false일 때만 0.12초 후 최종 판정 예약.
이미 예약된 최종 판정 타이머는 중복 생성하지 않음.[^coordinator]

최종 판정 시 세대가 다르면 종료.
CG가 true이면 즉시 확정하고, false이면 최종 표시를 붙인 AX 조회 수행.
최종 false에서 Space 예측을 취소한 뒤 확인 유지·일반 상태 적용 순서로 계속 진행.
Space 알림·확정이 없어도 2초 대기 타이머 만료 시 같은 세대 예측 취소.
취소는 기록·두 타이머 삭제와 조회 세대 증가 후 남은 숨김 사유를 재계산하는 동작.[^coordinator]

Space 예측 진입은 창 예측의 부재를 검사.
창 예측이 시작되면 이전 Space 예측 기록과 타이머를 먼저 취소한 뒤 새 입력·대기 세대를 설정.
확정·취소에는 현재 대기 세대 일치가 필요.
창 예측의 PID·포커스 변경 취소 규칙을 Space 예측에 그대로 적용하지 않음.[^coordinator][^visibility]

## 전체 화면 확인 유지와 종료

확인 유지는 `fullscreen` 사유가 있고 창 예측과 Space 예측이 모두 없을 때만 시작.
전체 화면에서 나갈 것이라는 입력 추정만으로 패널을 미리 표시하지 않음.[^visibility][^coordinator]

| 시작 신호 | 최종 확인 예약까지의 대기 |
|---|---|
| Space 변경 | 0.12초 |
| 앱 활성화 | 0.5초 |

이미 유지 중이며 PID·화면이 같으면 기존 유지 세대 재사용.
PID·화면이 다르면 새 유지 세대와 조회 세대 생성.
두 경우 모두 기존 유지 타이머를 취소하고 이번 신호의 대기 시간으로 다시 예약.[^coordinator]

| 예상 유지 세대와 현재 상태 | 처리 |
|---|---|
| 현재 유지 없음, 예상 세대 없음 | 일반 판정 적용 |
| 현재 유지 없음, 예상 세대 존재 | 오래된 결과로 폐기 |
| 현재 유지 있음, 예상 세대 다름 또는 없음 | 오래된 결과로 폐기 |
| 세대 일치, 일반 중간 판정 | true·false 모두 보류 |
| 세대 일치, 최종 판정 | 유지 기록·타이머 삭제 후 true·false 적용 |

최종 타이머에서 PID·화면이 바뀌었으면 유지 기록을 끝내고 최신 PID로 새 AX 조회.
문맥이 같으면 CG 결과를 진단 출처에만 남기고 항상 최종 AX 조회 수행.
이 경로에서는 CG가 true여도 그 값만으로 유지 단계를 끝내지 않음.
유지 타이머가 끝난 뒤 주기 확인이나 오버레이 종료 감시가 같은 세대의 AX 조회를 대체하면 최신 조회가 최종 판정을 담당.
0.12초·0.5초는 조회 시작 전 대기이며 AX 완료나 작업표시줄 복귀의 총시간 상한이 아님.
확인 유지에는 별도의 전체 만료 타이머가 없음.[^visibility][^coordinator]

## 화면 크기 오버레이의 종료 감시

AX 전체 화면 속성 없이 프레임 일치로 `fullscreen`이 된 경우에만 CG 창 번호를 감시 후보로 반환.
판정 처리 후 후보 번호가 있고 현재 `fullscreen` 사유가 남아 있으면 감시 시작.
같은 창을 이미 감시 중이면 타이머 재생성 없음.
다른 후보 또는 후보 없는 AX 결과는 기존 감시를 교체하거나 종료.[^coordinator]

0.25초마다 대상 창 하나의 CG 존재·화면 표시 여부·프레임 조회.
창 소멸·표시 안 됨·프레임 조회 실패 또는 x·y·너비·높이 중 하나가 화면과 8pt 이상 차이면 감시 종료 후 AX 재확인.
조건 충족만으로 패널을 직접 표시하지 않음.
확인된 전체 화면 사유가 없거나 패널 화면을 찾지 못해도 감시 종료.
이 감시를 끄면 일반 알림과 5초 재확인 경로 사용.[^coordinator][^visibility]

## 전용 overlay Space

호스트 생성에는 실행 환경 허용과 SkyLight의 생성·파괴·높이 지정·표시·숨김·창 이동·소속 조회 심벌이 모두 필요.
심벌 부재 또는 `DOCK_OVERLAY_SPACE=0`이면 호스트 없음.
호스트가 없어도 일반 패널의 모든 Space 참여 속성으로 동작.[^overlay-host][^panel-behavior]

실제 Space는 처음 유효한 창 번호를 고정할 때 지연 생성.
생성 인수는 type 1이며 반환 ID가 0이면 실패.
생성 후 절대 높이 0 설정과 표시 요청을 보내고 ID 보관.
고정 대상은 양수 창 번호만 사용하며 대상이 비면 false 반환.[^overlay-host]

각 창의 소속을 selector `0xF`로 읽어 호스트 Space 포함 여부 확인.
이미 포함된 창은 이동하지 않음.
빠진 창만 `SLSSpaceAddWindowsAndRemoveFromSpaces`와 selector `0x7`로 기존 Space에서 제거하며 호스트로 이동 요청.
이동 API 반환값을 성공 기준으로 쓰지 않고 이동 대상의 소속을 다시 읽어 확인.
생성 전·유효하지 않은 창 번호·조회 실패는 고정되지 않은 것으로 처리.[^overlay-host]

상주 대상은 화면별 작업표시줄 본체.
시작 메뉴·툴팁·창 미리보기도 표시할 때 같은 Space에 고정 요청.
이미 표시 중인 미리보기의 이미지 갱신에는 고정 요청 생략.
권한 중단 중에는 패널 고정 요청 없음.
패널 고정 실패는 로그에 기록.
내부 드래그는 별도의 운반 창을 만들지 않음.[^spaces][^lifecycle][^orchestration]

앱 종료 시 호스트 Space 숨김·파괴 요청 후 저장 ID 삭제.
호스트 ID와 창 소속 조회 결과는 사용자 설정으로 저장하지 않음.[^overlay-host][^termination]

## 일반 데스크톱 Space 소속 복구

복구 대상은 상주 패널 중 overlay Space 고정 읽기 확인이 false인 패널.
시작 메뉴·툴팁·창 미리보기는 이 복구 대상에 포함하지 않음.
복구 스위치가 꺼졌거나 권한 중단 중이면 종료.
처음 들어온 복구 요청은 이미 복구 중이면 중복 실행하지 않음.[^spaces][^lifecycle]

1. 패널 화면 UUID로 Space 배치를 읽고 전체 화면 Space를 제외한 일반 데스크톱 ID 수집.
2. 각 후보 창의 selector `0x7` 소속 조회.
3. 데스크톱이 둘 이상일 때 기대 ID에서 실제 소속을 뺀 누락 목록 계산.
4. 누락이 있는 패널만 `collectionBehavior=[]`로 설정.
5. 다음 메인 큐 실행에서 표준 참여 속성으로 복원.
6. 복원 후 0.12초 대기하여 같은 복구 절차로 다시 읽기.[^spaces][^visibility][^monitor]

표준 속성은 `canJoinAllSpaces`·`stationary`·`ignoresCycle`·`fullScreenAuxiliary`.
배치나 소속을 읽지 못한 경우는 누락으로 단정하지 않음.
일반 데스크톱이 0개·1개면 항상 누락 없음.
전체 화면 Space에 추가로 속한 사실은 복구 사유가 아님.[^panel-behavior][^visibility][^spaces]

한 복구 과정의 속성 비우기·복원 쓰기는 최대 세 번.
세 번 후에도 누락되면 오류 로그와 함께 진행 상태 해제.
이후 별도의 복구 요청에서 새 복구 과정 시작 가능.
누락이 없거나 후보가 없거나 배치 조회 불가인 경우에도 진행 상태 해제.[^spaces][^coordinator]

## 설정·실패·해제 경계

`fullscreenIntentEnabled` 기본값은 켜기이며 변경값을 `io.github.kimchanhyung98.taskbar.fullscreenIntentEnabled`에 저장.
실제 입력 모니터 활성은 저장 설정 켜기·`DOCK_FULLSCREEN_INTENT`가 `0`이 아님·권한 중단 아님을 모두 요구.
`DOCK_SPACE_INTENT=0`은 방향키·쓸기 예측만 차단.
다른 기존 스위치는 `DOCK_FULLSCREEN_SLS_VERDICT`, `DOCK_OVERLAY_WINDOW_WATCH`, `DOCK_SPACE_MEMBERSHIP_REPAIR`, `DOCK_OVERLAY_SPACE`이며 각각 `0`에서 해당 경로 비활성.[^settings][^switches][^orchestration]

포커스 캐시·Space 배치·세대·타이머·탭 복구 이력·overlay Space ID는 메모리에만 보관.
환경 스위치는 저장 설정을 변경하지 않음.
설정 해제 시 모니터 중지·제거와 패널의 진행 중 입력 예측 취소.
권한 중단 시 같은 정리 후 패널 해체와 유지·오버레이 감시 타이머 해제.[^monitor][^orchestration][^lifecycle]

모니터 중지는 관찰·캐시 세대 증가, 갱신 병합 상태 초기화, 캐시·배치 삭제, 알림·AX 관찰·탭 해제 순서.
기존 조회 완료는 세대·실행 상태 검사로 캐시에 다시 반영하지 않음.
중지 뒤 도착한 앱 활성화 알림도 실행 상태 검사에서 종료하여 AX 감시를 다시 만들지 않음.
비동기 AX 등록·해제는 같은 직렬 큐에서 대상 관찰자·요소·콜백 포인터를 함께 전달.
탭 종료 대기는 최대 1초.[^monitor][^intent]

탭 생성 실패는 오류 로그 후 입력 관찰 미시작 상태.
사용자 입력으로 비활성화된 탭은 같은 인스턴스에서 재활성화하지 않음.
타임아웃에 의한 탭 비활성은 단조 시간 기준 최근 60초 이력을 검사.
60초를 초과한 이력만 제거하고 남은 이력이 세 번 미만이면 재활성화.
네 번째 비활성에서는 같은 탭 인스턴스를 중단 상태로 고정하며 시간 경과만으로 재활성화하지 않음.
종료 상태가 이미 설정된 탭도 복구 경로에서 제외.
이 경우에도 일반 전체 화면 관측 경로는 유지.[^monitor][^intent][^coordinator]

타이머의 1.2초·2초 값은 예약 대기 시간이며 메인 큐 지연까지 포함한 엄격한 실행 상한은 아님.[^coordinator]
권한 안내는 [권한](/docs/system/permissions.md), 설정 위치는 [설정과 메뉴 막대](/docs/system/settings.md), 출처별 관측은 [진단](/docs/system/diagnostics.md) 참조.

## 회귀 테스트의 입력과 기대 결과

다음은 관련 단위 테스트가 고정하는 계약.[^tests]

| 입력·상태 | 기대 결과 |
|---|---|
| 화면 크기의 `AXScrollArea` 또는 역할 없음 | AX 전체 화면 속성 여부와 무관하게 전체 화면 아님 |
| AX 전체 화면 반쪽 창·대상 화면에 창 면적 절반 이상 | 전체 화면이며 일반 데스크톱 반쪽 창은 전체 화면 아님 |
| AX 전체 화면 아님·화면 크기·계층 -1 | 일반 창이며 계층 미상·양수이면 전체 화면 |
| 감시 창 소멸·표시 안 됨·프레임 없음 | 재판정 필요이며 화면을 덮은 작은 오차는 감시 유지 |
| 녹색 버튼에 Caps Lock·비수식 플래그만 추가 | 요청 허용이며 Option·Fn·NumericPad 추가는 거부 |
| `Control-Command-F` 반복·다른 키·추가 수식키 | 요청 없음 |
| 진행 중 캐시 갱신에 추가 요청 두 번 | 현재 조회 뒤 후속 조회 하나이며 앞선 토큰 재완료 무시 |
| 관찰 세대·활성 PID가 바뀐 조회 완료 | 기존 캐시로 교체하지 않음 |
| 전달 작업을 대기 중 취소 | 늦은 실행 불가이며 실행 중인 작업의 취소는 실패 |
| 사용자 입력에 의한 탭 비활성 후 65초에 타임아웃 | 처음부터 재활성화하지 않으며 나중에도 중단 유지 |
| 타임아웃에 의한 탭 비활성 시각 0·1·2·3초 | 처음 세 번 재활성화, 네 번째 중단, 64초에도 중단 유지 |
| 타임아웃에 의한 탭 비활성 시각 0·1·61·62초 | 오래된 이력 제거로 네 번 모두 재활성화 가능 |
| Space 순서 `[1,2,3,4]`, 전체 화면 3, 현재 2 | 오른쪽만 허용이며 현재가 3이면 양쪽 불허 |
| 3터치 x 변화 -0.2·y 변화 0 | 자연스러운 스크롤 켜기에서 오른쪽, 끄기에서 왼쪽 |
| 3터치 가로 0.055·세로 0.267 변화 | 세로 이동 우세로 요청 없음 |
| 같은 쓸기 묶음에서 방향 출력 후 추가 이동 | 추가 요청 없음 |
| 대기 세대 7에 세대 6 취소 | 상태 유지이며 세대 7 확정 시 대기가 전체 화면으로 교체 |
| 자동 숨김과 대기 세대 8이 함께 존재한 상태의 세대 8 취소 | 자동 숨김 보존과 패널 숨김 유지 |
| 확인된 전체 화면·입력 예측 없음 | 확인 유지 시작 가능이며 입력 예측 존재 시 시작 불가 |
| 유지 세대 일치·중간 true 또는 false | 모두 보류하며 최종 판정만 적용 |
| 이미 종료된 유지 세대 또는 다른 유지 세대의 최종 결과 | 오래된 결과로 폐기 |
| 기대 데스크톱 `[1,3,1020]`, 실제 소속 `[1]` | 누락 `[3,1020]`이며 데스크톱이 하나면 누락 없음 |
| 복구 횟수 0·2·3 | 각각 재시도 허용·허용·불허 |

이 테스트는 순수 판정·상태 전이를 검증하며 실제 SkyLight 호출 성공이나 물리 입력의 전환 시점을 보증하지 않음.
이벤트 탭·다중 화면 전환·Space 소속의 실제 동작은 [실행 검증](/docs/development/verification.md) 대상.

[^coordinator]: [PanelCoordinator+Fullscreen](/App/Entry/PanelCoordinator+Fullscreen.swift).
[^lifecycle]: [PanelCoordinator](/App/Entry/PanelCoordinator.swift).
[^classification]: [FullscreenWindowClassifier](/Platform/CoreGraphics/FullscreenWindowClassifier.swift).
[^cg-probe]: [WindowLiftCGWindowProbe](/Platform/CoreGraphics/WindowLiftCGWindowProbe.swift).
[^intent]: [FullscreenIntentDecision](/Platform/CoreGraphics/FullscreenIntentDecision.swift).
[^monitor]: [FullscreenIntentMonitor](/Platform/CoreGraphics/FullscreenIntentMonitor.swift).
[^visibility]: [PanelVisibilityState](/App/Composition/PanelVisibilityState.swift).
[^orchestration]: [TaskbarScreenOrchestrator](/App/Entry/TaskbarScreenOrchestrator.swift).
[^settings]: [AppSettingsStore](/App/Composition/AppSettingsStore.swift).
[^switches]: [DebugSwitch](/Core/Support/DebugSwitch.swift).
[^spaces]: [PanelCoordinator+Spaces](/App/Entry/PanelCoordinator+Spaces.swift), [시작 메뉴](/App/Entry/PanelCoordinator+StartMenu.swift), [툴팁](/App/Entry/PanelCoordinator+Tooltip.swift), [창 미리보기](/App/Entry/PanelCoordinator+WindowPreview.swift).
[^overlay-host]: [OverlaySpaceHost](/Platform/CoreGraphics/OverlaySpaceHost.swift).
[^panel-behavior]: [NonConstrainingPanel](/App/Entry/NonConstrainingPanel.swift).
[^termination]: [AppDelegate](/App/Entry/AppDelegate.swift).
[^tests]: [FullscreenClassificationTests](/Tests/Unit/FullscreenClassificationTests.swift), [FullscreenIntentDecisionTests](/Tests/Unit/FullscreenIntentDecisionTests.swift), [PanelVisibilityStateTests](/Tests/Unit/PanelVisibilityStateTests.swift), [AppSettingsStoreTests](/Tests/Unit/AppSettingsStoreTests.swift).
