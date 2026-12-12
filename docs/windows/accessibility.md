---
type: Reference
title: Accessibility 읽기와 창 명령
description: AX 읽기 결과, 창 핸들 매칭, 캐시, 창 명령과 실패 판정의 실행 계약.
tags: [windows, accessibility, actions]
sources:
  - id: reader
    resource: taskbar 저장소의 Platform/Accessibility/AXWindowReader.swift
    title: AX 읽기 결과와 창 프레임 쓰기
  - id: match
    resource: taskbar 저장소의 Platform/Accessibility/AXWindowMatchPolicy.swift 및 Core/Model/WindowFrameMatchPolicy.swift
    title: 제목·프레임 매칭 점수
  - id: cache
    resource: taskbar 저장소의 Platform/Accessibility/AXElementCache.swift, Platform/AppTracking/AppTracker.swift 및 WindowSeatReconciler.swift
    title: AX 요소 캐시의 저장·제거와 이전 창 제목 보존
  - id: executor
    resource: taskbar 저장소의 Platform/Accessibility/AccessibilityWindowActionExecutor.swift, PlatformActionExecutor.swift 및 Platform/AppTracking/ProcessLiveness.swift
    title: 실제 창 명령과 앱 단위 대체 동작
  - id: browser
    resource: taskbar 저장소의 Platform/Accessibility/BrowserMenuCommand.swift 및 Tests/Unit/BrowserMenuCommandTests.swift
    title: 브라우저 메뉴 식별과 실행 조건
  - id: handoff
    resource: taskbar 저장소의 Core/Support/MinimizeHandoffTarget.swift
    title: 최소화·닫기 전 포커스 인계
  - id: finder
    resource: taskbar 저장소의 Platform/Finder/FinderNewWindowOpener.swift 및 Core/Support/FinderNewWindowTarget.swift
    title: 창 없는 Finder의 새 창 요청
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/AXWindowReaderResultTests.swift, AppTrackerReadSemanticsTests.swift, ActionExecutionSwitchesTests.swift, WindowPreviewActionPlanTests.swift, AXElementCacheTests.swift, WindowActionTests.swift, WindowEligibilityTests.swift 및 MinimizeHandoffTargetTests.swift
    title: 결과 구분·핸들 선택·포커스 인계 회귀 테스트
---

# Accessibility 읽기와 창 명령

창 목록 수집과 창 조작에 사용하는 AX API 계약.
사용자 의도를 고르는 [작업 조작](/docs/taskbar/interaction.md)과 창 목록을 유지하는 [창 추적](/docs/windows/tracking.md)의 하위 실행 계층.[^reader][^executor]
권한 확인·안내·복구는 [권한](/docs/system/permissions.md) 참조.

## 구성과 입출력

| 구성 요소 | 입력 | 출력 |
|---|---|---|
| `AXWindowReader` | PID, AX 요소, 선택적 timeout | 창 목록·속성·핸들·프레임 쓰기 결과 |
| `AXWindowMatchPolicy` | 대상 제목·프레임, 선택적 CG ID 일치 조건과 후보 목록 | 조건을 만족하는 유일한 최저 점수 후보 또는 없음 |
| `AXElementCache` | PID와 CG 창 ID | 이전 수집에서 얻은 AX 요소 |
| `AccessibilityWindowActionExecutor` | 구체적인 창 핸들 | 명령 성공 여부와 최소화 확인값 |
| `PlatformActionExecutor` | 명령, 해당 시점 스냅샷, 직전 최소화 선행 정보 | 실행 성공 여부 |

`PlatformActionExecutor.execute`는 요청의 `windowID`가 스냅샷에 없으면 실패 반환.
`app-*` 항목은 앱 단위 실행으로 바로 분기.
실제 창의 새 창·앱 숨김·앱 종료 요청도 창 핸들 없이 실행.[^executor]

## 창 목록과 개별 속성의 결과

`AXWindowReadResult`는 `.success([AXWindowSnapshot])`와 `.unread(AXError)` 구분.
성공한 빈 배열은 읽기 실패와 다른 상태.
`windowsOrEmpty`는 호환용으로 읽기 실패를 빈 배열에 매핑하므로, 상태 보존이 필요한 추적 경로는 원래 결과형 사용.[^reader]

