---
type: Reference
title: 작업표시줄 구성
description: 작업 영역과 카드의 표시 단위, 상태 표현 및 창 제목 처리 규칙.
tags: [taskbar, projection, titles]
sources:
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift 및 App/Scenes/StripProjection.swift
    title: 영역 구성과 화면별 표시 모델
  - id: strip-item
    resource: taskbar 저장소의 UI/ReadModel/StripItem.swift
    title: 카드 식별과 대표 창
  - id: chip
    resource: taskbar 저장소의 App/Scenes/ChipView.swift 및 App/Scenes/DockStripView.swift
    title: 카드 상태와 제목 표시
  - id: title-trim
    resource: taskbar 저장소의 Core/Support/StripSharedAffixTrim.swift
    title: 제목의 공통 부분 정리
  - id: title-settle
    resource: taskbar 저장소의 Core/Support/WindowTitleSettle.swift 및 App/Composition/AppComposition.swift
    title: 반복 변경 제목의 표시 안정화
  - id: front-window
    resource: taskbar 저장소의 Core/Support/FrontWindowIndicatorDecision.swift
    title: 포커스 창 표시 판단
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/WindowDisplayTitleTests.swift 및 StripSharedAffixTrimTests.swift 및 WindowTitleSettleTests.swift 및 FrontWindowIndicatorDecisionTests.swift
    title: 제목과 포커스 표시 회귀 테스트
---

# 작업표시줄 구성

실행 중인 창을 직접 찾고 전환하는 카드 목록.
창별 카드, 창 없는 실행 앱의 진입점, 종료한 고정 앱의 실행 아이콘을 함께 표시.[^projection]
앱의 보존·배치는 [앱 구성](/docs/apps/membership.md), 카드 조작은 [상호작용](/docs/taskbar/interaction.md), 위치 기억은 [순서와 드래그](/docs/taskbar/ordering.md)에서 정의.

## 영역과 표시 대상

| 영역 | 구성 | 적용 조건 |
|---|---|---|
| 왼쪽 | 왼쪽 고정 앱, Shelf | 앱 표시 조건과 Shelf 표시 설정 적용 |
| 작업 영역 | 실제 창, 앱 단위 대체 카드, 고정 앱 실행 아이콘 | 서랍 앱과 다른 영역에서 대표하는 창 제외 |
| 오른쪽 | 고정 폴더, 휴지통 | 폴더 등록과 휴지통 표시 설정 적용 |

빈 영역은 생략하며, 남은 영역 사이에 구분선 표시.
서랍에 넣은 앱은 모든 창을 작업표시줄에서 제외.
왼쪽 고정 앱의 주 창은 왼쪽 아이콘에서 대표하고, 별도 창은 작업 영역에 표시.
휴지통 창과 일반 카드의 중복 표시 조건은 [휴지통](/docs/files/trash.md)에서 정의.[^projection]

왼쪽 앱의 주 창 선택은 [메신저와 왼쪽 고정](/docs/apps/messaging.md) 참조.
고정 폴더와 Shelf의 내용은 [파일·폴더](/docs/files/folders.md) 참조.

## 카드의 단위

| 표시 항목 | 의미 | 실제 창 동작 대상 |
|---|---|---|
| 일반 창 카드 | 물리 창 하나 | 해당 창 |
| 네이티브 탭 카드 | 같은 표시 그룹으로 묶인 창 | 현재 대표 탭 |
| 앱 단위 대체 카드 | 실행 중인 앱의 창 없는 진입점 | 앱 수준 동작 |
| 종료한 고정 앱 아이콘 | 다음 실행을 위한 진입점 | 앱 실행 |

`StripItem.id`는 카드의 표시 그룹 식별자.
`actionWindowID`는 현재 조작할 대표 창 식별자.
탭 전환으로 동작 대상이 바뀌어도 표시 그룹이 같으면 카드 식별자 유지.[^strip-item]

대표 창은 활성 창 우선 선택.
활성 창이 없으면 최소화·숨김 상태가 아닌 창 우선 선택.
그마저 없으면 CG 창 ID를 기준으로 안정적인 대표 선택.[^strip-item]

추적 계층의 창 포함 조건과 네이티브 탭 병합 근거는 [창 추적](/docs/windows/tracking.md)에서 정의.
위치가 겹친다는 이유만으로 표시 계층에서 독립 창을 합치지 않음.[^strip-item]

