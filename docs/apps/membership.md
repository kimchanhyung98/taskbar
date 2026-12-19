---
type: Reference
title: 앱 보존과 배치
description: 작업표시줄·시작 메뉴 고정의 상태 전이, 실행 아이콘·프로세스 추적과 저장 규칙.
tags: [apps, membership, launcher]
sources:
  - id: kept
    resource: taskbar 저장소의 App/Composition/KeptAppStore.swift 및 DrawerStore.swift
    title: 작업표시줄과 시작 메뉴의 고정 목록·순서
  - id: dock-import
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift, DrawerStore.swift, App/Scenes/TaskbarSettingsView.swift 및 Tests/Unit/SettingsCoordinatorTests.swift
    title: Dock 앱 선택과 작업표시줄 고정 목록 추가
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift, DockStripView.swift, StripProjection.swift 및 Core/Support/FinderTaskbarPolicy.swift
    title: 고정 앱의 작업표시줄 투영
  - id: menus
    resource: taskbar 저장소의 App/Scenes/LauncherMembershipItem.swift, StartMenuView.swift 및 Core/Support/LauncherMenuPlan.swift
    title: 소속 메뉴와 실행 아이콘 메뉴
  - id: click
    resource: taskbar 저장소의 App/Scenes/LauncherChip.swift, ChipView.swift 및 ChipPressFeedback.swift
    title: 실행 아이콘 클릭과 Finder 예외
  - id: names
    resource: taskbar 저장소의 App/Scenes/AppPresentationResolver.swift, AppIconFreshness.swift, Core/Support/AppDisplayNameCache.swift 및 Tests/Unit/AppDisplayNameCacheTests.swift
    title: 앱 표시 이름과 아이콘 캐시
  - id: running-state
    resource: taskbar 저장소의 App/Composition/RunningApplicationStore.swift 및 Core/Support/RunningStateSweepDecision.swift
    title: 실행 프로세스·숨김 상태의 세대별 추적
  - id: catalog
    resource: taskbar 저장소의 App/Composition/StartMenuCatalog.swift 및 Core/Support/DirectoryWatcher.swift 및 Tests/Unit/StartMenuCatalogTests.swift
    title: 설치 앱 목록·검색·폴더 변경 감시
  - id: running-tests
    resource: taskbar 저장소의 Tests/Unit/RunningStateSweepDecisionTests.swift
    title: 실행 프로세스 재조정 검사
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/KeptAppStoreTests.swift, TaskbarPinOrderTests.swift 및 LauncherMenuPlanTests.swift
    title: 고정 목록·순서·저장·메뉴 회귀 테스트
  - id: badge-scope
    resource: taskbar 저장소의 App/Scenes/DockStripView.swift 및 App/Entry/TaskbarScreenOrchestrator.swift 및 App/Entry/AppDelegate.swift
    title: 화면별 조회 대상과 표시 위치
  - id: badge-reader
    resource: taskbar 저장소의 App/Composition/BadgeStore.swift 및 Core/Support/BadgeReadPlan.swift 및 Platform/Accessibility/DockBadgeReader.swift
    title: 배지 조회와 강조 상태
  - id: badge-view
    resource: taskbar 저장소의 App/Scenes/ChipBadgeView.swift 및 ChipView.swift 및 LauncherChip.swift
    title: 배지와 강조 표시
  - id: badge-settings
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift, TaskbarTheme.swift, SettingsCoordinator.swift 및 App/Scenes/TaskbarSettingsView.swift
    title: 독립된 배지와 강조 설정
  - id: badge-tests
    resource: taskbar 저장소의 Tests/Unit/BadgeReadPlanTests.swift 및 BadgeStoreTests.swift
    title: 순환 조회, 실패와 강조 회귀 테스트
---

# 앱 보존과 배치

앱 종료 후 작업표시줄에 아이콘을 남기는 앱 보존과 시작 메뉴 고정을 독립적으로 관리.
두 목록 모두 번들 ID로 항목을 식별.[^kept]

## 상태와 표시

| 상태 | 표시 조건 | 다른 목록에 미치는 영향 |
|---|---|---|
| 작업표시줄 보존 | 실행 여부와 무관하게 고정 영역에 아이콘 유지 | 시작 메뉴 고정 유지 |
| 시작 메뉴 고정 | 설치·실행 여부와 무관하게 자리 유지 | 작업표시줄 창·아이콘을 숨기지 않음 |

