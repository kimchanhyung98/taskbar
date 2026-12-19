---
type: Reference
title: 작업 카드 상호작용
description: 창 카드의 클릭·메뉴·연속 입력·스크롤과 동작 결과 반영 조건.
tags: [taskbar, interaction, actions]
sources:
  - id: actions
    resource: taskbar 저장소의 Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift
    title: 클릭 의도에서 OS 동작 선택
  - id: chip-menu
    resource: taskbar 저장소의 App/Scenes/ChipView.swift, LauncherChip.swift, DockStripView.swift, WindowTitleTooltip.swift, AppMenuFragments.swift 및 Core/Support/WindowListMenuPlan.swift
    title: 작업 카드 메뉴와 창 목록
  - id: runtime
    resource: taskbar 저장소의 App/Composition/AppComposition.swift
    title: 예상 상태와 실행 요청 처리
  - id: settle
    resource: taskbar 저장소의 Core/Support/MinimizeSettleGate.swift
    title: 최소화 직후 복원 요청의 실행 조건
  - id: optimistic
    resource: taskbar 저장소의 Core/Model/WindowModels.swift 및 App/Composition/AppComposition.swift
    title: 예상 상태의 생성·확인·해제
  - id: feedback
    resource: taskbar 저장소의 App/Composition/IntentPipeline/IntentPipeline.swift
    title: 실행 결과와 후속 스냅샷의 조정
  - id: scroll
    resource: taskbar 저장소의 Core/Support/StripWheelScroll.swift 및 App/Scenes/StripWheelScrollInterceptor.swift
    title: 세로 입력의 가로 스크롤 변환
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/WindowActionTests.swift, MinimizeSettleGateTests.swift, FeedbackTickPolicyTests.swift, WindowListMenuPlanTests.swift, WindowTitleTooltipTests.swift 및 StripWheelScrollTests.swift
    title: 카드 동작과 피드백 회귀 테스트
---

# 작업 카드 상호작용

실제 창 카드는 대상 창의 현재 상태에 따라 활성화 또는 최소화.
앱 단위 대체 카드의 기본 클릭은 앱 활성화로 처리.[^actions]
종료한 고정 앱과 시작 메뉴 실행 아이콘의 클릭 규칙은 [앱 구성](/docs/apps/membership.md) 참조.

## 기본 클릭

| 클릭 대상 | 확인 조건 | 선택 동작 |
|---|---|---|
| 실제 창 | 활성 상태이며 앱·포커스 창이 전면이고 다른 창에 가리지 않음 | 창 최소화 |
| 실제 창 | 다른 창·앱이 전면 | 대상 창 활성화 |
| 실제 창 | 최소화 또는 앱 숨김 상태 | 대상 창 활성화 |
| 앱 단위 대체 카드 | 전면 여부와 관계없음 | 앱 활성화 |
| 결합 버튼 | 현재 화면에 표시할 작업이 같은 앱에 2개 이상 | 창 선택·닫기 메뉴 표시 |

작업표시줄 설정의 `전면 창의 버튼을 클릭하면 최소화`를 끄면 첫 행의 조건에서도 최소화하지 않고 대상 창 활성화.
이 설정은 기본 켜기이며, 결합 버튼의 창 선택 메뉴와 오른쪽 클릭 메뉴의 최소화·복원 항목은 설정과 관계없이 유지.[^chip-menu]
결합 버튼이 작업 하나만 대표하면 해당 작업의 기본 클릭 규칙 적용.
고정 영역에서 작업을 대표하는 버튼도 같은 규칙 사용.[^chip-menu]
실제 창의 활성 여부와 앱의 전면 여부를 함께 확인.
활성 창 토글은 메인 스레드 밖에서 AX 포커스 창 ID와 현재 CG 화면 목록을 읽어 가림 여부까지 확인.
조회 전후에 앱 전면 상태를 확인하며, 조회 후 현재 PID·CG ID가 다르거나 닫힘·소멸 상태이면 요청 폐기.
조회 중 같은 창을 다시 누르면 이전 조회를 취소하고 활성화 요청.
필요한 창 정보가 없거나 확인할 수 없으면 최소화 대신 활성화.[^actions][^feedback]

같은 앱의 다른 창 활성화가 아직 반영되지 않았다면 기존 활성 표시만으로 최소화하지 않음.
이 경우 대상 창 활성화를 선택하여 뒤쪽 창을 잘못 최소화하는 상황 방지.[^actions]

