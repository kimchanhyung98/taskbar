---
type: Reference
title: 작업 순서와 드래그
description: 작업 카드의 배치 우선순위, 순서 저장과 서랍 사이 드래그의 적용 경계.
tags: [taskbar, ordering, drag, persistence]
sources:
  - id: external-drop
    resource: taskbar 저장소의 App/Scenes/StripFileDropDelegate.swift, DockStripView+ExternalDrop.swift 및 Core/Support/StripDropRouting.swift, DroppedApplication.swift, FinderTrash.swift
    title: 외부 앱 드롭과 입력 검증
  - id: ordering
    resource: taskbar 저장소의 UI/ReadModel/StripItem.swift
    title: 순서 조정과 블록 배치 판단
  - id: order-store
    resource: taskbar 저장소의 App/Composition/StripOrderStore.swift
    title: 실시간 순서와 고정 앱 순서 저장
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift 및 App/Scenes/DockStripView.swift 및 App/Entry/AppDelegate.swift
    title: 화면별 필터와 드래그 표시
  - id: drag
    resource: taskbar 저장소의 Core/Support/DragConversionPlan.swift 및 App/Composition/DragController.swift
    title: 영역 사이 드래그 변환
  - id: landing
    resource: taskbar 저장소의 Core/Support/StripBlockLanding.swift 및 Core/Support/StripPointerBox.swift
    title: 서랍에서 작업 영역으로 돌아오는 위치 판단
  - id: membership
    resource: taskbar 저장소의 App/Composition/AppMembershipController.swift
    title: 드래그 완료 시 앱 보존 처리
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/KeptAppPositionTests.swift 및 StripBlockLandingTests.swift 및 DragConversionPlanTests.swift
    title: 순서 복원과 영역 이동 회귀 테스트
---

# 작업 순서와 드래그

작업 영역의 카드 순서를 기억하고, 새 창·종료·서랍 이동이 있어도 이미 정한 상대 순서를 유지하는 구성.
일반 작업 영역과 서랍의 순서는 각각 별도 관리.[^order-store]
앱을 어느 영역에 둘지는 [앱 구성](/docs/apps/membership.md)에서 정의.

## 새 카드의 배치 순서

현재 목록에 계속 있는 카드는 기억한 상대 순서 유지.
새 카드가 추가될 때만 다음 우선순위 적용.[^ordering]

| 순위 | 조건 | 위치 |
|---|---|---|
| 1 | 같은 앱의 카드가 이미 있음 | 같은 앱의 마지막 카드 뒤 |
| 2 | 같은 앱 카드가 없고 고정 앱의 저장 순서가 있음 | 고정 앱별 저장 순서에 맞는 위치 |
| 3 | 위 조건에 해당하지 않음 | 작업 영역 끝 |

기존 카드의 순서 보존이 새 카드의 배치 규칙보다 우선.[^ordering][^tests]

예를 들어 A 앱의 두 카드 뒤에 B 카드가 있으면, 새 A 창은 기존 A 카드 뒤에 추가.
A 카드 자체를 사용자가 옮겼다면 다음 조회에서도 그 배치를 유지.[^ordering]

순서 계산의 입력은 기억한 카드 ID 배열, 현재 카드 ID 배열, 카드별 앱 키, 보존 앱별 순위.[^ordering]
출력은 현재 카드의 정렬 배열과 새 카드마다 적용한 위치·판정 이유.[^ordering]
현재 집합에 포함된 기억한 ID를 먼저 보존한 뒤, 기억하지 않은 현재 ID를 입력 순서대로 삽입.[^ordering]
같은 앱의 새 창 여러 개는 현재 입력 순서를 유지하며 마지막 같은 앱 카드 뒤에 연속 삽입.[^ordering]
앱 키가 없는 새 카드는 같은 앱·보존 순위를 적용할 수 없으므로 끝에 추가.[^ordering]