1. `AXUIElementCreateApplication(pid)`로 앱 요소 생성.
2. 지정된 timeout을 앱 요소에 설정.
3. `kAXWindowsAttribute`에서 창 요소 배열 읽기.
4. `kAXFocusedWindowAttribute`에서 포커스 창 요소 읽기.
5. 각 창 요소에 timeout을 설정하고 창 ID·제목·프레임·role·subrole·최소화 상태 읽기.[^reader]

배열 읽기 실패 또는 결과 타입 불일치 시 `.unread` 반환.
타입 불일치에는 실제 반환된 AX 오류 코드가 그대로 사용되므로 `.unread(.success)`도 표현 가능.
포커스 상태는 읽은 포커스 요소와 창 요소의 `CFEqual` 결과.
포커스 요소를 못 읽으면 각 창의 `isFocusedWindow = false`.
최소화 속성은 `Bool?`인 `isMinimizedRead`로 읽기 여부 보존.
일반 `isMinimized` 필드는 읽지 못한 경우 `false`.
위치·크기 속성이 올바른 `AXValue`의 CGPoint·CGSize가 아니면 프레임 없음.[^reader]

| 제목 결과 | 분류 | 기존 제목과 결합 |
|---|---|---|
| 성공한 비어 있지 않은 문자열 | `.value(trimmed)` | 새 제목 사용 |
| 성공한 공백 문자열 | `.empty` | 빈 제목으로 변경 |
| `attributeUnsupported`·`noValue` | `.empty` | 빈 제목으로 변경 |
| 성공했지만 문자열 타입 아님 | `.unread(.failure)` | 이전 제목 또는 빈 문자열 |
| 그 밖의 오류 | `.unread(error)` | 이전 제목 또는 빈 문자열 |

제목 앞뒤 공백과 줄바꿈 제거.
추적기는 같은 CG ID를 유지할 때만 이전 제목 전달.
대표 탭 교체·탭 분리·새 창 생성은 이전 탭의 제목을 상속하지 않음.[^reader][^cache][^tests]

## CG 창 ID 추출

동적 심벌 `_AXUIElementGetWindow`를 우선 탐색하고 `AXUIElementGetWindow`를 다음 후보로 사용.
탐색 위치는 ApplicationServices와 그 안의 HIServices 프레임워크.
브리지 실패 시 `AXWindowID`, `AXWindowNumber` 속성 순서로 확인.
속성의 숫자 또는 앞뒤 공백을 제거한 UInt32 문자열 허용.
ID 0과 변환 실패는 식별 불가로 처리.[^reader]

캐시 검증의 `matchesCGWindowID`는 브리지로만 확인.
이 검증에서는 숫자 속성 대체 경로를 사용하지 않음.[^reader]

## timeout과 재시도 단위

| 경로 | 설정값·시도 |
|---|---|
| 기본 이벤트·주기 창 수집 | AX messaging timeout 0.1초 |
| 캐시한 요소의 CG ID 검증 | AX messaging timeout 0.05초 |
| CG ID로 새 핸들 찾기 | 기본 전체 탐색 deadline 0.1초 |
| 제목·프레임으로 핸들 찾기 | 요소별 messaging timeout 0.5초 |
| 앱 단위 활성화의 창 조회 | messaging timeout 0.3초 |
| 프레임 읽기·쓰기 | 기본 messaging timeout 0.1초 |

messaging timeout은 각 AX 통신의 설정값이며 전체 창 열거의 완료 제한 아님.
여러 창의 여러 속성을 순차 조회하므로 총 소요 시간은 설정값보다 길어질 수 있음.
timeout을 지정한 목록 읽기는 각 일반 속성에 1회 시도.
포커스 요소 읽기는 기본 2회 시도 유지.
timeout 없는 읽기는 시스템 timeout과 기본 2회 시도 사용.
공통 속성 읽기는 `cannotComplete`일 때만 즉시 재시도하며 다른 오류는 바로 반환.[^reader]

CG ID 핸들 탐색은 monotonic deadline까지 남은 시간을 매 호출 전에 다시 설정.
AX 호출 자체가 반환해야 다음 deadline을 검사하므로 엄격한 전체 실행 시간 보장은 아님.[^reader]