다른 창의 활성화 진행 여부는 같은 PID의 창만 비교.[^optimistic]
상대 창에 예상 `active`가 있고 실제 스냅샷은 아직 `active`가 아니면 진행 중으로 판정.[^optimistic]
클릭한 창에도 예상 `active`가 있고 그 시각이 상대 창보다 더 최신이면 전면 확인 단계로 진행.[^optimistic][^feedback]
두 예상 시각이 같으면 상대 창 활성화 진행 중으로 처리.[^optimistic]
이 보호 규칙은 기본 활성화된 `staleActiveGuard` 설정에 종속.[^actions]

스냅샷에 클릭 대상 ID가 없으면 계획 단계에서는 활성화 요청 반환.[^actions]
계획 결과만으로 대상의 존재나 OS 동작 성공을 확정하지 않음.[^actions][^runtime]
메뉴에서 지정한 활성화·최소화·숨김·닫기·종료·새 창 의도는 클릭 전환 판정을 거치지 않고 대응 동작으로 변환.[^actions]

네이티브 탭 카드의 클릭은 현재 대표 탭에 전달.
카드 표시 단위와 대표 선택 기준은 [작업표시줄 구성](/docs/taskbar/overview.md) 참조.

## 창 미리보기

추천 설정은 미리보기를 끄고 Windows 10·11은 켬.
설정 → 작업표시줄 → 창 미리보기 표시에서 변경하며 macOS 14 이상은 화면 기록 권한이 있을 때 썸네일 표시.
macOS 12·13 또는 캡처 불가 상태에서는 아이콘·제목의 카드 사용.
카드 크기는 창의 가로세로 비율에 맞추고, 창이 없는 앱은 작은 카드로 표시.
첫 창을 기다리는 작업 버튼에는 미리보기 카드를 표시하지 않으며 필요한 경우 제목과 배지만 도구 설명으로 표시.
포인터가 미리보기 패널 위에 있는 동안에는 같은 카드의 크기를 유지해 열기·닫기 위치가 바뀌지 않도록 함.
최소화한 창과 숨긴 앱의 창은 캡처가 가능하면 복원하지 않고 정지 이미지로 표시.
선택한 창을 복원하거나 앱 숨김을 해제하면 라이브 미리보기를 재개.

포인터를 올리는 동작은 창의 포커스를 바꾸지 않음.

