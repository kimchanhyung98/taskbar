---
type: Reference
title: 고정 폴더와 내용 탐색
description: 고정 폴더의 등록·드래그·설정과 Finder 창 미리보기, 내용 조회·정렬·탐색·실패 조건.
tags: [files, folders, navigation]
sources:
  - id: store
    resource: taskbar 저장소의 App/Composition/PinnedFolderStore.swift, App/Entry/AppDelegate.swift 및 Core/Support/FilePathNormalization.swift
    title: 폴더 선택·경로 식별·설정 저장
  - id: contents
    resource: taskbar 저장소의 Core/Support/FolderContentsLoader.swift
    title: 목록 데이터·정렬·사전 조회
  - id: entry
    resource: taskbar 저장소의 App/Scenes/PinnedFolderChip.swift, DockStripView.swift, DockStripView+Actions.swift 및 Core/Support/FolderInteraction.swift
    title: 폴더 메뉴·클릭·미리보기 진입
  - id: reorder
    resource: taskbar 저장소의 Core/Support/FolderChipDropZone.swift, App/Composition/DragController.swift 및 App/Entry/TaskbarScreenOrchestrator.swift
    title: 고정 카드 드래그의 최종 위치와 해제
  - id: finder-preview
    resource: taskbar 저장소의 Platform/Finder/FinderWindowContentsReader.swift, FinderWindowRules.swift, FinderAutomationPermission.swift, Core/Support/FinderAppleEventMatcher.swift 및 App/Scenes/GestureMonitorInstaller.swift
    title: Finder 창의 폴더 URL 조회·권한·유일 매칭
  - id: cache
    resource: taskbar 저장소의 App/Composition/PinnedFolderCoverStore.swift 및 Core/Support/DirectoryWatcher.swift
    title: 폴더 캐시와 변경 감시
  - id: popup
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Popups.swift 및 App/Scenes/FolderGridPopupView.swift
    title: 팝업 선택·Grid 탐색·비동기 응답
  - id: presentation
    resource: taskbar 저장소의 Core/Support/StackFanGeometry.swift, Core/Support/FolderListMenuPlan.swift 및 App/Scenes/StackPopupListMenu.swift
    title: 보기 결정·Fan 한도·List 하위 메뉴
  - id: menu
    resource: taskbar 저장소의 App/Composition/FileItemMenuBuilder.swift
    title: 파일 명령과 완료 동작
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/PinnedFolderStoreTests.swift, FolderSortTests.swift, FolderContentsLoaderTests.swift, FolderListMenuPlanTests.swift, StackFanGeometryTests.swift, FolderChipDropZoneTests.swift 및 FinderAppleEventMatcherTests.swift
    title: 저장·정렬·보기 분기 테스트
---

# 고정 폴더와 내용 탐색

폴더 경로를 작업표시줄에 고정하고 내용을 내부 팝업 또는 Finder에서 확인하는 기능.[^store][^popup]
등록과 해제는 원본 폴더의 위치·내용을 변경하지 않음.
폴더 안으로 파일을 놓는 실제 이동·복사는 [파일 드롭과 이동](/docs/files/file-transfer.md) 참조.

## 입력과 저장 상태

| 저장 키 | 값 | 누락·잘못된 값의 읽기 결과 |
|---|---|---|
| `pinnedFolderPaths` | 표시 순서의 경로 배열 | 빈 배열 |
| `pinnedFolderSortOrders` | 경로 → 정렬 raw value | 사전이 없으면 빈 사전, 개별 값이 없거나 미지원이면 `dateAdded` |
| `pinnedFolderDisplayModes` | 경로 → `folder`·`stack` | 개별 값이 없거나 미지원이면 `stack` |
| `pinnedFolderViewModes` | 경로 → `fan`·`grid`·`list`·`automatic` | 개별 값이 없거나 미지원이면 `automatic` |
| `pinnedFolderUnopenedSeeds` | 아직 열지 않은 기본 폴더 경로 배열 | 빈 집합 |