## 창 핸들 선택 우선순위

1. PID·CG ID 캐시의 AX 요소 검증.
2. 현재 앱의 포커스 창, 메인 창, 전체 창 목록 순서로 CG ID 일치 확인.
3. 전체 창 목록에서 제목·프레임 점수로 유일한 후보 선택.[^reader][^executor]

기본 설정은 캐시와 CG ID 경로 사용.
CG ID가 없으면 3단계로 바로 이동.
Finder 창 명령과 일반 창 활성화는 숨긴 앱을 먼저 숨김 해제하고 최대 0.2초 동안 상태 전환 대기.
방금 숨김 해제한 앱은 캐시와 CG ID 경로를 모두 건너뜀.
Finder 또는 방금 숨김 해제한 앱의 3단계는 최대 3회 시도하며 재시도 간격은 150ms.
그 밖의 일반 앱은 1회 시도.
빠른 경로로 얻은 핸들에도 스냅샷의 제목·프레임을 채워 후속 재탐색에 사용.[^executor][^tests]
닫기 또는 숨김 해제 직후의 최소화 요청에 대상 CG ID가 있으면 3단계와 재시도에서 같은 ID가 확인된 후보만 허용.
후보의 ID를 읽지 못하거나 다른 ID이면 제목·프레임이 같아도 제외.
활성화 요청과 숨김 해제를 거치지 않은 최소화 요청에는 이 추가 조건을 적용하지 않음.[^executor][^match]

## 제목·프레임 매칭

제목 정규화는 앞뒤 공백 제거와 소문자 변환.
후보 점수는 작을수록 우선.[^match]

| 입력 조건 | 후보 처리 |
|---|---|
| 대상 제목 없음 | 제목 비교 생략 |
| 대상 제목 있는데 후보 제목 없음 | 제외 |
| 정규화 제목 일치 | 제목 점수 0 |
| 한 제목이 다른 제목을 포함 | 제목 점수 25 |
| 제목 불일치 | 제외 |
| 대상 프레임 없음 | 프레임 비교 생략 |
| 대상 프레임 있는데 후보 프레임 없음 | 제외 |
| x·y·너비·높이 중 하나라도 차이 24pt 초과 | 제외 |
| 나머지 프레임 | 네 차이의 절댓값 합을 정수로 변환하여 점수에 합산 |

최저 점수 후보가 정확히 하나일 때만 핸들 반환.
최저 점수 동률은 실패이며 첫 번째 후보를 임의 선택하지 않음.
제목·프레임이 모두 없는 경우 후보 하나만 선택 가능.[^match][^tests]

## AX 요소 캐시

캐시 키는 `(pid, cgWindowID)`이며 값은 AX 요소.
PID가 0 이하이거나 CG ID가 0이면 저장·조회 거부.
공유 캐시는 잠금으로 보호하고 `DockSnapshot`에는 넣지 않음.
AX 조회에 성공하면 적격 창을 저장.
CG 목록도 정상 수집했을 때만 전체 layer-0 ID 집합에 없는 해당 PID 항목 제거.[^cache]

| 검증·이벤트 | 캐시 처리 |
|---|---|
| 요소의 현재 CG ID가 기대값과 같음 | 캐시 핸들 사용 |
| 현재 CG ID를 읽었지만 기대값과 다름 | 해당 캐시 삭제 후 다음 경로 |
| 현재 CG ID를 읽지 못함 | 캐시 유지 후 다음 경로 |
| AX 목록에서만 사라짐 | 그 이유만으로 삭제하지 않음 |
| 창 소멸 알림 | 해당 PID·CG ID 삭제 |
| Finder를 포함한 앱 제거·프로세스 소멸 정리 | 해당 PID 전체 삭제 |

`AppTracker.stop()`은 공유 AX 캐시 전체 초기화를 호출하지 않음.
따라서 캐시 존재만으로 유효성을 신뢰하지 않고 실행 때 CG ID 재검증.[^cache]

## 토글의 전면 창 확인

