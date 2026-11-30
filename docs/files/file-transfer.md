---
type: Reference
title: 파일 드롭과 이동
description: 파일 드롭의 입력 우선순위·위치 분기·앱 식별과 경로 필터·볼륨별 이동·부분 실패 계약.
tags: [files, drag-drop, transfer]
sources:
  - id: routing
    resource: taskbar 저장소의 Core/Support/StripDropRouting.swift, App/Scenes/StripFileDropDelegate.swift 및 DockStripView.swift
    title: 드롭 대상·입력 URL·완료 분기
  - id: identity
    resource: taskbar 저장소의 Core/Support/DroppedApplication.swift 및 Core/Support/FinderTrash.swift
    title: 앱 번들·별칭과 휴지통 경로 판정
  - id: entry
    resource: taskbar 저장소의 App/Scenes/DockStripView+ExternalDrop.swift 및 App/Entry/PanelCoordinator+PanelSetup.swift
    title: 드롭 실행·수명과 결과 표시
  - id: eligibility
    resource: taskbar 저장소의 Core/Support/FolderDropPlan.swift
    title: 이동 대상 경로 필터
  - id: mover
    resource: taskbar 저장소의 App/Composition/FileMover.swift
    title: 볼륨별 이동·임시 복사·충돌 처리
  - id: provider
    resource: taskbar 저장소의 Core/Support/FileDragItemProvider.swift
    title: 원본 파일 URL 전달
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/StripDropRoutingTests.swift, FolderDropPlanTests.swift, FileMoverTests.swift 및 FileDragItemProviderTests.swift
    title: 드롭 입력·분기·파일 처리 테스트
---

# 파일 드롭과 이동

파일 URL과 놓은 위치를 입력으로 받아 참조 보관·폴더 고정·앱 고정·파일 이동·휴지통 처리를 구분하는 기능.[^routing]
같은 디렉터리도 기존 폴더의 중앙에서는 파일 작업, 폴더 고정 위치에서는 경로 등록 수행.
드롭 수락과 실제 파일 작업 성공은 별도 결과.[^routing][^mover]

## 결과 종류

| 대상 | 실행 결과 | 원본 변경 |
|---|---|---|
| `stash` | Shelf 앞에 경로 참조 추가 | 없음 |
| `pin(index)` | 지정 위치에 디렉터리 경로 등록·재배치 | 없음 |
| `keepApp` | 앱 보존과 작업표시줄 위치 설정 | 없음 |
| `moveInto(path)` | 대상 폴더에 이동 또는 복사 | 볼륨 조건에 따름 |
| `trash` | 파일·앱 삭제 또는 볼륨 추출 | 항목 종류에 따름 |
| `none` | 드롭 거부 | 없음 |

앱 고정은 [앱 소속과 보존](/docs/apps/membership.md), 참조 보관은 [Shelf](/docs/files/shelf.md), 삭제·추출은 [휴지통](/docs/files/trash.md) 참조.
폴더 순서 저장은 [고정 폴더](/docs/files/folders.md) 참조.

## 드래그 입력과 종류 판정

외부 드롭은 `UTType.fileURL` 제공자가 있는 경우 검증 대상으로 수락.
호버 중에는 드래그 pasteboard에서 URL을 동기 조회.
pasteboard의 `changeCount`가 같으면 같은 세션의 분석 결과 재사용.[^routing]

분석 순서.[^routing]

1. pasteboard의 URL 목록 확보.
2. 휴지통 내부 URL 제외.
3. 남은 URL에서 앱 번들 식별.
4. 앱을 제외한 항목의 디렉터리 여부 조회.
5. 남은 전체 항목이 비시동 볼륨 루트인지 판정.

원래 목록은 비어 있지 않고 남은 항목이 없으면 휴지통 항목만 있는 드래그로 판정.
혼합 입력의 휴지통 항목은 제외하고 나머지만 계속 처리.
앱이 하나라도 있으면 전체 호버 경로는 앱 경로 사용.
일반 파일의 별도 경로도 함께 계산해 완료 시 혼합 입력 분리.[^routing]