경로 목록과 사전은 `UserDefaults`에서 읽은 값을 그대로 적재.
초기 적재 시 전체 경로 재정규화·중복 정리·존재 검사 없음.
미열람 목록은 메모리에서 집합으로 관리하고 저장 시 경로순 배열 사용.[^store]

추가·삽입·조회·설정·제거 입력은 `NSString.standardizingPath` 적용 후 끝의 `/` 제거.
루트 `/`는 유지하며 `~` 확장과 `..` 정리를 포함.
식별 기준은 정규화한 경로 문자열.
파일 ID·inode 기반 동일성이나 모든 별칭·심볼릭 링크의 동일 경로 통합은 보장하지 않음.[^store]

## 등록·순서·해제

**Add Folder…**는 앱을 활성화한 뒤 디렉터리만 선택하는 `NSOpenPanel` 표시.
다중 선택 허용.
확정 시 선택 URL 순서대로 목록 끝에 추가하며 취소 시 변경 없음.[^store]

| 동작 | 상태 변경 |
|---|---|
| 새 경로 추가 | 빈 경로가 아니면 끝에 추가 |
| 이미 등록한 경로 추가 | 기존 순서 유지 |
| 지정 위치에 새 경로 삽입 | 요청 위치를 `0...기존 개수`로 제한한 뒤 삽입 |
| 기존 경로를 지정 위치에 삽입 | 기존 항목 제거 후 삽입, 기존 위치가 요청 위치 앞이면 요청 위치에서 1 차감 |
| 폴더끼리 드래그 | 대상 폴더 앞·뒤로 원본 경로 이동 |
| 고정 해제 | 경로·세 가지 폴더별 설정·미열람 상태 제거 |

추가·삽입·정렬 결과가 같으면 새 목록 저장 생략.
고정 경로가 제거되면 해당 폴더의 열린 팝업도 닫기.[^store][^popup]
드롭 위치의 고정·이동 구분은 [파일 드롭과 이동](/docs/files/file-transfer.md) 참조.

## 고정 카드의 드래그

드래그 중 다른 폴더 카드 전체 프레임을 지나면 해당 카드의 중점 기준 앞·뒤로 즉시 순서 변경.
원본 카드와 앱·작업 카드는 이 정렬 대상에서 제외.
중점과 정확히 같은 x값은 대상 앞에 배치.[^entry]

최종 놓기 위치는 화면 좌표를 작업표시줄의 좌상단 기준 좌표로 바꾼 뒤 판정.
작업표시줄의 보이는 사각형 밖에 추가 허용 여백 없음.[^reorder]

| 최종 위치 | 결과 |
|---|---|
| 폴더 영역 | 고정 유지, 드래그 중 반영한 순서 유지 |
| 휴지통 위 | 폴더 영역으로 처리하여 고정 유지 |
| 작업표시줄 안의 폴더 영역 왼쪽 | 고정 해제 후 원래 폴더를 Finder로 열기 |
| 작업표시줄 밖 | 고정 해제 |

고정 카드 자체를 휴지통에 놓는 동작은 외부 파일 URL을 휴지통에 놓는 동작과 구분.
이 카드 드래그로 원본 폴더를 삭제하거나 이동하지 않음.[^reorder]

폴더 영역 왼쪽 경계는 가장 왼쪽 폴더 프레임.
드래그로 마지막 폴더 자리가 접혀 프레임이 사라지면 휴지통 왼쪽 끝, 휴지통도 없으면 작업표시줄 오른쪽 끝 사용.
아직 첫 프레임을 얻지 못한 경우 최종 판정 geometry를 설치하지 않음.
geometry가 없으면 폴더 영역으로 처리하여 고정 해제·Finder 열기 생략.[^entry][^reorder]
공통 드래그 수명과 취소는 [순서와 드래그](/docs/taskbar/ordering.md) 참조.

## 클릭과 폴더 메뉴

기본 클릭 정책은 내용 미리보기.
**Preview Contents**도 같은 팝업 진입점 사용.
폴더 항목 프레임이나 작업표시줄 화면 좌표가 없으면 미리보기 요청 생략.
**Open in Finder**는 원래 폴더 URL을 바로 열며 폴더 고정 상태 유지.[^entry]

