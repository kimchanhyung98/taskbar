---
type: Reference
title: 로컬 저장과 복원
description: 설정, 앱 소속과 표시 순서의 저장 범위 및 복원 조건.
tags: [storage, settings, persistence]
sources:
  - id: app-settings
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift, PanelGeometry.swift 및 Core/Support/InstallLineage.swift, DefaultsValueParsing.swift, StartMenuPreferences.swift
    title: 앱 설정과 새 설치 판정
  - id: language
    resource: taskbar 저장소의 Core/Support/AppLanguageOption.swift 및 App/Entry/TaskbarApp.swift
    title: 저장 언어의 시작 전 이전
  - id: memberships
    resource: taskbar 저장소의 App/Composition/KeptAppStore.swift 및 DrawerStore.swift
    title: 앱 소속 저장
  - id: ordering
    resource: taskbar 저장소의 App/Composition/StripOrderStore.swift 및 DrawerStore.swift
    title: 작업표시줄과 시작 메뉴 순서 복원
  - id: diagnostic-storage
    resource: taskbar 저장소의 App/Composition/TelemetryRecorder.swift 및 Core/Support/TaskbarIdentity.swift
    title: 동의·설치 ID·미전송 요약의 전용 저장소
  - id: storage-tests
    resource: taskbar 저장소의 Tests/Unit/AppSettingsStoreTests.swift, InstallLineageTests.swift, KeptAppStoreTests.swift, KeptAppPositionTests.swift, TaskOrderReconciliationTests.swift, DrawerStoreMigrationTests.swift
    title: 저장·복원 경계 테스트
  - id: native-dock
    resource: taskbar 저장소의 App/Composition/NativeDockPreferencesService.swift, SettingsCoordinator.swift 및 Tests/Unit/NativeDockRestoreTests.swift
    title: 시스템 Dock 설정 복원
  - id: update-storage
    resource: taskbar 저장소의 Core/Support/ScheduledUpdatePresentation.swift 및 App/Composition/SparkleUpdateService.swift
    title: 베타 업데이트 참여 저장
  - id: app-usage
    resource: taskbar 저장소의 App/Composition/RecentAppStore.swift 및 FrequentAppUsage.swift
    title: 최근 앱·주간 사용 빈도 저장
---

# 로컬 저장과 복원

사용자 설정·앱 소속은 앱의 `UserDefaults`에 저장.[^app-settings][^memberships]
로그 저장과 진단 보고서 수명은 [진단과 로그](/docs/system/diagnostics.md), 네트워크 전송은 [외부 연동](/docs/system/integrations.md) 참조.

## 저장 경계

| 정보 | 저장 단위 | 재실행·재부팅 시 동작 |
|---|---|---|
| 앱 표시·숨김·단축키 설정 | 앱 환경설정 키 | 저장값 복원 |
| 작업표시줄·시작 메뉴 고정 | 번들 ID 배열 | 앱 종료 후에도 소속 유지 |
| 일반·묶음 작업 순서 | 별도 카드 ID 배열과 공통 부팅 시각 | 같은 부팅 안에서만 각 순서 복원 |
| 고정 앱 순위 | 번들 ID 배열 | 컴퓨터 재부팅 후에도 순위 사용 |
| 시작 메뉴 순서 | 번들 ID 배열 | 현재 보이지 않는 소속 앱도 순서 유지 |

소속, 표시 상태, 순서는 별도 데이터.
앱이 현재 화면에서 사라졌다는 이유만으로 소속을 제거하지 않음.[^memberships][^ordering]

## 앱 설정과 새 설치

표시·숨김·크기·언어·단축키 변경은 각 설정의 저장 키에 반영.
설정의 사용자 의미와 기본값은 [설정과 메뉴 막대](/docs/system/settings.md) 참조.[^app-settings]

새 설치 여부는 스토어 생성 전에 읽은 앱 영구 환경설정 도메인으로 판정.
도메인이 없거나 비어 있으면 `pristine`, 키가 하나라도 있으면 `priorUse`.
번들 ID가 없으면 기존 사용으로 판정.[^app-settings]

새 설치 판정은 개별 키가 없는 상태와 다름.
설정 변경 후 남은 빈 배열도 명시적 상태로 보존.
빈 배열을 미설정 상태로 취급하면 사용자가 해제한 소속이 다시 추가될 수 있음.[^memberships]