`PlatformActionExecutor.isWindowFrontmost`는 대상 CG ID가 있어야 수행.
앱의 AX 포커스 창과 그 CG ID를 읽고 대상 번호와 비교.
앱·창 요소의 messaging timeout은 각각 0.1초이며 읽기 시도는 각 1회.
현재 화면의 CG 목록에서 PID·CG ID가 일치하는 대상과 유효한 프레임·양의 alpha를 요구.
대상 앞에 겹치는 창이 있거나 필요한 속성을 읽지 못하면 확인 실패.
Taskbar 자신의 창, 음수 layer, alpha 0인 창은 가림에서 제외.
앱 전면 여부와 조회 후 창의 동일성은 상위 `IntentPipeline`이 확인.[^executor]

## 활성화·최소화 해제

다른 앱의 `.active`·`.inactive` 창 활성화는 핸들 조회 전에 CG ID로 조기 포커스 요청.
최소화 선행 정보가 있거나 창이 최소화·숨김 상태이면 조기 요청 생략.
숨겨진 Finder 또는 일반 앱의 창 활성화 요청은 먼저 `unhide()` 후 20ms 간격으로 최대 0.2초 확인.
Finder의 창 단위 요청은 이후에도 구체적인 창 핸들 경로 유지.[^executor]

최소화 여부의 긍정 정보는 `forcedMinimizedPrior` 또는 스냅샷 `.minimized`.
둘 다 없으면 AX 최소화 속성을 새로 읽어 확인.
최소화 확인 시 `kAXMinimized = false` 쓰기.
쓰기 실패이면 활성화 실패를 반환하고 이후 포커스·raise 실행은 생략.
동일 PID의 다른 모든 창이 `.minimized`인 경우에만 복원 직전 앱 앞쪽 전환 허용.
숨김·비활성 등 최소화 이외의 형제 창이 하나라도 있으면 사전 전환 금지.[^executor]

직전 최소화 요청으로 생긴 선행 정보가 있고 사전 전환하지 않았다면 CG layer-0 화면 표시를 2ms 간격으로 최대 0.9초 대기.
대기 만료 후에도 다음 포커스 단계 진행.
복원 직후 알려진 CG ID로 SkyLight 포커스 요청 후 `kAXMain = true` 설정.
그 뒤 AX 요소의 CG ID로 SkyLight 포커스와 `kAXRaiseAction` 수행.
SkyLight 경로가 없고 앱도 활성 상태가 아니면 `NSRunningApplication.activate` 사용.[^executor]

일반 창의 성공값은 SkyLight 호출 경로 사용, AX raise 성공, 앱 활성 상태 중 하나.
이 성공값만으로 대상 창의 실제 포커스 완료를 보장하지 않음.
Finder는 AX 포커스 요소가 대상과 같은지 추가 확인.
Finder 확인은 기본 0.6초 동안 100ms 간격이며 필요하면 핸들 재탐색.
각 재탐색 AX 시간까지 포함한 엄격한 0.6초 상한은 아님.[^executor]

## 최소화

1. `kAXMinimized = true` 쓰기.
2. 최소화 속성을 다시 읽어 `true`이면 성공.
3. 확인 실패 시 `kAXMinimizeButton`의 `kAXPressAction` 실행.
4. 버튼 실행 후에도 최소화 속성이 `true`일 때만 성공.[^executor]

최소화 버튼이 없더라도 최종 읽기값이 이미 `true`이면 성공.
버튼 누르기가 실패하면 해당 시도는 실패.
속성을 읽지 못한 `nil`도 확인 성공으로 취급하지 않음.[^executor]

기본 최소화 실패 후 최소화 확인값이 `true`가 아니면 기존 핸들로 120ms 간격 최대 8회 재시도.
방금 숨김 해제한 Finder는 먼저 100ms 대기 후 핸들을 최대 2회 재탐색하는 별도 경로 사용.
이 별도 재탐색 간격은 100ms이며 핸들을 찾으면 그 최소화 결과를 바로 반환.
모든 실패 시 `false` 반환하여 상위 예상 상태 해제에 사용.[^executor]

[WindowLab](/docs/development/window-lab.md)의 `restore(_:requiredCGWindowID:)`는 최소화 해제·raise 후 `false` 읽기 확인.
속성 쓰기 자체가 실패하면 같은 CG 창 번호와 제목·프레임 조건을 만족하는 핸들을 다시 찾아 1회 더 수행.
일반 활성화의 복원 분기는 이 독립 API를 호출하지 않고 위 활성화 순서 사용.[^executor]