메뉴에 정렬·표시 방식·내용 보기 방식과 **Add Folder…**, **Remove from Taskbar** 제공.
표시 방식 `folder`는 폴더 자체를, `stack`은 정렬한 내용의 앞 항목들을 대표 정보로 사용.
표시 방식은 내용 팝업의 Fan·Grid·List 선택과 별도로 저장.
메뉴를 열 때 현재 저장 설정으로 선택 상태 구성.[^entry][^store]

## Finder 창에서 폴더 미리보기

로컬 이벤트 감시의 트랙패드 세게 클릭과 마우스 가운데 버튼을 미리보기 입력으로 사용.
압력 단계가 2 미만에서 2로 진입할 때 한 번 실행.
가운데 버튼은 `otherMouseDown`의 `buttonNumber == 2` 사용.[^finder-preview]

포인터의 화면 좌표를 작업표시줄 좌표로 변환한 뒤 다음 순서로 대상 선택.[^entry]

1. 고정 폴더 항목 프레임을 먼저 검사.
2. 일치하면 해당 고정 폴더의 일반 미리보기 요청.
3. 그 밖에는 작업 카드 프레임 검사.
4. 현재 snapshot의 실제 Finder 창 카드일 때만 폴더 URL 조회.
5. 앱 단위 대체 카드·다른 앱·빈 영역이면 동작 없음.

Finder 조회 입력은 PID·선택적 CGWindowID·제목·선택적 창 bounds.
성공 결과는 파일 URL 하나.
해당 URL로 `finderWindowPreview` 진입점의 팝업 열기를 요청하므로 저장한 보기 설정과 관계없이 Grid 사용.
이 과정에서 폴더를 자동 고정하지 않음.[^entry][^popup]

### AX 조회 순서

1. 손쉬운 사용 권한 확인.
2. PID가 양수이고 해당 프로세스의 번들 ID가 `com.apple.finder`인지 확인.
3. CGWindowID 존재 확인.
4. AX 창 목록을 메시징 제한 0.35초로 조회.
5. Finder 추적 조건을 만족하는 창 중 CGWindowID가 같은 첫 창 선택.
6. 해당 창의 `AXDocument`에서 유효한 파일 디렉터리 URL 조회.
7. 없으면 같은 기준으로 `AXURL` 조회.
8. 둘 다 없으면 자동화 권한을 시스템 요청 없이 확인.
9. 허용이면 AX에서 얻은 제목·bounds를 Apple Events 매칭 입력으로 반환.[^finder-preview]

Finder 추적 후보는 창 ID·제목·bounds가 있는 항목.
기본 창 role/subrole 조건 또는 최소화된 `AXWindow + AXDialog` 조건 적용.
bounds의 폭·높이는 각각 40 이상이어야 함.
제목을 공백·줄바꿈 제거와 소문자화한 결과가 비어 있거나 `finder`·`访达`이면 제외.[^finder-preview]
공통 기본 창 role/subrole 조건은 [창 추적](/docs/windows/tracking.md) 참조.

AX 속성은 URL·NSURL 또는 문자열만 변환 대상으로 수락.
문자열은 `file://` URL 또는 `/`로 시작하는 POSIX 경로만 수락.
최종 URL은 파일 URL이고 `isDirectory` 조회 결과가 참일 때만 사용.
파일·가상 URL·속성을 읽을 수 없는 경로는 다음 조회 경로로 넘김.[^finder-preview]

### AX 실패와 권한 처리

| AX 단계 결과 | 후속 동작 |
|---|---|
| 디렉터리 URL 확보 | 즉시 팝업 열기 요청 |
| Apple Events 입력 확보 | 백그라운드에서 Finder 창 목록 조회 |
| CGWindowID 없음·대상 AX 창 없음 | 카드에 저장된 제목·bounds로 Apple Events 조회 |
| 자동화 권한 필요 | 시스템 요청을 켠 권한 확인 후 카드의 제목·bounds로 조회 |
| 카드 bounds도 없음 | 경고음 후 종료 |
| 손쉬운 사용 미허용·Finder 프로세스 없음·그 밖의 오류 | 로그·경고음 후 종료 |

