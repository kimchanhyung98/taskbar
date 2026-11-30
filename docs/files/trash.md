---
type: Reference
title: 휴지통
description: 휴지통의 권한·목록·개수 상태와 비우기·파일 삭제·앱 삭제·볼륨 추출의 순서·실패 계약.
tags: [files, trash, finder, permissions]
sources:
  - id: state
    resource: taskbar 저장소의 App/Composition/TrashStateStore.swift 및 TrashStateStore+Live.swift
    title: 권한·조회·변경 명령·사용자 안내
  - id: policy
    resource: taskbar 저장소의 Core/Support/FinderTrash.swift 및 App/Scenes/DockStripView+Projection.swift
    title: 응답 해석·상태 전이·목록·창 흡수
  - id: popup
    resource: taskbar 저장소의 App/Scenes/TrashGridPopupView.swift 및 DockStripView+Trash.swift
    title: 팝업·항목 선택·메뉴
  - id: drop
    resource: taskbar 저장소의 Core/Support/StripDropRouting.swift 및 App/Scenes/DockStripView+ExternalDrop.swift
    title: 파일·앱·볼륨 분리와 앱 등록 정리
  - id: finder
    resource: taskbar 저장소의 Platform/Finder/FinderTrashClient.swift
    title: Finder Apple Event·실행 큐·시간 제한
  - id: watcher
    resource: taskbar 저장소의 Core/Support/TrashDirectoryWatcher.swift 및 App/Composition/TrashStateStore+Live.swift
    title: 로컬 휴지통 감시와 변경 시각
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/FinderTrashTests.swift, TrashStateStoreTests.swift 및 StripDropRoutingTests.swift
    title: 권한·상태·명령·드롭 테스트
---

# 휴지통

휴지통 목록 확인·파일과 앱 삭제·볼륨 추출·휴지통 비우기를 제공하는 작업표시줄 항목.[^popup][^drop]
목록과 개수·앱 삭제·비우기는 Finder 자동화 사용.
일반 파일 삭제와 권한 실패 시 대체 동작은 명령별로 구분.[^state]

## 활성 조건과 상태

런타임 시작 상태와 휴지통 표시 설정이 모두 참일 때 활성.
비활성 상태에서는 목록·개수 조회·삭제·추출·비우기 요청 실행 없음.
시작 시 앱 활성화 알림 구독.
활성 조건을 만족하면 휴지통 감시 시작과 개수 조회 요청.
표시 해제 또는 중지 시 감시와 진행 중 결과의 적용 수명 종료.[^state]

| 상태 | 초기값 | 의미 |
|---|---|---|
| `isFull` | `false` | 마지막으로 채택한 개수 또는 독립 성공의 추정 상태 |
| `status` | `unavailable` | Finder 자동화 상태 |
| `isEmptying` | `false` | 권한 확인·확인 대화·실제 비우기를 포함한 중복 방지 |
| `listing` | `idle` | 팝업 표시용 목록 상태 |
| `popupShowing` | `false` | 변경 완료 시 목록 재조회 여부 |

이 상태는 저장 설정과 별개의 메모리 상태.
휴지통 목록을 자체 파일이나 `UserDefaults`에 저장하지 않음.[^state]
표시 설정은 [설정](/docs/system/settings.md) 참조.

## 권한 상태와 요청 우선순위

| OSStatus | 상태 |
|---|---|
| `0` | `granted` |
| `-1743` | `denied` |
| `-1744` | `notDetermined` |
| 그 밖의 값 | `unavailable` |

시스템 권한 요청은 `notDetermined`이고 사용자가 팝업 열기·자체 드롭·비우기를 실행한 경우에만 허용.
앱 시작·표시 설정·앱 활성화·내부 파일 메뉴의 삭제 통지에서는 권한 요청창을 열지 않음.[^policy]

명시적 동작의 권한 확인 순서.[^state]

