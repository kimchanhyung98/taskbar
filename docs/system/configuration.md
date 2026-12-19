---
type: Reference
title: 사용자 구성 파일
description: 설정 창과 CLI의 JSON 저장·검사·불러오기, 시작 시 자동 적용 조건과 오류 처리.
tags: [settings, configuration, cli]
sources:
  - id: configuration
    resource: taskbar 저장소의 App/Composition/TaskbarConfiguration.swift, SettingsCoordinator.swift 및 App/Scenes/ConfigurationFileControls.swift
    title: 구성 형식과 실행 중 적용
  - id: startup
    resource: taskbar 저장소의 App/Composition/StartupConfiguration.swift 및 App/Entry/TaskbarApp.swift
    title: 앱 시작 시 적용 순서
  - id: cli
    resource: taskbar 저장소의 App/Entry/ConfigurationCommand.swift, App/Composition/KeptAppStore.swift 및 DrawerStore.swift
    title: 구성 명령과 고정 목록 이전
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/TaskbarConfigurationTests.swift, StartupConfigurationTests.swift, AppSettingsStoreTests.swift 및 SettingsCoordinatorTests.swift
    title: 형식·설정 이전·자동 적용 검사
---

# 사용자 구성 파일

[설정](/docs/system/settings.md) → 일반 → 구성 파일에서 JSON 저장·불러오기 지원.[^configuration]
불러오기는 확인창에서 적용을 눌러야 실행.
구성 파일의 버전·값 범위·단축키·PNG를 먼저 검사하고 오류가 있으면 기존 설정 유지.
Taskbar가 활성화된 상태에서는 기존 시작 메뉴 단축키를 해제한 뒤 작업표시줄 단축키와 파일에 지정한 시작 메뉴 단축키를 차례로 등록.
등록이 끝나면 나머지 값 적용.
등록 실패 시 이전 단축키 복원을 시도하며 저장값은 유지.
정지 중에는 OS 단축키 등록 없이 적용.
CLI·시작 시 자동 적용도 단축키의 형식과 저장 범위를 검증한 뒤 설정을 저장한다.
다른 앱의 단축키 점유 여부는 이 저장 단계에서 확인하지 않는다.
OS 등록은 앱 실행·재활성화 때 수행하며, 실패해도 저장한 선택을 유지하고 다음 실행 때 다시 등록을 시도한다.
시작 파일의 적용 이력에는 설정 저장을 마친 시점의 해시만 기록.[^startup]
단축키 등록 결과는 이 기록에 포함하지 않음.

## 파일 형식과 적용 범위

| 구분 | 항목 |
|---|---|
| 포함 | 작업표시줄·시작 메뉴·화면 배치 설정, 언어 선택, 단축키, 시작 버튼 PNG, 고정 앱과 순서, 앱 사용 기록 수집 여부 |
| 제외 | 앱 활성화 상태, 실제 사용 기록, 접근 권한, 로그인 항목, macOS Dock 설정, 업데이트·진단 설정 |

- 언어 변경은 다음 실행부터 적용.
  대상 Mac에 없는 시작 메뉴 고정 앱도 목록에 남으며 설치 후 실행 가능.
  연결되지 않은 고정 디스플레이는 기존 규칙에 따라 주 화면을 임시로 사용한다.