보존 앱 순위 대상은 전체 보존 목록.[^projection]
순위가 있는 새 앱은 현재 결과의 마지막 `기존 순위 ≤ 새 순위` 카드 뒤에 삽입.[^ordering]
그 카드가 없으면 첫 `기존 순위 > 새 순위` 카드 앞에 삽입.[^ordering]
순위가 있는 기존 카드가 하나도 없으면 맨 앞에 삽입.[^ordering]
기존 카드를 전부 순위순으로 다시 정렬하지 않으므로 사용자가 섞어 둔 임시 앱 위치는 유지.[^ordering]

## 작업 영역 안의 재정렬

드래그한 카드를 대상 카드의 왼쪽 또는 오른쪽에 삽입.
드래그한 카드와 대상이 같거나 목록에 없는 경우 순서 유지.
실제 순서가 바뀐 경우에만 상태와 저장값 갱신.[^ordering][^order-store]

다른 카드의 추가·삭제가 이미 정한 카드 사이의 상대 순서를 바꾸지 않음.
순서 변경은 창의 전면·최소화 상태를 직접 바꾸는 명령이 아님.[^ordering][^order-store]

작업 카드 드래그는 누른 위치에서 8pt 이동 시 시작.[^projection]
다른 카드의 전체 프레임 안에 포인터가 있을 때만 일반 카드 재정렬 수행.[^projection]
포인터 X가 대상 중심보다 크면 뒤, 같거나 작으면 앞에 삽입.[^projection]
서랍 드롭 영역 위에서는 일반 카드 재정렬 중단.[^projection]
카드 사이의 빈 간격이나 카드 행 위로 벗어난 위치에서는 현재 순서 유지.[^projection]

묶음 이동은 전달받은 ID 중 현재 배열에 있는 ID만 선택하며 전달 순서 유지.[^ordering]
묶음 내부 ID 또는 존재하지 않는 ID를 기준으로 삼으면 변경 없음.[^ordering]
묶음 기준 ID가 없으면 묶음을 배열 끝으로 이동.[^ordering]
단일 카드 이동과 묶음 이동은 드래그 도중 실제 순서에 즉시 반영.[^order-store]
이동 뒤 취소하더라도 영역 소속 복구와 별개로 일반 재정렬 전체를 시작 순서로 되돌리는 기능은 없음.[^drag][^order-store]

## 카드가 잠시 사라질 때

현재 스냅샷에서 카드가 사라져도 순서 기억은 5초간 유지.
기억한 위치는 새 카드 배치의 기준으로만 사용하고, 없는 카드를 화면에 표시하지 않음.[^order-store]

5초 안에 같은 카드가 돌아오면 기존 순서로 복귀.
같은 앱의 창 카드가 실행 아이콘으로 바뀌거나 새 창으로 교체될 때도 앱 연결 정보를 이용해 위치 유지.
조회 시점에 보관 기간을 넘긴 정보는 순서와 앱 연결 기억에서 정리.[^order-store]

부재 시각은 화면 계산이 아닌 스냅샷 동기화 `sync`에서 처음 한 번 기록.[^order-store]
첫 부재 화면이 동기화보다 먼저 계산되어 시각이 아직 없으면 보관 기간 안에 있는 기준점으로 취급.[^order-store]
경과 시간이 정확히 5초이면 유지하고 5초를 초과하면 제거.[^order-store]
부재 카드는 정렬 계산에만 넣은 뒤 표시 결과에서 제거.[^order-store]
같은 ID가 돌아오면 부재 시각 삭제.[^order-store]
카드→앱 키 사전은 현재 입력이 우선하며, 사라진 카드의 이전 연결은 보관 기간 동안 유지.[^order-store]
앱 키를 잃은 `app-번들ID` 항목은 접두사를 제외한 문자열에서 앱 키 복구.[^order-store]
동기화 뒤 현재 카드와 기억한 카드 모두에 없는 앱 키 연결 제거.[^order-store]

이 보관 기간은 창이 실제로 살아 있는지 판단하는 기준이 아님.
최소화·숨김·읽기 실패에서 창을 유지하는 조건은 [창 추적](/docs/windows/tracking.md)의 책임.

## 저장 경계

| 저장값 | 보관 대상 | 사용 범위 |
|---|---|---|
| `stripLiveOrder` | `tabgrp-*`와 보존한 앱의 `app-*` 카드 순서 | 같은 macOS 부팅 기간 |
| `stripLiveOrderBootTime` | 순서를 저장한 부팅 시각 | 정확한 카드 순서 재사용 여부 판단 |
| `stripKeptAppOrderV1` | 일반 고정 앱의 bundle ID 순서 | Mac 재부팅 후에도 사용 |