1. 권한 요청 순번 증가와 현재 개수 조회 세대 무효화.
2. 시스템 요청 없이 현재 권한 조회.
3. 결과가 현재 수명·순번에 맞으면 저장 상태 갱신.
4. 동작과 상태가 요청 조건을 만족할 때만 시스템 요청을 켠 재조회.
5. 최신 결과가 `granted`일 때만 허용 결과 전달.

권한 상태가 변경되면 개수 조회 세대도 증가.
이미 시작한 명령 응답이 권한을 갱신하려면 명령 당시 권한 순번이 여전히 최신이어야 함.
더 새로운 권한 요청이 생긴 경우 이전 권한 콜백은 상태를 덮어쓰지 않고 호출자에 허용 실패 전달.
비활성화·수명 변경 후 콜백은 적용하지 않음.[^state]

명시적 `denied` 상태에서는 채워짐 상태를 `false`로 바꾸고 비우기 메뉴 제거.
그 밖의 권한 상태에서는 비우기 메뉴를 유지하되 실제 실행 전에 권한 확인.
비우기 중에는 항목 메뉴의 비우기 비활성화와 저장소의 중복 실행 차단 적용.[^policy][^state]
권한 복구 방법은 [권한과 복구](/docs/system/permissions.md) 참조.

## 목록 열기와 조회

휴지통 클릭 시 앱 내부 팝업 열기.
이 클릭만으로 Finder 창을 열거나 최소화하지 않음.
필요한 항목 좌표를 아직 얻지 못한 경우 열기 요청 생략.[^popup]
공통 세션과 닫힘 조건은 [패널과 팝업](/docs/taskbar/panels.md) 참조.

목록 요청 순서.[^state]

1. 목록 순번 증가와 `popupShowing=true` 설정.
2. 기존 상태가 `loaded`이면 이전 목록 유지.
3. 그 밖의 상태이면 `loading` 표시.
4. 팝업 열기 동작으로 Finder 권한 확인.
5. 허용 실패이면 `unavailable`과 개수 재조회 요청.
6. 허용 성공이면 Finder의 휴지통 전체 항목 URL 요청.
7. 현재 수명·목록 순번이 같은 결과만 목록에 반영.
8. 목록 성공·실패와 무관하게 개수 재조회 요청.

닫기 시 목록 순번을 증가시키고 `popupShowing=false` 설정.
기존 목록은 보존하되 닫기 전 요청의 늦은 응답은 제외.
다시 열면 이전 `loaded` 목록을 먼저 표시한 뒤 재조회.[^state]

| 목록 상태 | 의미와 안내 |
|---|---|
| `idle`·`loading` | 읽는 중 |
| `loaded`이며 항목 없음 | 비어 있음 |
| `loaded`이며 생략 항목 있음 | 나머지는 Finder에서 확인 |
| `unavailable` | Finder 자동화 허용 안내 |

`unavailable`에는 권한 거부·미결정·Finder 응답 실패·시간 초과가 함께 포함.
현재 안내 문구만으로 실제 실패 원인을 구분할 수 없음.[^state][^popup]

## 목록 입력과 200개 제한

Finder에서 받은 문자열을 URL로 파싱.
파일 URL이 아니거나 마지막 경로 이름이 비어 있거나 `/`이면 제외.
이름은 URL의 마지막 경로 구성 요소 사용.
디렉터리 여부는 URL의 `hasDirectoryPath` 사용.
원본 파일 속성이나 내용을 직접 열어 목록을 보강하지 않음.[^policy][^popup]

유효한 항목을 지역화 이름순으로 정렬한 뒤 앞 200개 표시.
생략 수는 `max(0, 유효 항목 수 − 200)`.
중복 URL을 별도로 제거하는 단계 없음.
Finder의 빈 배열은 정상적인 빈 휴지통, 응답 `nil`은 조회 실패.[^policy][^finder]

