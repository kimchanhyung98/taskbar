---
type: Reference
title: Shelf 임시 보관
description: Shelf의 참조 목록·입력 순서·열기·제거와 파일 존재·접근 불가·외부 전달의 상태 계약.
tags: [files, shelf, storage]
sources:
  - id: store
    resource: taskbar 저장소의 App/Composition/ShelfStore.swift 및 Core/Support/FilePathNormalization.swift
    title: 참조 목록 연산과 경로 저장
  - id: popup
    resource: taskbar 저장소의 App/Scenes/ShelfGridPopupView.swift, ShelfChip.swift, DockStripView.swift 및 App/Entry/PanelCoordinator+Popups.swift
    title: Shelf 열기·항목 선택·메뉴·팝업 수명
  - id: reachability
    resource: taskbar 저장소의 Core/Support/FolderContentsLoader.swift
    title: 파일 존재·접근 판단과 항목 데이터
  - id: file-actions
    resource: taskbar 저장소의 App/Composition/FileItemMenuBuilder.swift 및 Core/Support/FileDragItemProvider.swift
    title: 파일 명령·성공 후처리·외부 전달
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/ShelfLogicTests.swift, FinderTrashTests.swift 및 FileDragItemProviderTests.swift
    title: 목록 연산·접근 판단·원본 URL 테스트
---

# Shelf 임시 보관

여러 파일·폴더의 경로를 한곳에 모아 다시 열거나 다른 앱으로 전달하는 기능.
보관 시 파일을 이동·복제하지 않으며 원래 위치의 파일을 참조.[^store]
입력 항목 종류와 드롭 대상은 [파일 드롭과 이동](/docs/files/file-transfer.md)에서 결정.

## 입력과 저장 상태

저장 상태는 `itemPaths: [String]` 하나.
배열 순서가 표시 순서이며 `UserDefaults`의 `shelfItemPaths`에 저장.
저장 키가 없거나 문자열 배열이 아니면 빈 목록으로 시작.[^store]

초기 적재에서는 저장 배열을 그대로 사용.
기존 경로 전체의 재정규화·중복 제거·존재 확인은 수행하지 않음.
추가·제거 입력에만 공통 경로 정규화 적용.
정규화와 문자열 식별의 범위는 [고정 폴더](/docs/files/folders.md) 참조.[^store]

경로 문자열만 보관하며 security-scoped bookmark·파일 사본·파일 ID 저장 없음.
외부 프로그램이 원본을 이동해도 새 위치를 추적하지 않음.
표시 설정을 끄는 동작과 참조 목록 삭제는 별개.[^store][^popup]
표시 여부는 [설정](/docs/system/settings.md), 앱 전체 저장 범위는 [로컬 저장](/docs/system/storage.md) 참조.

## 참조 추가 연산

드롭에서 받은 URL의 경로 배열을 입력 순서대로 처리.[^store]

1. 각 입력 경로 정규화.
2. 빈 경로 제외.
3. 같은 입력의 중복은 첫 항목만 유지.
4. 남은 입력 목록을 결과 앞에 배치.
5. 기존 목록에서는 새 입력에 포함된 경로 모두 제외.
6. 기존의 나머지 경로를 원래 순서로 뒤에 배치.
7. 결과가 기존 배열과 다를 때만 발행·저장.

새 입력이 하나도 남지 않으면 기존 목록 유지.
이미 보관한 경로를 다시 추가하면 해당 입력 순서대로 앞에 재배치.
기존 배열에만 있던 중복 항목까지 일괄 정리하는 연산은 아님.[^store]

| 기존 목록 | 새 입력 | 결과 |
|---|---|---|
| `[A, B]` | `[C, D]` | `[C, D, A, B]` |
| `[A, B, C]` | `[B, A, B]` | `[B, A, C]` |
| `[A, B]` | 빈 입력 | `[A, B]` |

앱 번들과 휴지통 내부 항목은 [드롭 분기](/docs/files/file-transfer.md)에서 별도 처리하므로 일반 Shelf 드롭 입력에서 제외.
파일 접근 성공 여부는 저장의 선행 조건이 아니며 실제 접근 상태는 목록을 구성할 때 판단.[^store][^reachability]

## 열기와 정리 순서