폴더 고정용 가장자리 분기는 앱을 제외한 항목이 하나 이상이고 모두 디렉터리일 때 활성화.
따라서 앱과 폴더의 혼합 입력도 이 조건을 만족할 수 있음.
일반 파일이 하나라도 섞이면 가장자리 분기 비활성화.[^routing]

## 앱·별칭 식별

앱 식별은 파일 URL에만 적용.
`isAliasFileKey == true`이면 대화상자 표시·볼륨 마운트 없이 대상 해석.
해석 실패·대상 접근 불가·대상이 휴지통 내부인 경우 앱으로 분류하지 않음.
해석한 대상 또는 원래 URL의 content type이 있으면 `.application` 준수 여부로 판단.
content type을 얻지 못한 경우에만 확장자 `app`을 대소문자 구분 없이 검사.[^identity]

디렉터리라는 사실만으로 앱 여부를 판단하지 않음.
명시적 별칭 해석은 `isAliasFileKey` 결과에 따르며 임의의 모든 경로를 완전 정규화하는 단계는 없음.
휴지통 밖의 앱 고정에는 판정된 번들 URL 전달.
휴지통 분기에는 원래 드롭 URL 전달하므로 앱을 가리키는 링크 자체를 삭제할 수 있음.[^identity][^routing]

## 휴지통 경로 제외

휴지통 판정은 표준화한 파일 경로의 구성 요소 비교.
홈의 `.Trash` 바로 아래와 그 자식 경로 제외.
시동 볼륨의 `/.Trashes/<uid>/항목`과 `/Volumes/<볼륨>/.Trashes/<uid>/항목` 형태도 제외.
휴지통 디렉터리 자체는 내부 항목으로 판정하지 않음.
문자열 접두사만 같은 일반 폴더는 제외하지 않음.[^identity]

이 필터는 URL 경로를 검사하며 파일 내용을 읽지 않음.
모든 부모 심볼릭 링크를 해석하는 검사는 아님.
앱으로 해석한 별칭 대상에는 별도의 휴지통 검사 추가.[^identity]

## 위치 분기의 우선순위

좌표는 작업표시줄 좌표계의 x값 사용.
프레임은 delegate 생성 시 복사하지 않고 각 드롭 콜백 실행 시 조회.
세로 영역의 수락은 드롭 호스트가 담당하며 경로 결정은 수평 위치만 사용.[^routing]

다음 순서에서 처음 일치한 결과 선택.[^routing]

1. 휴지통 항목만 있는 입력이면 `none`.
2. 휴지통 프레임이 유효하고 x가 왼쪽 경계 이상이면 휴지통 조건 검사.
3. 앱 드래그는 휴지통 오른쪽 경계 이내일 때만 `trash`.
4. 일반 파일 경로는 휴지통 오른쪽 여백까지 `trash`.
5. 남은 앱 드래그는 작업표시줄 어디서든 `keepApp`.
6. Shelf가 켜져 있으나 프레임이 아직 0이면 `none`.
7. 유효한 Shelf 프레임 안이면 `stash`.
8. 폴더 영역과 허용 여백 밖이면 `none`.
9. 폴더 중앙 구간 안이면 해당 경로의 `moveInto`.
10. 나머지 유효 폴더 영역이면 `pin(index)`.

Shelf가 꺼져 있으면 프레임을 `nil`로 전달하므로 오래된 좌표를 사용하지 않음.
Shelf 좌표가 준비되지 않은 경우에도 앞서 판정한 앱·휴지통 경로는 유지.[^routing]

## 폴더 중앙·가장자리·삽입 위치

폴더 고정용 입력에서는 각 폴더 항목 폭의 좌우 25%를 고정 위치로 사용.
양 경계 안쪽을 포함하는 중앙 50%는 해당 폴더로 이동.
일반 파일이 섞이면 가장자리 비율을 0으로 바꿔 항목 전체 폭을 이동 위치로 사용.[^routing]

