---
type: Reference
title: 로컬 저장과 복원
description: 설정, 앱 소속, 표시 순서, 파일 참조와 문서 사용 기록의 저장 범위 및 복원 조건.
tags: [storage, settings, persistence]
sources:
  - id: app-settings
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift, PanelGeometry.swift 및 Core/Support/InstallLineage.swift, DefaultsValueParsing.swift
    title: 앱 설정과 새 설치 판정
  - id: memberships
    resource: taskbar 저장소의 App/Composition/KeptAppStore.swift, MessagingAppStore.swift 및 DrawerStore.swift
    title: 앱 소속 저장
  - id: ordering
    resource: taskbar 저장소의 App/Composition/StripOrderStore.swift 및 DrawerOrderStore.swift
    title: 작업표시줄과 서랍 순서 복원
  - id: file-references
    resource: taskbar 저장소의 App/Composition/PinnedFolderStore.swift, ShelfStore.swift 및 Core/Support/FolderContentsLoader.swift
    title: 폴더 설정과 임시 파일 참조
  - id: document-usage
    resource: taskbar 저장소의 App/Composition/DocumentUsageStore.swift 및 Core/Support/DocumentUsageRanking.swift
    title: 자주 사용한 문서 기록
  - id: installation-license
    resource: taskbar 저장소의 Core/Support/InstallationRecord.swift 및 App/Composition/LicenseStore.swift
    title: 첫 실행과 라이선스 코드 저장
  - id: storage-tests
    resource: taskbar 저장소의 Tests/Unit/AppSettingsStoreTests.swift, InstallLineageTests.swift, KeptAppStoreTests.swift, KeptAppPositionTests.swift, DrawerOrderStoreTests.swift, PinnedFolderStoreTests.swift, ShelfLogicTests.swift, DocumentUsageRankingTests.swift 및 InstallationRecordTests.swift
    title: 저장·복원 경계 테스트
---

# 로컬 저장과 복원

사용자 설정·앱 소속·파일 참조는 앱의 `UserDefaults`에 저장.
문서 사용 횟수는 별도 JSON 파일에 저장.[^app-settings][^memberships][^file-references][^document-usage]
로그 저장과 진단 보고서 수명은 [진단과 로그](/docs/system/diagnostics.md), 네트워크 전송은 [외부 연동](/docs/system/integrations.md) 참조.

## 저장 경계

| 정보 | 저장 단위 | 재실행·재부팅 시 동작 |
|---|---|---|
| 앱 표시·숨김·단축키 설정 | 앱 환경설정 키 | 저장값 복원 |
| 고정·메신저·서랍 소속 | 번들 ID 배열과 제외 집합 | 앱 종료 후에도 소속 유지 |
| 실시간 작업 순서 | 카드 ID와 부팅 시각 | 같은 부팅 안에서만 정확한 순서 복원 |
| 고정 앱 순위 | 번들 ID 배열 | 컴퓨터 재부팅 후에도 순위 사용 |
| 서랍 순서 | 번들 ID 배열 | 현재 보이지 않는 소속 앱도 순서 유지 |
| 고정 폴더 | 정규화 경로와 폴더별 설정 | 경로와 보기 설정 복원 |
| Shelf | 정규화 파일 경로 배열 | 원본 파일을 이동하지 않고 참조 복원 |
| 자주 사용한 문서 | 앱별 경로·횟수·시각 | JSON에서 복원해 최근 목록과 함께 정렬 |

소속, 표시 상태, 순서는 별도 데이터.
앱이 현재 화면에서 사라졌다는 이유만으로 소속을 제거하지 않음.[^memberships][^ordering]

## 앱 설정과 새 설치

표시·숨김·크기·언어·단축키 변경은 각 설정의 저장 키에 반영.
설정의 사용자 의미와 기본값은 [설정과 메뉴 막대](/docs/system/settings.md) 참조.[^app-settings]

새 설치 여부는 스토어 생성 전에 읽은 앱 영구 환경설정 도메인으로 판정.
도메인이 없거나 비어 있으면 `pristine`, 키가 하나라도 있으면 `priorUse`.
번들 ID가 없으면 기존 사용으로 판정.[^app-settings]

새 설치 판정은 개별 키가 없는 상태와 다름.
예를 들어 폴더를 고정한 적이 없는 기존 사용자에게 Downloads를 자동 추가하지 않음.[^file-references]
설정 변경 후 남은 빈 배열도 명시적 상태로 보존.
빈 배열을 미설정 상태로 취급하면 사용자가 해제한 소속이 다시 추가될 수 있음.[^memberships]

