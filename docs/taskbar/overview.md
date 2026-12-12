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
    resource: taskbar 저장소의 App/Scenes/ChipView.swift, DockStripView.swift, TaskbarSettingsView.swift, App/Composition/TaskbarTheme.swift 및 Resources/Localizable.xcstrings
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

## 화면 구성

바는 화면 하단 전체 폭 사용.
추천 설정·Windows 10은 왼쪽, Windows 11은 가운데 정렬이며 설정에서 변경 가능.
기본 높이는 추천·Windows 10이 30pt, Windows 11이 40pt.
제목을 켠 작업 버튼의 기본 폭은 171pt, 글꼴은 12pt이며 바 높이와 독립적으로 조절.
[테마와 설정](/docs/system/settings.md#테마-프리셋과-기본값-복원) 참조.

## 영역과 표시 대상

화면 아래쪽의 전체 폭에 시작 버튼·고정 앱·창 작업을 배치.
시작 버튼은 본체와 같은 패널에 포함.[^chip]

| 영역 | 구성 | 순서 |
|---|---|---|
| 시작 버튼 | 시작 메뉴 토글 | 바의 첫 버튼 |
| 고정 앱 | 실행 여부와 무관하게 남는 앱 아이콘 | `KeptAppStore.bundleIDs` |
| 창 작업 | 실제 창과 창 없는 실행 앱 | `StripOrderStore`의 작업 순서 |

고정 앱이 실행 중이어도 고정 아이콘 유지.
결합을 끄면 창 작업도 별도 표시.
결합할 때는 고정 아이콘이 같은 앱의 표시 창들을 대표하고 작업 영역의 중복 앱 버튼은 생략.
시작 메뉴 고정은 이 두 영역의 멤버십과 독립.[^projection]
Finder 휴지통 창도 일반 창 카드로 표시.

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
| `isAppLevelFallback` | 카드 ID의 `app-` 접두사 여부 |
| `canMinimize`·`canClose` | 앱 단위 대체 카드가 아닐 때 참 |
| `canHide` | 모든 카드에서 참 |

카드 생성은 비어 있지 않은 그룹을 전제로 하며, 앱별 전체 창을 임의로 하나로 합치지 않음.[^strip-item]

### 영역 투영 순서

1. 스냅샷을 카드로 변환하고 중복 ID 제거.
2. Finder의 창 없는 대체 카드는 고정 여부와 관계없이 제외.
3. 모든 화면의 작업 순서를 먼저 계산.
4. 화면별 표시 조건을 적용하고 다른 화면의 ID를 별도 보관.
5. 표시 작업의 제목을 정리하고 고정하지 않은 앱의 첫 작업에 배지 배정.
6. 바의 가용 폭과 결합 설정에 따라 실제 버튼 배열 계산.[^projection]

고정 앱은 작업 스냅샷과 별도 목록이므로 앱 종료나 화면 필터로 사라지지 않음.
순서 저장에는 화면 필터 전 전체 작업 목록 전달.[^projection]

## 아이콘과 제목의 선택

제목 표시 설정을 켜고 결합하지 않은 작업에는 제목 표시.
제목을 끄거나 앱별로 결합하면 아이콘 중심의 슬롯 사용.
작업 너비는 100–260pt, 기본 171pt이며 글자 길이에 따라 슬롯 너비가 바뀌지 않음.
제목 글꼴 크기는 10–16pt, 기본 12pt.[^chip]

## 결합과 넘침

‘같은 앱의 창 묶기’는 ‘항상’·‘공간이 부족할 때’·‘안 함’ 중 선택.
세 테마의 기본값은 모두 ‘항상’이며 창 제목은 숨김.[^chip]
‘공간이 부족할 때’는 펼친 작업 수와 슬롯 너비의 곱이 작업 영역 너비를 초과할 때만 결합.
현재 화면과 데스크톱의 표시 조건을 통과한 작업만 결합하며, 같은 앱의 작업이 2개 이상이면 [창 선택·닫기 메뉴](/docs/taskbar/interaction.md#오른쪽-클릭-메뉴) 제공.[^chip]
결합과 같은 앱 인접 배치 설정은 작업의 원래 수동 순서를 보존.[^projection]

넘침은 가로 스크롤 또는 더 보기 메뉴로 처리.
메뉴 방식은 더 보기 버튼 폭을 먼저 확보하고 완전히 들어가는 작업만 직접 표시.
남은 작업은 메뉴에 모두 유지.
고정 아이콘은 별도 가로 스크롤 영역 사용.
가운데 정렬은 실제 버튼 폭만 사용하고, 고정 앱이 많아도 작업 영역을 일부 확보.[^projection]

## 상태의 의미

최소화·숨김 표시 설정을 켜면 유효 상태를 최소화 제목의 대괄호·숨김 제목의 소괄호와 흐림에 반영.
현재 Space에 보이지 않는다는 이유만으로 최소화나 앱 숨김으로 취급하지 않음.
제목이 있는 카드의 상태 표현과 클릭 직후 예상 상태는 같은 유효 상태 사용.[^chip]

전면 앱의 포커스 창에 해당하는 카드 배경을 강조.
앱 단위 대체 카드에는 포커스 창 표시를 적용하지 않음.
여러 활성화 예상 상태가 겹치면 가장 최근 클릭의 예상 상태 우선.
최소화·숨김이 진행 중인 카드의 기존 포커스 표시는 즉시 제외.[^front-window]

표시할 포커스 창이 없는 경우 다른 카드를 대신 강조하지 않음.[^front-window]
표시 옵션은 [설정](/docs/system/settings.md), 화면별 필터는 [화면 배치](/docs/windows/displays.md) 참조.

유효 상태는 `actionWindowID`에 연결한 예상 상태가 있으면 그 값, 없으면 스냅샷 상태 사용.[^chip]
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
외부 창 제목과 앱 이름이 `Taskbar`여도 번역하지 않고 원문 유지.[^strip-item]

공통 부분은 화면·데스크톱 필터를 통과한 작업끼리 비교하며, 더 보기 메뉴로 넘어갈 작업도 포함.
표시용 제목을 정리해도 창 추적용 제목, 메뉴의 창 제목, 작업표시줄 툴팁의 전체 제목은 유지.[^projection][^chip]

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
[^chip]: [ChipView](/App/Scenes/ChipView.swift), [DockStripView](/App/Scenes/DockStripView.swift), [작업표시줄 설정](/App/Scenes/TaskbarSettingsView.swift), [테마 기본값](/App/Composition/TaskbarTheme.swift), [설정 문구](/Resources/Localizable.xcstrings).
[^title-trim]: [StripSharedAffixTrim](/Core/Support/StripSharedAffixTrim.swift).
[^title-settle]: [WindowTitleSettle](/Core/Support/WindowTitleSettle.swift), [AppComposition](/App/Composition/AppComposition.swift).
[^front-window]: [FrontWindowIndicatorDecision](/Core/Support/FrontWindowIndicatorDecision.swift).
[^tests]: [WindowDisplayTitleTests](/Tests/Unit/WindowDisplayTitleTests.swift), [StripSharedAffixTrimTests](/Tests/Unit/StripSharedAffixTrimTests.swift), [WindowTitleSettleTests](/Tests/Unit/WindowTitleSettleTests.swift), [FrontWindowIndicatorDecisionTests](/Tests/Unit/FrontWindowIndicatorDecisionTests.swift).