Finder 원시 응답의 오류 번호가 0이 아니거나 직접 결과 객체가 없으면 `nil`.
Apple Event 목록이면 문자열로 읽을 수 있는 요소만 수집.
목록이 아니고 문자열이면 항목 하나로 변환.
목록도 문자열도 아니면 빈 배열로 변환하므로 일부 비정상 응답이 빈 휴지통으로 보일 수 있음.[^finder]

## 항목 선택과 Finder 열기

항목 클릭 또는 **Show in Finder**는 팝업을 닫고 Finder `reveal`로 해당 항목 선택 요청.
**Copy Name**은 일반 pasteboard를 비운 뒤 항목 이름 문자열 기록.
복사 후 팝업 유지.
내부 팝업에서 파일 내용 열기·복원·개별 영구 삭제·항목 드래그 제공 없음.[^popup]

**Open in Finder**는 추적 중인 휴지통 창이 있으면 해당 창 활성화.
후보는 제목이 일치하는 Finder 창 중 앞 창 → 보이는 창 → 나머지 창 순서.
기본 제목 집합은 `Trash`·`废纸篓`와 현재 시스템이 반환한 홈 휴지통 표시 이름.[^policy][^state]

기존 창을 찾지 못하면 Finder의 통합 휴지통 객체에 열기 요청.
실패 시 홈의 `~/.Trash`를 Finder로 여는 대체 경로 사용.
성공·시간 초과·사용자 취소 응답에서는 대체 열기 없음.
대체 경로는 홈 휴지통만 표시하며 다른 볼륨의 휴지통 전체를 합치지 않음.[^finder]

열기와 선택 요청은 Finder 앱 전체를 활성화하지 않음.
이후 최대 6초 동안 창 추적에 휴지통 창이 나타나기를 기다려 해당 창만 활성화.
창을 찾지 못했다고 Finder의 다른 창을 대신 활성화하지 않음.[^state]

## 휴지통 비우기

비우기는 되돌릴 수 없는 전체 영구 삭제 요청.
실제 명령 전에 다음 순서 적용.[^state]

1. 활성 상태이고 `isEmptying=false`인지 확인.
2. 권한 확인 전에 `isEmptying=true` 설정.
3. 명시적 비우기 동작으로 권한 확인.
4. 미허용이면 실행 상태 해제와 Finder 열기·개수 재조회 후 종료.
5. 허용이면 앱을 활성화하고 영구 삭제 확인 대화 표시.
6. 사용자가 취소하면 실행 상태 해제와 개수 재조회 후 종료.
7. 확인하면 변경 작업 시작과 비대화형 Finder 비우기 요청.

확인 대화에는 취소 불가 안내와 **Empty Trash**, **Cancel** 제공.
Escape는 취소에 연결.
모달 확인은 메인 실행 루프 작업으로 예약하며 일반 메인 큐 블록 안에 중첩하지 않음.[^state]

Finder가 상호작용 필요를 반환하면 Finder를 활성화하고 대화형으로 한 번 재요청.
대화형 재요청에서도 상호작용 필요가 반환되면 추가 반복 없음.
권한 거부·권한 요청 필요 응답이면 Finder 휴지통 열기.
성공과 사용자 취소는 경고음 없음.
시간 초과·Finder 부재·그 밖의 실패는 경고음 발생.[^state]

최종 응답 후 `isEmptying=false`.
성공이면 비어 있음 방향으로 변경 완료 처리.
취소·실패이면 방향 추정 없이 실제 상태 재조회.
확인 대기·명령 대기 중의 추가 비우기 호출은 무시.[^state]

## 드롭 항목 분리

입력 순서대로 비시동 볼륨 루트 → 앱 → 일반 파일 순으로 분류.
앱은 실행 중인 번들 경로와 비교해 삭제 대상과 거부 대상으로 분리.
실제 작업 전달 순서는 추출 요청 → 실행 앱 안내 → 앱 삭제 요청 → 일반 파일 삭제 요청.
각 요청은 비동기로 진행하므로 완료 순서는 별도.[^drop]