설정의 미리보기 배치에서 가로 카드형과 단일 카드형 선택.
기본 가로 카드형은 화면 폭에 맞춰 최대 3개 창을 표시하며, 나머지는 이전·다음 버튼으로 페이지 전환.
단일 카드형은 같은 버튼으로 창 하나씩 전환.
가로 카드에 포인터를 올리면 해당 창을 선택하고, 최소화·숨김 상태가 아니면 라이브 캡처로 전환.
각 카드의 본문 클릭은 해당 창을 활성화하고 빨간 버튼은 해당 대표 창 하나만 닫음.
저장하지 않은 변경 사항이 있으면 대상 앱이 저장 여부를 물을 수 있음.
창 없는 일반 앱의 빨간 버튼은 창 부재를 다시 확인한 뒤 앱 종료 요청.
Finder·Taskbar는 제외.
캡처 수명·이탈 유예·대상 재검증·OS 검증 한계는 [미리보기 패널](/docs/taskbar/panels.md#창-미리보기) 참조.

## 클릭 직후와 연속 입력

클릭 의도를 OS 동작으로 변환한 뒤 예상 상태를 먼저 반영.
최소화를 요청한 다음 바로 다시 누르면, 아직 이전 스냅샷이 보여도 복원 요청으로 판단.[^runtime][^actions]

표시·활성화·최소화 입력은 기존 요청의 처리 중 상태만으로 차단하지 않음.
닫기·종료는 같은 창에 처리 중인 요청이 있으면 중복 실행을 막음.[^runtime]

예상 상태는 실제 창 상태의 영구 대체값이 아님.
OS 실행 결과와 이후 스냅샷을 받아 다시 조정.[^runtime][^feedback]

처리 순서는 같은 창의 대기 요청 취소, 닫기·종료 중복 검사, 이전 비동기 계획 취소, 동작 계획과 필요한 전면 확인, 예상 상태 기록, 처리 중 피드백 기록, 최소화 대기 판정, 실행 큐 전달.[^runtime][^feedback]
닫기·종료 중복 검사는 앱 전체가 아닌 창 ID별 처리 중 상태에 적용.[^runtime][^feedback]
허용한 새 입력은 같은 창의 이전 실행 식별자를 무효화하고, 계획이 끝나면 새 `RequestID`와 `pending` 피드백 기록.
늦은 이전 요청의 성공·실패 결과는 새 요청의 피드백을 변경하지 않음.[^feedback]
실행 큐는 `.userInitiated` 동시 큐이며, 실행에 넘길 스냅샷은 실제 큐 전달 시점에 확보.[^runtime]

### 예상 상태의 생명주기

| 계획한 동작 | 기록하는 예상 상태 |
|---|---|
| 활성화 | `active` |
| 최소화 | `minimized` |
| 앱 숨기기 | `hidden` |
| 닫기·앱 종료·새 창 | 새 예상 상태를 기록하지 않음 |

앱 숨기기는 클릭한 창 ID에만 예상 상태를 기록하며 같은 앱의 다른 카드는 후속 스냅샷 사용.[^optimistic]
기록값은 상태·생성 시각·포커스 이전 유예 여부·시스템 예측 여부로 구성.[^optimistic]
최소화 상태에서 복원을 계획한 활성화에는 포커스 이전 유예 부여.[^optimistic]

다음 조건을 순서대로 검사하여 예상 상태 제거.[^optimistic]

1. 생성 후 4초 초과.
2. 실제 스냅샷에서 해당 창이 사라짐.
3. 실제 상태가 예상 상태와 일치.
4. 예상 최소화·숨김에 대해 실제 상태가 `disappeared`로 확인.
5. 시스템이 예측한 활성 창이 실제로 최소화·숨김 상태로 확인.
6. 같은 PID의 다른 창이 신뢰할 수 있는 활성 창으로 확인.

다른 창에 예상 최소화·숨김이 남아 있으면 그 창의 기존 실제 `active`는 교체 근거에서 제외.[^optimistic]
포커스 이전 유예가 있으면 생성 후 1.5초 이하 동안 다른 활성 창으로 인한 제거 보류.[^optimistic]
다만 같은 PID의 다른 창에도 예상 `active`가 있으면 유예 중에도 제거.[^optimistic]
기한 초과 시 현재 실제 상태로 돌아가며 예상 상태 제거 자체로 추가 오류 알림을 띄우지 않음.[^optimistic]

최소화·닫기 실행에서 다음 포커스 창을 예측하면 그 창에 시스템 예상 활성 상태를 기록 가능.[^runtime]
이미 예상 상태가 있거나 현재 스냅샷에서 최소화·숨김이면 시스템 예측을 기록하지 않음.
예측 콜백도 해당 실행 식별자가 아직 유효할 때만 반영.[^runtime]

## 최소화 직후 복원

최소화를 해제한 창이 연결된 모든 화면에서 완전히 벗어났을 때만 [위치 보정](/docs/windows/displays.md#최소화-해제-후-위치-보정)을 적용.
일부가 보이는 창은 사용자가 둔 위치를 유지.

같은 창에 최소화를 요청한 직후 복원 입력이 오면 최소화가 적용되었는지 확인.
스냅샷이 최소화를 확인하면 바로 복원 요청 실행.
확인하지 못해도 최소화 요청 후 1초가 지나면 복원 요청 실행.[^settle]

이 대기는 해당 창의 활성화 요청에만 적용.
다른 창의 클릭이나 최소화·숨김 요청을 함께 대기시키지 않음.
같은 창의 새 입력이 오면 아직 실행하지 않은 이전 대기 요청 취소.[^settle][^runtime]

최소화 요청 후 2초 안의 활성화에는 직전 최소화 요청 사실을 실행 계층에 전달.
실행 계층이 오래된 스냅샷만 보고 일반 앱 활성화로 처리하지 않도록 하는 조건.[^settle][^runtime]

경과 시간이 정확히 1초이면 실행 허용, 정확히 2초이면 직전 최소화 정보 전달 종료.[^settle]
시계 역전으로 경과 시간이 음수이면 대기 없이 실행하고 직전 최소화 정보도 전달하지 않음.[^settle]
최소화 API가 즉시 실패를 반환해도 최근 최소화 시각은 지우지 않음.[^runtime]
최소화 애니메이션 중 즉시 읽은 상태가 오래된 값일 가능성을 유지하기 위한 경계.[^runtime]
대기 요청은 창 ID와 UUID 세대를 가진 `RequestID`로 식별하며, 취소 후 도착한 이전 타이머는 실행하지 않음.[^runtime]
새 입력이 대기 요청을 취소하면 이전 피드백을 실패로 전환한 뒤 중복 검사 수행.[^runtime]

## 오른쪽 클릭 메뉴

| 항목 | 대상과 의미 |
|---|---|
| New Window | 실제 창 카드에서 해당 앱의 새 창 요청 |
| New Tab / New Private Window | Safari·Chrome·Firefox의 새 탭 또는 비공개 창 요청 |
| Minimize / Restore | 현재 유효 상태에 따라 최소화 또는 복원 |
| Hide App / Show | 해당 앱 전체 숨기기 또는 표시 |
| Close Window | 카드가 대표하는 창 닫기 |
| Quit | Finder를 제외한 해당 앱 종료 |

오른쪽 클릭과 Control+왼쪽 클릭은 같은 네이티브 메뉴 경로 사용.
메뉴를 열 때 현재 상태와 설정을 다시 확인.
막 최소화한 카드를 오른쪽 클릭하면 예상 상태를 사용해 복원 항목 선택.[^chip-menu]

앱 단위 대체 카드에는 창 최소화·창 닫기 대신 앱 표시·숨기기와 종료 제공.
네이티브 탭 카드에서 `Close Window`를 선택하면 카드의 모든 구성 창에 닫기 요청.[^chip-menu]

실행 중인 Finder의 고정 아이콘과 창 카드에는 폴더 이동·서버 연결 명령 제공.
Finder의 고정 아이콘과 창 카드에는 앱 종료·강제 종료 항목을 표시하지 않음.
앱 고정·해제는 [앱 구성](/docs/apps/membership.md)에서 정의.[^chip-menu]

작업을 2개 이상 대표하는 결합 버튼은 기본 클릭과 같은 창 선택·닫기 메뉴에 Finder·브라우저 전용 명령과 고정·해제 항목을 추가.
창 선택 시 표시 슬롯과 대표 창 ID·CG 창 번호·PID가 여전히 같은지 확인.
닫기 하위 메뉴에서도 같은 대상을 확인하고 선택한 슬롯의 현재 구성 창 모두에 닫기 요청.
여러 PID가 섞인 결합 버튼에서는 앱 종료·강제 종료를 제공하지 않음.[^chip-menu]

브라우저 명령은 카드의 PID를 전달해 해당 프로세스에만 요청.
대상이 이미 종료됐으면 다른 인스턴스로 전환하지 않음.
지원 앱과 메뉴 탐색·권한·실패 조건은 [브라우저 메뉴 명령](/docs/windows/accessibility.md#브라우저-메뉴-명령) 참조.
보통 종료 항목은 `Quit App`이며 메뉴가 열린 상태에서 Option을 누르면 `Force Quit`으로 대체.[^chip-menu]
번들 ID가 없거나 Taskbar 자신의 번들 ID이면 강제 종료 대체 항목 없음.[^chip-menu]
작업 카드의 강제 종료는 선택한 카드의 PID와 번들 ID가 일치할 때만 제공.[^chip-menu]
메뉴를 열 때 저장한 프로세스 시작 시각을 선택 시 다시 확인하고, 이미 종료됐거나 PID가 재사용됐으면 요청하지 않음.
작업을 대표하지 않는 고정 실행 아이콘(`LauncherChip`)은 메뉴를 열 때 확인한 해당 앱의 일반 실행 인스턴스 전체에 강제 종료 요청.[^chip-menu]
이 강제 종료는 창별 `IntentPipeline` 대기·피드백 경로를 거치지 않음.[^chip-menu]

## 앱 아이콘의 창 목록

실행 중인 앱의 `LauncherChip`과 앱 단위 대체 카드는 같은 번들 ID의 창 목록을 제공.
결합 버튼의 창 선택 메뉴는 현재 작업표시줄에 표시하는 작업만 대상으로 구성.[^chip-menu]

- 같은 네이티브 탭 그룹은 목록 한 행으로 병합.
- 앱 단위 대체 항목, 닫기 처리 중 항목, 사라진 항목은 제외.
- 포커스 창은 체크 표시.
- 그룹 전체가 최소화된 경우에만 최소화 표시.
- 행 선택 시 해당 그룹의 대표 창 활성화.[^chip-menu]

목록은 오른쪽 클릭 시 보유한 스냅샷으로 구성.
이 경로에서 OS 창 목록을 새로 조회하지 않음.[^chip-menu]

창 목록은 스냅샷의 `orderedWindowIDs` 순서로 검사하고 같은 `groupID`를 첫 등장 위치에 병합.[^chip-menu]
대표는 첫 활성 창, 첫 비최소화·비숨김 창, 그룹의 첫 창 순서로 선택.[^chip-menu]
마지막 대체 선택은 작업 카드의 가장 작은 CG 창 ID 선택과 다른 계약.[^chip-menu]
대표가 활성 상태이면 포커스 표시를 우선 적용하고, 그 외에 모든 구성 창이 최소화된 경우만 최소화 표시.[^chip-menu]
활성 창도 없고 숨김·최소화 창이 섞여 있으면 상태 표시 없음.[^chip-menu]
메뉴 제목은 원래 제목의 빈 값 대체만 적용하며 작업 카드용 접두사·접미사 축약은 적용하지 않음.[^chip-menu]

## 카드가 화면 폭을 넘을 때

작업 영역은 설정에 따라 가로 스크롤 또는 ‘더 많은 창’ 메뉴 사용.
메뉴의 단일 작업을 선택하면 창을 활성화하고, 여러 작업을 묶은 항목에서는 하위 메뉴로 창 선택·닫기 제공.
고정 앱 영역은 항상 가로 스크롤 사용.[^chip-menu]

가로 스크롤 영역에서 내용이 넘칠 때만 세로 입력을 가로 이동으로 변환.
세로 값이 0이거나 `|deltaY| ≤ |deltaX|`이면 기본 스크롤 처리에 위임.[^scroll]
부호는 장치 방향 반전이면 -1, 그 외에는 +1.[^scroll]
연속 입력의 가로 이동량은 `부호 × deltaY`, 불연속 입력은 `clamp(부호 × deltaY × 56 × 배율, -120, 120)`.[^scroll]
배율은 작업표시줄 설정의 `마우스 휠 스크롤 속도`이며 느리게 0.5, 보통 1, 빠르게 2를 사용하고 기본값은 보통.
배율은 불연속 입력에만 적용하며 축 판정·방향 부호·이벤트당 상한 120pt와 연속 입력의 1:1 이동은 바꾸지 않음.[^scroll]
스크롤 위치는 `현재 X + 이동량`을 0부터 최대 가로 넘침 범위 안으로 제한.[^scroll]
내용 넘침이 없거나 실제 `NSScrollView`를 찾지 못하면 변환 경로를 수행하지 않음.[^scroll]
같은 창에서 휠 입력 영역의 중앙을 포함하는 스크롤 뷰만 선택.
입력 영역이 비어 있거나 창에 연결되지 않으면 선택하지 않으며, 캐시된 스크롤 뷰도 매번 같은 조건으로 확인.[^scroll]

## 실행 결과와 상태 경계

`LifecycleActionPlanner`는 즉시 실행 요청 또는 전면 확인이 필요한 계획을 반환.
`IntentPipeline`이 필요한 비동기 확인과 최신 상태 대조 후 `PlatformActionRequest` 확정.
`AppRuntime`은 최신 스냅샷과 함께 실행 요청을 작업 큐에 전달.
`IntentPipeline`은 실행 결과와 후속 스냅샷으로 처리 상태 갱신.[^actions][^runtime][^feedback]

처리 중 피드백은 4초를 넘으면 실패 상태로 전환.
성공·실패 피드백은 1.5초간 유지.
즉시 조회에서는 실패했어도 후속 스냅샷에서 목표 상태가 확인되면 성공으로 정정 가능.[^feedback]

활성화와 새 창 요청은 실행 계층이 성공을 반환하면 즉시 성공으로 기록.
새 창은 기존 카드와 다른 식별자로 생기므로 기존 카드 상태가 바뀌기를 기다리지 않음.[^feedback]

| 피드백 동작 | 스냅샷에서 성공으로 확인하는 상태 |
|---|---|
| 활성화 | 대상 창 `active` |
| 최소화 | 대상 창 `minimized` 또는 `disappeared` |
| 앱 숨기기 | 대상 창 `hidden` 또는 `disappeared` |
| 창 닫기 | 대상 창 `closedPending` 또는 ID 자체가 없음 |
| 앱 종료 | 대상 창 레코드의 상태가 `disappeared` |
| 새 창 | 기존 카드 스냅샷으로 성공 확인하지 않음 |

앱 종료 피드백은 대상 ID가 사전에서 없어진 사실만으로 성공 처리하지 않음.[^feedback]
피드백은 OS 최종 상태 전체를 증명하는 결과가 아니라 이 표와 실행 반환값에 따른 내부 상태.[^feedback]
처리 중 상태가 정확히 4초이면 유지하며 4초를 초과한 조정에서 실패로 전환.[^feedback]
성공·실패 상태는 마지막 상태 전환 후 정확히 1.5초까지 유지하고 초과하면 제거.[^feedback]
같은 성공 상태가 다시 확인되어도 전환 시각을 연장하지 않음.[^feedback]
실패 상태가 남아 있는 동안 목표 상태가 확인되면 성공으로 바꾸고 그 시각부터 1.5초 유지.[^feedback]
피드백 또는 예상 상태가 있는 동안만 0.5초 주기·0.05초 허용 오차의 조정 타이머 사용.[^runtime]

피드백과 예상 상태는 실행 중 메모리 상태.
앱 실행을 멈추면 진행 중 계획과 상태 조정 타이머를 중단하고 실행 식별자·피드백·예상 상태 초기화.
뒤늦은 이전 실행 콜백은 새 실행 상태를 변경하거나 타이머를 다시 시작하지 않음.
표시 피드백의 만료와 실행 식별자의 수명은 별개이며, 유효한 실행 식별자는 완료 또는 새 입력·초기화로 해제.[^runtime][^feedback]

## 테스트가 고정하는 계약

| 테스트 | 확인 범위 |
|---|---|
| `WindowActionTests` | 포커스·가림 판단, 비동기 조회의 최신 창 대조·취소, 예상 상태와 재시작 피드백 |
| `WindowTitleTooltipTests` | 대표 창 교체 감지, 결합 메뉴에서 현재 탭 전체 닫기 대상 선택 |
| `MinimizeSettleGateTests` | 확인 즉시 실행, 1초 상한, 2초 선행 요청 정보 |
| `FeedbackTickPolicyTests` | 늦은 실행 결과 차단, 표시·실행 수명 분리, 상태 정정·만료·타이머 조건 |
| `WindowListMenuPlanTests` | 그룹 병합, 대체 항목 제외, 최소화 표시 조건 |
| `StripWheelScrollTests` | 입력 방향 선택, 연속·불연속 입력 환산과 상한 |
| `WheelScrollTargetTests` | 인접 영역 선택, 위치 이동 뒤 캐시 갱신, 다른 창·빈 영역·창 없는 계층 제외 |

위 테스트는 판단과 상태 전이를 확인하는 범위.
실제 앱의 권한·포커스·애니메이션 결과는 [실행 검증](/docs/development/verification.md)의 별도 확인 대상.[^tests]

[^actions]: [LifecycleActionPlanner](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift).
[^chip-menu]: [ChipView](/App/Scenes/ChipView.swift), [LauncherChip](/App/Scenes/LauncherChip.swift), [DockStripView](/App/Scenes/DockStripView.swift), [WindowPreviewTarget](/App/Scenes/WindowTitleTooltip.swift), [WindowListMenuPlan](/Core/Support/WindowListMenuPlan.swift), [AppMenuFragments](/App/Scenes/AppMenuFragments.swift).
[^runtime]: [AppComposition](/App/Composition/AppComposition.swift).
[^settle]: [MinimizeSettleGate](/Core/Support/MinimizeSettleGate.swift).
[^optimistic]: [WindowModels의 OptimisticWindowState](/Core/Model/WindowModels.swift), [AppComposition](/App/Composition/AppComposition.swift).
[^feedback]: [IntentPipeline](/App/Composition/IntentPipeline/IntentPipeline.swift).
[^scroll]: [StripWheelScroll](/Core/Support/StripWheelScroll.swift), [StripWheelScrollInterceptor](/App/Scenes/StripWheelScrollInterceptor.swift).
[^tests]: [WindowActionTests](/Tests/Unit/WindowActionTests.swift), [MinimizeSettleGateTests](/Tests/Unit/MinimizeSettleGateTests.swift), [FeedbackTickPolicyTests](/Tests/Unit/FeedbackTickPolicyTests.swift), [WindowListMenuPlanTests](/Tests/Unit/WindowListMenuPlanTests.swift), [WindowTitleTooltipTests](/Tests/Unit/WindowTitleTooltipTests.swift), [StripWheelScrollTests](/Tests/Unit/StripWheelScrollTests.swift).