### 스냅샷에서 카드 생성

입력은 순서가 있는 창 ID 배열 `orderedWindowIDs`와 ID별 `WindowRecord` 사전.[^strip-item]

1. ID 배열 순서대로 사전에 존재하는 창만 선택.
2. CG 창 ID가 있는 창은 `groupID`가 같은 항목끼리 병합.
3. CG 창 ID가 없는 항목은 각각 독립 카드로 유지.
4. 그룹의 첫 등장 순서대로 카드 배열 생성.
5. 번들 ID별 카드 수 계산.
6. 번들 ID가 없으면 `appID`를 앱별 집계 키로 사용.

대표 선택은 그룹 입력 순서상 첫 활성 창, 첫 비최소화·비숨김 창, 가장 작은 CG 창 ID의 창 순서.[^strip-item]
CG 창 ID가 없는 창은 마지막 비교에서 최댓값으로 취급.[^strip-item]
대표 창의 제목·상태·프로세스 ID·프레임·화면 UUID를 카드에 복사.[^strip-item]

| 출력 필드 | 계약 |
|---|---|
| `id` | 첫 구성 창의 `groupID` |
| `actionWindowID` | 선택한 대표 창의 실제 ID |
| `memberWindowIDs` | 입력 순서의 모든 구성 창 ID |
| `sameAppCardCount` | 화면별 필터 전 같은 앱의 카드 수 |
| `showsTitle` | 카드 수가 2 이상인지 여부 |
| `isAppLevelFallback` | 카드 ID의 `app-` 접두사 여부 |
| `canMinimize`·`canClose` | 앱 단위 대체 카드가 아닐 때 참 |
| `canHide` | 모든 카드에서 참 |

카드 생성은 비어 있지 않은 그룹을 전제로 하며, 앱별 전체 창을 임의로 하나로 합치지 않음.[^strip-item]

### 영역 투영 순서

`makeProjection`은 한 번의 화면 계산에서 하나의 스냅샷 변환 결과를 공유.[^projection]

1. 휴지통 표시가 켜져 있으면 휴지통 중복 제외 조건 적용.
2. 남은 스냅샷을 카드로 변환하고 앱별 카드·숨김 집합 생성.
3. 서랍 앱과 보존하지 않은 Finder의 앱 단위 대체 카드 제외.
4. 표시 자격을 갖춘 왼쪽 고정 앱마다 주 창 선택.
5. 선택한 주 창과 해당 앱의 대체 카드를 일반 작업 영역에서 제외.
6. 일반 보존 앱에 실제 창이 없으면 `app-번들ID` 실행 아이콘 추가.
7. 전체 작업 영역의 기억한 순서 적용.
8. 화면별 표시 조건 적용.
9. 해당 화면의 카드끼리 표시 제목 정리.
10. 드래그 삽입 공간과 임시 숨김을 표시 배열에만 적용.
11. 왼쪽·작업·오른쪽 영역을 합치고 빈 영역 제외.

Finder는 보존 실행 아이콘으로 교체하지 않고 전용 동작을 가진 대체 카드 경로 유지.[^projection]
실제 창 카드 ID는 표시 그룹 ID, 실행 아이콘 ID는 `app-번들ID`, 왼쪽 고정 ID는 `msg-app-번들ID` 사용.[^projection]
폴더 ID는 `folder-경로`, Shelf·휴지통 ID는 각각 `shelf`·`trash` 사용.[^projection]

## 아이콘과 제목의 선택

일반 앱의 카드가 하나이면 아이콘 중심으로 표시.
같은 앱의 카드가 둘 이상이면 제목도 표시.
카드 수는 화면별 필터 전의 스냅샷에서 계산하므로, 한 화면에 카드가 하나만 남아도 제목이 표시될 수 있음.[^strip-item][^projection]

왼쪽 고정 앱에서 작업 영역으로 나온 별도 창은 제목 표시.
왼쪽 영역의 주 창 아이콘은 제목 없는 아이콘 형태 유지.[^chip]

## 상태의 의미

실제 창의 최소화·앱 숨김 상태를 카드에 반영.
현재 Space에 보이지 않는다는 이유만으로 최소화나 앱 숨김으로 취급하지 않음.
제목이 있는 카드의 상태 표현과 클릭 직후 예상 상태는 같은 유효 상태 사용.[^chip]