Shelf 클릭 또는 **Open Shelf** 명령으로 열기 요청.
같은 Shelf가 열려 있으면 닫기.
실제 새 열기 직전에 `prune()`으로 확실히 사라진 원본 참조 정리.
남은 목록으로 Grid 팝업을 구성하고 저장 목록 변경 관찰.[^popup]

폴더·Shelf·휴지통의 전환과 세션 종료 조건은 [패널과 팝업](/docs/taskbar/panels.md) 참조.
Shelf에는 하위 폴더 탐색·뒤로 가기·전체 목록을 Finder에서 여는 명령 없음.[^popup]

| 상태 | 표시·동작 |
|---|---|
| 표시 항목 없음 | 파일을 놓아 보관하라는 안내 |
| 모두 접근 가능 | 저장 순서의 파일·폴더 |
| 접근 불가 항목 포함 | 참조 유지와 폴더 접근 허용 안내 |
| 원본이 확실히 없음 | 정리 때 저장 목록에서 제거, 렌더 조회에서도 제외 |

빈 목록 안내를 접근 불가 안내보다 먼저 판단.
표시 항목의 개수 제한이나 이름·날짜 재정렬 없음.[^popup][^reachability]

## 원본 존재와 접근 실패

존재 판정은 원본 경로에 대한 `lstat` 호출 결과 사용.[^reachability]

| 결과 | 분류 | 저장 참조 | 표시 데이터 |
|---|---|---|---|
| 호출 성공 | `exists` | 유지 | 리소스 속성 조회 |
| `ENOENT` | `missing` | 다음 정리에서 제거 | 제외 |
| `ENOTDIR` | `missing` | 다음 정리에서 제거 | 제외 |
| 그 밖의 실패 | `inaccessible` | 유지 | 접근 불가 항목 |

권한 거부·입출력 오류를 원본 삭제로 간주하지 않음.
`lstat`은 링크 자체를 검사하므로 끊어진 심볼릭 링크라도 링크가 있으면 `exists`가 될 수 있음.
`exists`는 원본을 연결 앱에서 성공적으로 열 수 있다는 보장이 아님.[^reachability]

접근 불가 항목은 원래 URL과 마지막 경로 이름 유지.
디렉터리 여부는 `false`, 날짜는 `nil`, `isAccessible=false`로 구성.
파일 속성·썸네일·드래그 URL 사용은 제한하지만 참조 제거 명령은 유지.[^reachability][^popup]

존재 확인에 성공한 경로의 리소스 속성 조회가 실패해도 항목 유지.
이 경우 날짜는 `nil`, 디렉터리 여부는 `false`이며 `isAccessible` 기본값은 `true`.
따라서 모든 리소스 속성 실패가 접근 불가 안내로 나타나는 구조는 아님.[^reachability]
실제 macOS 권한과 복구 경로는 [권한과 복구](/docs/system/permissions.md) 참조.

## 파일·폴더 선택

항목 클릭 시 원래 URL에 `NSWorkspace.open` 요청.
파일은 연결 앱으로, 폴더는 일반적으로 Finder로 전달.
요청 직후 팝업 닫기.
Shelf 내부에서 디렉터리 내용으로 내려가는 동작 없음.[^popup]

접근 불가 항목에도 클릭 동작은 유지.
이 핸들러는 `open`의 성공 여부를 확인하거나 실패 대화상자를 표시하지 않음.
클릭 후 팝업이 닫혔다는 사실만으로 원본 열기 성공을 판단하지 않음.[^popup]

## 드래그로 원본 전달

접근 가능한 항목만 드래그 URL 제공.
접근 불가 항목에는 드래그 제공자 생성 없음.[^popup]

제공자는 원본 URL을 `NSURL`로 등록한 `NSItemProvider`.
파일 내용 사본이나 별도 `suggestedName` 등록 없음.
실제 복사·이동은 드롭을 받는 앱의 동작에 따름.[^file-actions]

외부로 드래그를 시작하거나 끝낸 것만으로 Shelf 참조를 제거하지 않음.
수신 앱이 원본을 옮겼다면 다음 정리에서 기존 경로를 다시 판정.
이 앱의 폴더·휴지통으로 전달하는 경우 [파일 이동](/docs/files/file-transfer.md)·[휴지통](/docs/files/trash.md) 규칙 적용.[^popup][^store]

## 참조 제거와 실제 삭제