일반 앱의 임시 앱 단위 대체 카드는 정확한 순서 저장 대상에서 제외.
Mac 재부팅 후에는 이전 창 식별자를 재사용하지 않고, 고정 앱별 순서로 새 카드를 배치.[^ordering][^order-store]

고정 앱 순서는 시작 시 한 번만 적용하는 값이 아님.
뒤늦게 실행되거나 창이 생긴 앱에도 같은 순서 규칙 적용.
보존을 해제하면 해당 앱을 고정 앱 순서에서 제외.[^order-store]

서랍 안에 있어 작업 영역에서 보이지 않는 고정 앱의 자리도 저장 목록에 유지.
현재 보이는 앱을 드래그할 때는 해당 앱들이 차지하는 순서만 교체.[^order-store]
서랍의 저장 키·정렬은 [서랍](/docs/apps/drawer.md) 참조.

정확한 순서 복원은 저장된 부팅 키가 존재하고 `kern.boottime` 초 값이 현재 부팅 값과 같을 때만 수행.[^order-store]
일반 `cgw-*` 식별자는 이 순서 저장 필터에 포함하지 않음.[^ordering]
`stripKeptAppOrderV1`이 있으면 현재 자격이 있는 ID만 중복 없이 유지하고 누락한 보존 앱을 입력 순서대로 추가.[^order-store]
키가 없으면 이전 `stripLiveOrder`의 `app-*`에서 앱 ID를 추출한 뒤 현재 보존 앱 목록과 합쳐 초기화.[^order-store]
보존 순위 갱신은 카드 배열에서 앱별 첫 등장만 사용.[^order-store]
표시한 앱들이 기존 전체 보존 목록에서 차지한 자리만 새 상대 순서로 교체.[^order-store]
예: 전체 `[A, 숨긴 B, C]`에서 C를 A 앞으로 옮기면 `[C, 숨긴 B, A]` 저장.[^order-store]

## 작업표시줄에서 서랍으로

작업 카드를 서랍 버튼 또는 열린 서랍으로 드래그하면 해당 앱을 서랍에 배치.
한 창을 드래그해도 배치는 앱 단위로 변경하므로 같은 앱의 다른 창 카드도 작업표시줄에서 제외.[^drag][^membership]

드래그 도중의 임시 배치와 완료 처리는 별도 단계.
임시 표시 단계에서는 보존 설정을 변경하지 않으며, 완료 시 `AppMembershipController`의 상태 변경 규칙 적용.[^drag][^membership]
출발 영역별 보존 설정 변화는 [앱 보존과 배치](/docs/apps/membership.md) 참조.

빈 번들 ID이거나 번들 ID가 없는 카드는 서랍 배치 불가.[^drag]
실제 창 여부와 무관하게 유효한 번들 ID가 있으면 앱 단위 대체 카드도 서랍 배치 가능.[^drag]
열린 서랍 본문에 들어가면 임시로 서랍 소속을 추가하고 현재 드래그 출처를 서랍으로 전환.[^drag]
본문에서 다시 나오면 추가한 소속을 제거하고 원래 출처 복구.[^drag]
서랍 버튼에 바로 놓으면 해당 앱을 서랍 앞쪽에 배치.[^drag]
일반 카드를 바탕화면에 놓는 동작만으로 보존·소속을 제거하지 않음.[^drag]

## 서랍에서 작업표시줄로

일반 앱은 실제 창이 있으면 해당 앱의 창 카드들을 하나의 묶음으로 배치.
실제 창이 없지만 앱 단위 대체 항목이나 보존한 실행 아이콘이 있으면 해당 항목으로 배치.[^drag][^order-store]

묶음 안의 카드 상대 순서는 유지.
표시할 카드가 아직 생성되지 않은 순간에는 앱 ID와 목표 위치만 보관.
다음 상태 갱신에서 실제 카드 ID를 확인하고 묶음 전체를 목표 위치에 배치.[^order-store]