시작 메뉴의 전체 앱은 설치 카탈로그, 고정 격자는 `DrawerStore`의 순서 있는 목록 사용.
작업표시줄은 실제 창·창 없는 실행 앱의 대체 카드·보존 앱의 아이콘으로 구성.[^projection]
시작 메뉴 고정·해제·재정렬은 `DrawerStore`, 작업표시줄 고정·해제·재정렬은 `KeptAppStore`로 처리.[^kept]

## 상태 변경과 메뉴

| 사용자 명령 | 작업표시줄 보존 | 시작 메뉴 고정 |
|---|---|---|
| 작업표시줄 고정·해제 | 변경 | 유지 |
| 시작 메뉴 고정·해제 | 유지 | 변경 |
| 작업 카드 재정렬 | 작업 순서만 변경 | 유지 |
| 시작 메뉴 고정 앱 재정렬 | 유지 | 순서만 변경 |

작업표시줄 앱 메뉴와 시작 메뉴에서 ‘작업표시줄에 고정’ 선택.
시작 메뉴의 앱 메뉴에서 ‘시작 메뉴에 고정’을 별도로 선택.[^menus]
Finder에도 같은 고정 선택 적용.
설치되지 않은 시작 메뉴 고정 앱은 고정 해제와 순서 변경만 가능.
세부 입력·저장 규칙은 [시작 메뉴](/docs/apps/start-menu.md) 참조.

## Dock에서 작업표시줄로 가져오기

- 설정 → 작업표시줄 → 고정 앱에서 ‘앱 선택…’을 열면 `DrawerStore.dockAppIDs()`가 macOS Dock의 `persistent-apps`를 읽음.
- 폴더·구분선·중복 ID·기존 고정 앱·Taskbar 자체를 제외하고, 시스템이 같은 번들 ID로 찾은 설치 앱만 표시.[^catalog][^dock-import]
- 선택한 앱은 ‘작업표시줄에 고정’을 누르는 시점의 고정 목록 뒤에 선택 창에 표시한 순서대로 추가.
- 이미 추가된 앱은 건너뛰고, 새로 추가할 앱은 저장 직전에 선택한 경로에서 번들 ID와 실행 파일을 다시 확인.
- 한 앱이라도 사라졌거나 번들 ID가 달라졌거나 실행 파일을 사용할 수 없으면 선택 전체를 저장하지 않고 기존 목록 유지.
- 읽기 실패·취소·빈 선택·구성 파일의 고정 목록 제한 초과 시에도 기존 목록 유지.
- 시작 메뉴와 작업표시줄은 각각 최대 200개까지 고정 가능.
  한도에 도달하면 해당 목록에 새 앱을 고정할 수 없으며 기존 앱의 고정 해제는 가능.
  Dock에서 한 번에 추가할 때는 남은 개수만큼 선택 가능.
  선택 후 다른 경로에서 고정한 앱도 계산하며 한도를 넘으면 선택한 앱을 하나도 추가하지 않음.
- [순서 잠금](/docs/taskbar/ordering.md)은 드래그에만 적용하므로 잠금 중에도 한도 내에서 새 앱 추가 가능.
- 시작 메뉴와 macOS Dock에 쓰지 않으며 이후 Dock 변경을 동기화하지 않음.[^kept][^dock-import]
- [구성 파일 가져오기](/docs/system/configuration.md)는 파일의 고정 목록으로 교체하므로 적용 범위가 다름.

## 보존 앱의 실행 아이콘

고정 앱 아이콘은 실행 중이거나 실제 창이 있어도 고정 영역에 유지.
결합을 끄면 같은 앱의 창도 작업 영역에 별도 표시.
결합하면 고정 아이콘이 해당 화면의 작업을 대표하며, 작업이 여러 개일 때 클릭하면 창 선택 메뉴 표시.
창 없는 실행 앱도 같은 결합 규칙을 따르며, Finder의 창 없는 항목은 고정 여부와 관계없이 작업 목록에서 제외.[^projection]