명시적 자동화 요청의 결과가 허용이 아니면 경고음 후 종료.
창 ID 없음·AX 창 미발견의 우회 경로는 별도 명시적 자동화 사전 확인 없이 AppleScript 조회로 진행.
권한 자체는 Finder를 대상으로 `AEDeterminePermissionToAutomateTarget`에 wildcard 이벤트 클래스·ID와 요청 여부를 전달해 확인.[^entry][^finder-preview]

### Finder 목록의 출력과 파싱

AppleScript는 먼저 `get Finder windows` 결과를 확보한 뒤 각 창 순회.
스크립트의 명시적 제한 시간은 2초.
각 창의 이름·bounds·target을 개별 조회하므로 한 속성 실패가 전체 순회를 중단하지 않음.
target은 URL을 먼저 읽고 실패하면 alias의 POSIX 경로로 변환 시도.[^finder-preview]

각 행은 다음 7개 필드를 탭으로 구분하고 줄바꿈으로 종료.[^finder-preview]

`이름 | left | top | right | bottom | target URL 또는 경로 | 필드 오류 요약`

빈 행은 제외하고 필드가 정확히 7개인 행만 수락.
네 bounds 필드가 숫자로 변환되지 않으면 제외.
target이 위의 파일 디렉터리 URL 조건을 만족하지 않으면 제외.
필드 오류 요약이 있어도 이름·bounds·target을 사용할 수 있으면 후보 유지.
오류 요약은 처음 발생한 값만 전체 파싱 결과에 보존.[^finder-preview]

비교 사각형은 `x=left`, `y=top`, `width=right-left`, `height=bottom-top`.
Finder bounds를 별도의 y축 반전 없이 AX 비교 좌표로 사용.
필드 안의 탭·줄바꿈을 별도로 escape하는 형식은 아니므로 해당 문자가 있는 이름·경로의 파싱은 보장하지 않음.[^finder-preview]

### 유일한 창 선택과 늦은 결과

제목이 원문 기준 정확히 같고 x·y·폭·높이의 차이가 각각 8 이하인 후보만 선택.
후보가 정확히 하나일 때만 해당 URL 반환.
후보 없음·후보 중복이면 지원하지 않는 창 오류.
스크립트 실행 실패·시간 초과·문자열 결과 없음은 빈 후보 목록으로 처리되어 같은 매칭 실패로 종료.[^finder-preview]

조회 실패 시 로그와 경고음만 제공하며 빈 팝업을 열지 않음.
목록 조회는 백그라운드 큐, 성공한 팝업 요청은 메인 큐에서 실행.
Finder URL 조회 콜백에는 별도 요청 세대·취소·현재 카드 확인 없음.
따라서 늦게 도착한 이전 조회도 당시 저장한 위치에 팝업 열기 요청을 보낼 수 있음.[^entry]

## 신규 설치의 Downloads

다음 조건을 모두 만족할 때만 Downloads 기본 등록.[^store]

- 설치 계보가 `pristine`.
- `pinnedFolderPaths` 저장 키 자체가 없음.
- 시스템에서 Downloads URL 조회 가능.

기존 설치나 명시적으로 저장한 빈 배열에는 기본 등록 없음.
폴더 목록 발행 전에 미열람 경로 저장.
미열람 폴더는 표지용 목록 조회와 디렉터리 감시를 시작하지 않음.
첫 열기 시 미열람 상태를 제거하고 전체 고정 폴더 캐시 동기화 요청.
고정 해제 시 미열람 상태도 제거.[^store][^cache][^popup]

## 목록 데이터와 정렬