| 항목 | 처리 |
|---|---|
| 일반 파일 | 파일 시스템의 휴지통 이동 |
| 실행 중인 앱 또는 해당 앱을 가리키는 링크 | 삭제 거부와 종료 후 재시도 안내 |
| 실행 중이 아닌 앱 또는 링크 | Finder 삭제 또는 시스템 recycle |
| 비시동 볼륨 루트 | 볼륨 추출 |
| 시동 볼륨 `/` | 추출·일반 파일 삭제 대상에서 제외 |

원래 URL 선택·휴지통 내부 항목 제외·앱 식별 세부는 [파일 드롭과 이동](/docs/files/file-transfer.md) 참조.

## 일반 파일 삭제

실제 파일 삭제 전에 파일 URL인지 재확인.
content type이 앱이면 거부하며 type을 얻지 못하면 `.app` 확장자로 판단.
볼륨 루트 속성이 있거나 경로가 `/` 또는 조회한 볼륨 URL과 같으면 거부.[^state]

백그라운드 큐에서 각 항목에 `FileManager.trashItem` 호출.
한 항목의 실패 뒤에도 나머지 항목 계속 처리.
실패가 하나라도 있으면 경고음.
성공이 하나라도 있으면 시스템 UI 효과음 설정을 따르는 휴지통 소리 요청.[^state]

파일 이동 자체는 Finder 자동화 권한을 선행 조건으로 사용하지 않음.
성공 후 현재 비우기 중이 아니면 자체 드롭 동작의 권한 확인 수행.
그 후 채워짐 방향으로 변경 완료와 개수 재조회.
현재 비우기 중이면 별도 권한 확인 없이 변경 완료.
전부 실패하면 방향 추정 없이 변경 완료.[^state]

폴더·Shelf 파일 메뉴의 삭제 성공 통지는 별도의 즉시 변경 시작·종료 처리.
이 통지는 권한 요청창을 띄우지 않음.[^state]

## 앱 삭제와 링크 처리

실행 중 비교 경로는 표준화·심볼릭 링크 해석·끝 `/` 제거 적용.
앱 별칭의 경우 식별된 실제 번들을 실행 중 목록과 비교.
실행 중이면 원본 번들뿐 아니라 그 앱을 가리키는 드롭 링크도 삭제 거부.
앱을 자동 종료하지 않고 해당 이름들을 합쳐 종료 후 재시도 안내.[^drop][^state]

삭제 가능한 앱의 처리 순서.[^state]

1. 변경 작업 ID 발급.
2. 자체 드롭 동작으로 Finder 자동화 권한 확인.
3. 허용이면 원래 드롭 URL들을 Finder 비대화형 `delete`로 전달.
4. 미허용이면 원래 URL들을 `NSWorkspace.recycle`로 전달.
5. Finder가 상호작용을 요구하면 Finder 활성화.
6. 원래 위치에 남은 항목만 다시 찾아 대화형 삭제로 한 번 전달.
7. 완료 후 최초 입력 전체에서 실제 사라진 경로 확인.

Finder 삭제 응답이 `denied`·`wouldPrompt`·`finderUnavailable`이면 시스템 recycle로 전환.
대화형 재요청에서도 같은 대체 조건 적용.
사용자 취소는 별도 실패 경고음 없이 실제 이동한 항목만 후처리.
그 밖의 결과는 원래 위치에 남은 항목이 있으면 경고음.[^state]

성공 판단은 Finder 응답이나 recycle 완료 인수보다 원본 경로의 존재 확인 우선.
속성 조회의 `fileReadNoSuchFile`만 확실히 사라진 항목으로 인정.
권한·입출력 등 다른 오류는 남아 있는 항목으로 취급.
처음 일부가 이동한 뒤 대화형 재시도·대체 경로로 전환해도 최초 입력 전체를 기준으로 결과 집계.[^state]

