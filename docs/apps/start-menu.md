---
type: Reference
title: 시작 메뉴
description: 설치 앱 검색·고정·최근 앱과 파일·키보드 탐색·메뉴 수명 계약.
tags: [apps, start-menu, launcher]
sources:
  - id: view
    resource: taskbar 저장소의 App/Scenes/StartMenuView.swift, StartMenuSettingsView.swift, App/Entry/PanelCoordinator+StartMenu.swift, PanelCoordinator+Layout.swift, TaskbarScreenOrchestrator.swift 및 AppDelegate.swift
    title: 시작 메뉴 표시와 입력
  - id: storage
    resource: taskbar 저장소의 App/Composition/DrawerStore.swift, KeptAppStore.swift 및 TaskbarTheme.swift
    title: 시작 메뉴 고정 목록·순서 이관
  - id: launch-state
    resource: taskbar 저장소의 App/Composition/AppLaunchController.swift 및 App/Composition/AppComposition.swift
    title: 앱 열기와 실행 세션
  - id: launch-target
    resource: taskbar 저장소의 Core/Support/AppLaunchTargetDecision.swift 및 App/Composition/AppLaunchController.swift
    title: 실행 경로 검증
  - id: input
    resource: taskbar 저장소의 Core/Support/StartMenuInteraction.swift 및 App/Scenes/StartMenuSearchField.swift
    title: 키보드·IME·바깥 클릭·배치 판단
  - id: history
    resource: taskbar 저장소의 App/Composition/RecentAppStore.swift 및 FrequentAppUsage.swift
    title: 최근 앱·주간 사용 빈도 저장 계층
  - id: recent-files
    resource: taskbar 저장소의 App/Composition/StartMenuFileStore.swift 및 Core/Support/StartMenuPreferences.swift
    title: 최근 파일 조회와 최근 앱 대체 표시
---

# 시작 메뉴

시작 버튼으로 메뉴를 열고 닫음.
시작 메뉴 고정과 작업표시줄 고정은 독립이며, 시작 메뉴에 고정해도 창 카드를 숨기지 않음.[^view]

## 테마별 배치

- 첫 실행 안내에서 구성 선택.
- 이후 설정 → 일반 → 기본 구성에서 테마를 고르고 구성 적용 선택.
테마를 바꿔도 작업표시줄과 시작 메뉴의 고정 앱·순서는 유지.

| 테마 | 기본 정렬 | 배율 100%의 크기 | 빈 검색의 구성 |
|---|---|---|---|
| 추천 설정 | 왼쪽 | 640×650pt | 왼쪽 전체 앱, 오른쪽 위 고정·아래 최근 앱 |
| Windows 10 | 왼쪽 | 640×650pt | 왼쪽 자주 쓰는 앱·전체 앱, 오른쪽 고정 타일 |
| Windows 11 | 가운데 | 600×650pt | 고정·최근 항목과 전체 앱 페이지 전환 |

정렬은 테마와 별도로 바꿀 수 있으며 메뉴도 선택한 정렬을 따름.
배율을 바꾸면 실제 패널과 내부 아이콘·행 크기를 함께 조절.
작업표시줄 위쪽의 화면 가용 영역(`visibleFrame`) 안에 메뉴를 배치하고, 좁은 작업표시줄 폭으로 메뉴 너비를 제한하지 않음.[^view][^input]

## 목록·검색·고정

- 검색은 설치 앱 카탈로그의 표시 이름·파일명·별칭·키워드·Finder 태그 검색 사용.
  검색 중에는 표시 방식과 관계없이 결과 목록을 제공.
- 저장된 Windows 11 스타일은 고정·최근 영역과 전체 앱 페이지를 전환.
  전체 앱은 분류·격자·목록 중 선택 가능.
  다른 스타일은 이름순 목록과 머리글을 사용.
- Windows 10 스타일은 왼쪽에 자주 쓰는 앱 최대 3개와 전체 앱 목록, 오른쪽에 고정 타일 표시.
  자주 쓰는 앱의 표시는 최근 앱 표시와 별도 저장.
