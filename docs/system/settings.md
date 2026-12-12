---
type: Reference
title: 설정과 메뉴 막대
description: 메뉴 막대와 설정 창의 항목, 기본값, 적용 시점과 시스템 설정 변경 조건.
tags: [settings, menu-bar]
sources:
  - id: settings-store
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift
    title: 앱 설정과 기본값
  - id: settings-ui
    resource: taskbar 저장소의 App/Scenes/SettingsWindowView.swift, GeneralSettingsView.swift, SettingsTab.swift, StartButtonIcon.swift, App/Entry/SettingsWindowController.swift 및 Core/Support/AccessoryWindowPresentation.swift
    title: 설정 창과 탭
  - id: status-menu
    resource: taskbar 저장소의 App/Entry/StatusMenuController.swift 및 AppDelegate.swift
    title: 메뉴 막대와 작업표시줄 메뉴
  - id: system-settings
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift, LaunchAtLoginService.swift, LegacyLoginItemBackend.swift, NativeDockPreferencesService.swift 및 AutoHideToggleMenuModel.swift
    title: 시스템 설정 적용
  - id: language
    resource: taskbar 저장소의 Core/Support/AppLanguageOption.swift
    title: 언어 선택과 지역 변형
  - id: geometry
    resource: taskbar 저장소의 App/Composition/PanelGeometry.swift
    title: 크기와 제목 폭 범위
  - id: configuration
    resource: taskbar 저장소의 App/Composition/TaskbarConfiguration.swift, StartupConfiguration.swift, App/Entry/ConfigurationCommand.swift 및 App/Scenes/ConfigurationFileControls.swift
    title: JSON 구성 파일과 적용
  - id: setting-tests
    resource: taskbar 저장소의 Tests/Unit/AppSettingsStoreTests.swift, SettingsCoordinatorTests.swift, AppSettingsStoreTests+NativeDock.swift, SettingsCoordinatorTests+NativeDock.swift, NativeDockRestoreTests.swift, LaunchAtLoginServiceTests.swift 및 AccessoryWindowPresentationTests.swift
    title: 설정 저장과 시스템 상태 처리 테스트
---

# 설정과 메뉴 막대

메뉴 막대는 설정 창과 종료 명령을 제공.
설정 창은 언어, 입력, 시작 메뉴 배치·기록, 진단과 업데이트 관리 담당.[^status-menu][^settings-ui]
현재 앱 표시 이름은 Taskbar.
taskbar의 제품 범위와 릴리스 결정은 [제품 범위](/docs/product/overview.md) 참조.

## 메뉴 막대

일반 설정의 메뉴 막대 아이콘 표시 선택은 즉시 적용·저장하며 기본값은 켜기.
아이콘을 숨겨도 앱과 작업표시줄은 계속 실행.
시작 버튼을 우클릭하거나 Taskbar를 다시 열면 설정에 접근 가능.
권한·설치 안내가 필요한 상태에서 다시 열면 기존 안내 창을 표시.[^settings-store][^settings-ui][^status-menu]

메뉴 막대와 시작 버튼 우클릭은 별도의 네이티브 메뉴 사용.[^status-menu]

| 진입점 | 항목 |
|---|---|
| 메뉴 막대 아이콘 | 설정, 종료 |
| 시작 버튼 우클릭 | 메뉴 설정, 시스템 설정, 종료 |

두 설정 명령은 같은 설정 창을 열며, 시스템 설정은 macOS 설정 앱을 실행.
업데이트가 있으면 메뉴 막대 아이콘에 상태 점을 표시하고 실제 확인·설치는 설정의 정보 영역에서 진행.
작업표시줄 메뉴가 열린 동안 자동 숨김을 억제하고 닫으면 해제.[^status-menu]

설정의 Dock 영역에서 `macOS Dock 숨기기` 토글로 즉시 적용.
켜면 원래 Dock 설정을 저장한 뒤 숨기고, 끄면 저장한 설정으로 복원.
일시 정지·종료·권한 상실 때도 복원하며, 숨김 선택은 다음 시작을 위해 별도 저장.
작업표시줄 지연은 작업표시줄 영역에서 변경 즉시 저장.[^system-settings][^settings-ui]

정보 영역의 진단 요약 공유는 기본 꺼짐.
동의하면 정해진 문제 횟수와 설정 요약만 전송하며, 일반 설정 복원과 별도로 보관.
전송 구성이 없고 저장된 동의도 없으면 토글은 비활성화.
공유를 꺼도 보고서 수집·복사는 사용 가능.
전송 항목과 철회 처리는 [진단과 로그](/docs/system/diagnostics.md) 참조.[^settings-ui]

## 주요 기본값

저장값이 있으면 기존 선택 유지.
아래 표는 기존 설치에서 해당 설정을 저장하지 않은 경우의 값.
새 설치에는 다음 절의 추천 테마를 적용.[^settings-store]