## 최소화·닫기 전 포커스 인계

대상 앱이 현재 활성이고 대상 AX 요소가 앱의 포커스 창과 같을 때만 인계 판단.
화면에 보이는 CG layer-0 목록에서 자기 앱을 제외하고 앞뒤 순서 수집.
대상 창 바로 뒤부터 탐색하며 대상이 목록에 없으면 처음부터 탐색.
스냅샷에 없는 창과 최소화·숨김 창은 제외.[^executor][^handoff]

첫 적격 후보가 같은 PID이면 형제 창의 자동 인계를 예측하고 앱 전환 생략.
다른 PID이면 해당 창을 인계 대상으로 선택.
인계 대상의 예상 활성 상태는 실제 최소화·닫기보다 먼저 상위 계층에 전달.[^handoff][^executor]

앞쪽 앱 전환은 SkyLight의 `kCPSNoWindows = 0x400`을 먼저 사용.
불가능하면 앱 요소의 `kAXFrontmost = true` 쓰기.
원래 앱의 비활성화를 2ms 간격으로 확인하되 AX messaging timeout은 0.05초.
최소화의 비활성화 확인 한도는 0.1초, 닫기는 0.5초.
최소화의 최초 포커스 읽기는 한 번이며 닫기는 `cannotComplete`에 한해 최대 0.5초 재확인.
비활성화 확인 시간이 지나도 요청한 작업은 진행.[^executor]

최초 시도 또는 재시도로 최소화·닫기에 성공한 경우에만 인계 마무리.
사전 전환에 성공했으면 인계 창에 make-key 요청.
사전 전환 불가였으면 50ms 후 대상 앱 activate 요청.
숨김 해제 후 Finder 창 핸들을 다시 찾은 경우에도 처음 선택한 인계 대상 유지.[^executor]

## 닫기·숨김·종료·새 창

| 명령 | 실행 API와 성공 기준 |
|---|---|
| 닫기 | `kAXCloseButton`을 읽고 `kAXPressAction` 성공 |
| 앱 숨김 | `NSRunningApplication.hide()` 반환값 |
| 앱 종료 | `NSRunningApplication.terminate()` 반환값 |
| 일반 새 창 | 앱 활성화 후 80ms 대기하고 대상 PID에 Command-N key down·up 전송 |

닫기는 버튼 조회 또는 누르기의 `cannotComplete`만 50ms 간격으로 재시도.
재시도 판단 deadline은 0.6초이며 그 밖의 오류는 즉시 실패.
창이 실제 사라졌는지는 닫기 반환값에서 별도 확인하지 않음.
방금 숨김 해제한 Finder의 닫기 실패는 100ms 후 핸들 재탐색 최대 2회와 닫기 재수행.
종료 성공값도 프로세스 종료 완료 확인이 아닌 API 요청 결과.[^executor]

새 창은 가상 키 코드 45와 Command 플래그 사용.
이벤트 소스나 key down·up 생성 실패는 실패 반환.
전송 이후 창 생성 여부는 확인하지 않음.
Command-N의 앱별 의미에 따라 새 문서가 열리거나 아무 변화가 없을 수 있음.[^executor]

## 미리보기에서 선택한 창의 활성화·닫기

실제 창의 미리보기는 `executePreviewAction`에서 별도 처리.
프로세스 시작 시각과 CG 전체 목록의 PID·창 번호를 대조하고, 캐시 또는 CG 창 번호로만 핸들 선택.
핸들이 없거나 대상이 바뀌면 제목·프레임 재탐색이나 앱 단위 실행 없이 중단.[^executor][^tests]