사라진 원본이 하나 이상이면 해당 URL 배열만 완료 콜백으로 반환.
실제 앱 번들이 드롭 원본이며 번들 ID를 얻은 경우에만 앱 보존 해제와 서랍 제거.
별칭·심볼릭 링크만 삭제한 경우 앱 보존·서랍 설정 유지.[^drop]
앱 등록 상태는 [앱 소속과 보존](/docs/apps/membership.md) 참조.

## 볼륨 추출

파일 URL이고 해석한 경로가 `/`가 아니며 `isVolume == true`인 항목만 추출 분기.
각 볼륨에 `unmountAndEjectDevice` 호출하며 일부 실패 후에도 계속 처리.
여러 볼륨이 실패하면 첫 실패 볼륨 이름으로 한 번 안내.[^drop][^state]

현재 안내는 실패 원인과 무관하게 사용 중이라 추출할 수 없다는 문구 사용.
오류별 구체 원인·강제 추출·재시도 선택은 이 경로에서 제공하지 않음.[^state]

## 개수 조회와 변경 결과의 우선순위

개수 조회는 물리적으로 한 번에 하나만 실행.
변경 작업 중에는 새 개수 조회 시작 보류.
추가 요청은 `pending` 하나로 합치며 외부 변경 조회가 변경 직후 조회보다 우선.[^state]

각 조회는 저장소 수명·개수 요청 ID·상태 세대와 당시 변경 시각을 캡처.
시스템 요청 없는 권한 확인 후 허용일 때만 Finder 개수 요청.
개수 결과는 현재 수명·상태 세대가 같고 변경 작업이 없을 때만 채택.
음수가 아닌 개수의 `0`은 비어 있음, 양수는 채워짐.
개수 없는 실패는 기존 채워짐 상태 유지하되 권한 거부는 비어 있음으로 전환.[^state][^policy]

변경 시작과 끝마다 상태 세대 증가.
고유 변경 ID 집합으로 동시에 진행 중인 파일 삭제·앱 삭제·비우기 추적.
마지막 변경이 끝나기 전에는 후속 개수 조회 보류.[^policy][^state]

다음 조건을 모두 만족할 때만 성공 방향으로 즉시 상태 예측.[^policy]

- 변경 작업이 다른 변경과 겹치지 않음.
- 성공 방향이 확인됨.
- 현재 권한이 허용 상태.

독립 삭제 성공은 채워짐, 독립 비우기 성공은 비어 있음으로 예측.
직후 개수 결과가 예측과 반대이면 예측을 유지하고 `needsAuthoritativeRead=true` 설정.
외부 조회 결과 또는 같은 방향의 개수 결과가 오면 표시를 실제 개수에 맞추고 플래그 해제.
이 플래그 자체로 타이머나 추가 요청을 예약하지 않음.[^policy][^state]

겹친 변경·실패·권한 미허용은 방향을 예측하지 않고 외부 조회 요청.
변경 종료 시 팝업이 열려 있으면 목록도 다시 요청.
닫힌 팝업의 보존 목록은 다음 열기에서 갱신.[^state]

## 변경 감시와 수명 종료

감시 대상은 홈 `~/.Trash`와 마운트된 로컬 비시동 볼륨의 `.Trashes/<uid>`.
네트워크 볼륨은 변경 시각 조회와 감시 목록에서 제외.
경로와 수정일의 사전을 변경 표식으로 사용하며 읽지 못한 수정일은 `nil`로 보존.[^watcher][^policy]

앱 활성화와 휴지통 FSEvents 알림에서 표식을 백그라운드 조회.
마지막 성공한 개수 조회에 대응하는 표식과 다를 때만 개수 재조회.
개수 조회 실패는 성공한 표식을 갱신하지 않음.[^state]