| 설정 | 기본값·조건 |
|---|---|
| 작업표시줄 활성화 | 켜기, 일시 정지 선택은 재실행 후에도 유지 |
| 로그인 시 실행 | 끄기, 실제 상태는 macOS에서 다시 조회 |
| 메뉴 막대 아이콘 표시 | 켜기, 숨겨도 작업표시줄 실행과 독립 |
| 작업표시줄 숨김 | 항상 표시 |
| 숨김으로 전환할 때 사용할 지연 | 이전 선택이 없으면 0.1초 |
| 전체 화면 전환 예측 | 켜기 |
| 화면 모양 | 시스템 설정 따르기 |
| 최대화 창 겹침 방지 | 새 설치에서만 켜기, 기존 사용자의 저장값 유지 |
| 일반 창 겹침 방지 | 끄기, 최대화 창 옵션과 독립 |
| 창 미리보기 | 끄기, 화면 기록 권한과 독립 |
| 창 제목 폭 | 171pt, 조절 범위 100–260pt |
| 작업표시줄 정렬 | 저장된 테마의 정렬, 테마도 없으면 Windows 11의 가운데 |
| 창 버튼 결합 | 안 함 |
| 같은 앱 창 인접 배치 | 끄기, 수동 순서와 독립 |
| 제목·최소화·숨김 표시 | 켜기 |
| 제목 글꼴 크기 | 12pt, 10–16pt |
| 넘침 처리 | 가로 스크롤, 더 보기 메뉴 선택 가능 |
| 표시할 창 | 모든 데스크톱, 현재 데스크톱만 선택 가능 |
| 투명도·유리 배경 | 50%, 켜기 |
| 앱 배지 표시 | 켜기 |
| 새 배지·개수 증가 강조 | 끄기, 배지 표시와 독립 |
| 시작 메뉴 스타일 | 저장값이 없거나 알 수 없으면 Windows 11 배치 |
| 시작 버튼 아이콘 | 기본 아이콘, 시스템 앱·Windows 로고·PNG 등으로 변경 가능 |
| 시작 메뉴 배율 | 100%, 조절 범위 70–150% |
| 시작 메뉴 글꼴·고정 열 | 13pt·5열, 조절 범위 10–18pt·3–6열 |
| 시작 메뉴 영역 | 고정·전체 앱 표시, 크기 잠금 끄기 |
| 최근 앱 표시 | 켜기 |
| Windows 11 최근 항목 | 앱과 파일, 다른 스타일은 최근 앱 표시 유지 |
| 자주 쓰는 앱 표시 | Windows 10에서 기존 최근 표시 설정을 최초 한 번 이관해 독립 저장 |
| 최근 표시 개수 | 5개, 조절 범위 1–10개 |
| 앱 사용 기록 수집 | 켜기, 최근 앱 표시와 독립 |

기본값과 새 설치 판정은 `AppSettingsStore`, 제목 폭은 `PanelGeometry` 기준.[^settings-store][^geometry]

## 일시 정지와 다시 시작

사이드바의 활성화를 끄면 작업표시줄·시작 메뉴·사용 기록 감시·전역 단축키를 중단.
설정 창은 유지하고, 권한이 유효하면 앱이 조정한 창을 복원하며 시스템 Dock 복원도 기다림.
정지 선택은 즉시 저장하므로 복원이 실패하거나 앱을 다시 실행해도 자동으로 켜지지 않음.[^settings-store][^system-settings][^status-menu]

다시 켜면 손쉬운 사용 권한을 확인하고 Dock 세션과 두 전역 단축키를 확보한 뒤 작업표시줄 시작.
Dock 재적용이나 단축키 등록에 실패하면 Dock 복원을 시도하고 오류와 정지 상태 유지.
변경 중에는 추가 활성화 요청과 설정 창의 편집을 막고, 종료 요청은 진행 중인 변경 완료를 기다림.[^system-settings][^status-menu]

정지 중에도 설정과 테마를 편집·저장 가능.
단축키는 입력을 검증해 저장하되 실제 등록은 다시 켤 때 수행.
테마 적용은 활성화 선택을 유지하지만 메뉴 막대 아이콘 표시는 프리셋 기본값인 켜기로 복원.
정지 중에는 초기 안내 다시 열기를 비활성화하고 Dock 변경 요청도 거부.
재개가 끝나면 아직 완료하지 않은 최초 안내를 다시 확인.[^settings-store][^system-settings]

## 테마 프리셋과 기본값 복원

설정 → 일반 → 기본 구성에서 추천 기본 설정·Windows 10·Windows 11 중 하나를 고른 뒤 구성 적용을 누르면 확인창 표시.
카드를 선택하는 동안에는 설정을 변경하지 않으며 확인창에서 주요 현재값과 적용 후 값을 비교.
취소하면 기존 설정 유지.
테마 기본값과 다른 설정이 있으면 사용자 설정으로 표시하고, 같은 테마를 다시 적용해 복원 가능.[^settings-store][^settings-ui]

| 설정 | 추천 | Windows 10 | Windows 11 |
|---|---|---|---|
| 높이·정렬 | 30pt·왼쪽 | 30pt·왼쪽 | 40pt·가운데 |
| 표시 화면 | 주 화면 | 모든 화면 | 모든 화면 |
| 창 미리보기 | 끄기 | 켜기 | 켜기 |
| 넘침 처리 | 더 보기 메뉴 | 가로 스크롤 | 더 보기 메뉴 |
| 고정 앱 열 | 5열 | 3열 | 5열 |
| 시작 아이콘 | 시스템 앱 런처, 없으면 앱 격자 | Windows 10 | Windows 11 |
| 자주 쓰는 앱 | 끄기 | 켜기 | 끄기 |

세 테마 모두 앱별 창 결합·현재 데스크톱 표시를 사용하고 창 제목·상태 표시는 끄기.
최대화 창 겹침 방지·전체 화면 전환 예측·배지·배지 강조는 켜고 일반 창 겹침 방지는 끄기.
작업표시줄은 항상 표시, 전역 단축키는 `⌥⇧⌘D`, 시작 메뉴 단축키는 설정 안 함으로 복원.
최근 표시는 켜고 개수는 5개로 복원하며 저장된 기록은 유지.
언어·사용 기록 수집 여부·고정 앱과 순서·로그인·업데이트·시스템 Dock의 설정과 복원 기록은 유지.
단축키 등록에 실패하면 오류를 표시하고 테마·저장값은 바꾸지 않음.[^settings-store][^system-settings]