고정 아이콘에 결합된 작업이 없으면 클릭을 `AppRuntime.openApplication`에 전달.[^click]
앱의 전면 창을 최소화할지는 작업표시줄 설정의 `전면 창의 버튼을 클릭하면 최소화` 선택을 따르며, 끄면 활성화만 요청.
현재 작업표시줄에 해당 앱의 실제 창이 없고 실행을 기다리는 동안 고정 아이콘에 움직이지 않는 테두리를 표시하고 중복 클릭을 차단.
창 없는 실행 앱이 고정 아이콘에 결합돼도 테두리와 VoiceOver 안내, 중복 클릭 차단을 유지.
분리된 작업 버튼에도 같은 안내를 표시하고, 더보기 메뉴와 미리보기에서도 창 없는 앱의 중복 활성화 요청을 차단.
시작 메뉴에서 앱을 다시 선택해도 해당 프로세스의 첫 창을 기다리는 동안에는 다시 열기를 요청하지 않음.
실제 창이 있으면 결합 여부와 관계없이 고정 아이콘의 창 전환을 유지하고, 여러 창이 결합된 버튼은 창 선택 메뉴도 유지.[^click]
선호 앱 경로 검증·실행 세션·활성화·새 창 생성의 세부 조건은 [상호작용](/docs/taskbar/interaction.md) 참조.

## 앱 표시 이름

이름은 번들 ID별 캐시를 사용하며 다음 우선순위로 결정.[^names]

1. 실행 중 인스턴스의 비어 있지 않은 `localizedName`.
2. 번들 캐시와 디스크의 기본 정보·현지화 이름에 차이가 없으면 Spotlight `kMDItemDisplayName`.
3. 사용자 언어와 개발 언어에 맞는 `InfoPlist.strings`를 디스크에서 읽고 `CFBundleDisplayName`, `CFBundleName` 순서.
   해당 번역 파일이 없으면 Resources 바로 아래의 `InfoPlist.strings`를 조회.
4. 해당 strings를 읽지 못하고 `InfoPlist.loctable`이 있으면 기존 Bundle 현지화 정보에서 같은 두 키 순서.
5. 디스크에서 읽은 앱 번들의 기본 정보에서 같은 두 키 순서.
6. 앱 URL의 확장자를 제외한 마지막 경로 이름.
7. 앱 URL도 없으면 번들 ID.

설치된 앱에서 얻은 이름은 앞뒤 공백을 제거하고 끝의 `.app`을 제거.[^names]
빈 결과나 번들 ID 자체로의 대체 결과는 이름 캐시에 저장하지 않으므로 이후 조회에서 재시도.[^names]
앱 시작·종료 알림을 받으면 해당 번들 ID의 표시 이름 캐시 무효화.[^names]
번역 파일이 새로 생기거나 삭제되어 현지화 이름이 달라져도 디스크값을 우선.[^names]
아이콘은 설치 경로가 지정되면 경로별로 캐시하고, 지정되지 않으면 번들 ID별로 캐시.[^names]
파일 상태 변경을 확인하면 해당 원본 아이콘과 크기별 비트맵 캐시를 함께 무효화.[^names]
설치 경로가 없어 기본 아이콘을 표시한 앱은 해당 앱의 활성화 알림에서 번들 ID로 저장한 기본 아이콘과 비트맵을 지우고 다시 조회.[^names]

## 설치 앱 카탈로그

`StartMenuCatalog`는 설치 앱의 조회·검색을 제공하는 독립 컴포넌트.[^catalog]
AppDelegate가 런타임 시작 때 `start()`로 감시를 시작하고 일시 정지·권한 상실·종료 때 `stop()` 호출.
같은 카탈로그를 화면별 시작 메뉴에 공유.

- 기본 조회 순서: `/Applications`, `/Applications/Utilities`, `/System/Applications`, `/System/Applications/Utilities`, 사용자의 `Applications` 폴더.
- Finder는 별도 설치 경로를 조회하여 전체 목록에 한 번 포함.
- 각 루트의 직속 앱을 먼저 읽고 일반 하위 폴더를 너비 우선 탐색.
  숨김 폴더·패키지 내부·링크된 하위 디렉터리는 탐색하지 않음.
  앱 링크와 명시한 루트 링크는 허용.
- 빈 값이 아닌 번들 ID와 실행 가능한 파일이 있는 `APPL` 앱 포함.
  `XPCService` 선언이 없는 독립 `XPC!` 앱과 Finder의 `FNDR`도 허용.
- 같은 번들 ID는 먼저 찾은 설치 경로 선택.
  표시 이름순으로 정렬하고 이름이 같으면 번들 ID로 순서 고정.
- 이름의 완전 일치, 접두 일치, 나머지 이름·키워드 일치 순으로 검색.
  파일명·번들 이름·Spotlight 별칭과 키워드·Finder 태그도 검색 대상.
  검색 입력 중에는 수집한 메모리값 사용.
- 한글 이름은 초성으로 그룹화하고 된소리는 기본 자음 그룹에 포함.
  숫자·기호는 `#` 그룹.