## 포크 개발 설정 이전

포크의 릴리스·디버그 영구 도메인 안에 남은 초기 개발 설정만 이전.
허용된 `com.tungsten.edge.` 키를 같은 접미사의 `io.github.kimchanhyung98.taskbar.` 키로 옮기며, 새 키에 이미 저장한 값은 유지.
등록 기본값은 사용자의 저장값으로 취급하지 않음.
이전 대상의 옛 키는 제거하고, 삭제된 설정·포크 전용 신규 옵션의 옛 키는 읽거나 제거하지 않음.[^app-settings]

옛 자동 숨김 `enabled` 값은 현재 `delay`가 없을 때만 가져온 뒤 아래 지연 이전 규칙 적용.
upstream 앱이나 다른 앱의 환경설정 도메인은 조회·변경하지 않음.[^app-settings][^storage-tests]
CLI 내보내기도 포크 원본을 확인한 뒤 임시 사본에만 같은 이관 적용.
업데이트한 앱의 첫 실행 전에도 이관한 값을 내보내며 원본 저장소는 유지.[^app-settings][^storage-tests]

## 언어 설정 이전

`AppleLanguages`는 접두사 없는 macOS 앱별 언어 키.
앱 영구 도메인의 첫 저장 언어가 영어·한국어·일본어에 해당하지 않으면 SwiftUI 앱 초기화 전에 `["en"]`으로 변경.
지원 언어의 지역 코드와 저장값이 없거나 빈 배열인 상태는 유지.
시스템 전역 언어를 상속해 읽은 값은 명시적 앱 설정으로 취급하지 않음.[^language]

## AppSettingsStore 키 전체

아래 키는 모두 `io.github.kimchanhyung98.taskbar.` 접두사 사용.
표의 키에 이 접두사를 붙인 문자열이 실제 `UserDefaults` 키.
등록 기본값은 영구 도메인에 실제 값을 쓴 것과 구분.[^app-settings]
표의 미저장 상태는 저장소 초기화 기준이며, 새 설치에는 이후 추천 테마 적용.