FSEvents 지연값은 0.5초이며 첫 이벤트도 지연 구간에 포함.
아직 없는 휴지통 경로도 감시 목록에 포함.
볼륨 마운트·해제 시 목록을 다시 계산하고 스트림 교체.
늦은 경로 계산 결과는 현재 감시 세대가 같을 때만 적용.[^watcher]

스트림 생성·시작 실패에는 별도 사용자 안내 없음.
이 경우 디렉터리 이벤트에 의한 즉시 갱신을 보장하지 않으며 앱 활성화의 표식 비교는 별도 유지.[^watcher][^state]

중지·표시 해제 시 저장소 수명·권한 순번·목록 순번 증가.
목록은 `idle`, 표시 플래그는 `false`, 변경 작업·대기 조회·표식·비우기 상태는 초기화.
이미 진행 중인 물리 개수 조회 자리는 실제 콜백이 돌아올 때까지 유지.
따라서 재시작하더라도 이전 요청과 새 개수 요청을 동시에 실행하지 않음.[^state]

## Finder 응답과 대기 제한

모든 Apple Event의 대상은 `com.apple.finder`.
비대화형 요청은 응답 대기·상호작용 금지·자동 동의창 금지 옵션 사용.
대화형 재요청만 상호작용 허용으로 변경하며 자동 동의창 금지는 유지.
권한 동의창은 명령 옵션이 아닌 앞선 명시적 권한 확인 단계에서 처리.[^policy][^finder]

| 작업 | 이벤트 클래스 / ID | 전달 대상 |
|---|---|---|
| 개수 | `core` / `cnte` | Finder의 `trash` 객체, 항목 클래스 `cobj` |
| 비우기 | `fndr` / `empt` | Finder 휴지통 비우기 명령 |
| 앱 삭제 | `core` / `delo` | 원본 파일 URL descriptor 목록 |
| 목록 | `core` / `getd` | 휴지통 전체 항목의 URL 속성 |
| 열기 | `aevt` / `odoc` | Finder의 `trash` 객체 |
| 항목 선택 | `misc` / `mvis` | 선택 파일 URL descriptor |
| Finder 활성화 | `misc` / `actv` | Finder 앱 |

휴지통 객체·전체 항목·URL 속성은 Apple Event object specifier로 구성.
필수 descriptor 변환 실패는 명령 실패 또는 목록 `nil`로 전달.[^finder]

| 명령 | 대기 상한 | 실행 큐 |
|---|---|---|
| 권한·개수 | 개수 5초 | 상태 직렬 큐 |
| 일반 비우기 | 30초 | 명령 직렬 큐 |
| 일반 앱 삭제 | 120초 | 명령 직렬 큐 |
| 대화형 비우기·삭제 | 600초 | 명령 직렬 큐 |
| 목록 | 10초 | 목록 직렬 큐 |
| 휴지통 열기·항목 선택 | 5초 | 목록 직렬 큐 |
| Finder 활성화 | 5초 | 명령 직렬 큐 |

목록·열기·선택은 긴 대화형 삭제에 막히지 않도록 별도 큐 사용.
권한 확인 함수에는 이 표의 개수 제한 시간을 적용하지 않음.[^finder]

개수·명령 응답은 전송 오류 → 응답 내부 오류 순서로 첫 0이 아닌 오류를 채택.
전송이 성공해도 응답 내부 오류가 있으면 실패 처리.[^policy]

| 오류·응답 | 결과 |
|---|---|
| `-128` | 사용자 취소 |
| `-1713` | Finder 상호작용 필요 |
| `-1712` | 시간 초과 |
| `-1743` | 자동화 거부 |
| `-1744` | 권한 요청 필요 |
| `-600` | Finder 사용 불가 |
| 응답 없음 | `failed(-1708)` |
| 개수 정수 누락·음수 | `failed(-1700)` |
| 그 밖의 오류 | 원래 오류 코드의 `failed` |