삽입 위치는 포인터의 가로 좌표와 가장 가까운 카드 중심으로 판단.
카드 사이의 간격에서도 삽입 위치를 정하며, 맨 왼쪽·오른쪽에서는 첫 카드 앞·마지막 카드 뒤 선택.
작업 영역에 다른 카드가 없으면 끝 위치 사용.[^landing][^order-store]

드래그를 되돌리면 임시로 추가한 카드 순서와 부재 기억 제거.
이 임시 순서가 5초 보관 규칙으로 다시 나타나지 않도록 함께 정리.[^order-store]

### 서랍에서 꺼낼 수 있는 조건

다음 순서의 첫 일치 조건 사용.[^drag]

| 순서 | 입력 조건 | 결과 |
|---|---|---|
| 1 | 빈 번들 ID | 거부 |
| 2 | 실제 창 존재 | 실제 창 묶음 배치 |
| 3 | 스냅샷 항목 또는 보존 상태 존재 | 앱 단위 항목 배치 |
| 4 | 나머지 | 거부 |

실행 프로세스 존재만으로는 3번 조건을 충족하지 않음.[^drag]

임시 일반 영역 복귀 시 서랍 소속을 제거하고, 앱 ID·기준 카드 ID·앞뒤 위치를 정렬 저장소에 보관.[^drag][^order-store]
다음 동기화에서 해당 앱의 `app-*`가 아닌 카드들을 묶음으로 선택.[^order-store]
해당 카드가 없으면 같은 앱의 `app-*` 항목 하나를 대신 선택.[^order-store]
완료 시 임시 묶음 추적만 지우고 배치한 카드는 유지.[^order-store]
복귀 취소 시 실제로 연결했던 카드 ID와 부재 시각을 지운 뒤 서랍 소속 복구.[^order-store][^drag]
카드가 사라지거나 화면 구성이 바뀌어 드래그가 취소되면 해당 변환 전 소속으로 복구.[^drag]
드래그 시작 시 표시 복사본을 만들지 못하면 드래그 상태에 진입하지 않음.[^drag]

### 경계와 완료 판정

서랍에서 일반 영역으로 꺼낼 때 입력 좌표는 화면 왼쪽 아래 기준.[^landing]
진입 범위는 작업 영역 왼쪽·아래 8pt, 위 16pt, 오른쪽은 서랍 버튼 바깥 끝까지 확장.[^landing][^projection]
취소 범위는 왼쪽·아래 24pt, 위 40pt, 오른쪽 끝에서 추가 16pt를 초과한 위치.[^landing]
진입 범위 밖이지만 취소 범위 안이면 직전 변환 상태 유지.[^landing]
일반 작업표시줄 카드의 표시 공간은 위쪽 진입 여유 0pt·이탈 6pt를 사용하며 다른 경계값은 같음.[^landing]

묶음 삽입 후보는 너비·높이가 모두 양수인 다른 카드 프레임만 사용.[^landing]
포인터와 중심의 가로 거리가 같은 후보는 카드 ID 사전순으로 선택.[^landing]
중심과 같은 X는 앞쪽 삽입으로 판정.[^landing]

마우스 해제 시 일반 영역으로 변환한 서랍 앱은 변환 확정.[^drag]
아직 변환하지 않은 서랍 앱은 작업표시줄 드롭 영역에서만 서랍 소속 제거.[^drag]
최종 소속 적용 뒤 최초 출발 영역을 기준으로 보존 활성화 여부 판단.[^drag]
현재 임시 출처가 서랍으로 바뀌어도 최초 출발 영역은 별도 유지.[^drag]

## 여러 화면과 표시 전용 상태

화면별 목록은 전체 작업 순서를 계산한 뒤 해당 화면에 맞게 필터.
한 화면에 보이지 않는다는 이유로 다른 화면의 카드를 순서에서 제거하지 않음.[^projection]

드래그 중 빈 삽입 공간과 작업표시줄 밖으로 끌어낸 카드의 숨김은 표시용 배열에만 적용.
공통 카드 목록과 순서 저장에는 임시 공간을 추가하지 않음.
여러 작업표시줄이 있어도 현재 드래그를 담당하는 표면만 빈 공간을 처리.[^projection]