새 설치에는 추천 테마를 적용하고 첫 안내에서 다른 테마를 선택 가능.
권한 안내나 앱 재실행으로 중단돼도 테마 선택 대기를 유지.
테마가 없는 기존 설치는 Windows 11 배치와 기존 미리보기·사용자 설정 유지.
설정창에서 프리셋을 적용하면 대기 중인 첫 테마 선택도 완료.[^settings-store]

정보 영역의 설정 초기화는 현재 테마를 적용한 뒤 시작 메뉴 고정 목록·순서를 현재 macOS Dock에서 다시 가져옴.
Dock 목록이 비어 있으면 고정 목록도 비우고, 읽지 못하면 기존 목록 유지.
테마 재적용만 할 때는 두 고정 목록과 순서를 보존하므로 두 명령의 범위를 구분.[^system-settings]

## 사용자 구성 저장·불러오기

일반 탭의 구성 파일 → 저장 / 불러오기로 JSON 파일 관리.
불러오기는 확인창에서 적용을 눌러야 실행.
구성 파일의 버전·값 범위·단축키·PNG를 먼저 검사하고 오류가 있으면 기존 설정 유지.
앱이 활성화된 상태에서는 두 단축키 등록에 성공한 뒤 나머지 값 적용.
등록 실패 시 이전 단축키 복원을 시도하며 저장값은 유지.
정지 중에는 OS 단축키 등록 없이 적용.
CLI·시작 시 자동 적용도 단축키의 형식과 저장 범위를 검증한 뒤 설정을 저장한다.
다른 앱의 단축키 점유 여부는 이 저장 단계에서 확인하지 않는다.
OS 등록은 앱 실행·재활성화 때 수행하며, 실패해도 저장한 선택을 유지하고 다음 실행 때 다시 등록을 시도한다.
시작 파일의 해시는 설정 저장 완료를 뜻하며 단축키 등록 성공을 뜻하지 않는다.

- 포함: 작업표시줄·시작 메뉴·화면 배치 설정, 언어 선택, 단축키, 시작 버튼 PNG, 고정 앱과 순서, 앱 사용 기록 수집 여부.
- 제외: 앱 활성화 상태, 실제 사용 기록, 접근 권한, 로그인 항목, macOS Dock 설정, 업데이트·진단 설정.
- 언어 변경은 다음 실행부터 적용.
  다른 Mac에 없는 고정 앱은 설치 후 표시된다.
  연결되지 않은 고정 디스플레이는 기존 규칙에 따라 주 화면을 임시로 사용한다.
- 파일 버전은 `1`. 키를 정렬한 JSON이며 PNG는 Base64로 저장한다.
  알 수 없는 버전·열거값과 범위 밖 숫자는 거부한다.
  최대 파일 크기는 8MiB다.
  PNG는 설정 창의 파일 선택과 같은 제한을 적용한다.
  원본은 5MiB 이하·각 변 8192픽셀 이하만 허용하고, 가져오기·자동 적용·내보내기 전에 비율을 유지하며 긴 변을 최대 256픽셀로 줄인다.[^configuration]

구현: [구성 형식](/App/Composition/TaskbarConfiguration.swift), [적용 조정자](/App/Composition/SettingsCoordinator.swift), [파일 선택 UI](/App/Scenes/ConfigurationFileControls.swift).

### 시작 시 구성 파일 자동 적용

`~/.config/taskbar/settings.json`에 구성 파일을 두면 다음 앱 실행 시 자동으로 읽는다.
별도의 가져오기 명령이나 설정 창 조작은 필요 없다.

- 파일을 처음 발견하거나 마지막 적용 이후 내용이 바뀌면 전체 구성을 적용한다.
  공백·줄바꿈 변경도 내용 변경에 포함한다.
- 파일이 같으면 건너뛴다.
  따라서 앱에서 변경한 설정은 다음 실행에도 유지된다.
- 적용은 언어와 설정 저장소 초기화 전에 수행한다.
  새 Mac에서도 초기 구성 선택이나 기본 고정 앱 추가가 가져온 값을 덮어쓰지 않는다.
  macOS 권한 승인은 별도다.
- 파일이 없거나 삭제되었으면 기존 설정으로 실행한다.
  같은 내용으로 다시 생성하면 재적용하지 않는다.
- 잘못된 JSON, 지원하지 않는 버전, 잘못된 값, 8MiB 초과 파일은 적용하지 않는다.
  기존 설정을 유지하고 설정 창에 오류를 표시한다.
  파일을 고치고 다시 실행하면 재시도한다.
- 일반 파일과 심볼릭 링크를 지원한다.
  앱은 원본을 읽기만 하며 적용한 내용의 SHA-256을 앱 환경설정에 저장한다.
  개발·배포 앱의 적용 이력은 서로 독립적이다.
- 실행 중에는 파일 변경을 감시하지 않는다.
  앱을 완전히 종료한 뒤 다시 실행해야 적용된다.
  같은 앱의 다른 인스턴스가 실행 중이거나 임시 설치 위치에서 실행하면 적용을 보류한다.
- Debug의 `--reset-taskbar-settings` 인수는 자동 구성 파일이 없고 첫 테마 선택이 끝난 경우에만 기본값을 복원한다.
  Xcode 실행 구성에 이 인수를 포함하며 오류가 있는 자동 구성 파일도 초기화에서 보호한다.