| 키 접미사 | 저장 타입 | 미저장 상태·허용값 | 초기화 시 처리 |
|---|---|---|---|
| `launchAtLogin` | Bool | `false` | 등록 기본값, 시스템 상태의 최초 화면용 캐시 |
| `isEnabled` | Bool | `true` | 등록 기본값, 저장한 일시 정지 선택 유지 |
| `showMenuBarIcon` | Bool | `true` | 등록 기본값 |
| `showsBadges` | Bool | `true` | 등록 기본값 |
| `badgeAttentionEnabled` | Bool | `false` | 미저장 값을 새로 기록하지 않음, 배지 표시와 독립 |
| `firstRunThemePending` | Bool | 없음=`false` | 초기화에서는 기록하지 않음, 새 설치의 테마 준비 시 `true`, 테마 선택 안내 종료·명시적 테마 적용·구성 가져오기 시 키 제거 |
| `startMenuStyle` | String | `recommended`, `windows10`, `windows11` | 누락·알 수 없는 값은 `windows11`로 사용, 새 설치에서는 추천 테마 적용 |
| `startMenuScale` | Int | 100%, 70–150% | 유한 숫자를 반올림해 범위 제한, 잘못된 타입은 100, 재저장 없음 |
| `startMenuFontSize` | Int | 13pt, 10–18pt | 유한 숫자를 반올림해 범위 제한, 잘못된 타입은 13, 재저장 없음 |
| `startMenuColumns` | Int | 5열, 3–6열 | 유한 숫자를 반올림해 범위 제한, 잘못된 타입은 5, 재저장 없음 |
| `startMenuPreferences` | Data, JSON | `StartMenuPreferences`의 기본값 | 디코딩 실패 시 전체 기본값 사용, 읽은 비율은 보정하되 재저장 없음 |
| `startIcon` | String | `startMenu` | 문자열이 없으면 기본 아이콘 사용, 기존 `default`는 Taskbar 로고로 표시, 알 수 없는 문자열도 저장값은 유지 |
| `startIconPNG` | Data, 선택 | 없음 | 저장된 데이터를 읽으며 PNG 검증·축소는 파일 선택·구성 가져오기 단계에서 수행 |
| `showFrequentApps` | Bool | Windows 10에서는 기존 최근 앱 표시값, 그 밖에는 `false` | 저장값을 Bool로 읽지 못하면 초기값을 한 번 기록 |
| `recentAppLimit` | Int | `5` | 유한 숫자를 반올림해 1–10으로 제한, 잘못된 타입은 기본값 |
| `showRecentApps` | Bool | `true` | 최근 목록 표시만 제어, 기록 수집과 독립 |
| `recordsAppUsage` | Bool | `true` | 끄면 새 기록 수집 중지, 기존 기록 유지 |
| `dockPanelHeight` | Double | 30pt, 정수 24–48pt | 유효 숫자→이전 `dockSize`→30 순, 보정값 저장 |
| `windowLabelWidth.points` | Double | 171pt, 정수 100–260pt | 보정해 사용하되 초기화에서 재저장하지 않음 |
| `titleFontSize` | Int | 12, 10–16 | 잘못된 타입은 기본값, 범위 제한 |
| `taskbarTransparency` | Int | 50, 0–100 | 잘못된 타입은 기본값, 범위 제한 |
| `taskbarCombineMode` | String | `always`, `whenFull`, `never` | 미저장·알 수 없는 값은 `never` |
| `taskbarAlignment` | String | `left`, `center` | 미저장·알 수 없는 값은 저장된 테마의 정렬. 테마도 없으면 Windows 11의 가운데 |
| `taskbarOverflowMode` | String | `scroll`, `menu` | 미저장·알 수 없는 값은 `scroll` |
| `taskbarDesktopScope` | String | `allDesktops`, `currentDesktop` | 미저장·알 수 없는 값은 `allDesktops`, 재저장 없음 |
| `usesGlassBackground` | Bool | `true` | 등록 기본값 |
| `groupTasksByApp` | Bool | `false` | 일반·묶음 순서는 별도 저장 |
| `showsTaskTitles` | Bool | `true` | 결합한 버튼에는 제목을 표시하지 않음 |
| `marksWindowState` | Bool | `true` | 최소화·숨김 상태의 제목 표시 |
| `appearance` | String | `system`, `light`, `dark` | 누락·알 수 없는 값은 `system`으로 사용, 재저장 없음 |
| `windowLiftEnabled` | Bool | `false` | 초기화에서는 저장값 조회, 새 설치의 추천 테마 적용 시 켜기 |
| `generalWindowLiftEnabled` | Bool | `false` | `bool(forKey:)` 조회, 최대화 옵션과 독립 |
| `windowPreviewsEnabled` | Bool | `false` | `bool(forKey:)` 조회, 화면 기록 권한과 독립 |
| `windowPreviewLayout` | String | `horizontal` | `horizontal`·`single`, 누락·알 수 없는 값은 `horizontal` |
| `fullscreenIntentEnabled` | Bool | `true` | 등록 기본값 |
| `minimizesFrontWindowOnClick` | Bool | `true` | 등록 기본값, 끄면 전면 창 버튼·고정 아이콘 클릭 시 최소화 대신 활성화 |
| `pinnedAppOrderLocked` | Bool | `false` | 모든 화면에서 고정 아이콘의 드래그만 차단, 테마를 적용하면 잠금 해제 |
| `stripWheelSpeed` | String | `normal` | `slow`·`normal`·`fast`, 누락·알 수 없는 값은 `normal`로 사용하고 재저장 없음 |
| `hotKey.edgeAutoHideMode` | Dictionary | 없음=`⌥⇧⌘D` | `keyCode`, `modifiers`, `glyphs` 판독, 초기화에서 재저장 없음 |
| `hotKey.startMenu` | Dictionary | 없음=미설정 | 같은 단축키 사전 형식으로 판독, 잘못된 형식은 미설정으로 사용하고 원래 값 유지 |
| `taskbarScreen.mode` | String | `followMouse`, `mainDisplay`, `pinned`, `allScreens` | 누락은 `followMouse`, 이전 `allScreensPerDisplay`는 아래 규칙으로 이전 |
| `taskbarScreen.buttonScope` | String | `allDisplays`, `mainAndOwningDisplay`, `owningDisplay` | 누락·알 수 없는 값은 `allDisplays`로 사용, 기존 문자열은 보존 |
| `taskbarScreen.pinned` | Dictionary | 없음 | `uuid: String`, `name: String` |
| `taskbarScreen.perDisplaySeedPending` | Bool, 이전 예약 | 없음·`false`=예약 없음, `true`=대기 | 현재 새 설치에서는 생성하지 않음, 이전 예약 소비 시 `false` 기록 |
| `hasSeenWelcome` | Bool | `false` | 초기 안내 확인 여부 |
| `autoHide.nativeDock.delay` | Double | 1.0초 | 시스템 상태 표시용, 등록 기본값과 보정값 재저장 |
| `autoHide.nativeDock.requestedDelay` | Double, 선택 | 없음=숨김 켜기 | `-1`은 끄기, 나머지 유효한 지연은 `999` 숨김으로 해석. 외부 변경 보존 시 `-1` 저장 |
| `autoHide.nativeDock.firstRunHidePending` | 타입 미해석, 이전 키 | 현재 값 사용하지 않음 | 초기화에서는 읽거나 쓰지 않음, Dock 숨김 요청 저장·해제 시 키 제거 |
| `autoHide.nativeDock.restoreJournal` | Data, plist | 없음 | 원래 값·적용값·진행 중 목표·복원 상태·재시작 필요 여부 |
| `autoHide.nativeDock.lastEnabledDelay` | Double | 현재 값 또는 1.0초 | 현재 항상 표시 여부에 따라 복원, 보정값 재저장 |
| `autoHide.edge.delay` | Double | `-1.0`=항상 표시 | 등록 기본값, 잘못된 저장 타입은 0.1초로 재저장 |
| `autoHide.edge.lastEnabledDelay` | Double | 현재 값 또는 0.1초 | 현재 항상 표시 여부에 따라 복원, 보정값 재저장 |
| `dockSize` | String, 이전 키 | `small`→46, 나머지 알려진 단계→48pt | 현재 높이를 유효한 숫자로 읽지 못할 때만 사용, 키 보존 |
| `autoHide.nativeDock.enabled` | Bool, 이전 키 | `false`이면 해당 delay를 `-1.0`으로 변경 | 초기화 시 키 제거 |
| `autoHide.edge.enabled` | Bool, 이전 키 | `false`이면 해당 delay를 `-1.0`으로 변경 | 초기화 시 키 제거 |