## AppSettingsStore 키 전체

아래 키는 모두 `io.github.kimchanhyung98.taskbar.` 접두사 사용.
표의 키에 이 접두사를 붙인 문자열이 실제 `UserDefaults` 키.
등록 기본값은 영구 도메인에 실제 값을 쓴 것과 구분.[^app-settings]

| 키 접미사 | 저장 타입 | 미저장 상태·허용값 | 초기화 시 처리 |
|---|---|---|---|
| `launchAtLogin` | Bool | `false` | 등록 기본값, 시스템 상태의 최초 화면용 캐시 |
| `showShelf` | Bool | `true` | 등록 기본값 |
| `showTrash` | Bool | `true` | 등록 기본값, `trash.visible` 무시 |
| `frontWindowBar` | Bool | `false` | 등록 기본값 |
| `dockPanelHeight` | Double | 54pt, 정수 32–120pt | 유효 숫자→이전 `dockSize`→54 순, 보정값 저장 |
| `windowLabelWidth.points` | Double | 140pt, 정수 40–240pt | 보정해 사용하되 초기화에서 재저장하지 않음 |
| `windowLabelWidth.fixed` | Bool | `false` | `bool(forKey:)` 조회 |
| `hoverStyle` | String | `quiet`, `standard` | 누락·알 수 없는 값은 `quiet`로 저장 |
| `appearance` | String | `system`, `light`, `dark` | 누락·알 수 없는 값은 `system`으로 사용, 재저장 없음 |
| `windowLiftEnabled` | Bool | 기존 사용자는 `false` | `pristine`이며 키가 없을 때만 `true` 기록 |
| `fullscreenIntentEnabled` | Bool | `true` | 등록 기본값 |
| `hotKey.edgeAutoHideMode` | Dictionary | 없음=`⌥⇧⌘D` | `keyCode`, `modifiers`, `glyphs` 판독, 초기화에서 재저장 없음 |
| `scrollReverserEnabled` | Bool | `false` | `bool(forKey:)` 조회 |
| `taskbarScreen.mode` | String | `followMouse`, `pinned`, `allScreens`, `allScreensPerDisplay` | 누락은 `followMouse`, 상세 규칙은 아래 표 |
| `taskbarScreen.pinned` | Dictionary | 없음 | `uuid: String`, `name: String` |
| `taskbarScreen.perDisplaySeedPending` | Bool | 없음=기존 사용자, `false`=소비 완료 | 새 설치에서만 키가 없을 때 `true` 기록 |
| `hasSubscribed` | Bool | `false` | 이메일 등록 성공 표시용, 구독 권한 원장 아님 |
| `hasSeenWelcome` | Bool | `false` | 초기 안내 확인 여부 |
| `autoHide.nativeDock.delay` | Double | 1.0초 | 등록 기본값, 보정값 재저장 |
| `autoHide.nativeDock.lastEnabledDelay` | Double | 현재 값 또는 1.0초 | 현재 항상 표시 여부에 따라 복원, 보정값 재저장 |
| `autoHide.edge.delay` | Double | `-1.0`=항상 표시 | 등록 기본값, 잘못된 저장 타입은 0.1초로 재저장 |
| `autoHide.edge.lastEnabledDelay` | Double | 현재 값 또는 0.1초 | 현재 항상 표시 여부에 따라 복원, 보정값 재저장 |
| `dockSize` | String, 이전 키 | `small`→46, `medium`→54, `large`→62, `extraLarge`→70pt | 현재 높이를 유효한 숫자로 읽지 못할 때만 사용, 키 보존 |
| `autoHide.nativeDock.enabled` | Bool, 이전 키 | `false`이면 해당 delay를 `-1.0`으로 변경 | 초기화 시 키 제거 |
| `autoHide.edge.enabled` | Bool, 이전 키 | `false`이면 해당 delay를 `-1.0`으로 변경 | 초기화 시 키 제거 |

키·타입·초기화 순서는 `AppSettingsStore` 기준.[^app-settings]
일반 Bool 키는 `UserDefaults.bool(forKey:)` 사용이며 엄격한 Bool 전용 검증과 다름.
숫자형 크기·지연은 `NSNumber` 중 `CFBoolean`·문자열·NaN·무한대를 제외.
높이·제목 폭은 가장 가까운 정수 pt로 반올림한 뒤 범위 제한.[^app-settings]