폴더 한 단계의 직접 자식만 조회하며 숨김 파일 제외.
각 항목에 URL·표시 이름·디렉터리 여부·추가일·수정일·생성일·패키지 여부·별칭 여부 저장.
표시 이름은 파일 시스템의 표시 이름 사용.
개별 리소스 속성 조회 실패 시 해당 항목 유지와 날짜 `nil`·불리언 `false` 적용.
디렉터리 전체 열거 실패는 호출자에게 오류 전달.[^contents]

| 정렬 기준 | 우선순위 |
|---|---|
| 이름 | `localizedStandardCompare` 오름차순 |
| 추가일 | 추가일 → 수정일 → 가장 오래된 날짜, 내림차순 |
| 수정일 | 수정일 → 추가일 → 가장 오래된 날짜, 내림차순 |
| 생성일 | 생성일 → 수정일 → 가장 오래된 날짜, 내림차순 |
| 종류 | 디렉터리 → 확장자 있는 파일 → 확장자 없는 파일, 같은 그룹은 종류명 → 이름 |

날짜 동률은 지역화 이름순으로 구분.
종류명은 확장자의 `UTType.localizedDescription` 사용.
종류 설명을 얻지 못하면 소문자 확장자 사용.
디렉터리와 확장자 없는 파일의 종류명은 빈 문자열.[^contents]

## 캐시와 첫 열기

폴더 캐시는 경로별 `정렬 기준 + 전체 항목 목록` 저장.
요청한 정렬 기준이 캐시와 같을 때만 재사용.
표지용 항목은 같은 정렬 목록의 앞 3개이며 하위 폴더도 포함.[^cache][^contents]

첫 화면의 목록 선택 순서.[^popup][^contents]

1. 경로·정렬 기준이 맞는 캐시 조회.
2. 캐시가 없으면 백그라운드에서 폴더 열거와 정렬 시작.
3. 호출자는 최대 0.15초 동안 사전 조회 대기.
4. 시간 내 성공 시 항목 배열 사용.
5. 시간 초과 또는 읽기 실패 시 `nil` 사용.

사전 조회의 빈 배열은 읽기에 성공한 빈 폴더.
`nil`은 시간 초과와 읽기 실패를 구분하지 못한 상태.
시간 초과 후에도 백그라운드 작업은 완료까지 계속되지만 그 결과를 열린 팝업에 나중에 주입하지 않음.[^contents]

표지용 백그라운드 조회 실패는 빈 배열로 캐시되며 별도 읽기 오류를 보존하지 않음.
따라서 표지 캐시의 빈 배열만으로 폴더가 실제로 비어 있다고 판단할 수 없음.
Grid는 별도 재조회를 수행해 실패 안내 제공.[^cache][^popup]

## 팝업 선택

같은 내용을 다시 클릭하면 닫기.
다른 내용 선택과 닫힘 완료·재열기 제한은 [패널과 팝업](/docs/taskbar/panels.md)의 공통 세션 규칙 적용.[^popup]

보기 결정은 다음 순서 적용.[^popup][^presentation]

1. 고정 폴더에서 시작한 열기가 아니면 Grid.
2. 저장한 방식이 List이면 사전 조회 성공 여부와 무관하게 List.
3. 목록 또는 작업표시줄 패널을 얻지 못하면 Grid.
4. 나머지는 저장 방식·항목 수·현재 화면의 사용 가능 높이로 결정.

| 선택 | 결과 |
|---|---|
| Grid | 전체 항목을 Grid에 전달 |
| List | 계층형 메뉴에 목록 전달 |
| Fan | 수용 가능한 개수까지 전달하고 나머지는 Finder 안내 |
| Automatic | 전체 항목과 Finder 항목 1개가 수용되면 Fan, 아니면 Grid |

보기 판단용 높이는 `Int(0.8 × (메뉴 막대 아래 화면 높이 − 작업표시줄 점유 높이))`.
Fan의 수용 슬롯은 `max(1, 높이 / 64)`이며 정수 나눗셈 적용.
마지막 슬롯 하나는 Finder 열기에 사용.
Fan을 강제한 경우 표시 파일 수는 `min(항목 수, 슬롯 수 − 1)`.
Automatic의 Fan 조건은 `항목 수 + 1 <= 높이 / 64`.[^presentation]