키·타입·초기화 순서는 `AppSettingsStore` 기준.[^app-settings]
일반 Bool 키는 `UserDefaults.bool(forKey:)` 사용이며 엄격한 Bool 전용 검증과 다름.
숫자형 크기·지연은 `NSNumber` 중 `CFBoolean`·문자열·NaN·무한대를 제외.
높이·제목 폭은 가장 가까운 정수 pt로 반올림한 뒤 범위 제한.[^app-settings]

`startMenuPreferences`는 다음 필드를 가진 JSON 데이터를 저장.
필수 필드 누락·알 수 없는 열거값 등으로 디코딩하지 못하면 아래 기본값 전체 사용.[^app-settings]

| 필드 | 타입 | 기본값·보정 |
|---|---|---|
| `locked` | Bool | `false` |
| `showsPins`, `showsAllApps` | Bool | 각각 `true` |
| `listFraction` | Double | `0.4`, 0.25–0.7로 제한, 비유한 값은 0.4 |
| `pinsFraction` | Double | `0.65`, 0.2–0.85로 제한, 비유한 값은 0.65 |
| `recentSource` | String | `appsAndFiles`, 허용값은 `appsAndFiles`·`apps`·`files`·`downloads` |
| `catalogView` | String | `categories`, 허용값은 `categories`·`grid`·`list` |