| 세부 상태 | 저장·복원 규칙 |
|---|---|
| `pinned`와 유효 선택 | UUID가 빈 문자열이 아니고 이름이 String이면 복원, 이름은 빈 문자열 허용 |
| `pinned`와 손상된 선택 | `followMouse`로 실행하며 mode 키도 다시 기록 |
| 알 수 없는 mode | `followMouse`로 실행하되 원래 키 유지 |
| 다른 화면 모드 선택 | 기존 pinned 사전 보존 |
| 화면 모드 명시 선택 | 값이 같아도 대기 중 새 설치 seed를 먼저 `false`로 소비 |
| 단축키 사전 | `keyCode`는 Int 0–65535, `modifiers`는 음수가 아닌 Int, `glyphs`는 비어 있지 않은 String |
| 단축키 초기화 | 위 형식 검사를 통과하지 못하면 기본 조합 사용, 저장된 사전은 그대로 유지 |
| 단축키 기본값 복원 | 기본 조합 등록 성공 후 사용자 사전 키 제거 |

단축키 저장 판독은 수정자 비트의 허용 조합 검사와 별개.
판독 함수는 `modifiers`의 UInt32 상한을 별도로 검사하지 않고 변환.
수동으로 손상시킨 모든 정수 입력을 안전하게 처리한다는 보장은 없음.[^app-settings]
정상 UI의 조합 검증과 등록 순서는 [입력과 초기 안내](/docs/system/input.md) 참조.

## 숨김 지연의 직렬화

두 delay 키는 `-1.0`, 0.1–3.0초의 0.1초 간격, `999.0` 중 하나로 정규화.
유한 입력 `<= -1`은 항상 표시, `>= 999`는 깨우지 않음.
그 사이는 0.1–3.0초로 제한 후 가장 가까운 0.1초로 반올림.
예를 들어 0과 -0.5는 0.1초, 3.1과 998은 3.0초.[^app-settings]

슬라이더 인덱스 0은 -1, 1–30은 0.1–3.0초, 31은 999.
인덱스 입력은 0–31로 제한.
설정 setter의 비유한 입력은 변경 없이 무시.
저장된 비유한 값·잘못된 타입은 그룹별 기본값으로 교체.[^app-settings]

현재 delay가 -1이 아니면 현재 값을 remembered에 복사.
현재 delay가 -1이면 remembered를 읽고 누락·잘못된 값·-1을 그룹 기본값으로 교체.
remembered는 유한 지연 또는 999만 허용.
setter는 현재 값과 같더라도 remembered부터 보정.
작업표시줄 단축키는 현재 delay와 -1 사이를 전환하며 숨김 진입 시 remembered 복원.[^app-settings]

두 이전 enabled 키의 `false`는 기존 delay보다 우선.
이전 enabled가 `true`이거나 없으면 기존 delay 유지 후 정규화.
두 enabled 키는 값과 관계없이 제거.[^app-settings]

`io.github.kimchanhyung98.taskbar.trash.visible`, `appearanceMode`, `displayMode`는 읽거나 변경하지 않는 이전 키.
이전 키의 값으로 현재 설정을 추정하지 않음.[^app-settings]

## 앱 소속 키

| 키 | 의미 |
|---|---|
| `keptAppBundleIDsV3` | 종료 후에도 유지할 고정 앱 |
| `keptAppFinderSeededV1` | Finder의 한 번만 수행하는 기본 고정 표시 |
| `messagingBundleIDsV2` | 메신저 영역의 앱 목록과 순서 |
| `messagingOptOutBundleIDsV2` | 자동 재등록을 막는 사용자 제외 |
| `drawerBundleIDs` | 서랍에 배치한 앱 |
| `drawerDisplayOrder` | 전체 서랍 소속의 표시 순서 |

고정 앱 V3가 있으면 그 값을 우선하며 이전 목록을 다시 합치지 않음.
V3가 없고 V2가 있으면 `keptAppBundleIDsV2`와 메신저 목록만 합침.
V3·V2가 모두 없으면 `keptAppBundleIDs`, `pinnedAppBundleIDs`, `drawerBundleIDs`, 메신저 순으로 합침.
메신저 원본은 `messagingBundleIDsV2` 존재 시 V2, 없으면 `messagingBundleIDs`.
번들 ID의 양끝 공백·줄바꿈 제거 후 빈 값과 중복을 제외하며 최초 등장 순서 보존.
빈 결과도 V3 키를 저장해 이전 목록의 반복 합치기 방지.
고정 앱의 이전 키는 되돌리기 호환성을 위해 읽기 전용으로 유지.[^memberships]