- 고정 ID는 순서대로 반환하며 설치 앱을 찾지 못해도 빈 항목으로 보존.
  카탈로그 밖의 앱은 LaunchServices로 조회하고 현재 번들 ID를 대조.

폴더별 파일 감시와 하나의 FSEvents 스트림을 사용하여 설치·삭제·하위 폴더 변경을 감지.[^catalog]
설치 루트가 없으면 존재하는 상위 폴더를 감시하고, 루트가 생기면 감시 범위를 갱신.
불완전한 앱은 번들·Contents·MacOS 디렉터리의 이벤트도 검사하여 실행 파일 복사 완료를 반영.
새 감시자 등록 직후 재조회하여 스캔과 감시 연결 사이의 변경을 확인.
취소된 스캔 결과는 게시하지 않으며 `stop()`은 감시·진행 중 조회·별도 경로 캐시를 해제.
`refresh()`는 별도 경로 캐시를 비우되 중지 상태에서는 조회를 시작하지 않음.

테스트는 임시 번들의 설치 조건·중복·검색·변경 감시·중지와 재시작을 검사.[^catalog]
기본 카탈로그 테스트는 실제 설치 루트를 읽어 Finder 포함을 확인하며 앱을 실행하지 않음.

## 실행·숨김 상태의 원본

`RunningApplicationStore`는 창 스냅샷과 독립적으로 일반 앱 프로세스를 추적.[^running-state]
창이 없어도 실행 아이콘의 실행·숨김 상태를 계산 가능.[^running-state]
추적 가능한 프로세스는 빈 값이 아닌 번들 ID, 생존 확인, 읽을 수 있는 프로세스 시작 시각을 가진 `.regular` 앱.[^running-state]
프로세스 세대는 `PID + 시작 초 + 시작 마이크로초`로 구성.[^running-state]
같은 PID가 재사용되면 이전 세대와 다른 프로세스로 처리.[^running-state]

| 게시 집합 | 계산 |
|---|---|
| `runningBundleIDs` | 추적 프로세스가 하나 이상인 번들 ID 집합 |
| `hiddenBundleIDs` | 같은 번들 ID의 추적 프로세스가 모두 숨김 상태인 집합 |

같은 앱의 프로세스 하나라도 숨기지 않았으면 앱 전체를 숨김으로 표시하지 않음.[^running-state]
집합 값이 바뀔 때만 게시하며 창 스냅샷은 읽거나 수정하지 않음.[^running-state]

### 시작과 알림 처리

시작 시 workspace의 실행 프로세스를 수집하고 시작·활성화·종료·숨김·숨김 해제 알림 구독.[^running-state]
시작·활성화 알림의 `.regular` 프로세스는 즉시 등록 또는 숨김 상태 갱신.[^running-state]
처음에는 일반 앱이 아니지만 세대와 번들 ID를 읽을 수 있으면 실행 정책 재확인 시작.[^running-state]
숨김·해제 알림은 미등록 일반 앱을 추가하고 이미 추적 중인 앱은 같은 세대일 때만 상태 갱신.[^running-state]
해당 알림에서 일반 앱 자격이나 세대를 확보하지 못하면 그 PID의 추적값 제거.[^running-state]

일반 앱으로 추적한 인스턴스는 `activationPolicy` KVO도 구독.[^running-state]
KVO만으로 일반 앱에서 벗어난 상태를 관측하면 즉시 제거하지 않고 재확인 예약.[^running-state]
관측 객체는 강하게 유지하고, 추적 제거 시 KVO를 해제한 뒤 객체 해제.[^running-state]

### 전체 상태 재조정

시작·활성화·종료 알림은 대상 프로세스 처리 뒤 전체 workspace 재조정을 요청.[^running-state]
직전 전체 조정이 없거나 2초 이상 지났으면 즉시 실행.[^running-state]
2초 미만이면 직전 조정의 2초 경계에 단일 작업만 예약하여 여러 알림 병합.[^running-state]
깨우기·로그인 세션 활성화 알림은 이 간격을 건너뛰고 즉시 전체 조정.[^running-state]
알림이 없는 동안 2초마다 상시 반복하는 폴링은 없음.[^running-state]

입력은 PID별 기존 추적값, 현재 workspace 관측값, 현재 POSIX 프로세스 세대.[^running-state]
출력은 제거할 이전 세대, 등록·갱신할 일반 앱, 재확인할 비일반 앱 목록.[^running-state]