| 세부 상태 | 저장·복원 규칙 |
|---|---|
| `pinned`와 유효 선택 | UUID가 빈 문자열이 아니고 이름이 String이면 복원, 이름은 빈 문자열 허용 |
| `pinned`와 손상된 선택 | `followMouse`로 실행하며 mode 키도 다시 기록 |
| 알 수 없는 mode | `followMouse`로 실행하되 원래 키 유지 |
| 이전 `allScreensPerDisplay` | `allScreens`로 다시 저장. 표시 범위 문자열이 없을 때만 `owningDisplay` 기록 |
| 다른 화면 모드 선택 | 기존 pinned 사전과 창 버튼 표시 범위 보존 |
| 화면 모드 명시 선택 | 값이 같아도 이전 버전의 자동 배치 예약이 남아 있으면 `false`로 변경 |
| 단축키 사전 | `keyCode`는 Int 0–65535, `modifiers`는 UInt32 범위의 Int, `glyphs`는 비어 있지 않은 String |
| 단축키 초기화 | 형식이 잘못되면 작업표시줄은 기본 조합, 시작 메뉴는 미설정으로 해석하고 기존 사전 유지 |
| 단축키 기본값 복원 | 활성화 상태에서는 기본 조합 등록 성공 후, 일시 정지 중에는 등록 없이 사용자 사전 키 제거 |

단축키 저장 판독은 수정자 비트의 허용 조합 검사와 별개.
판독 함수는 `keyCode`의 UInt16 범위와 `modifiers`의 UInt32 범위를 확인한 뒤 변환.
범위를 벗어난 값은 저장된 단축키로 사용하지 않으며 원래 사전은 보존.[^app-settings]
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

`io.github.kimchanhyung98.taskbar.showTrash`, `io.github.kimchanhyung98.taskbar.trash.visible`, `appearanceMode`, `displayMode`는 읽거나 변경하지 않는 이전 키.
이전 키의 값으로 현재 설정을 추정하지 않음.[^app-settings]

### 시스템 Dock 복원 기록

표시용 delay와 재적용 요청은 별도 저장.
숨김 선택이 없는 설치에서는 기본으로 Dock 숨김 적용.
끄기 선택은 `-1`로 저장해 다음 실행에도 유지하며, 이전 표시값만으로 숨김 선택을 추정하지 않음.
시작 때 이전 인스턴스 종료를 기다리고 defaults를 동기화한 후 두 알려진 빌드의 복원 저널과 현재 빌드의 요청을 읽음.
저널의 원래 값은 원시 plist Data로 저장해 Bool·정수·실수·키 부재를 구분.
앱이 쓴 값과 달라진 키는 복원 소유권을 포기하고 그대로 유지.
외부 변경을 보존할 때 숨김 끄기 저장·동기화를 먼저 끝낸 뒤 저널 제거.
손상된 저널은 덮어쓰지 않고 오류 반환하며, 복원·Dock 재시작 실패 시 저널 유지.[^native-dock]

## 앱 소속 키

| 키 | 의미 |
|---|---|
| `keptAppBundleIDsV3` | 종료 후에도 유지할 고정 앱 |
| `taskbarPinOrderMigratedV1` | 작업표시줄 고정 앱 순서의 일회성 이전 완료 여부 |
| `keptAppFinderSeededV1` | Finder의 한 번만 수행하는 기본 고정 표시 |
| `messagingBundleIDsV2` | 기존 메신저 목록. 고정 앱 이관에 읽기만 사용 |
| `messagingOptOutBundleIDsV2` | 사용하지 않는 기존 제외 목록. 변경하지 않음 |
| `drawerBundleIDs` | 시작 메뉴에 고정한 앱 |
| `drawerDisplayOrder` | 전체 시작 메뉴 고정 순서 |
| `keptAppBundleIDsV3.before200Limit` | 작업표시줄 고정 목록을 제한하기 전의 표시 순서 |
| `drawerBundleIDs.before200Limit` | 시작 메뉴 고정 목록을 제한하기 전의 표시 순서 |

두 고정 목록은 각각 최대 200개까지 저장.
기존 목록을 정렬한 뒤 개수 또는 ID 형식 때문에 그대로 내보낼 수 없으면 해당 목록을 위 백업 키에 한 번만 보존.
유효한 ID를 표시 순서대로 최대 200개 복원하고 이후 고정을 해제해도 백업에서 자동으로 채우지 않음.

고정 앱 V3가 있으면 그 목록에 있는 앱만 유지.
`taskbarPinOrderMigratedV1`이 거짓이거나 없으면 V3에 속한 앱을 기존 메신저 순서, `stripKeptAppOrderV1` 순서, 나머지 V3 순서로 한 번 정렬.
이후에는 이전 완료 표시를 저장하므로 사용자가 바꾼 고정 순서를 유지.[^memberships]