폴더 영역 왼쪽 기준은 첫 폴더의 왼쪽 끝.
고정 폴더가 없으면 유효한 휴지통 왼쪽 끝 사용.
둘 다 없으면 폴더 고정 영역 없음.
영역 앞쪽 허용 여백의 기본값은 8이며 작업표시줄에서는 배율을 곱해 전달.
뒤쪽 허용 여백의 기본값은 24.
호버 중 열린 삽입 간격이 처음·끝에 있으면 그 폭만큼 해당 경계 확장.[^routing]

삽입 위치는 중점이 놓은 x값보다 왼쪽에 있는 기존 폴더 수.
폴더 사이의 빈 영역과 허용 여백은 고정 위치.
고정 실행 단계에서는 앱을 다시 제외하고 디렉터리만 순서대로 삽입.
디렉터리 속성을 얻지 못한 경우 URL의 `hasDirectoryPath` 사용.[^routing][^entry]

## 드롭 완료와 URL 우선순위

완료 시점의 전체 대상·일반 파일 대상·좌표를 먼저 고정.
호버 상태를 종료한 뒤 대상이 `none`이거나 파일 URL 제공자가 없으면 `false` 반환.
그 외에는 pasteboard URL을 즉시 복사하고 각 제공자를 비동기로 읽기 시작.[^routing]

각 제공자 결과는 제공자 인덱스 위치에 기록.
모든 제공자 콜백이 끝난 뒤 메인 큐에서 다음 규칙 적용.[^routing]

1. 성공한 제공자 URL을 원래 제공자 순서대로 수집.
2. 하나라도 성공했으면 해당 목록만 사용.
3. 전부 실패했을 때만 완료 시점의 pasteboard 목록 사용.
4. 선택한 목록에서 휴지통 내부 URL 다시 제외.
5. 실제 URL로 앱 여부 재판정.

제공자 일부 성공 시 실패한 항목을 pasteboard로 보충하지 않음.
제공자에서 얻은 URL이 모두 휴지통 항목이어도 필터 이후에 pasteboard로 재전환하지 않음.
남은 URL이 없으면 작업 없이 종료.[^routing]

제공자 조회에 별도 제한 시간·취소·새 드래그 세대 확인 없음.
늦은 콜백도 저장한 완료 시점의 대상과 좌표로 작업 전달.
모든 콜백이 돌아오지 않으면 완료 분기 실행 없음.
`performDrop == true`는 비동기 조회를 시작했다는 뜻이며 파일 작업 성공을 보장하지 않음.[^routing]

## 혼합 입력의 완료 순서

전체 대상이 `trash`이면 모든 입력을 휴지통 처리로 전달.
그 외에는 앱과 일반 파일을 분리.
앱은 고정 경로로 전달하고 일반 파일은 별도 파일 경로에 전달.
일반 파일 경로가 `none`이면 해당 파일에는 작업 없음.[^routing]

동일 완료 콜백의 호출 순서는 휴지통 → 앱 고정 → 나머지 파일 작업.
이는 호출 순서이며 각 작업의 비동기 완료 순서를 보장하지 않음.
휴지통 오른쪽 여백에 앱과 파일을 함께 놓으면 앱은 고정하고 일반 파일은 휴지통 이동.[^routing]

## 호버와 완료 콜백의 분리

호버 시작 후에만 목표와 삽입 위치 갱신 허용.
드롭 완료·이탈 시 호버 종료와 상태 제거.
종료 뒤 도착한 호버 갱신은 무시.
마지막 갱신 후 0.35초 동안 종료 콜백이 없으면 세대를 확인하고 남은 호버 상태 정리.[^entry]

실제 등록을 기다리는 삽입 위치는 최대 1초 정리 타이머 사용.
새 드래그가 시작되면 이전 삽입 상태를 인계할 수 있으므로 이전 완료가 새 호버 상태를 지우지 않도록 조건 확인.
이 타이머는 파일 제공자 조회나 실제 이동을 취소하는 장치가 아님.[^entry]