- 활성화는 숨김·최소화 해제 후 대상 AX 요소의 포커스와 앱의 활성 상태까지 확인.
- 닫기는 닫기 버튼을 읽은 뒤 대상을 다시 확인하고 `kAXPressAction`을 한 번만 요청.
- 창 없는 앱의 미리보기는 [패널의 미리보기 동작](/docs/taskbar/panels.md#창-미리보기) 참조.[^executor]

## 브라우저 메뉴 명령

지원 번들은 Safari의 `com.apple.Safari`, Chrome의 `com.google.Chrome`, Firefox의 `org.mozilla.firefox`.
새 탭은 Command-T, 비공개 창은 Safari·Chrome의 Shift-Command-N 또는 Firefox의 Shift-Command-P로 메뉴 항목 식별.
키 이벤트 전송 대신 AX 메뉴 요소에 `kAXPressAction` 요청.[^browser]

명령 진입 시 손쉬운 사용 권한 확인.
권한이 없으면 실행하지 않음.
사용자 앱별·전역 단축키 설정에 같은 키·Command·Shift 조합이 있으면 잘못된 항목 실행을 피하기 위해 중단.
카드의 PID가 주어지면 해당 프로세스만 선택하며, 번들 ID 불일치·종료 상태면 중단.
PID가 없는 실행 아이콘은 동일 번들의 활성 프로세스, 그 밖의 실행 프로세스 순서로 선택.
실행 중인 프로세스가 없으면 앱 URL과 번들 ID를 확인한 뒤 `openApplication`으로 실행.[^browser]

대상 앱의 숨김을 해제하고 활성화한 뒤 별도 큐에서 AX 메뉴 조회.
Command-N과 Command-T가 함께 있는 메뉴를 파일 메뉴로 판별하므로 번역된 메뉴 이름에 의존하지 않음.
요청 항목이 없거나 비활성·중복이면 실행하지 않음.
메뉴 준비 재시도 기준은 4초, 조회 사이 대기는 0.12초, 개별 AX 통신 timeout은 0.25초.
한 번에 가져오는 자식 요소는 최대 64개이며 탐색 중에도 기한 확인.[^browser]

실행 직전에 요소 소유 PID와 앱 생존 상태를 다시 확인.
응답이 늦어도 이미 처리됐을 수 있으므로 `AXPress`는 한 번만 전송.
탭·비공개 창의 실제 생성 완료를 확인하거나 실행 오류를 사용자에게 별도 표시하는 경로는 없음.[^browser]

## 앱 단위 대체 실행

핸들 획득 실패 시 Finder 실제 창은 앱 단위 대체 실행 금지.
일반 실제 창의 최소화도 기본 설정에서 앱 숨김으로 대체하지 않음.
최소화 선행 정보가 있는 활성화 역시 앱 단위 대체 실행 금지.
일반 비최소화 창 활성화는 앱 단위 복구 가능.
닫기의 앱 단위 대체 실행은 항상 실패.[^executor][^tests]

앱 단위 복구는 종료한 프로세스를 거부하고 숨긴 앱을 먼저 숨김 해제.
0.3초 messaging timeout으로 창 목록을 조회하며 Finder는 추적 가능한 실제 창만 사용.
포커스된 비최소화 창, 다른 비최소화 창, 남은 첫 창 순서로 선택.
선택한 창의 CG ID·최소화 상태를 전달해 기존 창 활성화 경로에서 복원하고, Finder는 대상 창의 포커스까지 확인.
활성화 실패는 그대로 반환하며 다른 창 열기로 대체하지 않음.
사용할 창이 없거나 목록 읽기에 실패하면 Finder는 새 창 열기, 일반 앱은 bundle URL로 `NSWorkspace.openApplication` 요청.
일반 앱 열기는 새 인스턴스 생성과 다른 실행 앱 대체를 허용하지 않는 `AppLaunchOpenConfiguration.make()` 사용.
이 열기 요청은 완료 콜백 결과를 기다리지 않고 성공 반환.[^executor]

Finder 앱 단위 복구에서 사용할 창이 없으면 `FinderNewWindowOpener` 사용.
macOS 주 버전 27 이상이며 재열기 경로가 켜져 있으면 `aevt/rapp` AppleEvent 요청.
이벤트 timeout은 3초이며 Automation 동의 창을 띄우지 않는 옵션 사용.
프로세스 없음 오류 `-600`이면 최대 5초 동안 Finder 실행을 기다리고 실행에 성공한 경우에만 이벤트 1회 재전송.
전송·응답 오류 `-1712`는 대기 중인 이벤트로 보고 폴더 열기 대체 실행 생략.
그 밖의 실패 또는 재열기 미사용 시 Finder의 `NewWindowTarget`·`NewWindowTargetPath`로 폴더 선택.
`PfHm`은 홈, `PfDe`는 Desktop, `PfDo`는 Documents, `PfLo`는 저장 경로, `PfVo`는 저장 경로 또는 `/` 사용.
알 수 없는 선택과 잘못된 `PfLo` 경로는 홈 사용.
잘못된 `PfVo` 경로는 `/` 사용.
저장 경로는 일반 절대 경로 또는 `file://` 경로이며 `file://localhost/` 접두사도 허용.
일반 경로의 퍼센트 문자는 보존하고 `file://` 경로만 한 번 디코딩.
파일 URL의 퍼센트 디코딩 실패, 절대 경로가 아닌 값, 널 문자가 있는 경로는 거부.
대상 폴더 검사는 0.5초 대기이며 검사 불가·폴더 아님은 홈 사용.
폴더 검사는 한 번에 하나만 실행하며 timeout 뒤 이전 검사가 끝나기 전 새 검사는 즉시 불확정 반환.
Finder를 지정한 폴더 열기가 실패하면 홈 폴더로 한 번 재시도.
Finder 앱 URL을 찾지 못하면 기본 앱으로 폴더 열기만 요청.
일반 실행 진입점은 [앱 시작 메뉴](/docs/apps/start-menu.md) 참조.
이 경로는 새 창 요청 이후 성공 반환하며 창 생성 완료를 판정하지 않음.[^finder][^executor]

## SkyLight 실행 계약

SkyLight는 동적으로 불러오는 비공개 API 경로.
`GetProcessForPID`로 얻는 ProcessSerialNumber는 프로세스 세대 캐시에 보관.
함수 호출 실패 시 같은 PID의 현재 시작 시각과 캐시 시각이 일치할 때만 캐시 재사용.
시작 시각 조회 실패는 캐시 사용 불가, 시작 시각 변경은 캐시 삭제.
앞쪽 전환은 `_SLPSSetFrontProcessWithOptions`, 창 선택은 `SLPSPostEventRecordTo` 사용.
일반 전환 옵션은 `kCPSUserGenerated = 0x200`.
필요 심벌·프로세스 정보가 없으면 `false`로 반환하여 AX·앱 활성화 경로 사용.[^executor]

make-key 이벤트 버퍼 크기는 0x100바이트.
0x04에 0xf8, 0x08에 mouse-down 값 0x01, 0x3a에 0x10 설정.
0x3c부터 CG 창 ID 4바이트, 0x20부터 CGPoint `(300000, 300000)` 16바이트 기록.
mouse-up 없이 down 이벤트만 전송.
SkyLight 반환 코드는 실제 성공 판정에 반영하지 않으므로 호출 경로의 `true`와 실제 포커스 완료는 별도.[^executor]

## 프레임 쓰기와 복구 결과

`setFrame`은 위치·크기, `setSize`는 크기만 변경.
입력 프레임의 좌표는 유한값, 너비·높이는 양수, 허용 오차는 유한한 0 이상이어야 함.
기본 확인 허용 오차는 x·y·너비·높이 각각 1pt.
호출자가 지정한 `onlyIfCurrentMatches`와 현재 프레임이 다르면 쓰기 전 중단.[^reader]

1. 현재 프레임을 읽고 예상 현재값과 비교.
2. 이미 목표와 허용 오차 안에서 같으면 쓰기 없이 성공.
3. 실제 변경할 속성의 settable 여부 확인.
4. AXValue 생성 후 `onlyIfCurrentMatches`가 있으면 예상 현재 프레임을 한 번 더 확인.
5. 크기를 먼저 쓰고 위치를 나중에 쓰기.
6. 실제 프레임을 다시 읽어 목표와 비교.[^reader]

`setSize`는 최초 원점을 보존한 목표 프레임으로 결과 확인.
실제 크기 쓰기 직전 `preWriteCheck()`가 `false`이면 `.writeCancelled`로 중단하고 복구 생략.
쓰기 결과는 `.success(actualFrame)` 또는 `.failure(reason, rollback)`.
실패 이유는 잘못된 기하값, 최초 프레임 없음·불일치, 쓰기 가능 여부 조회 실패·쓰기 불가, 값 생성 실패, 쓰기 취소·실패, 검증 불가·불일치로 구분.[^reader]

복구 목표가 지정되고 실제 변경 가능성이 있는 쓰기·검증 실패일 때만 복구 시도.
쓰기 전 실패에는 복구를 수행하지 않음.
복구 결과는 미요청·복구 성공·복구 실패 구분.
복구 실패에는 실패 이유와 가능하면 현재 프레임 포함.
화면 간 이동과 겹침 방지의 별도 허용 오차·복구 판단은 [화면 배치](/docs/windows/displays.md) 참조.[^reader]

## 검증 범위

`AXWindowReaderResultTests`는 성공한 빈 목록과 읽기 실패, 제목의 빈 값과 읽기 오류 구분 검증.
`AppTrackerReadSemanticsTests`는 같은 창의 제목 보존과 탭 교체·분리 시 이전 제목을 상속하지 않는 조건 검증.
`ActionExecutionSwitchesTests`는 CG 창 번호 일치 조건, 세 핸들 경로 순서와 숨김 해제 직후의 예외 검증.
`WindowPreviewActionPlanTests`는 대상 변경 시 실행 중단과 선택한 핸들에만 요청하는 동작 검증.
`AXElementCacheTests`는 PID·CG ID 키, 잘못된 ID 거부, CG 소멸 기준 제거 검증.
`WindowActionTests`는 전면 창 확인과 최소화 복원 전 사전 활성화 허용 조건 검증.
`WindowEligibilityTests`는 창의 역할·크기·투명도에 따른 적격 규칙 검증.
`MinimizeHandoffTargetTests`는 바로 뒤 형제·다른 앱·미등록 창·대상 누락의 선택 검증.[^tests]
`BrowserMenuCommandTests`는 지원 번들·단축키·파일 메뉴 판별·비활성·중복·사용자 키 충돌 조건 검증.[^browser]
순수 판단 테스트와 실제 macOS AX 응답은 별도 검증 대상.
앱별 API 응답·애니메이션·포커스 전환 확인은 [실행 검증](/docs/development/verification.md) 참조.

[^reader]: [AXWindowReader](/Platform/Accessibility/AXWindowReader.swift).
[^match]: [AXWindowMatchPolicy](/Platform/Accessibility/AXWindowMatchPolicy.swift), [WindowFrameMatchPolicy](/Core/Model/WindowFrameMatchPolicy.swift).
[^cache]: [AXElementCache](/Platform/Accessibility/AXElementCache.swift), [AppTracker](/Platform/AppTracking/AppTracker.swift), [WindowSeatReconciler](/Platform/AppTracking/WindowSeatReconciler.swift).
[^executor]: [AX 창 실행기](/Platform/Accessibility/AccessibilityWindowActionExecutor.swift), [플랫폼 명령 실행기](/Platform/Accessibility/PlatformActionExecutor.swift), [ProcessLiveness](/Platform/AppTracking/ProcessLiveness.swift).
[^browser]: [브라우저 명령](/Platform/Accessibility/BrowserMenuCommand.swift), [명령 선택 테스트](/Tests/Unit/BrowserMenuCommandTests.swift).
[^handoff]: [MinimizeHandoffTarget](/Core/Support/MinimizeHandoffTarget.swift).
[^finder]: [FinderNewWindowOpener](/Platform/Finder/FinderNewWindowOpener.swift), [FinderNewWindowTarget](/Core/Support/FinderNewWindowTarget.swift).
[^tests]: [AXWindowReaderResultTests](/Tests/Unit/AXWindowReaderResultTests.swift), [AppTrackerReadSemanticsTests](/Tests/Unit/AppTrackerReadSemanticsTests.swift), [ActionExecutionSwitchesTests](/Tests/Unit/ActionExecutionSwitchesTests.swift), [WindowPreviewActionPlanTests](/Tests/Unit/WindowPreviewActionPlanTests.swift), [AXElementCacheTests](/Tests/Unit/AXElementCacheTests.swift), [WindowActionTests](/Tests/Unit/WindowActionTests.swift), [WindowEligibilityTests](/Tests/Unit/WindowEligibilityTests.swift), [MinimizeHandoffTargetTests](/Tests/Unit/MinimizeHandoffTargetTests.swift).