- 좌우 영역의 기본 비율은 전체 앱 40%, 오른쪽 60%.
  고정·최근 영역은 기본 65%·35%이며 각각 독립 스크롤.
  Windows 11에서 최근 앱·파일이 모두 없거나 최근 표시를 끄면 고정 영역이 남은 공간 사용.
- 설정 → 시작 메뉴에서 고정·전체 앱 표시, 영역 잠금, 비율 초기화를 조절.
  잠금을 끄면 구분선을 드래그해 전체 앱 영역 25–70%, 고정 영역 20–85% 범위에서 조절.
- 메뉴 배율은 70–150%(기본 100%), 글꼴은 10–18pt(기본 13pt).
  고정 앱의 최대 열 수는 3–6열로 설정하며, Windows 10의 기본값은 3열, 나머지 테마는 5열.
  가용 폭과 미설치 문구에 맞춰 실제 열 수 감소.[^storage][^view]
- 설치되지 않은 고정 앱은 자리를 유지하고 실행은 비활성화.
  고정 해제와 순서 이동은 가능.
- 앱을 오른쪽 클릭해 시작 메뉴 고정과 작업표시줄 고정을 각각 변경.
  최근 앱 행에서만 해당 앱을 최근 기록에서 제거하는 명령 제공.
- 고정 앱끼리 드래그하면 전체 고정 배열에서 대상이 있던 위치로 이동.
  비동기 드롭 데이터는 해당 드래그 토큰과 일치할 때만 적용.[^view]