개수·명령 성공은 권한 허용, 거부는 거부, 권한 요청 필요는 미결정, Finder 부재는 사용 불가 상태를 의미.
취소·시간 초과·상호작용 필요·일반 실패만으로 권한 상태를 바꾸지 않음.[^policy]

클라이언트 취소는 세대 증가로 아직 시작하지 않은 작업을 제외하는 방식.
이미 Finder로 보낸 명령을 물리적으로 중단하지 않음.
따라서 비활성화 후에도 외부 파일 작업은 끝날 수 있으나 저장소는 이전 수명의 결과를 적용하지 않음.[^finder][^state]

## Finder 창 카드의 중복 처리

휴지통 표시가 켜져 있을 때 다음 조건을 모두 만족하는 Finder 기록만 별도 작업 카드에서 제외.[^policy]

- `app-`로 시작하는 대체 그룹이 아닌 실제 창 그룹.
- 그룹에 기록이 하나뿐임.
- 제목이 휴지통 제목 집합과 일치.
- 해당 휴지통 그룹들을 제외한 다른 Finder 그룹이 남음.

휴지통 창만 있거나 다른 탭과 묶인 그룹이면 유지.
실제 추적 목록을 삭제하지 않고 표시 투영에서 제거.[^policy]
창 목록과 표시 목록의 관계는 [창 추적](/docs/windows/tracking.md) 참조.

## 구성 요소와 확인 범위

| 구성 요소 | 책임 |
|---|---|
| `TrashStateStore` | 수명·권한·목록·조회·변경 명령 |
| `TrashStateReducer` | 세대·중첩 변경·추정 상태와 실제 개수의 우선순위 |
| `FinderTrashClient` | Apple Event·큐·응답·시간 제한 |
| `TrashListingPlan`·`TrashMenuPlan` | 목록 제한과 권한별 메뉴 |
| `TrashDropPlan` | 볼륨·실행 앱·일반 파일 분리 |
| `TrashDirectoryWatcher` | 로컬 휴지통 변경 알림 |
| `TrashWindowLookup`·`TrashWindowAbsorption` | Finder 휴지통 창 선택과 중복 카드 처리 |

`FinderTrashTests`는 오류 해석·권한 요청 조건·오래된 응답·200개 한도·창 흡수 예외 확인.
`TrashStateStoreTests`는 확인·중복 방지·취소·목록 재사용·부분 성공·대체 삭제·추출 실패 안내 확인.
`StripDropRoutingTests`는 앱·볼륨·일반 파일 분리와 시동 디스크 제외 확인.[^tests]
실제 Finder 동의창·파일 삭제·볼륨 추출의 OS 동작은 [개발과 검증](/docs/development/verification.md) 참조.

[^state]: [TrashStateStore](/App/Composition/TrashStateStore.swift), [TrashStateStore+Live](/App/Composition/TrashStateStore+Live.swift).
[^policy]: [FinderTrash](/Core/Support/FinderTrash.swift), [DockStripView+Projection](/App/Scenes/DockStripView+Projection.swift).
[^popup]: [TrashGridPopupView](/App/Scenes/TrashGridPopupView.swift), [DockStripView+Trash](/App/Scenes/DockStripView+Trash.swift).
[^drop]: [StripDropRouting](/Core/Support/StripDropRouting.swift), [DockStripView+ExternalDrop](/App/Scenes/DockStripView+ExternalDrop.swift).
[^finder]: [FinderTrashClient](/Platform/Finder/FinderTrashClient.swift).
[^watcher]: [TrashDirectoryWatcher](/Core/Support/TrashDirectoryWatcher.swift), [TrashStateStore+Live](/App/Composition/TrashStateStore+Live.swift).
[^tests]: [FinderTrashTests](/Tests/Unit/FinderTrashTests.swift), [TrashStateStoreTests](/Tests/Unit/TrashStateStoreTests.swift), [StripDropRoutingTests](/Tests/Unit/StripDropRoutingTests.swift).