1. 기존 PID를 정렬한 뒤 현재 세대가 없으면 종료로 제거.
2. 현재 세대가 다르면 이전 세대 제거.
3. 현재 관측의 세대가 POSIX 세대와 같은 일반 앱이면 등록·갱신.
4. 같은 세대·번들 ID의 기존 앱이 비일반 앱으로 관측되면 정책 재확인.
5. workspace 목록에서만 빠졌고 POSIX 세대가 그대로이면 기존 상태 유지.

workspace의 일시적 누락만으로 프로세스 종료를 확정하지 않음.[^running-state]
관측에 이미 포함한 세대값은 재사용하고, 기존 추적 PID 중 관측에서 빠진 PID만 추가 생존 확인.[^running-state]

### 실행 정책 재확인

알림 후 누적 0.2·0.5·1·2·4·8·12·20초 시점에 재확인.[^running-state]
같은 PID·세대의 재요청은 기존 일정을 유지하고 관측 객체와 제거 확인 필요 여부만 갱신.[^running-state]
실행 중 여부, 작업 토큰, 세대, 번들 ID가 달라지면 해당 재확인 종료.[^running-state]
일반 앱으로 바뀌면 등록하고 남은 재확인 취소.[^running-state]
추적 중 앱이 비일반 앱으로 바뀐 경로는 첫 재확인에서도 같은 사실이면 추적에서 제거.[^running-state]
추적 제거 뒤에도 남은 20초 범위에서는 일반 앱으로 돌아오는지 확인 가능.[^running-state]
초기 비일반 앱은 일반 앱 전환 전까지 실행 표시 집합에 넣지 않음.[^running-state]

### 종료 재확인과 정지

종료 알림에서 POSIX 세대가 이미 없으면 즉시 추적·재확인 제거.[^running-state]
같은 세대가 아직 살아 있으면 종료 알림 후 누적 0.05·0.15·0.5·1·2초에 생존 재확인.[^running-state]
그 뒤에도 같은 세대가 살아 있으면 5초 간격으로 계속 확인.[^running-state]
세대 소멸·교체 확인 시 이전 세대만 제거하고 종료 재확인 중단.[^running-state]
같은 세대의 일반 앱을 다시 등록하면 종료 재확인 취소.[^running-state]
저장소 정지 시 알림·예약 작업·추적 프로세스를 지우고 빈 실행·숨김 집합 게시.[^running-state]
이 상태는 사용자 설정으로 저장하지 않음.[^running-state]

재조정 테스트의 핵심 기대 결과는 workspace 누락·같은 세대이면 유지, POSIX 소멸이면 제거, PID 재사용이면 이전 세대 제거 후 새 일반 앱 등록.[^running-tests]
한 번의 비일반 앱 관측은 제거 목록이 아닌 재확인 목록으로 출력.[^running-tests]

## 초기 등록과 Finder

Finder는 한 번만 보존 목록에 기본 등록.[^kept]
사용자가 해제한 Finder 보존은 다음 실행에서 다시 켜지지 않음.[^kept]
신규 설치이며 `com.apple.apps.launcher`가 설치되어 있으면 시스템 앱 실행기도 보존.[^kept]
기존 설치에는 시스템 앱 실행기를 자동 추가하지 않으며, Launchpad를 대체 항목으로 추가하지 않음.[^kept]

Finder도 시작 메뉴에 고정할 수 있음.[^menus]
Finder의 모든 창이 닫히면 작업 영역의 앱 단위 항목을 숨기고, 고정한 아이콘만 유지.
실제 Finder 창의 추적과 표시는 계속 유지.[^projection]

## 저장과 호환 조건

`KeptAppStore`는 고정 ID와 표시 순서를 `keptAppBundleIDsV3`에 함께 저장.
화면 순서 계약은 [순서와 드래그](/docs/taskbar/ordering.md), 저장소 전체 구성은 [로컬 저장](/docs/system/storage.md) 참조.

이전 키는 읽기 전용으로 유지하고, 빈 배열도 저장값으로 인정.[^kept]

| 조건 | 보존 목록 초기값 |
|---|---|
| `keptAppBundleIDsV3` 존재 | V3에 있는 앱만 유지하고 아래 순서 이전 규칙 적용 |
| V3 없음·`keptAppBundleIDsV2` 존재 | V2 뒤에 메신저 목록 추가 |
| V3·V2 없음 | `keptAppBundleIDs` → `pinnedAppBundleIDs` → `drawerBundleIDs` → 메신저 목록 순서로 결합 |