## Fan의 항목 선택

파일과 폴더 모두 `NSWorkspace.open`으로 열고 팝업 닫기.
Fan 내부의 하위 폴더 탐색 없음.
마지막 항목은 원본 폴더를 Finder로 열기.
생략 항목이 있으면 생략 개수에 맞춘 Finder 안내 제공.[^popup][^presentation]
Fan은 열 때 전달한 항목 배열을 사용하며 디렉터리 변경 감시 결과로 열린 목록을 다시 구성하지 않음.[^popup]

## Grid의 탐색과 읽기 상태

현재 위치는 `하위 탐색 스택의 마지막 URL`, 스택이 비어 있으면 고정한 루트 URL.
디렉터리 항목 선택 시 URL을 스택에 추가하고 해당 경로 조회.
패키지 여부를 별도로 제외하지 않으므로 `isDirectory == true`인 패키지도 하위 탐색 대상.
뒤로 가기 시 마지막 URL 하나 제거.
파일 선택 시 연결 앱으로 열고 팝업 닫기.
**Open in Finder**는 현재 탐색 중인 경로를 열고 팝업 닫기.[^popup]

모델의 초기 상태는 `entries=[]`, `loadFailed=false`, `didFirstLoad=false`.
사전 조회 결과가 있으면 그 목록을 넣고 `didFirstLoad=true`로 시작.
화면 표시 시 사전 조회 여부와 무관하게 루트를 다시 조회.
탐색 위치 변경 시 이전 디렉터리 감시를 중지한 뒤 새 감시와 조회 시작.[^popup]

조회마다 모델의 세대 번호 증가.
별도 직렬 큐에서 열거하고 메인 액터에서 현재 세대와 일치하는 결과만 적용.
성공 시 정렬 목록 반영과 실패 상태 해제.
동일 목록이면 목록 재발행 생략.
실패 시 목록을 비우고 **Can’t read this folder** 안내 표시.
첫 성공·실패 모두 `didFirstLoad=true`로 전환.[^popup]

화면 소멸 시 감시 중지.
감시 중지만으로 이미 실행 중인 조회를 취소하거나 세대를 변경하지는 않음.
같은 모델의 새 조회가 이전 결과를 배제하며, 다른 팝업의 열기·닫기는 세션 ID로 분리.
읽기 실패로 고정 경로를 자동 해제하지 않음.[^popup][^store]

## List의 단계별 조회

루트 메뉴에 최대 501개 항목과 **Options**, **Open in Finder** 제공.
501개를 초과하면 목록 끝에 비활성 `...` 추가.
빈 배열은 항목 없는 정상 목록.
사전 조회 `nil`은 비활성 `...`와 해당 디렉터리의 Finder 열기로 처리.[^presentation]
루트의 사전 조회가 `nil`이면 실패용 Finder 열기와 공통 루트 Finder 열기가 각각 추가되어 같은 명령이 두 번 표시될 수 있음.[^presentation]

하위 메뉴 판정 순서.[^presentation]

1. `isAlias`이면 UI 표시와 볼륨 마운트 없이 대상 URL 해석.
2. 해석에 성공하고 대상이 디렉터리이면서 패키지가 아니면 하위 메뉴.
3. 별칭이 아니면 `isDirectory && !isPackage`일 때 하위 메뉴.
4. 나머지는 원래 항목 URL을 여는 파일 메뉴.

`isAlias` 입력은 `isAliasFileKey`에서 가져오며 별도의 심볼릭 링크 플래그 조회 없음.[^contents]
하위 메뉴를 처음 펼칠 때만 0.15초 사전 조회 수행.
하위 단계에도 루트에서 선택한 정렬 기준과 501개 한도 적용.
한 번 조회한 하위 메뉴는 같은 메뉴 수명 동안 다시 읽지 않음.
성공한 하위 메뉴는 파일·더 깊은 하위 메뉴·생략 표시만 포함.
실패·시간 초과한 하위 메뉴에는 해당 경로의 Finder 열기 제공.[^presentation]

