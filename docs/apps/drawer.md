---
type: Reference
title: 서랍
description: 서랍 표시·순서·드롭·닫기 및 앱 실행 대상·대기 세션의 판정 계약.
tags: [apps, drawer, drag]
sources:
  - id: drawer-view
    resource: taskbar 저장소의 App/Scenes/DrawerView.swift 및 App/Entry/PanelCoordinator+Drawer.swift
    title: 서랍 표시와 조정
  - id: drawer-storage
    resource: taskbar 저장소의 App/Composition/DrawerStore.swift 및 App/Composition/DrawerOrderStore.swift
    title: 서랍 소속과 순서 저장
  - id: external-drop
    resource: taskbar 저장소의 Core/Support/DrawerAppDrop.swift 및 App/Entry/PanelCoordinator+PanelSetup.swift 및 App/Scenes/DrawerAppDropReceiver.swift
    title: 외부 앱의 서랍 드롭
  - id: click-away
    resource: taskbar 저장소의 Core/Support/DrawerClickAway.swift
    title: 서랍 밖 클릭 판단
  - id: launcher
    resource: taskbar 저장소의 App/Scenes/LauncherChip.swift
    title: 실행 아이콘의 기본 동작과 메뉴
  - id: launch-state
    resource: taskbar 저장소의 App/Composition/AppLaunchController.swift 및 App/Composition/AppComposition.swift 및 Core/Support/LaunchGateDecision.swift
    title: 실행 세션의 대기와 종료
  - id: launch-target
    resource: taskbar 저장소의 App/Composition/AppLaunchController.swift 및 Core/Support/AppLaunchTargetDecision.swift 및 Tests/Unit/AppLaunchTargetDecisionTests.swift
    title: 실행할 앱 번들 선택과 OS 열기 설정
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/DrawerOrderStoreTests.swift 및 DrawerAppDropTests.swift 및 DrawerClickAwayTests.swift 및 LaunchGateDecisionTests.swift
    title: 서랍 순서·드롭·클릭·실행 대기 회귀 테스트
---

# 서랍

작업표시줄에서 꺼내 둔 앱을 앱별 아이콘 하나로 표시하는 영역.[^drawer-view]
실행 중인 앱과 앱 보존을 켠 앱을 같은 순서에 배치하며, 실행 상태가 바뀌어도 그룹을 나누거나 재정렬하지 않음.[^drawer-view][^drawer-storage]
표시 자격과 보존 상태 변경은 [앱 보존과 배치](/docs/apps/membership.md)의 공통 규칙 적용.

## 표시와 열기

서랍은 저장한 소속 전체에서 표시 순서를 먼저 계산한 뒤, 실행 중이거나 보존한 앱만 표시.[^drawer-view]
종료되어 숨겨진 앱도 저장된 소속과 상대 순서를 유지.[^drawer-storage]
서랍 표시와 드래그에 사용하는 단위는 창 ID가 아닌 앱 번들 ID.[^drawer-view][^drawer-storage]

서랍 버튼을 통한 열기·닫기와 드래그 중 자동 열기는 `PanelCoordinator`에서 조정.[^drawer-view]
패널 수명·0.4초 드래그 자동 열기·다른 화면과의 소유 관계는 [패널과 팝업](/docs/taskbar/panels.md) 참조.
다른 화면으로 이어지는 작업표시줄 배치는 [화면 배치](/docs/windows/displays.md) 참조.