## 실제 이동 대상 선별

폴더 이동 직전에 앱을 다시 제외.
`FolderDropPlan`은 파일을 수정하지 않고 이동 가능한 원본 URL 목록 반환.[^entry][^eligibility]

비교용 대상은 표준화 후 심볼릭 링크 해석.
각 원본은 표준화하고 부모 경로만 심볼릭 링크 해석.
마지막 경로 항목은 유지하므로 링크를 선택했을 때 링크 자체를 이동 대상으로 보존.
원본 디렉터리·심볼릭 링크 여부를 읽지 못하면 각각 `false` 사용.[^eligibility]

다음 순서로 입력 제거.[^eligibility]

1. 원본과 대상 폴더가 같은 경로인 항목.
2. 원본의 바로 위 부모가 대상 폴더인 항목.
3. 일반 디렉터리를 그 디렉터리 하위로 보내는 항목.
4. 이미 채택한 원본과 같은 경로인 중복 항목.
5. 다른 채택된 일반 디렉터리의 자식인 항목.

디렉터리 자기 포함·부모와 자식 정리에서 심볼릭 링크는 부모 디렉터리로 취급하지 않음.
경로 포함 관계는 구성 요소 단위로 비교하며 `/A`와 `/AB`를 부모·자식으로 간주하지 않음.
두 비교 경로의 볼륨이 모두 대소문자 구분을 지원할 때만 대소문자 구분.
볼륨 정보 누락·조회 실패 시 대소문자 구분 없이 literal 비교.[^eligibility]

중복이면 먼저 들어온 항목 유지.
부모와 자식 선택에서는 입력 순서와 무관하게 부모만 유지.
최종 반환은 남은 항목의 입력 순서와 표준화한 원래 URL 유지.
모든 항목이 제외되면 파일 작업과 오류 안내 없이 종료.[^eligibility][^entry]

## 볼륨별 실행 계약

실제 작업은 백그라운드 직렬 큐에서 항목별 처리.
각 항목의 최종 경로는 `대상 폴더 / 원본의 마지막 경로 이름`.
기존 항목이 최종 경로에 있으면 먼저 충돌로 분류.[^entry][^mover]

| 볼륨 확인 | 작업 | 성공 후 원본 |
|---|---|---|
| 원본 ID가 존재하고 대상 ID와 같음 | 원본을 최종 경로로 이동 | 이전 위치에서 사라짐 |
| 서로 다른 ID | 임시 복사 후 최종 이름 확정 | 유지 |
| 어느 한쪽 ID 누락·조회 실패 | 임시 복사 후 최종 이름 확정 | 유지 |

두 ID가 모두 없다는 이유로 같은 볼륨으로 판단하지 않음.
같은 볼륨 이동 실패 시 자동 복사 전환 없음.
이동 실패 뒤 최종 경로가 존재하면 충돌, 없으면 일반 실패.[^mover]

다른 볼륨·정보 불명 경로의 실행 순서.[^mover]

1. 고유 임시 이름 `.tungsten-drop-<UUID>-<원본 이름>` 생성.
2. 해당 임시 경로가 이미 존재하면 실패 반환.
3. 원본을 임시 경로로 복사.
4. 최종 경로가 새로 생겼으면 임시 항목 정리 후 충돌 반환.
5. 최종 경로가 없으면 임시 항목을 최종 이름으로 이동.
6. 예외 발생 시 만든 임시 경로 정리 시도.
7. 예외 후 최종 경로가 존재하면 충돌, 없으면 실패 반환.

기존 임시 항목은 해당 작업 소유가 아니므로 삭제하지 않음.
임시 복사를 완성한 뒤 이름을 확정하며 복사 중인 내용을 최종 이름으로 노출하지 않음.
정리에서 파일 시스템이 삭제를 거부하면 임시 항목이 남을 수 있음.[^mover]