## 변경 감시와 설정 변경

일반 디렉터리 감시는 `O_EVTONLY`로 열고 쓰기·이름 변경·삭제 이벤트 수신.
이벤트마다 이전 대기 작업을 취소하고 0.3초 뒤 한 번 갱신.
중지 시 대기 작업과 이벤트 소스 취소.
파일 디스크립터는 이벤트 소스 취소 완료에서 닫기.[^cache]

경로를 열 수 없으면 감시 객체 생성 실패.
조회는 계속 시도하지만 이후 변경 알림 수신은 보장하지 않음.
고정 목록 동기화는 미열람 기본 폴더를 제외한 경로의 감시를 보충하고 목록 재조회.[^cache]

표지 요청은 전체 폴더에 걸친 단조 증가 세대 번호 사용.
경로의 현재 세대가 같은 결과만 캐시·표지에 반영.
고정 해제 후 재등록한 경로의 이전 조회·썸네일 응답이 새 세대와 일치하지 않도록 처리.[^cache]

고정 해제 시 캐시·세대·표지 정리의 순회 대상은 기존 감시가 등록된 경로.
감시 생성이 실패한 경로는 해당 순회에서 빠지므로 고정 해제만으로 캐시와 진행 조회가 즉시 제거된다고 보장할 수 없음.[^cache]

정렬 설정 변경 시 전체 고정 폴더 캐시 갱신과 열린 폴더 팝업 재구성.
보기 방식 변경 시 열린 폴더 팝업 재구성.
기존 Grid와 새 방식이 모두 Grid이면 같은 세션의 내용을 교체하며 하위 탐색 위치 초기화.
그 외 방식 변경은 즉시 닫은 뒤 새 방식으로 열기.
열린 List는 이 재구성 대상에서 제외하며 다음 열기부터 설정 반영.[^popup]

## 공통 파일 메뉴

| 명령 | 입력·실행 | 팝업 |
|---|---|---|
| Open | 항목 URL을 연결 앱으로 열기 | 닫기 |
| Open With | 선택 앱에 항목 URL 전달 | 닫기 |
| Show in Finder | 원본 URL을 Finder에서 선택 | 닫기 |
| Copy | 일반 pasteboard를 비운 뒤 파일 URL 기록 | 유지 |
| Copy Path | 일반 pasteboard를 비운 뒤 경로 문자열 기록 | 유지 |
| Pin to Taskbar | 고정되지 않은 디렉터리에만 제공 | 유지 |
| Move to Trash | `FileManager.trashItem` 호출 | 유지 |

**Open With**는 메뉴를 만들 때 macOS 등록 앱을 조회.
표준화한 앱 경로로 중복 제거 후 기본 앱을 먼저 표시하고 나머지는 지역화 이름순.
앱이 없으면 비활성 **No Apps Available** 제공.[^menu]

열기 계열은 요청 직후 닫으며 실제 열기 성공 결과를 확인하지 않음.
파일 휴지통 이동 성공 시 휴지통 상태 갱신 요청과 호출자의 성공 후처리 실행.
실패 시 경고음만 제공하며 성공 후처리 실행 없음.
Grid 목록 갱신은 디렉터리 감시에 의존.[^menu][^popup]
Shelf의 참조 제거 명령은 [Shelf](/docs/files/shelf.md) 참조.

## 구성 요소와 확인 범위

| 구성 요소 | 책임 |
|---|---|
| `PinnedFolderStore` | 순서·폴더별 설정·미열람 상태 저장 |
| `PinnedFolderCoverStore` | 전체 목록 캐시·표지 입력·폴더별 감시 |
| `PanelCoordinator` | 세션 열기·보기 선택·설정 변경 반영 |
| `FolderPopupModel` | Grid 조회 상태·감시·늦은 결과 제외 |
| `FolderContentsLoader` | 한 단계 열거·정렬·사전 조회 |
| `FolderViewResolution`·`FolderListMenuPlan` | 항목 수에 따른 보기와 하위 메뉴 판단 |
| `FileItemMenuBuilder` | 항목 명령과 성공 후처리 |