메신저 목록과 제외 목록은 각각 독립적으로 V2 존재 여부 확인.
각 V2 키가 없으면 대응하는 `messagingBundleIDs`·`messagingOptOutBundleIDs` 값을 복사하고 이전 키 보존.
V2 키가 있으면 잘못된 타입도 빈 목록으로 해석하며 이전 값과 다시 합치지 않음.
메신저 소속은 순서 있는 String 배열, opt-out은 String 배열을 Set으로 해석.
mark는 opt-out 제거 후 미소속 ID를 뒤에 추가, unmark는 소속 제거와 opt-out 추가.
초기 배열 전체의 공백·중복 정리는 수행하지 않음.
사용자가 메신저 영역에서 뺀 앱은 자동 배치 대상에서 제외.
메신저 분류와 배지 표시 의미는 [앱 소속](/docs/apps/membership.md) 참조.[^memberships]

Finder seed는 `keptAppFinderSeededV1: Bool`이 false일 때 표식을 먼저 true로 기록한 후 Finder 추가.
한 번 seed가 끝난 뒤 수동으로 제거한 Finder는 다시 추가하지 않음.
시스템 앱 런처 `com.apple.apps.launcher`는 새 설치이고 실제 설치된 경우에만 추가.[^memberships]

`drawerBundleIDs`는 순서 있는 String 배열.
초기화 시 `launchFavoriteBundleIDs`가 String 배열이면 현재 서랍 뒤에 비어 있지 않은 미포함 값을 추가하고 이전 키 제거.
현재 서랍 배열 자체의 공백 정리·전면 중복 제거는 하지 않음.[^memberships]

## 순서의 수명

`stripLiveOrder`는 `[String]` 카드 ID 순서, `stripLiveOrderBootTime`은 부팅 시각의 Int 초.
부팅 시각은 `kern.boottime` 조회이며 실패 시 0 사용.
동일 여부 비교는 0을 별도로 배제하지 않으므로 0으로 저장된 기록도 현재 값이 0이면 일치 가능.
실시간 저장 대상은 `tabgrp-*`와 고정 앱의 `app-*`이며 임시 앱 fallback은 제외.
부팅 시각이 일치하지 않으면 저장된 카드 ID 순서를 사용하지 않음.[^ordering]
`stripKeptAppOrderV1`은 `[String]` 고정 앱 번들 ID 순위.
실제 대상은 stableKeptOrderProvider가 제공하며 현재 숨은 서랍 소속의 고정 앱도 포함 가능.
키가 없으면 저장된 liveOrder의 `app-` 접두사를 제거한 ID와 현재 대상 순서를 합침.
대상 밖 ID·중복을 제거하고 최초 등장 순서 보존.
키가 있으면 대상에 남은 ID를 보존하고 빠진 현재 대상만 뒤에 추가.
보이는 앱을 재정렬할 때 전체 목록 중 해당 앱들의 slot만 바꾸고 숨은 앱 slot 유지.
새 부팅에서 늦게 나타난 창에도 같은 앱 순위 적용.[^ordering]

추적 결과에서 잠깐 빠진 작업은 최대 5초 동안 순위 기억 유지.
해당 작업을 화면에 계속 그린다는 의미는 아님.
표시 결과는 현재 작업만 사용하며 순위 기억은 다시 나타날 때 위치 결정에 사용.[^ordering]

서랍은 창 ID 대신 번들 ID로 순서 저장.
실행 중이 아닌 앱도 소속에 남아 있으면 상대 순서 유지.
소속에서 제거한 앱은 순서 동기화 때 제거.[^ordering]

## 폴더와 Shelf

고정 폴더 경로는 `pinnedFolderPaths`에 표시 순서대로 저장.
폴더별 정렬·아이콘 표시·내용 보기 선택은 경로를 키로 하는 별도 사전 사용.[^file-references]