다른 화면의 작업표시줄에 놓을 때의 실제 창 이동·실패 처리는 [화면 배치](/docs/windows/displays.md)에서 정의.

## Finder에서 앱 고정

파일 URL 드롭은 앱 번들만 고정 대상으로 수락.
일반 파일·폴더는 무시하고, 휴지통 내부 항목은 앱 여부와 관계없이 제외.[^external-drop]
앱별 순서는 놓은 위치를 기준으로 정하며 원본 앱 번들을 이동·복사하지 않음.
이미 서랍에 있는 앱은 서랍에서 꺼내고 보존을 활성화.[^external-drop]

호버 중에는 drag pasteboard를 세션별로 읽고 앱 식별 결과와 삽입 위치 사용.
놓을 때 각 item provider의 URL을 원래 순서로 모음.
제공자 하나라도 성공하면 해당 결과만 사용하고, 모두 실패했을 때만 저장한 pasteboard 목록 사용.
휴지통 경로를 다시 제외한 후 실제 URL의 앱·별칭 판정 결과만 등록.
별칭은 대화상자·볼륨 마운트 없이 해석하며, 해석 실패·접근 불가·휴지통 대상은 제외.[^external-drop]

`performDrop == true`는 비동기 조회 시작을 뜻하며 등록 성공의 보장은 아님.
제공자 조회에 별도 제한 시간·취소·드래그 세대 검사는 없음.
늦은 완료도 놓은 시점의 좌표로 처리하며, 완료 콜백이 없으면 등록되지 않음.
호버 종료 뒤 새 호버 갱신은 무시하고, 삽입 공간은 완료 시 또는 1초 정리 타이머로 제거.[^external-drop]

## 구성 요소와 테스트

`StripOrdering`은 목록만 입력받아 배치 결과를 계산.
`StripOrderStore`는 순서 기억, 저장과 임시 묶음 배치를 관리.
`DragController`는 이동 대상 영역과 임시 변환·완료를 관리.[^ordering][^order-store][^drag]

| 테스트 | 확인 범위 |
|---|---|
| `KeptAppPositionTests` | 종료·재실행 시 위치, 같은 부팅과 다른 부팅의 복원, 뒤늦은 창 추가 |
| `StripBlockLandingTests` | 카드 반쪽·사이·양 끝·빈 영역의 삽입 위치 |
| `DragConversionPlanTests` | 앱의 서랍 복귀 조건과 보존 설정 변화 |

테스트는 순서 계산과 상태 전이의 계약을 확인.
실제 드래그와 창의 화면 이동은 [실행 검증](/docs/development/verification.md)의 확인 대상.[^tests]

[^ordering]: [StripItem의 StripOrdering](/UI/ReadModel/StripItem.swift).
[^order-store]: [StripOrderStore](/App/Composition/StripOrderStore.swift).
[^projection]: [DockStripView+Projection](/App/Scenes/DockStripView+Projection.swift), [DockStripView](/App/Scenes/DockStripView.swift), [AppDelegate](/App/Entry/AppDelegate.swift).
[^drag]: [DragConversionPlan](/Core/Support/DragConversionPlan.swift), [DragController](/App/Composition/DragController.swift).
[^landing]: [StripBlockLanding](/Core/Support/StripBlockLanding.swift), [StripPointerBox](/Core/Support/StripPointerBox.swift).
[^membership]: [AppMembershipController](/App/Composition/AppMembershipController.swift).
[^tests]: [KeptAppPositionTests](/Tests/Unit/KeptAppPositionTests.swift), [StripBlockLandingTests](/Tests/Unit/StripBlockLandingTests.swift), [DragConversionPlanTests](/Tests/Unit/DragConversionPlanTests.swift).

[^external-drop]: [StripFileDropDelegate](/App/Scenes/StripFileDropDelegate.swift), [StripDropRouting](/Core/Support/StripDropRouting.swift), [외부 앱 드롭](/App/Scenes/DockStripView+ExternalDrop.swift), [앱 판정](/Core/Support/DroppedApplication.swift), [휴지통 경로](/Core/Support/FinderTrash.swift).