화면 계산은 서랍 소속 전체 → 저장 순서 → 실행·보존 표시 자격 → 외부 드래그 미리보기 순서.[^drawer-view]
실행·숨김 집합은 [앱 실행 상태](/docs/apps/membership.md#실행숨김-상태의-원본)의 프로세스 투영 사용.
서랍 창이 닫혀도 뷰가 남을 수 있으므로 드래그 전환·정렬·클릭 콜백은 해당 서랍이 열렸는지 먼저 검사.[^drawer-view]
다른 화면의 열린 서랍을 닫힌 서랍의 오래된 좌표로 변경하지 않도록 하는 조건.[^drawer-view]

## 앱 실행과 닫기

실행 아이콘의 클릭 표와 Finder 예외는 [앱 보존과 배치](/docs/apps/membership.md) 참조.
서랍은 실행 아이콘이 어떤 동작을 수행했는지에 따라 닫기 여부 결정.[^launcher][^drawer-view]

| 동작 | 서랍 처리 |
|---|---|
| 왼쪽 클릭으로 앱 실행 | 닫기 요청 |
| 왼쪽 클릭으로 전면이 아닌 앱 열기 | 닫기 요청 |
| 왼쪽 클릭으로 전면 앱 숨기기 | 열린 상태 유지 |
| 오른쪽 메뉴의 열기 | 닫기 요청 없이 앱 실행 |
| 서랍 내부 클릭 | 위치만으로는 닫지 않음 |

메뉴의 열기는 기본 클릭에서 사용하는 닫기 콜백을 호출하지 않음.[^launcher]
창 목록과 표시·숨기기·종료 메뉴는 현재 아이콘의 실행 표시 상태에 맞춰 구성.[^launcher]

## 실행 중 표시

앱 프로세스가 나타났다는 사실만으로 서랍에서 시작한 실행을 완료 처리하지 않음.[^drawer-view][^launch-state]
실행 세션이 남아 있고 실제 창을 아직 확인하지 못했으면 실행 대기 상태 유지.[^drawer-view]
실행 대기 중에는 같은 아이콘의 중복 클릭 차단.[^launcher]

실행 세션의 해제 조건은 다음 우선순위 적용.[^launch-state]

1. 앱 열기 요청의 명시적 실패.
2. 세션 시작 시점에 없던 실제 창의 등장.
3. 실행 프로세스 종료 또는 프로세스 세대 불일치이며 다른 일반 앱 프로세스가 없는 상태.
4. 최소 1.5초 경과 후 실행 완료가 확인된 창 없는 앱이며 다른 일반 앱 프로세스가 없는 상태.
5. 20초 대기 시간 초과.

창 없는 앱 판단은 `.accessory`, 또는 창 없음 선언을 가진 `.prohibited` 프로세스에 적용.[^launch-state]
이미 실행 완료된 해당 유형의 앱은 새 대기 세션 없이 다시 열기 요청만 전송.[^launch-state]
시간 초과는 대기 상태 해제이며 새 창 생성 성공을 뜻하지 않음.[^launch-state]
실제 창 식별은 [창 추적](/docs/windows/tracking.md)의 스냅샷 사용.

서랍 아이콘의 실제 창 보유 집합은 현재 스냅샷의 앱 단위 대체 카드를 제외한 카드에서 계산.[^drawer-view]
`실행 대기 표시 = 런치 세션 있음 ∧ 현재 실제 창 없음`.[^drawer-view]
`실행 중 표시 = 일반 앱 프로세스 실행 중 ∧ 실행 대기 표시 아님`.[^drawer-view]
따라서 기존 실제 창이 있으면 새 창 대기 세션이 남아 있어도 실행 중 표시 가능.[^drawer-view]

### 실행할 앱 번들 선택

일반 실행 요청의 입력은 번들 ID, LaunchServices의 선호 URL과 전체 후보 URL, 각 후보의 창 없음 선언.[^launch-target][^launch-state]
빈 번들 ID이거나 후보 URL을 얻지 못하면 요청 거부·경고 로그 기록.[^launch-state]
아이콘은 요청을 수락한 경우에만 왼쪽 클릭의 서랍 닫기 콜백 호출.[^launcher]

공유 실행 컨트롤러에 설치 경로를 명시하면 해당 경로의 현재 `CFBundleIdentifier`가 요청과 일치해야 수락.[^launch-target]
일치하면 그 경로를 사용하고, 메타데이터가 없거나 ID가 다르면 시스템 후보로 대체하지 않고 거부.[^launch-target]
현재 서랍과 고정 아이콘은 경로를 지정하지 않으므로 아래 LaunchServices 선택 규칙 적용.[^launch-state]

1. 전체 후보 뒤에 선호 후보를 추가하고 정규 경로 기준으로 첫 등장만 유지.
2. 선호 후보가 다른 `.app` 내부에 없고 창 없음 선언도 없으면 선호 후보 선택.
3. 그렇지 않으면 같은 조건을 갖춘 첫 전체 후보 선택.
4. 조건에 맞는 후보가 없으면 선호 후보, 그것도 없으면 첫 후보 선택.

정규 경로는 파일 URL 표준화, 심볼릭 링크 해석, 재표준화 순서로 계산.[^launch-target]
상위 경로 구성 요소의 확장자가 대소문자 구분 없이 `app`이면 내부 앱으로 판정.[^launch-target]
창 없음 선언은 `LSUIElement` 또는 `LSBackgroundOnly`가 참인 경우.[^launch-state]
참 값은 Bool·NSNumber의 참, 문자열의 대소문자 무관 `1`·`true`·`yes` 허용.[^launch-state]
두 실행 경로 모두 창 없음 선언을 현재 디스크 메타데이터에서 읽으며 기존 `Bundle` 캐시에 의존하지 않음.[^launch-target]
설치 경로를 명시한 경우에만 같은 메타데이터의 번들 ID를 요청과 대조. LaunchServices 후보에서는 번들 ID를 다시 검증하지 않음.[^launch-target]
일반 실행에는 `createsNewApplicationInstance = false`, `allowsRunningApplicationSubstitution = false` 설정.[^launch-target]
독립된 새 인스턴스 생성을 요청하지 않으며 선택한 앱 URL 대신 다른 실행 앱으로 대체하는 동작도 허용하지 않음.[^launch-target]

### 런치 세션과 재확인

실행 세션은 번들 ID별 최대 하나이며 토큰으로 구분.[^launch-state]
세션 시작에는 단조 시계 시각, 기존 실제 창 식별 집합, 창 없음 선언 저장.[^launch-state]
실제 창 식별은 카드 ID·PID·프로세스 시작 초·마이크로초 조합.[^launch-state]
창의 프로세스 생존과 시작 시각을 확인할 수 없는 항목은 기준선에서 제외.[^launch-state]
중복 시작은 세션 생성 함수와 OS 실행 요청을 호출하지 않고 거부.[^launch-state]

OS 완료 콜백에는 반환된 앱·프로세스 세대·명시적 오류 여부 기록.[^launch-state]
이후 즉시 판정하고, 시작 후 1.5·3·5초와 20초에도 재확인.[^launch-state]
새 창 스냅샷을 받을 때도 현재 세션 전체 재확인.[^launch-state]
새 실제 창은 `현재 식별 집합 - 시작 기준선`이 비어 있지 않은 경우.[^launch-state]
창을 제공하는 프로세스가 OS 완료 콜백의 프로세스와 다르더라도 같은 번들 ID의 새 실제 창이면 인정.[^launch-state]

| 관측 | 기대 결과 |
|---|---|
| OS 열기 오류와 새 창이 동시에 존재 | 오류 해제 우선 |
| 시작 전부터 있던 창만 존재 | 새 창 조건 불충족 |
| 완료 콜백의 앱이 없고 오류도 없음 | 다른 해제 조건 또는 20초까지 대기 |
| 반환 프로세스가 사라졌으나 같은 앱의 다른 일반 프로세스 존재 | 종료 조건으로 해제하지 않음 |
| 일반 앱·미확인 정책·창 없음 선언 없는 prohibited | 정책만으로 해제하지 않음 |
| 정확히 1.5초·완료된 accessory·현재 세대·다른 일반 프로세스 없음 | 창 없이 대기 해제 |
| 앞 조건이 없고 정확히 20초 경과 | 시간 제한으로 해제 |

실행 세대는 생존 여부와 시작 시각까지 일치해야 현재 세대로 인정.[^launch-state]
같은 번들 ID의 다른 `.regular` 프로세스가 살아 있으면 비일반 프로세스만 보고 실행 완료 처리하지 않음.[^launch-state]
세션 해제 시 해당 재확인·시간 제한 작업을 취소하고 실행 대기 집합 갱신.[^launch-state]
뒤늦은 콜백의 토큰이 현재 세션과 다르면 상태 변경 없이 무시.[^launch-state]
런타임 정지 시 모든 세션과 예약 작업 제거.[^launch-state]
`AppRuntime`은 스냅샷 조회와 실행 대기 집합 게시를 연결하고, `AppLaunchController`가 세션·콜백·예약 작업의 수명을 소유.[^launch-state]
실패·프로세스 종료·시간 제한에 따른 해제는 실행 대기 종료이며 OS에서 새 창이 생성되었다는 보장은 아님.[^launch-state]

이미 실행 완료된 비일반 앱의 다시 열기는 세션 없이 같은 URL에 OS 열기 요청만 전송.[^launch-state]
이 예외는 살아 있는 `.accessory`, 또는 창 없음 선언을 가진 `.prohibited` 프로세스에 한정.[^launch-state]
해당 경로는 완료 콜백을 받지 않으며 수락 반환이 앱의 후속 반응을 증명하지 않음.[^launch-state]

## 서랍으로 드래그

작업표시줄의 앱을 서랍에 놓으면 해당 앱을 서랍으로 배치.[^drawer-view]
완료 시 앱 보존 활성화 규칙은 [앱 보존과 배치](/docs/apps/membership.md) 참조.
서랍에서 작업표시줄로 꺼내는 동작과 앱 단위 카드 묶음의 위치는 [순서와 드래그](/docs/taskbar/ordering.md) 참조.

Finder 등 외부에서 앱 번들을 드롭할 때 다음 규칙 적용.[^external-drop]

| 위치 | 서랍 내 위치 |
|---|---|
| 서랍 버튼 | 맨 앞 |
| 열린 서랍의 앱 왼쪽 절반 | 해당 앱 앞 |
| 열린 서랍의 앱 오른쪽 절반 | 해당 앱 뒤 |
| 열린 서랍의 빈 공간 | 맨 뒤 |

- 여러 앱을 함께 넣으면 드래그 순서를 유지한 한 묶음으로 삽입.[^external-drop]
- 이미 있는 앱은 중복 등록하지 않고 새 위치로 이동.[^external-drop]
- 기준 앱이 더 이상 서랍에 없으면 맨 뒤로 삽입.[^external-drop]
- 외부 앱을 넣을 때 앱 보존도 활성화.[^external-drop]
- 일반 파일은 앱 서랍에 넣지 않음.[^external-drop]
- 외부 드래그의 미리보기만으로 서랍 소속이나 저장 순서를 변경하지 않음.[^external-drop]

### 외부 앱 드롭의 입력과 순서

외부 드롭은 활성 드래그 세션이며 대상 영역에 진입한 상태에서만 수락.[^external-drop]
파일 URL 중 휴지통 안의 항목을 먼저 제외하고 앱 번들로 해석 가능한 항목만 전달.[^external-drop]
앱·별칭·심볼릭 링크 판별은 [외부 앱 드롭](/docs/taskbar/ordering.md#finder에서-앱-고정)의 공통 입력 규칙 적용.
앱이 하나도 남지 않으면 드롭 실패 반환.[^external-drop]
번들 ID를 읽지 못한 앱은 최종 소속 추가에서 제외.[^external-drop]
일반 파일이 섞여 있어도 앱으로 해석한 항목만 서랍 처리 대상으로 사용.[^external-drop]

서랍 버튼 드롭 범위는 표시 내용에서 사방 8pt 확장.[^external-drop]
열린 서랍의 기준 셀은 현재 표시 순서대로 검색한 첫 포함 프레임.[^external-drop]
포인터 X가 중심과 같으면 앞쪽, 더 크면 뒤쪽 선택.[^external-drop]
삽입 배열은 드롭한 ID의 빈 값·중복 제거 → 기존 배열에서 그 ID 제거 → 새 묶음 삽입 순서.[^external-drop]
예: 기존 `[A, B, C]`에 `[B, D, B]`를 A 앞에 넣으면 `[B, D, A, C]` 결과.[^external-drop]

미리보기 중 다른 셀에 진입하면 새 위치 선택.[^external-drop]
이미 열린 삽입 공간이나 어떤 셀에도 속하지 않는 위치에서는 현재 미리보기 위치 유지.[^external-drop]
최초 진입에 미리보기 위치가 없으면 끝을 사용하되, 드래그한 앱 자신의 셀이면 다음 다른 셀 앞 사용.[^external-drop]
드롭 완료 시 표시 순서를 먼저 저장하고 그 뒤 서랍 소속·보존을 추가.[^external-drop]
URL만 받은 경로의 번들 정보 읽기는 작업 큐에서 수행하고, 미리보기에서 이미 얻은 ID는 재조회 없이 사용.[^external-drop]

## 서랍 밖 클릭

서랍을 닫는 위치 판정은 실제 표시 영역을 기준으로 수행.[^click-away]

| 클릭 위치 | 처리 |
|---|---|
| 서랍 내부 | 유지 |
| 서랍 버튼의 일반 클릭 | 버튼 자체의 열기·닫기 처리에 위임 |
| 작업표시줄의 일반 누름 | 버튼을 놓을 때까지 대기 |
| 서랍 밖의 오른쪽 클릭 또는 Control 클릭 | 즉시 닫기 |
| 바탕화면 등 나머지 영역 | 즉시 닫기 |

작업표시줄에서 시작한 일반 클릭은 이동이 드래그 기준인 8pt 미만일 때 놓는 시점에 서랍 닫기.[^click-away]
한 번이라도 해당 이동 기준에 도달하면 원래 위치로 돌아와 놓아도 클릭으로 처리하지 않음.[^click-away]
따라서 작업표시줄의 앱을 열린 서랍으로 끌어오는 동작은 누르는 순간 서랍을 닫지 않음.[^click-away]

판정 우선순위는 서랍 내부, 보조 클릭, 서랍 버튼, 작업표시줄 일반 누름, 나머지 위치.[^click-away]
서랍 내부의 오른쪽 클릭은 첫 조건에 따라 유지.[^click-away]
작업표시줄 일반 누름은 시작점을 저장하고, 유클리드 이동 거리가 8pt 이상이면 저장점 제거.[^click-away]
해제 시 저장점이 남아 있고 거리도 8pt 미만인 경우만 닫기.[^click-away]
해제 후에는 결과와 무관하게 저장점 삭제.[^click-away]

## 저장과 구성 요소

서랍 소속은 `drawerBundleIDs`, 표시 순서는 `drawerDisplayOrder`에 별도 저장.[^drawer-storage]
순서는 현재 보이는 앱만이 아니라 저장된 소속 전체를 기준으로 유지.[^drawer-storage]
소속에서 제거된 앱은 순서 동기화 때 제외하고 새 소속은 기본적으로 끝에 추가.[^drawer-storage]
앱 재실행과 시스템 재시작 후에도 같은 번들 ID의 순서 사용.[^drawer-storage]

이전 `launchFavoriteBundleIDs`가 있으면 중복 없이 서랍 소속으로 합치고 이전 키 제거.[^drawer-storage]
이 호환 처리는 앱 보존 저장의 이전 키 유지 규칙과 별개.[^drawer-storage]
설정 저장 위치와 저장 책임은 [로컬 저장](/docs/system/storage.md) 참조.

서랍 소속의 기존 배열은 로드 시 일괄 공백 정리하지 않으며 표시 투영에서 빈 값과 중복 방어.[^drawer-storage]
이전 즐겨찾기 목록은 비어 있어도 이관 키를 제거하고, 비어 있지 않은 새 ID만 기존 소속 뒤에 추가.[^drawer-storage]
순서 조정은 저장 순서에서 현재 전체 소속만 남긴 뒤 누락한 소속을 입력 순서대로 추가.[^drawer-storage]
순수 화면 조회는 저장하지 않으며 `sync` 또는 실제 순서 변경 시에만 기록.[^drawer-storage]
서랍 내부 정렬은 8pt 이동부터 시작하고, 대상 셀 전체 프레임의 앞뒤 절반 기준 적용.[^drawer-view]
같은 ID·없는 출발 ID·없는 기준 ID의 재정렬은 변경 없음.[^drawer-storage]
숨긴 앱을 배열에서 제거하지 않으므로 보이는 앱 이동 뒤에도 숨긴 앱들 사이의 상대 순서 유지.[^drawer-storage]

| 구성 요소 | 책임 |
|---|---|
| `DrawerStore` | 서랍 소속의 등록·해제 |
| `DrawerOrderStore` | 숨겨진 앱을 포함한 전체 소속 순서 |
| `DrawerView` | 표시 자격, 실행 상태, 드래그 대상 투영 |
| `DrawerAppDrop` | 외부 앱의 삽입 위치와 묶음 순서 판단 |
| `DrawerClickAway` | 닫기 클릭과 드래그 구분 |
| `AppRuntime` | 스냅샷 전달과 실행 대기 집합 게시 |
| `AppLaunchController`·`LaunchGateDecision` | 실행 요청, 중복 세션 차단, 대기 종료 판단 |

각 책임은 서랍 저장·표시·드롭·실행 구성에서 연결.[^drawer-storage][^drawer-view][^external-drop][^click-away][^launch-state]

## 회귀 테스트의 의미

- `DrawerOrderStoreTests`: 숨겨진 소속의 상대 순서와 재로딩 후 순서 보존.[^tests]
- `DrawerAppDropTests`: 맨 앞·앱 앞뒤·맨 뒤 삽입, 중복 제거, 일반 파일 거부, 미리보기 위치 유지.[^tests]
- `DrawerClickAwayTests`: 버튼·작업표시줄·바탕화면의 구분과 드래그 뒤 클릭 오인 방지.[^tests]
- `LaunchGateDecisionTests`: 실제 창 등장, 실패, 프로세스 종료, 창 없는 앱, 시간 초과의 우선순위.[^tests]
- `AppLaunchTargetDecisionTests`: 시스템 후보 선택과 OS 열기 설정, 임시 번들의 명시 경로·ID 불일치·메타데이터 교체 처리.[^launch-target]

OS 앱 실행과 실제 드래그의 확인 범위는 [검증 기준](/docs/development/verification.md) 참조.

[^drawer-view]: [DrawerView.swift](/App/Scenes/DrawerView.swift), [PanelCoordinator+Drawer.swift](/App/Entry/PanelCoordinator+Drawer.swift).
[^drawer-storage]: [DrawerStore.swift](/App/Composition/DrawerStore.swift), [DrawerOrderStore.swift](/App/Composition/DrawerOrderStore.swift).
[^external-drop]: [DrawerAppDrop.swift](/Core/Support/DrawerAppDrop.swift), [PanelCoordinator+PanelSetup.swift](/App/Entry/PanelCoordinator+PanelSetup.swift), [DrawerAppDropReceiver.swift](/App/Scenes/DrawerAppDropReceiver.swift).
[^click-away]: [DrawerClickAway.swift](/Core/Support/DrawerClickAway.swift).
[^launcher]: [LauncherChip.swift](/App/Scenes/LauncherChip.swift).
[^launch-state]: [AppLaunchController.swift](/App/Composition/AppLaunchController.swift), [AppComposition.swift](/App/Composition/AppComposition.swift), [LaunchGateDecision.swift](/Core/Support/LaunchGateDecision.swift).
[^launch-target]: [AppLaunchController.swift](/App/Composition/AppLaunchController.swift), [AppLaunchTargetDecision.swift](/Core/Support/AppLaunchTargetDecision.swift), [AppLaunchTargetDecisionTests.swift](/Tests/Unit/AppLaunchTargetDecisionTests.swift).
[^tests]: [DrawerOrderStoreTests.swift](/Tests/Unit/DrawerOrderStoreTests.swift), [DrawerAppDropTests.swift](/Tests/Unit/DrawerAppDropTests.swift), [DrawerClickAwayTests.swift](/Tests/Unit/DrawerClickAwayTests.swift), [LaunchGateDecisionTests.swift](/Tests/Unit/LaunchGateDecisionTests.swift).