설치 폴더 감시는 작업표시줄 시작 때 켜고 일시 정지·권한 상실·앱 종료 때 중지.
메뉴를 열 때도 카탈로그 갱신 요청.
카탈로그의 목록·검색·감시 계약은 [앱 구성](/docs/apps/membership.md#설치-앱-카탈로그) 참조.[^view]

## 표시 영역과 시작 아이콘

Windows 11의 전체 앱은 번들의 `LSApplicationCategoryType`에 따라 개발 도구·생산성·디자인·엔터테인먼트·유틸리티·커뮤니케이션·게임으로 분류.
분류 정보가 없거나 지원 범주가 아니면 기타 앱에 표시하며 앱 이름으로 추정하지 않음.

시작 메뉴 설정의 아이콘 격자에서 기본 아이콘·Taskbar 로고·Windows 로고·앱 격자·Apple 메뉴·메뉴 아이콘·PNG를 선택.
Launchpad와 시스템 앱 런처는 설치된 경우에만 목록에 포함.
현재 시스템에 없는 앱 아이콘을 불러오면 저장값은 유지하고 앱 격자를 표시.
PNG는 5MiB 이하·각 변 8192픽셀 이하만 허용하고 긴 변을 최대 256픽셀로 줄인 복사본을 저장.
원본 파일을 옮겨도 아이콘은 유지.
[시작 아이콘](/docs/system/settings.md#시작-아이콘) 참조.

## 키보드와 닫기

설정의 시작 메뉴 영역에 있는 시작 메뉴 열기에서 전역 단축키를 지정.
기본값은 미설정이며, 같은 단축키로 메뉴를 열고 닫음.
어느 화면이든 열린 메뉴가 있으면 닫기만 수행.
열린 메뉴가 없으면 포인터가 있는 화면의 작업표시줄에서 열고, 해당 화면에 작업표시줄이 없으면 첫 작업표시줄 사용.[^view]
단축키 해제를 선택하면 등록과 저장값 제거.
자동 숨김 전환과 같은 조합은 거절하고, 등록 실패 시 이전 저장값 유지.
기록 취소·등록 수명과 기존 조합 복원의 한계는 [입력과 초기 안내](/docs/system/input.md) 참조.

검색 필드가 입력 포커스를 유지하면서 방향키로 결과 또는 격자를 이동.
Tab·Shift-Tab은 검색 필드와 비어 있지 않은 전체 앱·고정·최근·자주 쓰는 앱 영역 사이를 이동.
Windows 11의 전체 앱·뒤로 버튼도 키보드로 선택하고 Enter로 페이지 전환.
격자의 위·아래는 같은 열을 우선하며 미설치 항목을 건너뜀.
Enter는 선택한 앱이나 파일을 열며, 앱 검색 중 선택이 없으면 첫 결과 사용.
검색어를 바꾸거나 설치 목록이 바뀌면 선택을 현재 항목에 맞춰 갱신.[^input][^view]

IME 조합 중 방향키·Tab·Enter·Escape는 입력기에 위임.
조합이 없을 때 Escape는 검색어를 먼저 지우고, 검색이 비어 있으면 메뉴 종료.
검색 필드의 편집기를 다시 클릭하면 앱 선택을 해제하고 문자 편집으로 복귀.[^input]

메뉴 내부 클릭은 유지.
시작 버튼의 일반 왼쪽 클릭은 버튼 자체 토글에 위임.
바깥 클릭, 시작 버튼의 보조 클릭, 다른 앱의 클릭은 메뉴 종료.
다른 화면에서 메뉴를 열거나 테마·구성 파일 적용, 전체 화면 전환, 일시 정지, 권한 상실 시 메뉴 종료.
메뉴 배율·정렬이나 작업표시줄 높이만 바꾸면 열린 메뉴를 다시 배치.[^view]
설정 창을 열 때는 모든 화면의 시작 메뉴를 먼저 닫아 설정 창을 가리거나 삭제 전 기록을 계속 표시하지 않도록 처리.
열린 동안 자동 숨김을 억제하고, 닫을 때 로컬·전역 클릭 감시와 호스팅 콘텐츠를 해제.[^view]

## 앱 열기와 실행 세션

선택한 설치 경로와 같은 정규 경로의 살아 있는 일반 프로세스만 실행 중 후보로 사용.
후보 중 전면 프로세스를 우선하고, 해당 PID의 전면 창·비최소화 창·최소화 창 순서로 선택.
전면 앱을 선택해도 숨기기로 토글하지 않고 창 활성화 요청.
실행 대기 중인 앱에 선택 가능한 창이 없으면 중복 요청을 거부하고 시작 메뉴를 유지.
그 외에는 숨긴 앱 또는 선택 가능한 창이 없는 앱에 기존 숨김 해제·다시 열기 경로 사용.
후보가 없으면 선택 경로로 공유 실행 컨트롤러에 요청.[^launch-state]
요청 수락은 OS의 실제 창 표시 완료를 뜻하지 않음.

### 실행할 앱 번들 선택

일반 실행 요청의 입력은 번들 ID, LaunchServices의 선호 URL과 전체 후보 URL, 각 후보의 창 없음 선언.[^launch-target][^launch-state]
빈 번들 ID이거나 후보 URL을 얻지 못하면 요청 거부·경고 로그 기록.[^launch-state]
시작 메뉴는 앱 열기 요청을 수락하면 닫고, 거부하면 유지.[^view]

공유 실행 컨트롤러에 설치 경로를 명시하면 해당 경로의 현재 `CFBundleIdentifier`가 요청과 일치해야 수락.[^launch-target]
일치하면 그 경로를 사용하고, 메타데이터가 없거나 ID가 다르면 시스템 후보로 대체하지 않고 거부.[^launch-target]
시작 메뉴는 카탈로그의 선택 경로를 전달.
경로를 지정하지 않는 기존 작업표시줄 실행 아이콘에는 아래 LaunchServices 선택 규칙 적용.[^launch-state]

1. 전체 후보 뒤에 선호 후보를 추가하고 정규 경로 기준으로 첫 등장만 유지.
2. 선호 후보가 다른 `.app` 내부에 없고 창 없음 선언도 없으면 선호 후보 선택.
3. 그렇지 않으면 같은 조건을 갖춘 첫 전체 후보 선택.
4. 조건에 맞는 후보가 없으면 선호 후보, 그것도 없으면 첫 후보 선택.

정규 경로는 파일 URL 표준화, 심볼릭 링크 해석, 재표준화 순서로 계산.[^launch-target]
상위 경로 구성 요소의 확장자가 대소문자 구분 없이 `app`이면 내부 앱으로 판정.[^launch-target]
창 없음 선언은 `LSUIElement` 또는 `LSBackgroundOnly`가 참인 경우.[^launch-state]
참 값은 Bool·NSNumber의 참, 문자열의 대소문자 무관 `1`·`true`·`yes` 허용.[^launch-state]
두 실행 경로 모두 창 없음 선언을 현재 디스크 메타데이터에서 읽으며 기존 `Bundle` 캐시에 의존하지 않음.[^launch-target]
설치 경로를 명시한 경우에만 같은 메타데이터의 번들 ID를 요청과 대조.
LaunchServices 후보에서는 번들 ID를 다시 검증하지 않음.[^launch-target]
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

## 고정 목록 저장

`drawerBundleIDs`는 시작 메뉴 고정 목록, `drawerDisplayOrder`는 전체 고정 순서.
기존 목록과 `launchFavoriteBundleIDs`를 합쳐 빈 ID·중복을 제거한 뒤 저장 순서를 적용.
이전 즐겨찾기 키는 이관 후 제거.
저장 순서에 없는 고정 앱은 목록 끝에 추가.[^storage]
기존 목록은 [고정 목록 백업과 복원 규칙](/docs/system/storage.md#앱-소속-키)에 따라 최대 200개를 사용.

`drawerBundleIDs`와 `launchFavoriteBundleIDs`를 모두 읽을 수 없을 때만 macOS Dock의 앱 타일을 순서대로 가져옴.
앱 시작 때 작업표시줄 고정 목록을 먼저 이전하므로 이후에 가져온 Dock 앱과 이전 즐겨찾기는 작업표시줄에 추가되지 않음.[^view][^storage]
Dock을 읽지 못하거나 중복을 제거한 목록이 200개를 넘거나 유효하지 않은 ID가 있으면 저장하지 않고 다음 시작 때 재시도.
읽은 빈 배열은 초기화 완료로 저장.
사용자가 직접 비운 목록은 다음 실행에서도 비어 있는 상태 유지.
추가·제거는 목록과 순서를 함께 저장하고, 재정렬은 순서 키만 갱신.
실행·설치 여부가 바뀌어도 고정 소속과 상대 순서는 유지.[^storage]

## 최근 앱·사용 빈도 저장 계층

`RecentAppStore`는 작업표시줄 런타임과 함께 일반 앱의 실행·활성화 알림 구독 시작.
기록 여부와 표시 개수는 구독 시작 전에 저장된 설정을 적용하고 이후 변경도 즉시 반영.
일시 정지·권한 상실·앱 종료 때 설정 구독을 해제하고 최근 앱 감시를 중지.
모든 화면의 메뉴와 설정은 같은 스토어 사용.[^view][^history]

최근 앱 표시는 기본 켜기.
표시 가능한 최근 앱은 설치 카탈로그로 해석하고 검색 후보에도 포함.
추천 설정과 Windows 11에서는 최근 항목의 표시 여부와 개수를 조절하고, Windows 10에서는 자주 쓰는 앱의 표시 여부를 조절.
기록 수집과 전체 기록 삭제는 모든 테마에서 사용 가능.[^view]
표시 숨김과 기록 중지는 독립이며, 기록을 꺼도 기존 목록은 유지.
전체 삭제는 확인 후 최근·빈도 기록만 지우고 시작 메뉴·작업표시줄 고정은 유지.
기록이 켜져 있으면 이후 실행·전환부터 다시 누적.
설정 키와 기본값은 [설정과 메뉴 막대](/docs/system/settings.md#최근-앱과-사용-기록) 참조.
Windows 10 스타일에서 자주 쓰는 앱 표시가 켜진 동안만 빈도 집계를 활성화.
설정 구독이 시작 전에 이 조건을 적용하고 이후 변경에도 즉시 반영.[^history]

최근 기록은 실행·활성화 순서의 번들 ID를 최대 10개 보관.
같은 앱은 맨 앞으로 옮기고 빈 문자열과 중복은 제외.
표시 개수는 기본 5개, 허용 범위는 1–10개.
표시 개수를 줄여도 보관 기록 유지.
앱을 해석하는 호출자가 설치되지 않은 항목을 제외하면 다음 항목으로 빈 자리를 채움.
개별 제거는 최근 목록과 저장값에 즉시 반영.[^history]

`start()`는 일반 앱의 실행·활성화 알림을 한 번만 구독하고 자기 프로세스를 제외.
`stop()`은 구독을 해제하고 변경분 저장.
기록 중지는 기존 기록을 유지하며 이후 실행·활성화를 반영하지 않음.
재개는 현재 전면 앱을 빈도 집계의 시작 기준으로 사용하고 중지 기간을 소급 집계하지 않음.
전체 삭제는 두 기록과 예약 저장을 제거.
삭제 뒤 새 기록은 다시 쌓을 수 있음.[^history]

빈도 집계가 켜져 있을 때만 전면 앱 전환을 누적.
실행 알림과 같은 앱의 반복 활성화는 횟수에 포함하지 않음.
UTC 월요일을 경계로 이번 주와 지난 세 주만 보관하고 미래 주도 제외.
네 주 합계가 2회 이상인 앱을 횟수 내림차순, 마지막 사용 시각 내림차순, 번들 ID 오름차순으로 정렬.
빈도 집계를 끄면 기존 집계는 유지하되 새 활성화를 집계하지 않고 조회 결과는 빈 목록.[^history]

빈도 집계가 꺼져 있으면 최근 목록 변경을 즉시 저장.
켜져 있으면 첫 변경에서 60초 뒤 저장을 한 번 예약하고 이후 변경은 같은 예약에 포함.
예약 시각, 기록 중지, `stop()`에서 최근·빈도 변경분을 저장하며 변경이 없으면 쓰지 않음.
저장 전 비정상 종료한 경우 마지막 지연 변경분은 보장하지 않음.[^history]
키·타입은 [로컬 저장과 복원](/docs/system/storage.md#앱-사용-기록-키) 참조.

## 최근 파일

Windows 11 스타일에서 최근 항목을 앱과 파일 / 앱 / 최근 파일 / 다운로드 중 선택.
앱과 파일은 최근 앱에 최대 3개이자 표시 한도의 절반을 올림한 수만큼 자리를 배정하고, 나머지를 파일로 채움.
파일이 부족하면 남은 자리에 최근 앱을 추가하며 표시 한도는 앱과 파일의 합계에 적용.[^recent-files]

파일 조회는 메뉴가 열리고 최근 표시가 켜진 동안만 수행.
최근 파일은 문서·데스크탑·다운로드 폴더의 최근 30일 Spotlight 메타데이터를 마지막 사용 시각으로 정렬.
다운로드는 다운로드 폴더의 추가 시각으로 정렬.
각 쿼리는 수집 완료 또는 3초 후에 멈추며 최신 200개 결과 안에서 최대 10개를 선택.
실시간 감시는 하지 않음.[^recent-files]

최근 파일 조회가 비거나 실패하면 다운로드를 조회.
다운로드 인덱스도 비면 백그라운드에서 해당 폴더의 최상위 항목을 최대 200개, 탐색 예산 250ms로 확인.
이 직접 조회는 숨김 파일·하위 폴더·앱 패키지·심볼릭 링크를 제외하고 최근 30일의 추가 시각이 있는 읽기 가능한 일반 파일만 사용.
파일 내용은 읽지 않으며, 시각이 없거나 접근할 수 없는 항목은 건너뜀.[^recent-files]

파일이 끝까지 없으면 최근 앱으로 대체.
앱도 없으면 최근 영역을 접음.
제목은 실제 결과에 따라 최근 항목·최근 파일·다운로드·최근 앱으로 변경하고, 조회 중에는 로딩 상태 유지.
대체 결과는 저장된 항목 종류를 바꾸지 않으므로 다음 열기에서 다시 조회.
메뉴를 닫거나 소스·표시 한도를 바꾸면 이전 조회를 취소하고 늦은 결과는 폐기.
파일 목록은 디스크에 저장하지 않으며, 파일 열기 요청이 실패하면 메뉴에 오류 표시.[^recent-files][^view]

## 검증 범위

`StartMenuInteractionTests`는 키보드·IME·필드 편집기 클릭·스타일별 배율·작은 화면·PID별 창 선택을 확인.
SwiftUI 렌더 결과의 최근 제목 중복과 전체 앱 페이지의 키보드 전환도 검사.
`DrawerStoreMigrationTests`는 기존 목록 이관·Dock 일회 초기화·작업표시줄 고정 분리·미설치 자리·순서 재로딩을 확인.
`RecentAppStoreTests`는 임시 환경설정과 직접 기록 호출로 중지·재개·삭제, 기간 만료, 저장 횟수, 표시 제한과 재로드를 확인.
`AppSettingsStoreTests`는 최근 설정의 재시작 복원·범위·잘못된 저장값을, `SettingsCoordinatorTests`는 삭제 후 고정 목록과 기록 설정 보존을 확인.
`StartMenuFileStoreTests`는 조회 대역과 임시 폴더로 대체 순서·취소·개수 제한을 확인.
메뉴 렌더 검사는 대역 파일 결과의 다운로드 제목, 최근 앱으로 대체한 뒤 키보드 선택, 빈 영역 접기를 확인.
이 검사는 실제 사용자 폴더의 Spotlight 결과나 파일 연결 앱의 실행 성공을 검증하지 않음.
이 단위 테스트만으로 실제 OS 활성화 알림부터 메뉴 표시까지의 전체 경로를 검증한 것은 아님.
실제 앱 실행, 다른 화면·Space와 물리 입력은 별도 [실행 검증](/docs/development/verification.md) 대상.

[^view]: [StartMenuView.swift](/App/Scenes/StartMenuView.swift), [StartMenuSettingsView.swift](/App/Scenes/StartMenuSettingsView.swift), [PanelCoordinator+StartMenu.swift](/App/Entry/PanelCoordinator+StartMenu.swift), [PanelCoordinator+Layout.swift](/App/Entry/PanelCoordinator+Layout.swift), [TaskbarScreenOrchestrator.swift](/App/Entry/TaskbarScreenOrchestrator.swift), [AppDelegate.swift](/App/Entry/AppDelegate.swift).
[^input]: [StartMenuInteraction.swift](/Core/Support/StartMenuInteraction.swift), [StartMenuSearchField.swift](/App/Scenes/StartMenuSearchField.swift), [StartMenuInteractionTests.swift](/Tests/Unit/StartMenuInteractionTests.swift).
[^storage]: [DrawerStore.swift](/App/Composition/DrawerStore.swift), [KeptAppStore.swift](/App/Composition/KeptAppStore.swift), [TaskbarTheme.swift](/App/Composition/TaskbarTheme.swift), [DrawerStoreMigrationTests.swift](/Tests/Unit/DrawerStoreMigrationTests.swift).
[^launch-state]: [AppLaunchController.swift](/App/Composition/AppLaunchController.swift), [AppComposition.swift](/App/Composition/AppComposition.swift), [WindowListMenuPlan.swift](/Core/Support/WindowListMenuPlan.swift).
[^launch-target]: [AppLaunchTargetDecision.swift](/Core/Support/AppLaunchTargetDecision.swift), [AppLaunchTargetDecisionTests.swift](/Tests/Unit/AppLaunchTargetDecisionTests.swift).
[^history]: [RecentAppStore.swift](/App/Composition/RecentAppStore.swift), [FrequentAppUsage.swift](/App/Composition/FrequentAppUsage.swift), [RecentAppStoreTests.swift](/Tests/Unit/RecentAppStoreTests.swift), [AppSettingsStoreTests.swift](/Tests/Unit/AppSettingsStoreTests.swift), [SettingsCoordinatorTests.swift](/Tests/Unit/SettingsCoordinatorTests.swift).
[^recent-files]: [StartMenuFileStore.swift](/App/Composition/StartMenuFileStore.swift), [StartMenuPreferences.swift](/Core/Support/StartMenuPreferences.swift), [StartMenuFileStoreTests.swift](/Tests/Unit/StartMenuFileStoreTests.swift).