- 파일 버전은 `1`.
  `preferences`에 `frontClickMinimizes`, `wheelSpeed`, `pinnedAppOrderLocked`가 빠진 이전 파일은 각 누락 항목에 `true`, `normal`, `false`를 적용한다.
  키를 정렬한 JSON이며 PNG는 Base64로 저장한다.
  `preferences.startIcon`의 `startMenu`는 새 기본 아이콘, `default`는 기존 Taskbar 로고, `apps`는 macOS의 Applications 시스템 앱 아이콘을 가리킨다.
  해당 시스템 앱이 없으면 저장한 선택은 유지하고 앱 격자를 표시한다.
  `startMenu`를 지원하지 않는 이전 버전으로 설정을 옮길 때는 이전 버전에도 있는 아이콘을 선택한 뒤 내보낸다.
  알 수 없는 버전·열거값과 범위 밖 숫자는 거부한다.
  최대 파일 크기는 8MiB다.
  시작 메뉴와 작업표시줄은 각각 최대 200개까지 고정할 수 있다.
  어느 한쪽이라도 200개를 초과한 JSON 파일은 전체를 적용하지 않는다.
  앱이 저장된 고정 목록을 불러올 때 빈 값과 중복을 제거하며 작업표시줄은 ID 양끝의 공백도 먼저 제거한다.
  정리 후 200개를 넘거나 공백이 남은 ID 또는 255자를 넘는 ID가 있으면 해당 목록을 한 번만 백업하고 유효한 앱을 표시 순서대로 최대 200개 복원한다.
  시작 메뉴는 `drawerBundleIDs.before200Limit`, 작업표시줄은 `keptAppBundleIDsV3.before200Limit`에 백업한다.
  `config export`는 임시 사본에만 같은 규칙을 적용하므로 앱 환경설정에 백업을 남기지 않는다.
  가져오기·자동 적용·내보내기에는 [시작 아이콘](/docs/system/settings.md#시작-아이콘)과 같은 PNG 제한과 축소 규칙을 적용한다.
  파일에 PNG가 없으면 불러올 때 기존에 저장한 이미지도 제거한다.[^configuration]

## 시작 시 구성 파일 자동 적용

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
  기존 설정을 유지하고 설정 창을 처음 표시할 때 오류를 한 번 안내한다.
  파일을 고치고 다시 실행하면 재시도한다.
- 일반 파일과 심볼릭 링크를 지원한다.
  앱은 원본을 읽기만 하며 적용한 내용의 SHA-256을 앱 환경설정에 저장한다.
  개발·배포 앱의 적용 이력은 서로 독립적이다.
- 실행 중에는 파일 변경을 감시하지 않는다.
  앱을 완전히 종료한 뒤 다시 실행해야 적용된다.
  같은 앱의 다른 인스턴스가 실행 중이거나 임시 설치 위치에서 실행하면 적용을 보류한다.
- Debug의 `--reset-taskbar-settings` 인수는 자동 구성 파일이 없고 첫 테마 선택이 끝난 경우에만 기본값을 복원한다.
  Xcode 실행 구성에 이 인수를 포함하며 오류가 있는 자동 구성 파일도 초기화에서 보호한다.

적용 이력은 [로컬 저장과 복원](/docs/system/storage.md#구성-파일-적용-이력) 참조.[^startup]

## 터미널 사용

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
내보내기는 원본 설정을 메모리에 복사해 작업표시줄 고정 목록을 먼저 복원한 뒤 시작 메뉴 즐겨찾기를 이전한다.
이 과정에서 임시 환경설정 파일을 만들지 않는다.
이전 즐겨찾기를 작업표시줄에 중복으로 고정하거나 원본 설정을 변경하지 않는다.[^cli][^tests]
파일 처리·검증 오류는 표준 오류와 종료 코드 1로 반환한다.
잘못된 명령은 종료 코드 2를 사용한다.
개발 앱은 해당 앱 번들의 실행 파일 경로를 지정한다.
개발·배포 앱은 각자의 환경설정 도메인을 사용한다.
CLI는 앱 창, 권한 요청, 창 추적, Dock 변경을 시작하지 않는다.[^cli]

chezmoi 등으로 위 경로의 파일을 배치해도 같은 규칙으로 자동 적용된다.
dotfiles 구성과 적용 스크립트는 별도로 관리한다.
임의 경로의 JSON을 즉시 가져오거나 같은 파일을 강제로 재적용하려면 앱을 종료한 뒤 `"$taskbar_bin" config import /path/to/settings.json`을 실행한다.
`config import`는 자동 구성 파일의 적용 이력을 변경하지 않는다.
다음 실행 때 `~/.config/taskbar/settings.json`을 처음 발견하거나 마지막 자동 적용 이후 내용이 바뀌었으면 이 파일의 설정이 가져온 설정을 덮어쓸 수 있다.
가져온 설정을 유지하려면 앱을 실행하기 전에 자동 구성 파일을 다른 경로로 옮긴다.[^cli][^startup]

[^configuration]: [구성 형식](/App/Composition/TaskbarConfiguration.swift), [적용 조정](/App/Composition/SettingsCoordinator.swift), [파일 선택 화면](/App/Scenes/ConfigurationFileControls.swift).
[^startup]: [시작 시 구성 적용](/App/Composition/StartupConfiguration.swift), [앱 진입점](/App/Entry/TaskbarApp.swift).
[^cli]: [CLI 진입점](/App/Entry/ConfigurationCommand.swift), [작업표시줄 고정](/App/Composition/KeptAppStore.swift), [시작 메뉴 고정](/App/Composition/DrawerStore.swift).
[^tests]: [구성 검사](/Tests/Unit/TaskbarConfigurationTests.swift), [시작 파일 검사](/Tests/Unit/StartupConfigurationTests.swift), [내보내기 검사](/Tests/Unit/AppSettingsStoreTests.swift), [적용 검사](/Tests/Unit/SettingsCoordinatorTests.swift).