구현: [시작 시 구성 적용](/App/Composition/StartupConfiguration.swift), [앱 진입점](/App/Entry/TaskbarApp.swift). 검증: [자동 적용 테스트](/Tests/Unit/StartupConfigurationTests.swift).

### 터미널 사용

앱 실행 파일에 `config` 명령을 제공한다.
`export`와 `validate`는 앱이 실행 중이어도 사용할 수 있다.
`import`는 앱을 종료한 상태에서 사용한다.
실행 중이면 오류를 반환하며 설정을 쓰지 않는다.
실행 중에 적용하려면 설정 창의 불러오기를 사용한다.

```sh
taskbar_bin="/Applications/Taskbar.app/Contents/MacOS/Taskbar"
mkdir -p "$HOME/.config/taskbar"
"$taskbar_bin" config export "$HOME/.config/taskbar/settings.json"

# 다른 Mac에서는 이 경로에 같은 파일을 배치한 뒤 앱 실행
# 검증 명령은 선택 사항
"$taskbar_bin" config validate "$HOME/.config/taskbar/settings.json"
open /Applications/Taskbar.app
```

`config export` 또는 `config export -`는 JSON만 표준 출력으로 내보낸다.
오류는 표준 오류와 종료 코드 1로 반환한다.
잘못된 명령은 종료 코드 2를 사용한다.
개발 앱은 해당 앱 번들의 실행 파일 경로를 지정한다.
개발·배포 앱은 각자의 환경설정 도메인을 사용한다.
CLI는 앱 창, 권한 요청, 창 추적, Dock 변경을 시작하지 않는다.
[CLI 진입점](/App/Entry/ConfigurationCommand.swift)

chezmoi 등으로 위 경로의 파일을 배치해도 같은 규칙으로 자동 적용된다.
dotfiles 구성과 적용 스크립트는 별도로 관리한다.
임의 경로의 JSON을 즉시 가져오거나 같은 파일을 강제로 재적용하려면 앱을 종료한 뒤 `"$taskbar_bin" config import /path/to/settings.json`을 실행한다.

## 설정 창

사이드바는 구성(일반·작업표시줄·시작 메뉴·화면 및 창)과 시스템(Dock·정보) 두 묶음으로 여섯 영역을 표시.
머리말에는 영역 이름, 영역 설명을 여는 i 버튼, 현재 구성 이름을 표시.
항목 도움말은 항목 아래 설명으로 항상 표시.[^settings-ui]

| 영역 | 구성 |
|---|---|
| 일반 | 테마 프리셋, 언어, 화면 모양·유리, 로그인 시 실행, 메뉴 막대 아이콘, 구성 파일 |
| 작업표시줄 | 정렬·크기·투명도, 깨우기 지연·단축키, 창 버튼·제목·넘침, 미리보기, 배지·알림 강조 |
| 시작 메뉴 | 시작 아이콘, 단축키·크기·글자·열, 영역 크기, 표시 항목, 사용 기록·삭제 |
| 화면 및 창 | 표시 화면·작업 목록 범위, 최대화·일반 창 겹침 방지, 전체 화면 전환 예측 |
| Dock | Dock 숨기기 토글, Dock 위치, 최소화 효과·앱 아이콘으로 최소화, 시스템 Dock 설정 열기 |
| 정보 | 버전·업데이트, 진단 수집·공유·문제 목록, 설정 초기화, 개발 빌드의 디버그 명령 |

활성화 스위치는 사이드바 하단에 유지하며 정지·재개 중에는 설정 입력을 비활성화.
영역 선택은 실행 중에만 기억.
창을 닫으면 진단 보고서·창 제목 포함 선택·적용하지 않은 테마 선택을 폐기.[^settings-ui]
정보 영역의 베타 업데이트 받기는 기본 끄기이며 새 업데이트 확인부터 적용.
이미 찾거나 다운로드한 업데이트는 설치될 수 있고, 이 선택은 설정 초기화 뒤에도 유지.
업데이터가 없는 개발 빌드와 피드·공개키가 없는 배포 번들에서는 업데이트 항목 비활성화.
진단 수집 범위는 [진단과 로그](/docs/system/diagnostics.md), 업데이트 조건은 [외부 연동](/docs/system/integrations.md) 참조.

### 시작 아이콘

시작 메뉴 영역에서 시작 버튼 아이콘을 선택하면 즉시 적용·저장.
선택 목록에는 기본 아이콘, Windows 10·11 로고, 앱 격자, Apple 메뉴, 메뉴 아이콘을 표시.
Launchpad와 Applications 아이콘은 해당 시스템 앱이 설치된 경우에만 선택 목록에 표시.
다른 macOS에서 저장한 시스템 앱이 없으면 앱 격자로 표시하며 저장한 선택은 유지.

PNG 선택은 5MiB 이하·각 변 8192픽셀 이하의 PNG를 허용.
긴 변이 256픽셀을 넘으면 비율을 유지하며 축소한 복사본을 저장하므로 원본 파일을 옮기거나 삭제해도 사용 가능.
다른 아이콘으로 바꿔도 PNG는 보관하며 다시 선택 가능.
아이콘을 바꿔도 시작 버튼의 클릭 영역은 작업표시줄 높이 유지.
구현은 [아이콘 선택과 렌더링](/App/Scenes/StartButtonIcon.swift), [PNG 검증](/App/Composition/TaskbarConfiguration.swift), 검사는 [PNG와 저장값 검사](/Tests/Unit/TaskbarConfigurationTests.swift) 참조.[^settings-store][^settings-ui]

### 최근 앱과 사용 기록