포커스 창 표시를 켜면 전면 앱의 포커스 창에 해당하는 카드만 강조 대상으로 선택.
앱 단위 대체 카드에는 포커스 창 표시를 적용하지 않음.
여러 활성화 예상 상태가 겹치면 가장 최근 클릭의 예상 상태 우선.
최소화·숨김이 진행 중인 카드의 기존 포커스 표시는 즉시 제외.[^front-window]

표시할 포커스 창이 없는 경우 다른 카드를 대신 강조하지 않음.[^front-window]
표시 옵션은 [설정](/docs/system/settings.md), 화면별 필터는 [화면 배치](/docs/windows/displays.md) 참조.

유효 상태는 `actionWindowID`에 연결한 예상 상태가 있으면 그 값, 없으면 스냅샷 상태 사용.[^chip]
예상 상태가 있으면 `isOnDesktop`도 예상 상태가 `active`인지로 판단.[^chip]
예상 상태가 없으면 스냅샷의 `isOnDesktop` 사용.[^chip]
`isOnDesktop`은 현재 Space의 노출 여부와 별개이며, 창 최소화와 앱 숨김 사실로 계산.[^chip]

포커스 표시 후보는 앱 단위 대체 카드를 제외한 실제 카드 집합.[^front-window]
예상 활성화가 하나 이상이면 생성 시각이 가장 최신인 카드 하나 선택.[^front-window]
예상 활성화가 없으면 스냅샷의 활성 카드 중 예상 비활성 상태가 없는 카드 선택.[^front-window]

## 창 제목 정리

빈 제목이나 공백뿐인 제목은 앱 이름으로 표시.
창 제목 끝에 구분자와 앱 이름이 붙으면 표시용 제목에서 해당 접미사 제거.
앱 이름 자체인 제목이나 제거 후 빈 제목이 되는 경우 원문 유지.[^strip-item]

같은 앱의 여러 카드가 공통 접두사·접미사를 가지면 구분자 경계에서 해당 부분 정리.
예: `개인 — 메일`, `개인 — 일정`은 `메일`, `일정`으로 표시 가능한 조합.
다른 프로필 창이 추가되어 공통 부분이 아니게 되면 정리 대상에서 제외.[^title-trim]

다음 조건에서는 공통 부분을 제거하지 않음.[^title-trim]

- 비교할 제목이 하나뿐인 경우.
- 제거하면 하나 이상의 제목이 비는 경우.
- 공통 문자열에 구분자 경계가 없는 경우.

같은 제목이라는 이유만으로 축약을 금지하는 별도 조건은 없음.[^title-trim]
예: `New Tab` 두 개는 경계가 없어 유지되지만 `개인 — 메일` 두 개는 `메일`로 축약 가능.[^title-trim]

표시 제목은 빈 제목 대체, 앱 이름 접미사 제거, 공통 접두사 제거, 공통 접미사 제거 순서로 계산.[^strip-item][^projection]
앱 이름 접미사는 앞뒤 공백을 제거한 앱 이름과 대소문자까지 일치해야 제거.[^strip-item]
접미사 바로 앞의 구분자 한 개만 제거하므로 `A - B - Chrome`은 `A - B`로 변환.[^strip-item]
앱 이름 접미사의 허용 구분자는 ` - `, ` — `, ` – `, ` | `, ` · `, `-`, `—`, `–`, `|`.[^strip-item]
공통 부분의 허용 구분자는 위 목록에 ` » `, ` > `, `：`, `: `, `·`, `»`, `>`, `:`를 더한 집합.[^title-trim]

공통 접두사는 가장 긴 공통 문자열 안에서 마지막 구분자의 끝까지 제거.[^title-trim]
그 결과들에 대해 공통 접미사를 다시 구하고, 첫 구분자의 시작부터 끝까지 제거.[^title-trim]
각 단계는 모든 결과가 공백 제거 후 비어 있지 않을 때만 일괄 적용.[^title-trim]
접두사 단계가 성공하고 접미사 단계가 거부되면 접두사를 제거한 결과 유지.[^title-trim]
예: `mio: Notifications`와 `mio: New Tab`의 공통 `N`은 제거하지 않고 콜론 경계까지만 제거.[^title-trim]
원래 제목이 정확히 `macos-dock-cc-v2`이면 표시용 이름을 현지화된 `Taskbar`로 치환.[^strip-item]