| 명령 | 저장 참조 | 원본 | 팝업 |
|---|---|---|---|
| Remove from Shelf | 해당 정규화 경로의 모든 항목 제거 | 유지 | 유지 |
| Clear Shelf | 전체 제거 | 유지 | 열린 팝업은 빈 목록 반영 |
| Move to Trash 성공 | 성공 후처리에서 해당 경로 제거 | 휴지통 이동 | 유지 |
| Move to Trash 실패 | 유지 | 성공으로 처리하지 않음 | 유지 |

**Clear Shelf**는 보관 목록이 비어 있지 않을 때만 메뉴에 제공.
선택 즉시 목록을 비우며 별도 확인 대화상자 없음.
이미 빈 목록을 비우거나 없는 경로를 제거하면 저장 생략.[^popup][^store]

파일 휴지통 이동은 `FileManager.trashItem` 성공 뒤 참조 제거.
실패 시 경고음만 제공하고 참조 제거 콜백 실행 없음.
이 명령은 휴지통 전체 비우기와 별개.[^file-actions]

공통 메뉴의 열기·다른 앱으로 열기·Finder 선택은 요청 후 팝업 닫기.
파일 복사·경로 복사·폴더 고정은 팝업 유지.
폴더 고정은 `isDirectory == true`이고 아직 고정되지 않은 항목에만 제공.
접근 불가 항목은 디렉터리로 구성하지 않으므로 폴더 고정 메뉴 없음.[^popup][^file-actions]
공통 파일 메뉴의 세부 입력·실행 규칙은 [고정 폴더](/docs/files/folders.md) 참조.

## 갱신 경계

팝업은 렌더 시점에 저장 경로의 존재와 속성을 다시 읽음.
각 원본 디렉터리에 변경 감시를 등록하지 않음.
별도의 주기 조회나 비동기 목록 요청 세대도 없음.[^popup][^reachability]

외부에서 파일을 지웠을 때 다음 렌더에서 목록에서 사라질 수 있으나 저장 참조 제거는 `prune()` 실행 때 발생.
원본 이름 변경·이동에 대한 즉시 갱신은 보장하지 않음.
팝업을 다시 열면 정리와 속성 조회를 다시 수행.[^popup][^store]

## 구성 요소와 확인 범위

| 구성 요소 | 책임 | 확인 범위 |
|---|---|---|
| `ShelfStore` | 입력 병합·순서·참조 제거·저장 | `ShelfLogicTests` |
| `FileReachability` | 없음과 접근 불가 구분 | `FinderTrashTests` |
| `FolderContentsLoader.entries` | 저장 순서의 표시 데이터 구성 | 소스에서 오류별 분기 확인 |
| `ShelfGridPopupView` | 열기·참조 메뉴·접근 안내 | 실제 UI 확인 대상 |
| `FileDragItemProvider` | 원본 URL 제공 | `FileDragItemProviderTests` |

목록 테스트는 새 입력 우선·기존 항목 재배치·빈 입력·정규화 확인.
접근 판단 테스트는 없음과 권한·입출력 실패를 구분.
드래그 테스트는 ZIP·텍스트·폴더를 원본 파일 URL로 전달하고 이름을 유지하는 계약 확인.[^tests]
실제 수신 앱의 복사·이동 결과와 macOS 파일 접근은 [개발과 검증](/docs/development/verification.md) 참조.

[^store]: [ShelfStore](/App/Composition/ShelfStore.swift), [FilePathNormalization](/Core/Support/FilePathNormalization.swift).
[^popup]: [ShelfGridPopupView](/App/Scenes/ShelfGridPopupView.swift), [ShelfChip](/App/Scenes/ShelfChip.swift), [DockStripView](/App/Scenes/DockStripView.swift), [PanelCoordinator+Popups](/App/Entry/PanelCoordinator+Popups.swift).
[^reachability]: [FolderContentsLoader](/Core/Support/FolderContentsLoader.swift).
[^file-actions]: [FileItemMenuBuilder](/App/Composition/FileItemMenuBuilder.swift), [FileDragItemProvider](/Core/Support/FileDragItemProvider.swift).
[^tests]: [ShelfLogicTests](/Tests/Unit/ShelfLogicTests.swift), [FinderTrashTests](/Tests/Unit/FinderTrashTests.swift), [FileDragItemProviderTests](/Tests/Unit/FileDragItemProviderTests.swift).