V3가 없고 V2가 있으면 `keptAppBundleIDsV2`와 메신저 목록만 합침.
V3·V2가 모두 없으면 `keptAppBundleIDs`, `pinnedAppBundleIDs`, `drawerBundleIDs`, 메신저 순으로 합침.
메신저 원본은 `messagingBundleIDsV2` 존재 시 V2, 없으면 `messagingBundleIDs`.
번들 ID의 양끝 공백·줄바꿈 제거 후 빈 값과 중복을 제외하며 최초 등장 순서 보존.
빈 결과도 V3 키를 저장해 이전 목록의 반복 합치기 방지.
고정 앱의 이전 키는 되돌리기 호환성을 위해 읽기 전용으로 유지.[^memberships]

배지 조회 대상은 보이는 작업표시줄의 표시 앱과 실행 앱의 교집합이며, 기존 메신저 목록과 관계없음.
이전 목록은 고정 앱 이관에만 사용하고, 기존 제외 키는 읽거나 삭제하지 않음.
조회·표시 조건은 [앱 배지와 알림 강조](/docs/apps/membership.md#앱-배지와-알림-강조) 참조.[^memberships]

Finder seed는 `keptAppFinderSeededV1: Bool`이 false일 때 표식을 먼저 true로 기록한 후 자리가 있으면 Finder 추가.
한 번 seed가 끝난 뒤 수동으로 제거한 Finder는 다시 추가하지 않음.
시스템 앱 런처 `com.apple.apps.launcher`는 새 설치이고 실제 설치된 경우에만 추가.[^memberships]

시작 메뉴 고정 목록을 읽기 전에 작업표시줄 고정 목록의 이전을 완료.
`drawerBundleIDs`에 이전 즐겨찾기 `launchFavoriteBundleIDs`를 합쳐 빈 ID·중복을 제거하고 이전 즐겨찾기 키 제거.
`drawerDisplayOrder`를 적용해 시작 메뉴 표시 순서 복원.
두 목록이 모두 없을 때만 macOS Dock 앱 목록을 한 번 가져옴.
읽기 실패는 다음 실행에서 재시도하고, 저장한 빈 목록은 유지.
상세 이관·추가·제거·이동 계약은 [시작 메뉴](/docs/apps/start-menu.md#고정-목록-저장) 참조.[^memberships]

## 앱 사용 기록 키

다음 키는 접두사가 없는 앱 사용 기록 저장 키.
작업표시줄 실행 중 `recordsAppUsage`가 켜져 있으면 최근 앱 기록 수집.
일시 정지·권한 상실·앱 종료 시 실행 및 활성화 알림 구독을 해제하고 남은 기록 저장.
`showRecentApps`는 메뉴 표시만 제어하며, `recentAppLimit`은 표시 개수만 제한.
Windows 10 스타일에서 자주 쓰는 앱 표시를 켜면 빈도를 집계하며 기록 수집 설정도 적용.
다른 스타일이나 표시 끄기는 기존 기록을 보존하고 집계를 중지.[^app-usage][^app-settings]

| 키 | 저장 타입 | 보관·복원 규칙 |
|---|---|---|
| `startMenuRecentBundleIDs` | `[String]` | 빈 문자열·중복 제외, 최신 순 최대 10개, 표시 제한은 저장 목록을 줄이지 않음 |
| `startMenuFrequentAppWeeks` | plist `Data` | 주 번호별 번들 ID의 `UInt32` 횟수·마지막 사용 `Date`, 현재 UTC 주와 이전 세 주 유지 |

빈도 데이터의 디코딩 실패는 빈 집계로 시작.
주별 횟수는 `UInt32.max`에서 더 늘리지 않음.
집계·순위 조회 때 주 경계가 바뀌었으면 오래된 주와 미래 주를 제거하고 변경으로 표시.
빈도 집계가 켜져 있을 때 최근·빈도 변경은 최초 변경에서 60초 뒤 함께 저장.
최근 항목의 개별 제거는 즉시 저장하며, 기록 중지와 `stop()`도 남은 변경분 저장.
빈도 집계가 꺼져 있을 때 최근 기록 변경은 즉시 저장.
전체 삭제는 예약 저장을 취소하고 두 키를 제거해 이전 예약이 기록을 복원하지 않도록 처리.[^app-usage]
정렬·중지·재개 계약은 [시작 메뉴](/docs/apps/start-menu.md#최근-앱사용-빈도-저장-계층) 참조.

## 순서의 수명

`stripLiveOrder`는 일반 작업 순서, `stripGroupedLiveOrder`는 묶음 작업 순서를 각각 `[String]` 카드 ID 배열로 저장.
묶음 순서가 없으면 일반 순서에서 같은 앱의 창을 모아 표시하고, 묶음 드래그로 순서가 바뀐 뒤부터 별도 저장.
두 배열은 부팅 시각을 정수 초로 저장하는 `stripLiveOrderBootTime`을 공유.
부팅 시각은 `kern.boottime` 조회이며 실패 시 0 사용.
동일 여부 비교는 0을 별도로 배제하지 않으므로 0으로 저장된 기록도 현재 값이 0이면 일치 가능.
실시간 저장 대상은 비어 있지 않은 `tabgrp-*`와 `app-*`.
Finder를 제외한 창 없는 앱도 고정 여부와 무관하게 포함하고 임시 `cgw-*`는 제외.
부팅 시각이 없거나 일치하지 않으면 두 순서 모두 복원하지 않고 저장된 묶음 순서 키를 제거.[^ordering]

`stripKeptAppOrderV1`은 `[String]` 고정 앱 번들 ID 순위.
실제 대상은 stableKeptOrderProvider가 제공하며 현재 화면에서 보이지 않는 고정 앱도 포함 가능.
키가 없으면 저장된 liveOrder의 `app-` 접두사를 제거한 ID와 현재 대상 순서를 합침.
대상 밖 ID·중복을 제거하고 최초 등장 순서 보존.
키가 있으면 대상에 남은 ID를 보존하고 빠진 현재 대상만 뒤에 추가.
보이는 앱을 재정렬할 때 전체 목록 중 해당 앱들의 slot만 바꾸고 숨은 앱 slot 유지.
새 부팅에서 늦게 나타난 창에도 같은 앱 순위 적용.[^ordering]

추적 결과에서 빠진 작업은 즉시 표시에서 제외하되 5초 이내에 다시 나타나면 기존 위치를 사용.
누락 시간이 5초를 초과하면 순위 기억을 제거.[^ordering]

시작 메뉴는 창 ID 대신 번들 ID로 순서 저장.
실행 중이 아닌 앱도 소속에 남아 있으면 상대 순서 유지.
고정에서 제거한 앱은 목록과 순서에서 함께 제거.[^ordering]

## 이전 문서 사용 기록

이전 버전의 `~/Library/Application Support/<bundle ID>/document-usage.json`은 자동 삭제하지 않음.
앱별 최근 문서 메뉴와 수집기가 제거되어 이 파일을 읽거나 갱신하지 않음.

## 테스트가 확인하는 계약

| 테스트 | 확인 항목 |
|---|---|
| `AppSettingsStoreTests` | 키별 기본값·타입 보정·delay 및 높이 마이그레이션·화면 seed 소비 |
| `InstallLineageTests` | 빈 도메인과 기존 키 구분, 번들 ID 부재의 보수적 판정 |
| `KeptAppStoreTests`·`DrawerStoreMigrationTests` | 소속 저장·이전 값 해석·숨은 소속 순서 유지 |
| `KeptAppPositionTests` | 같은 부팅의 정확한 순서, 새 부팅의 앱 단위 순위, 늦게 나타난 창 배치 |
| `TaskOrderReconciliationTests` | 일반·묶음 순서의 독립 복원, 재부팅 시 묶음 순서 제거 |

위 계약은 코드와 해당 단위 테스트에서 확인 가능한 저장 의미.[^storage-tests]
실제 사용자 환경의 파일 접근·디스크 쓰기 성공은 별도 시스템 경계 확인 대상.

## 구성 파일 적용 이력

`~/.config/taskbar/settings.json`은 시작할 때만 읽으며 원본 파일을 수정하지 않음.
마지막으로 적용한 파일 내용의 SHA-256은 현재 앱의 영구 도메인에 `TaskbarIdentity.releaseID + ".configurationFile.lastAppliedSHA256"` 키로 저장.
파일 전체 검증과 적용에 성공한 뒤에만 해시를 갱신.
파일이 같거나 없어지면 현재 설정을 유지하고, 새 내용이면 다음 실행에서 적용.
개발·배포 앱은 같은 파일을 읽어도 별도의 적용 이력 사용.
JSON에는 이 해시·시스템 설정·실제 사용 기록·진단 공유 동의를 포함하지 않음.
자세한 범위와 명령은 [구성 파일](/docs/system/configuration.md) 참조.

## 업데이트 참여 선택

`io.github.kimchanhyung98.taskbar.receivesBetaUpdates`는 앱 환경설정 도메인에 저장하는 Bool.
저장값이 없거나 실제 Bool이 아니면 베타 참여 끄기로 처리.
사용자가 바꾸기 전에는 기본값을 영구 저장소에 쓰지 않음.
테마 적용·설정 초기화·일반 구성 JSON은 이 선택을 변경하지 않음.
자동 확인·다운로드 설정은 기존처럼 Sparkle이 소유.[^update-storage]

## 진단 공유 동의와 대기열

진단 요약은 해당 빌드의 `<번들 ID>.telemetry` 도메인을 사용한다.
작업표시줄 설정을 초기화해도 이 저장소의 동의 선택이나 설치 ID는 유지된다.[^diagnostic-storage]

| 키 | 저장 내용과 수명 |
|---|---|
| `diagnosticSharingEnabled` | 명시적으로 선택한 공유 여부. 저장된 동의가 없으면 끔 |
| `installID` | 동의 후 첫 요약에 필요한 임의 UUID. 공유를 꺼도 보관하며 다시 켜면 같은 설치 ID 사용 |
| `pendingDiagnostics.v1` | 동의 기간의 일별 집계, 전송 대기 이벤트와 재시도 상태. 앱을 종료하면 보관하고, 공유를 끄면 삭제 |

로컬 문제 파일은 이 도메인과 별도로 보관한다.
저장 위치·보관 기간·원격 집계 상한은 [진단과 로그](/docs/system/diagnostics.md) 참조.[^diagnostic-storage]

[^app-settings]: [AppSettingsStore](/App/Composition/AppSettingsStore.swift), [PanelGeometry](/App/Composition/PanelGeometry.swift), [InstallLineage](/Core/Support/InstallLineage.swift), [DefaultsValueParsing](/Core/Support/DefaultsValueParsing.swift), [시작 메뉴 설정](/Core/Support/StartMenuPreferences.swift).
[^language]: [언어 선택과 이전](/Core/Support/AppLanguageOption.swift), [앱 진입점](/App/Entry/TaskbarApp.swift).
[^memberships]: [KeptAppStore](/App/Composition/KeptAppStore.swift), [DrawerStore](/App/Composition/DrawerStore.swift).
[^ordering]: [StripOrderStore](/App/Composition/StripOrderStore.swift), [DrawerStore](/App/Composition/DrawerStore.swift).
[^storage-tests]: [AppSettingsStoreTests](/Tests/Unit/AppSettingsStoreTests.swift), [InstallLineageTests](/Tests/Unit/InstallLineageTests.swift), [KeptAppStoreTests](/Tests/Unit/KeptAppStoreTests.swift), [KeptAppPositionTests](/Tests/Unit/KeptAppPositionTests.swift), [TaskOrderReconciliationTests](/Tests/Unit/TaskOrderReconciliationTests.swift), [DrawerStoreMigrationTests](/Tests/Unit/DrawerStoreMigrationTests.swift).
[^app-usage]: [RecentAppStore](/App/Composition/RecentAppStore.swift), [FrequentAppUsage](/App/Composition/FrequentAppUsage.swift), [RecentAppStoreTests](/Tests/Unit/RecentAppStoreTests.swift).

[^native-dock]: [Dock 설정 서비스](/App/Composition/NativeDockPreferencesService.swift), [설정 조정](/App/Composition/SettingsCoordinator.swift), [복원 테스트](/Tests/Unit/NativeDockRestoreTests.swift).
[^diagnostic-storage]: [TelemetryRecorder](/App/Composition/TelemetryRecorder.swift), [TaskbarIdentity](/Core/Support/TaskbarIdentity.swift).

[^update-storage]: [업데이트 선택 저장](/Core/Support/ScheduledUpdatePresentation.swift), [Sparkle 서비스](/App/Composition/SparkleUpdateService.swift).