| 키 | 타입·기본값 |
|---|---|
| `pinnedFolderPaths` | `[String]`, 빈 배열 |
| `pinnedFolderSortOrders` | `[String: String]`, 빈 사전, 읽을 수 없는 값은 `dateAdded` |
| `pinnedFolderDisplayModes` | `[String: String]`, 빈 사전, 읽을 수 없는 값은 `stack` |
| `pinnedFolderViewModes` | `[String: String]`, 빈 사전, 읽을 수 없는 값은 `automatic` |
| `pinnedFolderUnopenedSeeds` | `[String]`를 Set으로 해석, 빈 집합, 저장 시 정렬 |
| `shelfItemPaths` | `[String]`, 빈 배열 |

폴더별 조회와 변경 시 경로의 `~` 확장·표준화·후행 슬래시 제거 적용.[^file-references]
고정 해제 시 해당 폴더의 세 가지 보기 설정도 제거.
폴더 자체나 안의 파일을 지우는 동작은 아님.[^file-references]

새 설치에서 추가한 Downloads는 처음 열기 전 상태를 `pinnedFolderUnopenedSeeds`에 기록.
사용자가 열기 전에는 표지 조회·디렉토리 감시를 시작하지 않도록 구분.
처음 열거나 고정을 해제하면 해당 표식 제거.[^file-references]

Shelf는 `shelfItemPaths`에 파일 참조만 저장.
다시 넣은 파일은 목록 앞쪽으로 이동하며 중복 경로 제거.
열 때 확실히 존재하지 않는 경로만 정리하고 접근 권한을 확인할 수 없는 파일 참조는 유지.[^file-references]
실제 파일 이동·열기와 폴더 보기는 [파일과 폴더](/docs/files/folders.md) 참조.

## 자주 사용한 문서

저장 위치는 `~/Library/Application Support/<bundle ID>/document-usage.json`.
앱별로 파일 경로, 사용 횟수, 마지막 사용 시각과 마지막 최근 목록 맨 위 항목 보관.
Application Support 경로를 얻지 못하면 임시 디렉토리 사용.
번들 ID가 없으면 현재 빌드의 `TaskbarIdentity.bundleID` 사용.[^document-usage]

| JSON 필드 | 타입·의미 |
|---|---|
| `version` | Int, 현재 1 |
| `bundles` | 번들 ID→BundleDocumentUsage 사전 |
| `bundles.<ID>.files` | 파일 경로→DocumentUsageRecord 사전 |
| `files.<path>.count` | Int, 사용 횟수 |
| `files.<path>.lastOpened` | Date, 마지막 집계 시각 |
| `bundles.<ID>.lastTop` | Optional String, 이전 최근 문서 첫 항목 |
| `bundles.<ID>.touchedAt` | Date, 앱 기록 변경 시각 |

날짜는 기본 `JSONEncoder`·`JSONDecoder`의 Date 숫자 형식 사용.
기준은 2001-01-01 00:00:00 UTC부터의 초.
새 메모리 기록은 files 빈 사전, lastTop nil, touchedAt distantPast로 시작.
로드 시에는 archive version과 Codable 해석만 확인하며 개수·횟수를 별도 보정하지 않음.
파일·앱 정리는 이후 기록 변경 경로에서 수행.[^document-usage]

1. 시스템 최근 문서 목록의 맨 위 항목을 읽어 이전 표본과 비교.
2. 이전·현재 항목이 모두 있고 서로 다르면 횟수 증가.
3. 앱 메뉴에서 직접 열면 횟수 증가와 마지막 항목 갱신.
4. 연속 저장 요청은 1초 지연으로 합쳐 JSON 교체 저장.[^document-usage]

최초 표본과 빈 목록은 열기 횟수에 포함하지 않음.
메뉴에서 직접 연 파일은 이후 시스템 목록 변화로 중복 집계하지 않도록 마지막 항목에 반영.[^document-usage]
정렬은 횟수, 마지막 사용 시각, 시스템 최근 순서, 경로 순서 적용.
일반 증가 처리에서 앱당 200개 파일을 목표로 정리.
횟수가 적고 마지막 사용이 오래된 파일부터 제거하며 동률이면 경로 순.
제거 후보가 방금 연 경로라면 중단하므로 200개 상한을 일시 초과할 수 있음.
앱별 기록은 touchedAt이 최신인 최대 40개 유지.[^document-usage]

시스템 최근 문서 폴더의 `.sfl` 포함 파일명과 수정 시각을 감시.
첫 디렉토리 표본은 기준선만 설정하며 변화 파일과 앱 활성화 때 최근 첫 문서 재조회.
기본 반환 목록은 10개이며 후보 18개까지 확인 후 최근 목록 밖에서 존재하지 않는 경로 제거.
`stop()`은 감시와 활성화 관찰 해제이며 대기 중 저장을 강제 flush하지 않음.[^document-usage]