메신저 목록은 `messagingBundleIDsV2`가 있으면 그 값을 사용하고, 없을 때만 `messagingBundleIDs` 사용.[^kept]
현재 키가 있지만 문자열 배열로 읽지 못하면 해당 경로의 입력을 빈 배열로 처리.[^kept]
결합한 목록은 앞뒤 공백 제거, 빈 값 제거, 첫 등장만 유지 순서로 정리.[^kept]
기존 V3에서 `taskbarPinOrderMigratedV1`이 참이 아니면 메신저 목록 → `stripKeptAppOrderV1` → 나머지 V3 순서로 한 번만 재정렬.
V3에 없는 앱은 추가하지 않으며, 순서 이전을 마쳤거나 V3를 처음 만들면 `taskbarPinOrderMigratedV1`을 참으로 저장.[^kept]
V3 최초 이관은 결과가 비어 있어도 키를 저장하여 이관 완료 표시.[^kept]
이관 완료 후 Finder 일회 등록을 적용하므로 이관 결과와 최종 보존 목록은 다를 수 있음.[^kept]
정렬과 중복 제거 후 유효하지 않은 ID가 있거나 200개를 넘으면 전체 목록을 `keptAppBundleIDsV3.before200Limit`에 한 번만 백업하고 유효한 ID를 순서대로 최대 200개 복원.
Finder 등록은 `keptAppFinderSeededV1`을 먼저 저장하고, 아직 없는 Finder만 자리가 있으면 목록 끝에 추가.
목록이 가득 찬 경우 나중에 사용자가 고정을 해제해도 빈자리를 자동으로 채우지 않음.[^kept]
보존 추가는 이미 있으면 쓰기 생략, 제거는 실제 개수가 바뀔 때만 쓰기 수행.[^kept]

## 구성 요소와 회귀 테스트

| 구성 요소 | 책임 | 관련 테스트가 확인하는 조건 |
|---|---|---|
| `KeptAppStore` | 고정 목록·표시 순서·초기 등록 | 고정·해제·재정렬, 빈 현재 키의 우선순위, 이전 키 보존, Finder 재등록 방지 |
| `LauncherMenuPlan` | 실행 아이콘 메뉴 순서 | 창 목록·열기·숨기기 분기와 종료의 마지막 배치 |

`KeptAppStoreTests`는 고정·해제와 저장 형식 이전을, `TaskbarPinOrderTests`는 고정 순서 변경·재실행 복원과 작업 순서의 독립 보존을 확인.[^tests]
이 표는 테스트의 검증 범위이며 실제 앱 클릭·OS 동작의 실행 결과는 [검증 기준](/docs/development/verification.md)에서 구분.

## 앱 배지와 알림 강조

시스템 Dock의 접근성 항목에서 앱의 배지 문자열을 읽는다.
메신저 분류와 관계없이 보이는 작업표시줄에 표시된 실행 앱을 대상으로 한다.
앱 서버에 직접 요청하지 않는다.[^badge-scope][^badge-reader]

### 조회 대상과 표시 위치

각 작업표시줄은 고정 앱과 화면·데스크톱 필터를 통과한 작업의 번들 ID를 등록한다.
스크롤 영역 밖이나 더 보기 메뉴에 있는 작업도 포함한다.
이 중 보이는 작업표시줄에 등록된 실행 앱을 조회한다.
여러 화면에 같은 앱이 표시되어도 읽기는 중복하지 않는다.[^badge-scope]

- 고정 앱은 고정 아이콘에, 그 밖의 앱은 해당 화면의 첫 작업 카드에만 표시한다.
  더 보기 메뉴의 항목에는 배지를 표시하지 않는다.[^projection]
- 작업표시줄에 표시되지 않거나 실행 중이 아닌 앱은 조회하지 않는다.
  시작 메뉴 고정 여부는 조회 자격에 영향을 주지 않는다.
- 화면별 목록은 [화면 배치](/docs/windows/displays.md)의 표시 범위를 따른다.
- 배지와 강조를 모두 끄면 해당 표면의 조회 대상을 비운다.[^badge-scope]

숫자 없는 `•`는 작은 점으로 표시한다.
그 밖의 문자열은 제한된 폭 안에서 축소·말줄임하며, 원문은 부모 카드의 도움말과 접근성 값에 유지한다.
배지는 아이콘 크기와 함께 확대하고 클릭을 가로채지 않는다.[^badge-view]

### 순환 조회와 오류 처리