## 결과와 실패 범위

`BatchResult`의 `succeeded`, `conflicts`, `failed`는 각각 원본 URL 배열.
대상 URL이나 상세 오류 객체는 이 결과에 포함하지 않음.
한 항목 실패 후에도 나머지 입력 계속 처리.
성공한 항목을 되돌리는 일괄 롤백 없음.[^mover]

이름 충돌 시 덮어쓰기·자동 이름 변경·사용자 선택 없음.
현재 UI는 충돌 또는 실패가 하나라도 있으면 경고음만 제공.
개별 실패 목록·다시 시도 대화상자는 이 실행 경로에서 제공하지 않음.[^entry]

## 앱 밖으로 파일 전달

폴더·Shelf에서 드래그한 항목은 `NSItemProvider(object: url as NSURL)`로 원본 파일 URL 전달.
파일 내용 사본이나 별도 `suggestedName`을 등록하지 않음.
실제 외부 앱의 복사·이동은 해당 수신 앱이 결정.[^provider]
작업표시줄이 제시하는 `.copy` 또는 generic 드래그 응답만으로 실제 복사·이동을 판단하지 않음.[^routing]

## 구성 요소와 확인 범위

| 구성 요소 | 책임 |
|---|---|
| `StripFileDropDelegate` | pasteboard 분석·제공자 수집·완료 시 입력 분리 |
| `StripDropRouting` | 위치와 항목 종류로 대상 계산 |
| `DroppedApplication`·`TrashPath` | 앱과 휴지통 내부 URL 판정 |
| `DockStripView` | 각 도메인 작업 전달·호버 수명 정리 |
| `FolderDropPlan` | 자기 포함·중복·부모와 자식 선택 제거 |
| `FileMover` | 볼륨 판단·실제 이동·임시 복사·결과 분류 |
| `FileMovingFileSystem` | 파일 시스템 호출과 테스트 대체 구현의 경계 |

`StripDropRoutingTests`는 입력 출처 우선순위·혼합 드롭·앱과 휴지통 경계·숨긴 Shelf·폴더 가장자리 확인.
`FolderDropPlanTests`는 자기 포함·중복·부모와 자식 선택·심볼릭 링크 경계 확인.
`FileMoverTests`는 같은 볼륨 이동·볼륨 ID 누락·충돌 경쟁·임시 정리·부분 실패 후 계속 처리 확인.
`FileDragItemProviderTests`는 ZIP·텍스트·폴더의 원본 URL과 이름 전달 확인.[^tests]
실제 외부 볼륨·파일 권한·제공자 콜백의 OS 동작은 [개발과 검증](/docs/development/verification.md) 참조.

[^routing]: [StripDropRouting](/Core/Support/StripDropRouting.swift), [StripFileDropDelegate](/App/Scenes/StripFileDropDelegate.swift), [DockStripView](/App/Scenes/DockStripView.swift).
[^identity]: [DroppedApplication](/Core/Support/DroppedApplication.swift), [FinderTrash](/Core/Support/FinderTrash.swift).
[^entry]: [DockStripView+ExternalDrop](/App/Scenes/DockStripView+ExternalDrop.swift), [PanelCoordinator+PanelSetup](/App/Entry/PanelCoordinator+PanelSetup.swift).
[^eligibility]: [FolderDropPlan](/Core/Support/FolderDropPlan.swift).
[^mover]: [FileMover](/App/Composition/FileMover.swift).
[^provider]: [FileDragItemProvider](/Core/Support/FileDragItemProvider.swift).
[^tests]: [StripDropRoutingTests](/Tests/Unit/StripDropRoutingTests.swift), [FolderDropPlanTests](/Tests/Unit/FolderDropPlanTests.swift), [FileMoverTests](/Tests/Unit/FileMoverTests.swift), [FileDragItemProviderTests](/Tests/Unit/FileDragItemProviderTests.swift).