공통 부분은 현재 화면에 실제 표시할 작업 카드끼리 비교.
표시용 제목을 정리해도 창 추적용 제목, 메뉴의 창 제목, 시스템 툴팁의 전체 제목은 유지.[^projection][^chip]

## 반복 변경 제목

일반적인 제목 변경은 즉시 반영.
같은 카드에서 6초 안에 네 번째 제목 변경이 발생하면 표시 제목을 기존 값으로 보류.
원래 제목이 2초간 바뀌지 않으면 최신 제목으로 갱신.[^title-settle]

보류는 표시용 제목에만 적용.
창 식별, 메뉴, 전체 제목 툴팁은 최신 원래 제목 사용.
카드가 목록에서 사라지면 해당 카드의 변경 횟수와 보류 상태 제거.
다른 카드의 제목 변경 횟수는 서로 영향 없음.[^title-settle]

상태는 카드 ID별 표시 제목·최신 원문·마지막 변경 시각·변경 시각 목록으로 구성.[^title-settle]
새 카드의 최초 제목은 변경 횟수에 넣지 않음.[^title-settle]
원문이 바뀐 시점마다 `현재 시각 - 6초`보다 오래된 기록을 제거한 뒤 현재 시각 추가.[^title-settle]
정확히 6초 전의 변경은 집계에 포함.[^title-settle]
변경 횟수가 3 이하이면 즉시 반영하고, 4 이상이면 직전 표시 제목 유지.[^title-settle]
원문이 그대로인 관측에서 마지막 변경 후 2초 이상이면 보류 해제.[^title-settle]
다음 해제 예약 시각은 보류 카드들의 `마지막 변경 시각 + 2초` 중 최솟값.[^title-settle]
출력 사전에는 원문과 다른 제목을 보류 중인 카드만 포함.[^title-settle]
이 상태는 저장하지 않으며, 카드 재등장 시 새 상태로 시작.[^title-settle]

## 구성 요소와 테스트

| 구성 요소 | 책임 |
|---|---|
| `StripItem` | 스냅샷을 카드 단위로 변환하고 대표 창 선택 |
| `StripProjection` | 화면에 표시할 영역·카드·제목·배지 위치 보관 |
| `DockStripView.makeProjection` | 앱 배치, 순서, 화면 필터와 영역 조합 |
| `ChipView` | 표시 모델과 동작 중 예상 상태를 화면에 반영 |

표시 구성은 위 모델을 거치며, 앱별 창 조회를 카드 렌더링에서 다시 수행하지 않는 구조.[^projection][^strip-item][^chip]

제목 테스트는 빈 제목 대체, 앱 이름 접미사, 공통 부분의 경계·빈 결과 방지를 확인.
제목 안정화 테스트는 네 번째 변경, 2초 안정 기간, 카드별 독립 상태와 목록 이탈을 확인.
포커스 표시 테스트는 실제 포커스 창 선택, 앱 단위 카드 제외, 최신 클릭 우선과 최소화 시 해제를 확인.[^tests]

[^projection]: [DockStripView+Projection](/App/Scenes/DockStripView+Projection.swift), [StripProjection](/App/Scenes/StripProjection.swift).
[^strip-item]: [StripItem](/UI/ReadModel/StripItem.swift).
[^chip]: [ChipView](/App/Scenes/ChipView.swift), [DockStripView](/App/Scenes/DockStripView.swift).
[^title-trim]: [StripSharedAffixTrim](/Core/Support/StripSharedAffixTrim.swift).
[^title-settle]: [WindowTitleSettle](/Core/Support/WindowTitleSettle.swift), [AppComposition](/App/Composition/AppComposition.swift).
[^front-window]: [FrontWindowIndicatorDecision](/Core/Support/FrontWindowIndicatorDecision.swift).
[^tests]: [WindowDisplayTitleTests](/Tests/Unit/WindowDisplayTitleTests.swift), [StripSharedAffixTrimTests](/Tests/Unit/StripSharedAffixTrimTests.swift), [WindowTitleSettleTests](/Tests/Unit/WindowTitleSettleTests.swift), [FrontWindowIndicatorDecisionTests](/Tests/Unit/FrontWindowIndicatorDecisionTests.swift).