시작 메뉴 영역에서 최근 표시, 표시 개수, 기록 수집을 변경.
최근 표시를 끄면 표시 개수 조절은 비활성화되지만 저장된 개수와 기록은 유지.
Windows 11 스타일은 최근 항목 종류를 앱과 파일·앱·최근 파일·다운로드 중 선택하며, 최근 표시를 끄면 이 선택도 비활성화.
파일 조회의 범위와 빈 결과 대체 순서는 [최근 파일](/docs/apps/start-menu.md#최근-파일) 참조.
기록을 꺼도 기존 최근 목록은 계속 볼 수 있고, 꺼져 있는 동안의 실행·전환은 저장하지 않음.
전체 기록 삭제는 확인창을 거쳐 최근·빈도 기록을 함께 제거.
고정 앱과 파일은 유지.
삭제는 기록 설정을 바꾸지 않으므로 기록이 켜져 있으면 이후 새 기록을 수집.
Windows 10 스타일은 자주 쓰는 앱을 최대 3개 표시하며 해당 표시 옵션을 켠 동안만 빈도를 집계.
다른 스타일은 최근 앱 표시를 사용.
모든 지원 macOS에서 같은 섹션 컨트롤 사용.[^settings-ui][^settings-store][^system-settings]

### 창 미리보기

옵션은 변경 즉시 저장하며 끄면 열린 미리보기 종료.
미리보기 배치는 가로 카드형과 단일 카드형 중 선택하며 기본값은 가로 카드형.
가로 카드형은 화면 폭에 맞춰 최대 3개 창을 표시하고, 단일 카드형은 한 번에 한 창을 표시.
배치 선택은 다음 실행과 JSON 구성 저장·불러오기에 유지.
배치 항목이 없는 이전 JSON 구성은 가로 카드형으로 적용.
macOS 14 이상에서 썸네일을 표시하려면 화면 기록 권한 필요.
권한은 별도의 허용 버튼에서만 요청.
macOS 12·13은 아이콘·제목·닫기 버튼 카드를 표시하며 옵션 설명에 이 제한 안내.
유리 배경과 macOS의 투명도 줄이기는 열린 미리보기에도 즉시 반영.
세부 동작은 [미리보기](/docs/taskbar/panels.md#창-미리보기), 요청 시점은 [화면 기록 권한](/docs/system/permissions.md#미리보기-화면-기록-권한) 참조.[^settings-ui][^settings-store]

### 설정 창의 수명

SettingsWindowController가 실행 중 영역 선택을 보유하며 최초 선택은 일반.
창은 기본 906×650pt, 최소 780×520pt이며 크기 조절 가능.
제목 막대 영역까지 콘텐츠를 표시하고 신호등 버튼은 사이드바 위쪽에 위치.
`TaskbarSettings` 이름으로 창 위치·크기를 저장하고 다음 실행에서 복원.[^settings-ui]

이미 열린 창은 기존 SwiftUI host를 유지하고 앞으로 표시하므로 편집 초안·스크롤 위치 보존.
영역을 바꾸면 스크롤 위치 초기화.
닫을 때 레이아웃 편집 종료, 진단 세션 close·제거, 초안 폐기, SwiftUI host 제거.
NSWindow와 선택 영역은 컨트롤러에 유지.[^settings-ui]

창 비활성화와 영역 변경에서도 진행 중 레이아웃 편집 종료.
비활성화 당시 단축키 기록 영역이 first responder이면 해제.[^settings-ui]

### 다시 표시할 위치

선호 화면은 마우스가 있는 화면, 기존 창의 화면, main 화면 순.
저장된 위치가 없는 최초 표시는 선호 화면의 visibleFrame 중앙에 배치.
다시 열 때 유지한 frame이 현재 화면에서 접근 가능한지 확인.[^settings-ui]

위치 복구 대상 화면은 창과 겹치는 면적이 가장 큰 화면 우선.
겹치는 화면이 없으면 선호 화면, 그마저 없으면 첫 화면 사용.
제목 막대가 화면과 겹친 너비가 0보다 크고 최소 `min(max(1pt, titlebarHeight), 16pt)` 높이가 보이며, 창이 어떤 화면과 겹치고 대상 화면에 들어가는 크기이면 위치 유지.
그 밖에는 창 크기를 visibleFrame 이내로 줄이고 위치를 해당 범위로 제한.
화면 목록이 비어 있으면 위치 복구 생략.[^settings-ui]

내용이 길어지면 창 내부에서 스크롤하며 창 높이를 자동 변경하지 않음.
화면 변경으로 이전 위치가 사라진 경우에도 다시 열 수 있도록 같은 복구 적용.
위치 판정 테스트는 유효 frame 유지·화면 밖 복귀·음수 좌표·큰 창 축소를 확인.[^setting-tests]

## 적용과 실패 처리

앱 내부 설정은 `AppSettingsStore`가 저장하고 화면에 변경을 알림.
메뉴와 설정 창은 같은 스토어와 `SettingsCoordinator` 사용.
`UserDefaults`의 키와 이전 저장값 해석은 [로컬 저장](/docs/system/storage.md) 참조.[^settings-store][^system-settings]

시스템 Dock·로그인 항목은 로컬 저장값만으로 현재 상태를 확정하지 않음.
- 상태 메뉴를 열면 저장된 표시 설정과 대기 중인 업데이트 상태로 메뉴 막대 아이콘 갱신.
- 일반 설정을 열면 로그인 항목 조회.
  임시 실행 위치를 제외하면 앱을 다시 활성화할 때도 조회.
- Dock 설정을 열거나 해당 화면에서 앱을 다시 활성화하면 Dock 자동 숨김과 최소화 설정 조회.
- 늦게 끝난 이전 조회는 더 최근의 변경을 덮어쓰지 않음.[^system-settings][^settings-ui][^status-menu]

Dock 적용은 쓰기 직전 상태 조회, 변경, 결과 재조회 순서.
여러 시스템 설정 쓰기는 하나의 트랜잭션이 아니므로 오류가 나도 일부 설정은 반영될 수 있음.
결과를 읽을 수 있으면 실제 읽은 값으로 화면 갱신.
결과를 읽지 못하면 성공 시 요청값, 실패 시 직전 상태 사용.[^system-settings]
시스템 Dock 쓰기가 불가능한 샌드박스 환경에서는 변경 요청을 거부하고 오류 반환.
Dock 설정 페이지를 여는 기능은 이 쓰기 제한과 별개.[^system-settings]

단축키 변경은 조합 검사, 시스템 등록, 저장 순서.
허용되지 않는 조합은 등록 전에 거부하며 등록 실패 시 저장값 유지.
기본값 복원도 기본 단축키 등록 성공 후 저장된 사용자 조합 제거.[^system-settings]

### 시스템 Dock 명령과 실제 상태

Dock 숨김의 기본값은 켜기이며, 기존 설치에도 저장된 선택이 없으면 적용.
끄기 선택은 별도로 저장해 다음 실행에도 유지.
기존의 유한 지연 요청은 숨김 켜기로, 항상 표시 요청은 끄기로 해석.
손쉬운 사용 권한이 있으면 시작 시 적용하고 권한 안내 중에는 기존 기록 복원만 수행.
첫 안내에서 Dock 숨김 제안을 해제하거나 건너뛰면 아직 적용하지 않은 기본 숨김 요청만 취소.
이미 적용한 명시적 요청과 기존 설치의 선택은 유지.[^settings-store][^system-settings]

| 요청 | `com.apple.dock` 쓰기 |
|---|---|
| Dock 숨기기 끄기 | 저장한 자동 숨김·지연·위치·크기·확대 설정 복원. 앱 밖에서 바꾼 값은 유지 |
| Dock 숨기기 켜기 | `autohide=true`, `autohide-delay=999.0`, `orientation="bottom"`, `tilesize=1`, `magnification=false` |
| Dock 위치 선택 | `orientation="left"`, `"bottom"` 또는 `"right"` |
| 최소화 효과 선택 | `mineffect="genie"` 또는 `"scale"` |
| 앱 아이콘으로 최소화 설정 | `minimize-to-application=true` 또는 `false` |

Dock 숨기기를 끄면 위치를 왼쪽·아래·오른쪽으로 선택해 Taskbar와 함께 사용 가능.
선택한 위치는 종료 후에도 유지하며, 이후 숨기기를 켰다가 끄면 해당 위치로 복원.
이전 숨김 적용이 실패해 위치 복원 기록이 남아 있으면 그 위치만 먼저 복원·정리한 뒤 새 위치를 적용하며, 다른 설정의 복원 기록은 유지.
숨기기가 켜져 있거나 위치를 읽지 못하면 위치 변경을 차단.

Dock 영역에서 최소화 효과와 앱 아이콘으로 최소화 여부를 변경.
탭 진입·앱 활성 복귀·적용 완료 때 시스템 값을 다시 읽고, 적용 실패 시에도 실제 읽은 값을 표시.
읽기에 실패하면 값을 추정해 편집하지 않고 안내 표시.
키가 없으면 요술 램프 효과와 앱 아이콘 최소화 끄기로 표시하며, 알 수 없는 효과값은 요술 램프로 표시.
이 두 설정은 자동 숨김 복원 대상이 아니므로 일시 정지·종료 후에도 유지.
정지·활성화 전환·적용 중에는 해당 컨트롤 편집을 차단.[^settings-ui][^system-settings]

쓰기 명령은 `/usr/bin/defaults`를 실행 파일과 인자 배열로 호출.
순서는 autohide, delay, 완전 숨김용 위치·크기·확대, mineffect, minimize-to-application 중 선택된 항목 순.
선택 항목이 있으면 끝에 `/usr/bin/killall Dock` 한 번 실행.
첫 명령 실패에서 중단.
자동 숨김 관련 원래 값과 적용 중인 값을 먼저 저널에 저장하므로 부분 실패도 이후 종료·시작 시 복원 대상으로 남음.
프로세스 시작 오류 또는 0이 아닌 종료 코드는 사용자 오류로 반환.[^system-settings]

| 시스템 읽기 조건 | 해석 |
|---|---|
| 샌드박스이거나 CFPreferences 동기화 실패 | 상태 읽기 불가 |
| `autohide` 누락 | 끄기 |
| `autohide`가 실제 CFBoolean이 아님 | 상태 읽기 불가 |
| 끄기, delay 누락·잘못된 타입 | 끄기 상태는 유지 |
| 켜기, delay 누락 | 시스템 기본값 0.5초로 로컬 표시 |
| 켜기, delay 잘못된 타입·비유한 값 | 상태 읽기 불가 |
| 켜기, delay 유한 음수·0 | 0.1초로 표시 |
| 켜기, 그 밖의 유한 delay | 앱의 지연 범위·간격으로 정규화 |

읽기·쓰기·복원은 하나의 직렬 백그라운드 큐에서 수행.
상태 읽기는 먼저 `CFPreferencesAppSynchronize` 호출.
화면 갱신을 위한 읽기 자체는 Dock 재시작을 하지 않음.[^system-settings]

| 쓰기 결과 | 읽기 결과 | 로컬 delay |
|---|---|---|
| 성공 | 읽기 가능 | 실제 시스템 상태의 정규화 값 |
| 성공 | 읽기 불가 | 요청값 |
| 실패 | 읽기 가능 | 부분 성공을 포함한 실제 상태 |
| 실패 | 읽기 불가 | 쓰기 직전 로컬값 |

최소화 옵션만 선택한 요청은 autohide 조회와 delay 캐시 변경 모두 생략.
Dock 쓰기 중에는 상태 갱신 조회를 시작하지 않으며 이미 시작된 이전 세대 결과도 폐기.
동시 적용 요청은 제출 순서대로 읽기·쓰기·재조회 완료.
일시 정지·활성화 전환 중 메뉴의 Dock 편집은 비활성화.
복원이 끝난 뒤에는 읽기 전용 조회로 복원 결과와 외부 변경을 표시.
Dock 설정 열기는 deep link 우선, 실패 시 `/System/Library/PreferencePanes/Dock.prefPane` 열기 시도.[^system-settings]

### Dock 세션과 복원

- 정상 설치본은 이전 인스턴스 종료를 기다린 뒤 저장된 복원 저널 처리.
  최대 5초 안에 종료되지 않으면 새 쓰기를 중단.
- 복원 성공 후 저장된 명시적 지연 요청을 재적용.
  최초 권한 안내 중에는 복원만 수행하며 기존 표시용 delay를 재적용 요청으로 취급하지 않음.
- 종료는 이미 제출한 쓰기 완료 후 복원.
  그 뒤의 새 적용 요청은 거부하며 중복 종료 요청은 같은 작업 공유.
- 저널은 자동 숨김·지연·완전 숨김용 위치·크기·확대의 원래 plist 타입과 키 부재를 보존.
  현재 값이 앱의 적용값 또는 적용 중 목표값일 때만 복원.
- 사용자가 외부에서 바꾼 키는 유지하고 재적용 요청 해제.
  이후 다시 명시적으로 적용하면 그 외부 값을 새 복원 기준으로 사용.
- 완전 숨김에서 유한 지연·항상 표시로 바꾸면 소유 중인 위치·크기·확대만 먼저 복원.
  최소화 효과·앱 아이콘 최소화 선택은 세션 종료 복원 대상이 아님.
- 복원 쓰기나 Dock 재시작 실패는 저널을 남겨 다음 실행에서 재시도.
  시스템 I/O 실패를 성공으로 처리하지 않음.[^system-settings]

## 언어와 단축키

언어를 고르기 전에는 macOS가 선택한 지원 언어 사용.
설정 선택 표시도 앱 영구 도메인만 읽어 명시적 선택을 판별하며, 값이 없으면 실제 번들 언어 사용.
명시적 선택은 앱의 `AppleLanguages`에 단일 언어 ID 배열로 저장하며 다음 실행부터 적용.
현재 표시된 언어를 다시 골라도 명시적 선택값 저장.
실행 중인 언어와 다른 언어를 고르면 언어 행에 재실행 안내와 재실행 버튼 표시.
현재 언어 선택 화면에는 시스템 따르기로 되돌리는 별도 항목 없음.[^language][^settings-ui]

언어 안내에서 재실행을 선택하면 도우미 프로세스를 시작한 뒤 현재 앱의 정상 종료 요청.
도우미는 기존 PID가 사라질 때까지 기다려 창·Dock 복원이 끝난 뒤 같은 번들 URL을 `/usr/bin/open`으로 실행.
번들 경로와 PID는 셸 명령 문자열에 삽입하지 않고 별도 인자로 전달.
도우미를 시작하지 못하면 오류를 표시하고 현재 앱 유지.
도우미 시작 자체가 후속 앱 실행의 성공 증명은 아님.[^settings-ui]
언어 메뉴는 영어·한국어·일본어 순서로 제공.
`en-US`, `ko_KR`, `ja-JP` 등 지역 코드도 해당 언어로 해석.
앱의 영구 도메인에 저장된 첫 언어가 지원 대상이 아니면, 앱 시작 시 `AppleLanguages`를 `["en"]`으로 변경.
언어 설정이 없거나 빈 배열이면 새 값을 쓰지 않고 시스템 선택을 유지.[^language]

작업표시줄의 항상 표시·숨김 전환 기본 단축키는 `⌥⇧⌘D`.
작업표시줄 영역에서 변경 가능하며 새 조합 등록 실패 시 저장값 유지와 이전 조합 재등록 시도.[^settings-store][^system-settings]
시작 메뉴 단축키는 시작 메뉴 영역에서 지정하며 기본값은 미설정.
두 동작에 같은 조합을 지정할 수 없고, 시작 메뉴 단축키를 해제하면 등록과 저장값 제거.
기록 중에는 두 전역 단축키를 잠시 해제하고 종료 시 복원 시도.
이전 조합의 재등록 성공까지 보장하지 않음.
등록 세대·반복 입력·조합 검증은 [입력과 초기 안내](/docs/system/input.md) 참조.
시스템 Dock의 `⌥⌘D`는 macOS 단축키.[^status-menu]

## 로그인

macOS 13 이상은 `SMAppService.mainApp`, macOS 12는 로그인 항목 목록 사용.
승인 대기 상태에서는 일반 영역에 상태와 로그인 항목 설정 입구 표시.
등록 대상은 현재 실행 중인 앱 번들.[^system-settings]

| 조회 상태 | 메뉴 상태 | 선택 시 요청 |
|---|---|---|
| `unsupported` | 비활성, 체크 해제 | 없음 |
| `off` | 활성, 체크 해제 | 등록 |
| `on` | 활성, 체크 표시 | 해제 |
| `requiresApproval` | 활성, 체크 해제, 설정 열기 표시 | 등록 재요청 |

macOS 13 이상 상태 enabled는 on, requiresApproval은 승인 대기.
notRegistered·notFound·알 수 없는 새 상태는 off로 해석.
등록 호출 성공 직후 on으로 낙관 표시하더라도 비동기 재조회 결과가 승인 대기로 바꿀 수 있음.[^system-settings]

macOS 12는 URL 표준화·심볼릭 링크 해석·후행 슬래시 제거 후 현재 앱 경로와 비교.
이미 등록되어 있으면 추가하지 않으며 해제 시 일치하는 항목 모두 제거.
목록을 열 수 없으면 unsupported, 삽입·삭제 실패면 writeFailed 반환.
목록 항목 해석 중 사용자 상호작용과 볼륨 마운트는 요청하지 않음.[^system-settings]

로그인 상태 초기 화면은 `launchAtLogin` 저장값에서 on/off를 생성.
시스템 재조회 결과는 표시 상태를 바꾸며 저장된 Bool을 직접 갱신하지 않음.
등록·해제 쓰기에 성공했을 때만 로컬 Bool과 낙관 상태 갱신.
실패 시 저장값 유지, 오류 반환, 실제 상태 재조회 예약.
각 조회·쓰기마다 세대 번호를 올리며 취소·이전 세대 조회는 무시.[^system-settings]

## 구성 요소와 테스트 계약

| 구성 요소 | 책임 | 관련 테스트의 확인 항목 |
|---|---|---|
| `AppSettingsStore` | 앱 설정 저장·기본값·이전 값 해석 | 잘못된 제목 폭 보정, 새 설치 숨김 기본값, 기존 사용자의 창 조정 선택 보존 |
| `SettingsCoordinator` | 시스템 설정 적용과 비동기 결과 조정 | 로그인 쓰기 실패 시 저장값 유지, Dock 부분 실패 결과 재조회, 이전 조회 무효화 |
| `TaskbarConfiguration`·`StartupConfiguration` | 전체 검증·PNG 정규화·변경된 시작 파일 적용 | JSON 왕복, 잘못된 입력의 부분 적용 방지, 해시 유지, 심볼릭 링크, 기존 설정 보존 |
| `LaunchAtLoginService` | OS별 로그인 항목 연결 | 현재 앱 경로 일치, 중복 등록 방지, 같은 앱의 중복 항목 해제 |
| `SettingsCoordinator.applyEdgeToggleShortcut` | 단축키 검증·등록·저장 | 거부된 조합은 등록하지 않음, 실행 중에는 등록 성공 후 저장, 정지 중에는 검증 후 등록 없이 저장, 복원 시 사용자 키 제거 |

테스트는 주입한 서비스와 별도 `UserDefaults`로 위 계약 확인.[^setting-tests]
실제 시스템 권한·단축키 충돌·Dock 재시작 확인 범위는 [개발 검증](/docs/development/verification.md) 참조.

[^settings-store]: [테마 기본값](/App/Composition/TaskbarTheme.swift), [AppSettingsStore](/App/Composition/AppSettingsStore.swift).
[^settings-ui]: [SettingsWindowView](/App/Scenes/SettingsWindowView.swift), [일반](/App/Scenes/GeneralSettingsView.swift), [작업표시줄](/App/Scenes/TaskbarSettingsView.swift), [시작 메뉴](/App/Scenes/StartMenuSettingsView.swift), [화면 및 창](/App/Scenes/DisplaySettingsView.swift), [Dock](/App/Scenes/DockSettingsView.swift), [정보](/App/Scenes/InformationSettingsView.swift), [SettingsTab](/App/Scenes/SettingsTab.swift), [SettingsWindowController](/App/Entry/SettingsWindowController.swift), [AccessoryWindowPresentation](/Core/Support/AccessoryWindowPresentation.swift).
[^status-menu]: [StatusMenuController](/App/Entry/StatusMenuController.swift).
[^system-settings]: [SettingsCoordinator](/App/Composition/SettingsCoordinator.swift), [LaunchAtLoginService](/App/Composition/LaunchAtLoginService.swift), [NativeDockPreferencesService](/App/Composition/NativeDockPreferencesService.swift), [LegacyLoginItemBackend](/App/Composition/LegacyLoginItemBackend.swift), [AutoHideToggleMenuModel](/App/Composition/AutoHideToggleMenuModel.swift).
[^language]: [AppLanguageOption](/Core/Support/AppLanguageOption.swift).
[^geometry]: [PanelGeometry](/App/Composition/PanelGeometry.swift).
[^setting-tests]: [AppSettingsStoreTests](/Tests/Unit/AppSettingsStoreTests.swift), [SettingsCoordinatorTests](/Tests/Unit/SettingsCoordinatorTests.swift), [Dock 명령 검사](/Tests/Unit/AppSettingsStoreTests+NativeDock.swift), [Dock 동기화 검사](/Tests/Unit/SettingsCoordinatorTests+NativeDock.swift), [NativeDockRestoreTests](/Tests/Unit/NativeDockRestoreTests.swift), [LaunchAtLoginServiceTests](/Tests/Unit/LaunchAtLoginServiceTests.swift), [AccessoryWindowPresentationTests](/Tests/Unit/AccessoryWindowPresentationTests.swift).
[^configuration]: [구성 검사](/Tests/Unit/TaskbarConfigurationTests.swift), [시작 파일 검사](/Tests/Unit/StartupConfigurationTests.swift).