조회 대상이 있으면 0.5초 간격으로 최대 네 앱을 읽는다.
정렬된 ID를 마지막 조회 위치 다음부터 순환한다.
이전 읽기가 끝나지 않았으면 그 차례를 건너뛴다.
대상이 없으면 타이머를 멈추고, 다시 대상이 생기면 즉시 한 번 읽는다.[^badge-reader]

| 조건 | 처리 |
|---|---|
| 캐시 없음, 캐시 없는 새 대상 추가, 읽기 실패 | 다음 차례에 Dock 타일 전체 탐색 |
| 캐시 생성 후 10초 이상 | 전체 탐색으로 캐시 갱신 |
| 유효한 캐시 | 이번 차례의 최대 네 앱만 직접 조회 |
| 전체 탐색 | 타일 위치를 찾고 이번 차례 앱의 배지 속성만 읽기 |
| 작업표시줄 숨김 | 해당 표면만의 조회를 중단하고 이전 배지 유지 |
| 앱 종료 또는 모든 표면에서 제거 | 배지와 강조 즉시 제거 |
| 읽기 중 대상 변경 또는 저장소 정지 | 이전 세대의 결과와 캐시 반영 거부. 전체 탐색 결과를 버렸으면 다음 차례에 재탐색 |
| Dock 타일 없음 또는 일시적인 AX 읽기 오류 | 직전 배지를 유지하고 재조회 |

앱은 타일의 `AXURL`에 있는 번들 ID로 식별한다.
배지 문자열은 `AXStatusLabel`에서 읽고 앞뒤 공백을 제거한다.
AX 통신 제한 시간은 0.25초이다.
값이 바뀐 타일은 URL과 번들 ID를 다시 확인한다.[^badge-reader]

전체 탐색의 자식·URL·배지 읽기가 실패하거나 자식·URL 값의 형식이 잘못되면 부분 결과를 게시하지 않는다.
빈 자식 목록과 URL 속성 미지원은 정상적인 부재이다.
배지의 빈 문자열·비문자열·`noValue`·`attributeUnsupported`는 확인된 배지 없음으로 처리한다.[^badge-reader]

조회에서 찾은 타일만 배지 결과에 병합한다.
타일을 찾지 못한 앱의 직전 값은 유지한다.
정지한 저장소는 이미 예약된 타이머 작업도 실행하지 않으며, 같은 사전은 다시 게시하지 않는다.[^badge-reader]

`DOCK_BADGE_TARGETED=0`은 화면 필터 없이 전체 Dock 배지를 읽는 진단 경로이다.
`DOCK_BADGE_PAUSE=0`은 빈 대상일 때도 타이머를 유지한다.
진단 스위치는 [진단과 로그](/docs/system/diagnostics.md) 참조.[^badge-reader]

### 새 알림 강조

배지 표시와 강조는 독립 설정이다.
기존 설치에서 각 설정의 저장값이 없으면 배지 표시는 켜고 강조는 끈다.
새 설치, 테마 적용, 설정 초기화 시에는 세 테마 모두 배지 표시와 강조를 켠다.[^badge-settings]

첫 조회는 기준값으로만 사용한다.
이후 백그라운드 앱에 배지가 새로 생기거나 정수 개수가 증가하면 두 번 점멸한 뒤 강조를 유지한다.
`0`에서 양수로 늘면 강조하지만 `0` 자체의 출현은 강조하지 않는다.
`•`·`99+`·`paused` 같은 비정수 문자열은 배지가 없던 상태에서 생긴 경우만 강조하며, 문자열 사이의 변경을 숫자 증가로 추정하지 않는다.[^badge-reader]

점멸 주기는 0.8초이고 전체 점멸은 1.6초이다.
강조 중에 새 변경이 와도 점멸을 다시 시작하지 않는다.
동작 줄이기가 켜져 있으면 점멸 없이 강조만 유지한다.[^badge-reader][^badge-view]

앱을 활성화하거나 배지가 실제로 사라지면 해당 앱의 강조를 해제한다.
활성화가 바뀌면 이전·새 전면 앱의 기준값을 다시 잡으므로, 조회 사이에 확인한 알림과 지연 결과를 다시 강조하지 않는다.
숨김·재표시, 읽기 실패, Dock 교체 뒤에는 기준값을 다시 잡아 관찰하지 못한 변경을 재생하지 않는다.[^badge-reader]

### 저장 호환성과 검증