`PinnedFolderStoreTests`는 저장값 없는 신규 설치와 빈 배열 저장의 차이, 최초 열기, 해제와 보기 저장 확인.
`FolderContentsLoaderTests`·`FolderSortTests`는 날짜 누락·동률·종류별 정렬 확인.
`FolderListMenuPlanTests`는 501개 경계와 패키지·별칭 분기 확인.
`StackFanGeometryTests`는 Automatic의 Fan 경계·생략 개수·동일 폴더 재열기 제한 확인.[^tests]
`FolderChipDropZoneTests`는 보이는 영역 경계·휴지통 포함·프레임 미확정·마지막 폴더 자리 접힘의 판정 확인.[^tests]
`FinderAppleEventMatcherTests`는 URL·POSIX 경로 파싱, 비파일 대상 제외, 좌표·허용오차·중복 후보 거부 확인.
이 테스트는 실제 AX 창 조회·Finder 자동화 동의·AppleScript 실행을 검증하지 않음.[^tests]
실제 파일 접근·Finder 열기·폴더 감시의 OS 동작 확인은 [개발과 검증](/docs/development/verification.md) 참조.

[^store]: [PinnedFolderStore](/App/Composition/PinnedFolderStore.swift), [AppDelegate](/App/Entry/AppDelegate.swift), [FilePathNormalization](/Core/Support/FilePathNormalization.swift).
[^contents]: [FolderContentsLoader](/Core/Support/FolderContentsLoader.swift).
[^entry]: [PinnedFolderChip](/App/Scenes/PinnedFolderChip.swift), [DockStripView](/App/Scenes/DockStripView.swift), [DockStripView+Actions](/App/Scenes/DockStripView+Actions.swift), [FolderInteraction](/Core/Support/FolderInteraction.swift).
[^reorder]: [FolderChipDropZone](/Core/Support/FolderChipDropZone.swift), [DragController](/App/Composition/DragController.swift), [TaskbarScreenOrchestrator](/App/Entry/TaskbarScreenOrchestrator.swift).
[^finder-preview]: [FinderWindowContentsReader](/Platform/Finder/FinderWindowContentsReader.swift), [FinderWindowRules](/Platform/Finder/FinderWindowRules.swift), [FinderAutomationPermission](/Platform/Finder/FinderAutomationPermission.swift), [FinderAppleEventMatcher](/Core/Support/FinderAppleEventMatcher.swift), [GestureMonitorInstaller](/App/Scenes/GestureMonitorInstaller.swift).
[^cache]: [PinnedFolderCoverStore](/App/Composition/PinnedFolderCoverStore.swift), [DirectoryWatcher](/Core/Support/DirectoryWatcher.swift).
[^popup]: [PanelCoordinator+Popups](/App/Entry/PanelCoordinator+Popups.swift), [FolderGridPopupView](/App/Scenes/FolderGridPopupView.swift).
[^presentation]: [StackFanGeometry](/Core/Support/StackFanGeometry.swift), [FolderListMenuPlan](/Core/Support/FolderListMenuPlan.swift), [StackPopupListMenu](/App/Scenes/StackPopupListMenu.swift).
[^menu]: [FileItemMenuBuilder](/App/Composition/FileItemMenuBuilder.swift).
[^tests]: [PinnedFolderStoreTests](/Tests/Unit/PinnedFolderStoreTests.swift), [FolderContentsLoaderTests](/Tests/Unit/FolderContentsLoaderTests.swift), [FolderSortTests](/Tests/Unit/FolderSortTests.swift), [FolderListMenuPlanTests](/Tests/Unit/FolderListMenuPlanTests.swift), [StackFanGeometryTests](/Tests/Unit/StackFanGeometryTests.swift), [FolderChipDropZoneTests](/Tests/Unit/FolderChipDropZoneTests.swift), [FinderAppleEventMatcherTests](/Tests/Unit/FinderAppleEventMatcherTests.swift).