JSON을 읽거나 해석할 수 없고 버전이 맞지 않으면 빈 기록으로 시작.
디렉토리 생성·쓰기 오류는 현재 구현에서 사용자에게 별도 보고하지 않음.
따라서 사용 횟수는 완전한 사용 이력이나 저장 성공을 보장하는 원장이 아님.[^document-usage]

## 첫 실행과 라이선스

`io.github.kimchanhyung98.taskbar.firstLaunchDate`는 값이 없을 때 현재 시각을 한 번 기록.
기존 기록은 다음 실행에서 덮어쓰지 않음.[^installation-license]
라이선스 코드는 `io.github.kimchanhyung98.taskbar.licenseKey`에 저장하며 다음 시작에서 서명 재검증.
새 코드가 유효할 때만 저장값 교체.[^installation-license]
발급 상태와 오프라인 검증 범위는 [외부 연동과 라이선스](/docs/system/integrations.md) 참조.

## 테스트가 확인하는 계약

| 테스트 | 확인 항목 |
|---|---|
| `AppSettingsStoreTests` | 키별 기본값·타입 보정·delay 및 높이 마이그레이션·화면 seed 소비 |
| `InstallLineageTests` | 빈 도메인과 기존 키 구분, 번들 ID 부재의 보수적 판정 |
| `KeptAppStoreTests`·`DrawerOrderStoreTests` | 소속 저장·이전 값 해석·숨은 소속 순서 유지 |
| `KeptAppPositionTests` | 같은 부팅의 정확한 순서, 새 부팅의 앱 단위 순위, 늦게 나타난 창 배치 |
| `PinnedFolderStoreTests`·`ShelfLogicTests` | 폴더별 보기 저장, 새 설치 표식, 경로 중복·순서 정리 |
| `DocumentUsageRankingTests` | 최초 표본 제외, 횟수 정렬과 파일·앱 상한 |
| `InstallationRecordTests` | 첫 기록 이후 시각 유지와 저장 키 계약 |

위 계약은 코드와 해당 단위 테스트에서 확인 가능한 저장 의미.[^storage-tests]
실제 사용자 환경의 파일 접근·디스크 쓰기 성공은 별도 시스템 경계 확인 대상.

[^app-settings]: [AppSettingsStore](/App/Composition/AppSettingsStore.swift), [PanelGeometry](/App/Composition/PanelGeometry.swift), [InstallLineage](/Core/Support/InstallLineage.swift), [DefaultsValueParsing](/Core/Support/DefaultsValueParsing.swift).
[^memberships]: [KeptAppStore](/App/Composition/KeptAppStore.swift), [MessagingAppStore](/App/Composition/MessagingAppStore.swift), [DrawerStore](/App/Composition/DrawerStore.swift).
[^ordering]: [StripOrderStore](/App/Composition/StripOrderStore.swift), [DrawerOrderStore](/App/Composition/DrawerOrderStore.swift).
[^file-references]: [PinnedFolderStore](/App/Composition/PinnedFolderStore.swift), [ShelfStore](/App/Composition/ShelfStore.swift), [FolderContentsLoader](/Core/Support/FolderContentsLoader.swift).
[^document-usage]: [DocumentUsageStore](/App/Composition/DocumentUsageStore.swift), [DocumentUsageRanking](/Core/Support/DocumentUsageRanking.swift).
[^installation-license]: [InstallationRecord](/Core/Support/InstallationRecord.swift), [LicenseStore](/App/Composition/LicenseStore.swift).
[^storage-tests]: [AppSettingsStoreTests](/Tests/Unit/AppSettingsStoreTests.swift), [InstallLineageTests](/Tests/Unit/InstallLineageTests.swift), [KeptAppStoreTests](/Tests/Unit/KeptAppStoreTests.swift), [KeptAppPositionTests](/Tests/Unit/KeptAppPositionTests.swift), [DrawerOrderStoreTests](/Tests/Unit/DrawerOrderStoreTests.swift), [PinnedFolderStoreTests](/Tests/Unit/PinnedFolderStoreTests.swift), [ShelfLogicTests](/Tests/Unit/ShelfLogicTests.swift), [DocumentUsageRankingTests](/Tests/Unit/DocumentUsageRankingTests.swift), [InstallationRecordTests](/Tests/Unit/InstallationRecordTests.swift).