메신저 분류 목록은 더 이상 배지 대상을 정하지 않는다.
과거 메신저 목록을 고정 앱으로 이전하는 `KeptAppStore` 규칙과 원래 저장값은 유지한다.
[앱 보존과 배치](/docs/apps/membership.md#저장과-호환-조건) 참조.

전용 테스트는 네 앱 단위 순환, 다중 표면, 정지 후 늦은 결과, AX 실패와 정상적인 부재, 강조 기준값·증가·앱 활성화·동작 줄이기를 검증한다.
제어된 reader를 사용하는 테스트이므로 실제 앱의 Dock 배지 제공 여부까지 보장하지 않는다.[^badge-tests]


[^kept]: [KeptAppStore.swift](/App/Composition/KeptAppStore.swift), [DrawerStore.swift](/App/Composition/DrawerStore.swift).
[^dock-import]: [Dock 앱 목록](/App/Composition/DrawerStore.swift), [설정 조정](/App/Composition/SettingsCoordinator.swift), [작업표시줄 설정](/App/Scenes/TaskbarSettingsView.swift), [SettingsCoordinatorTests](/Tests/Unit/SettingsCoordinatorTests.swift).
[^projection]: [DockStripView+Projection.swift](/App/Scenes/DockStripView+Projection.swift), [DockStripView.swift](/App/Scenes/DockStripView.swift), [StripProjection.swift](/App/Scenes/StripProjection.swift), [FinderTaskbarPolicy.swift](/Core/Support/FinderTaskbarPolicy.swift).
[^menus]: [LauncherMembershipItem.swift](/App/Scenes/LauncherMembershipItem.swift), [StartMenuView.swift](/App/Scenes/StartMenuView.swift), [LauncherMenuPlan.swift](/Core/Support/LauncherMenuPlan.swift).
[^click]: [LauncherChip](/App/Scenes/LauncherChip.swift), [ChipView](/App/Scenes/ChipView.swift), [ChipLaunchFeedback](/App/Scenes/ChipPressFeedback.swift).
[^names]: [AppPresentationResolver.swift](/App/Scenes/AppPresentationResolver.swift), [AppIconFreshness.swift](/App/Scenes/AppIconFreshness.swift), [AppDisplayNameCache.swift](/Core/Support/AppDisplayNameCache.swift), [AppDisplayNameCacheTests.swift](/Tests/Unit/AppDisplayNameCacheTests.swift).
[^running-state]: [RunningApplicationStore.swift](/App/Composition/RunningApplicationStore.swift), [RunningStateSweepDecision.swift](/Core/Support/RunningStateSweepDecision.swift).
[^catalog]: [StartMenuCatalog.swift](/App/Composition/StartMenuCatalog.swift), [DirectoryWatcher.swift](/Core/Support/DirectoryWatcher.swift), [StartMenuCatalogTests.swift](/Tests/Unit/StartMenuCatalogTests.swift).
[^running-tests]: [RunningStateSweepDecisionTests.swift](/Tests/Unit/RunningStateSweepDecisionTests.swift).
[^tests]: [KeptAppStoreTests](/Tests/Unit/KeptAppStoreTests.swift), [TaskbarPinOrderTests](/Tests/Unit/TaskbarPinOrderTests.swift), [LauncherMenuPlanTests](/Tests/Unit/LauncherMenuPlanTests.swift).

[^badge-scope]: [DockStripView](/App/Scenes/DockStripView.swift), [TaskbarScreenOrchestrator](/App/Entry/TaskbarScreenOrchestrator.swift), [AppDelegate](/App/Entry/AppDelegate.swift).
[^badge-reader]: [BadgeStore](/App/Composition/BadgeStore.swift), [BadgeReadPlan](/Core/Support/BadgeReadPlan.swift), [DockBadgeReader](/Platform/Accessibility/DockBadgeReader.swift).
[^badge-view]: [ChipBadgeView](/App/Scenes/ChipBadgeView.swift), [ChipView](/App/Scenes/ChipView.swift), [LauncherChip](/App/Scenes/LauncherChip.swift).
[^badge-settings]: [AppSettingsStore](/App/Composition/AppSettingsStore.swift), [TaskbarTheme](/App/Composition/TaskbarTheme.swift), [SettingsCoordinator](/App/Composition/SettingsCoordinator.swift), [TaskbarSettingsView](/App/Scenes/TaskbarSettingsView.swift).
[^badge-tests]: [BadgeReadPlanTests](/Tests/Unit/BadgeReadPlanTests.swift), [BadgeStoreTests](/Tests/Unit/BadgeStoreTests.swift).
