---
type: Reference
title: 주요 사용 흐름
description: 시작·창 전환·앱 배치·문서 접근·화면 전환·설정·권한 복구·종료의 사용자 흐름과 분기 조건.
tags: [product, flows]
sources:
  - id: startup
    resource: taskbar 저장소의 App/Entry/TaskbarApp.swift, AppDelegate.swift, App/Composition/StartupConfiguration.swift, Core/Support/InstallLineage.swift 및 Platform/Permissions/PermissionRecoveryMachine.swift
    title: 설치·권한별 시작 흐름
  - id: clicks
    resource: taskbar 저장소의 Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift, App/Scenes/ChipView.swift, LauncherChip.swift, AppMenuFragments.swift 및 WindowTitleTooltip.swift
    title: 창 카드와 실행 아이콘의 클릭
  - id: welcome
    resource: taskbar 저장소의 Core/Support/WelcomeGuideDecision.swift 및 WelcomeGuideSelection.swift
    title: Dock 권장 설정 안내의 표시와 적용 조건
  - id: launch
    resource: taskbar 저장소의 App/Composition/AppComposition.swift 및 Core/Support/LaunchGateDecision.swift
    title: 앱 실행 요청과 중복·시간 초과 처리
  - id: membership
    resource: taskbar 저장소의 App/Composition/KeptAppStore.swift 및 DrawerStore.swift
    title: 앱 정리의 상태 변경
  - id: files
    resource: taskbar 저장소의 App/Scenes/LauncherMembershipItem.swift 및 App/Composition/DragController.swift
    title: 고정 명령과 내부 드래그
  - id: displays
    resource: taskbar 저장소의 Core/Support/TaskbarScreenPlacement.swift, StripDisplayFilter.swift, App/Scenes/DisplaySettingsView.swift 및 DockStripView+Projection.swift
    title: 화면 선택과 표시 범위
  - id: settings
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift, LaunchAtLoginService.swift, App/Entry/StatusMenuController.swift, App/Scenes/SettingsWindowView.swift 및 TaskbarSettingsView.swift
    title: 설정 적용과 오류 전달
  - id: diagnostics
    resource: taskbar 저장소의 App/Scenes/SettingsTab.swift, InformationSettingsView.swift 및 App/Composition/DiagnosticSnapshotCollector.swift
    title: 로컬 진단 수집과 복사
  - id: visibility
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Visibility.swift 및 PanelCoordinator+Fullscreen.swift
    title: 화면 하단 호출과 전체 화면 대응
  - id: integrations
    resource: taskbar 저장소의 App/Composition/SparkleUpdateService.swift 및 Resources/Info.plist
    title: 업데이트 실행 조건
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/WelcomeGuideDecisionTests.swift, LaunchGateDecisionTests.swift, StartMenuInteractionTests.swift, StripDisplayFilterTests.swift, SettingsCoordinatorTests.swift 및 SettingsCoordinatorTests+NativeDock.swift
    title: 사용자 흐름의 분기·상태·실패 계약 테스트
---

# 주요 사용 흐름

현재 구현의 사용자 동작을 도메인 사이의 연결 관점에서 설명.
시작 버튼·전체 폭 배치 등 제품 목표의 구현 여부는 [제품 범위](/docs/product/overview.md) 참조.
현재 체크아웃을 실행하려면 [개발과 검증](/docs/development/verification.md)의 실행 제한부터 확인.

## 첫 시작

```mermaid
flowchart TD
    Start[앱 시작] --> Location{임시 실행 위치인가}
    Location -->|예| Relocate[Applications로 이동 안내]
    Location -->|아니요| Permission{손쉬운 사용 허용 여부}
    Permission -->|없음| Guide[권한 안내와 확인 대기]
    Guide -->|허용| Enabled{저장된 활성화 선택}
    Permission -->|있음| Enabled
    Enabled -->|켜기| Runtime[창 추적과 작업표시줄 시작]
    Enabled -->|끄기| Paused[설정 접근을 유지하고 일시 정지]
```

정상 위치의 앱은 권한 안내 중에도 메뉴·단축키·업데이트 서비스의 시작 경로 존재.
권한 부여 전 모든 서비스가 정지해 있다고 해석하지 않음.[^startup]
읽기 전용 볼륨·App Translocation의 임시 복사본은 이동 안내만 표시.[^startup]
임시 복사본은 기존 인스턴스 종료·단축키 등록·업데이트 시작·권한 요청·권한 폴링을 수행하지 않음.[^startup]
정상 위치에서 처음 권한을 부여하면 현재 프로세스에서 저장된 활성화 선택에 따라 작업표시줄 시작 또는 정지 유지.[^startup]

앱 진입점에서 `~/.config/taskbar/settings.json`의 변경 여부와 적용 조건을 먼저 확인.
자동 구성 적용 후 앱의 영구 설정 도메인이 없거나 비어 있을 때만 신규 설치 기본값 적용.[^startup]
이 시점에 추천 테마와 최대화 창 겹침 방지를 적용하고 최초 테마 선택·Dock 숨김을 예약.
시스템 앱 실행기의 기본 고정은 해당 앱이 설치된 경우에만 적용.[^startup]
초기값과 기존 설치의 차이는 [설정](/docs/system/settings.md) 참조.

### 첫 테마 선택과 시스템 Dock 권장 설정 안내

작업표시줄 실행과 Dock 세션 준비가 끝나면 최초 안내의 필요 여부 판정.
새 설치에서는 추천·Windows 10·Windows 11 중 선택하며 추천이 미리 선택된 상태.
Windows 테마 적용은 확인창을 거치고 취소하면 변경하지 않음.
권한 안내나 앱 재실행으로 중단돼도 테마 선택 대기는 유지.
Dock 안내가 필요하지 않거나 상태를 읽지 못해도 첫 테마 선택은 표시.[^startup]

다음 표는 같은 창에 Dock 권장 옵션을 표시할지 결정하는 조건.[^welcome]

| 조건 | 결과 |
|---|---|
| 이미 안내를 확인함 | 재표시하지 않음 |
| 시스템 Dock 설정 쓰기 불가 | 안내 생략 후 확인 완료로 저장 |
| Dock 자동 숨김 상태 조회 실패 | 이번 표시만 생략하고 확인 완료는 저장하지 않음 |
| Dock 자동 숨김이 이미 켜짐 | 안내 생략 후 확인 완료로 저장 |
| 미확인·쓰기 가능·Dock 자동 숨김 꺼짐 | 권장 설정 안내 표시 |

위 분기는 `WelcomeGuideDecision`의 순서대로 적용.[^welcome]
선택 항목은 Dock 숨김·축소 효과·앱 아이콘으로 최소화의 세 가지.[^welcome]
적용 시 선택한 항목만 한 번의 Dock 설정 쓰기 경로에 전달.[^startup]
테마 선택 또는 창 닫기로 첫 테마 선택은 완료.
Dock을 읽지 못한 경우에는 Dock 안내 확인 완료를 저장하지 않고 다음 실행에서 다시 확인.
Dock 제안을 거절하면 아직 적용하지 않은 최초 숨김 예약만 취소.[^startup]
적용 오류가 나면 경고 표시하며, 이미 저장한 확인 완료 표시는 유지.[^startup]
설정을 바꾸려면 이후 시스템 Dock 설정 진입점 사용.

## 원하는 창으로 돌아가기

작업표시줄에서 대상 창 카드를 선택하면 현재 상태에 따라 한 가지 동작 결정.[^clicks]

| 선택 시점의 조건 | 동작 |
|---|---|
| 실제 창이 활성 상태이고 앱·포커스 창이 전면이며 가리지 않음 | 해당 창 최소화 |
| 같은 앱의 다른 창 활성화가 아직 진행 중 | 오래된 활성 표시만으로 최소화하지 않고 대상 창 활성화 |
| 실제 창이 비활성·최소화·숨김 상태이거나 앱이 전면이 아님 | 대상 창 활성화·복원 요청 |
| 앱 단위 대체 항목 | 앱 전면 여부와 관계없이 앱 활성화 |

작업표시줄 설정에서 `전면 창의 버튼을 클릭하면 최소화`를 끄면 첫 행의 조건에서도 최소화 대신 활성화.
기본값은 켜기이며 고정 아이콘의 전면 창 클릭에도 같은 선택 적용.[^clicks]
앱 전면 여부는 클릭 시점에 다시 조회.
활성 창은 실제 포커스와 다른 창의 가림도 비동기로 확인.
조회 중 같은 창을 다시 누르거나 전면 상태를 확인하지 못하면 최소화 대신 활성화.[^clicks]
실제 창의 상태 판단에는 직전 활성화·최소화·숨김 요청의 예상 상태 반영.[^clicks]
위 판정은 동작 요청 선택이며 OS 작업 성공의 보장은 아님.[^launch]

같은 앱에 여러 창이 있으면 결합한 버튼에서 창 선택.
결합을 끄면 각 창 카드에서 바로 전환.
네이티브 탭 그룹은 카드 하나로 묶일 수 있으므로 카드 수와 탭 수는 다를 수 있음.
표시 단위와 상세 클릭 규칙은 [작업표시줄 표시](/docs/taskbar/overview.md) 및 [작업 실행](/docs/taskbar/interaction.md) 참조.

### 창 메뉴와 앱 실행 아이콘

Safari·Google Chrome·Firefox는 고정 아이콘·작업 카드에서 새 탭·새 비공개 창 명령 제공.
실제 창 하나를 나타내는 버튼의 오른쪽 클릭 메뉴에서 새 창·최소화/복원·앱 숨기기/표시·창 닫기 요청.
여러 작업을 결합한 버튼에서는 창 닫기 하위 메뉴에서 대상을 선택.
선택한 카드의 대표 창이 여전히 일치할 때만 해당 카드의 현재 `memberWindowIDs`에 닫기 요청 전달.[^clicks]
Finder에는 앱 종료 명령을 표시하지 않으며 여러 작업을 결합한 버튼에서는 모든 작업의 PID가 같을 때만 앱 종료 제공.[^clicks]
앱 단위 항목에는 실제 창이 있을 때 창 목록 제공.[^clicks]
창 목록에서 선택한 행은 해당 대표 창의 활성화 요청으로 연결.[^clicks]

시작 메뉴 앱 선택은 선택 경로의 실행 프로세스와 창을 열며 전면 앱을 숨기지 않음.
숨긴 앱·창 없는 앱은 숨김 해제·다시 열기, 미실행 앱은 해당 설치 경로 실행 요청.
수락 시 메뉴를 닫고 거부 시 유지.
[시작 메뉴](/docs/apps/start-menu.md)의 경로·PID 선택 계약 적용.

실행 아이콘의 새 실행 요청은 bundle ID별 실행 세션으로 관리.[^launch]
실행 대기 중에는 창 없는 앱이 고정 아이콘에 결합된 뒤에도 중복 클릭과 중복 세션 시작 거부.
현재 작업표시줄에 실제 창이 있으면 결합 여부와 관계없이 고정 아이콘으로 창 전환 가능하며, 여러 창이 결합되면 선택 메뉴 유지.[^clicks][^launch]
실제 창 없이 실행 대기 중인 고정 아이콘에는 움직이지 않는 테두리를 표시하고 VoiceOver 값에 "실행 준비 중"을 배지 뒤에 추가.
실행 점·배지·보조 메뉴는 그대로 유지하며 대기가 해제되면 테두리와 안내를 함께 제거.[^clicks][^launch]
실행 요청 수락은 새 창 표시 완료를 보장하지 않음.[^launch]
새 실제 창, 실행 오류, 프로세스 종료, 창 없는 앱 판정, 20초 시간 초과 중 해당 조건으로 대기 해제.[^launch]
창 없는 앱 판정은 실행 완료와 최소 1.5초 경과 조건을 함께 사용.[^launch]
이미 실행 완료된 메뉴 막대·백그라운드 앱의 재열기는 별도 실행 대기 세션 없이 전달 가능.[^launch]

## 작업표시줄과 시작 메뉴 고정

| 사용자 의도 | 동작 | 설정 결과 |
|---|---|---|
| 종료 후 작업표시줄에서 접근 | 작업표시줄 고정 켜기 | 실행 아이콘 유지 |
| Dock에 있는 앱을 한 번에 고정 | 설정 → 작업표시줄 → 고정 앱 → 앱 선택… | 선택한 앱을 기존 목록 뒤에 Dock 순서대로 추가[^settings] |
| 고정 아이콘 위치 유지 | 고정 아이콘의 오른쪽 클릭 메뉴 → 고정 앱 순서 잠금 | 고정 영역에서만 끌어 옮기기를 막고 진행 중인 고정 앱 드래그도 취소[^files] |
| 시작 메뉴에서 빠르게 접근 | 시작 메뉴에 고정 | 실행·설치 여부와 무관하게 자리 유지 |
| 시작 메뉴 고정 순서 변경 | 고정 앱끼리 드래그 | 고정 순서만 갱신 |

시작 메뉴 고정은 작업표시줄 창을 숨기지 않고 작업 카드 재정렬은 시작 메뉴 고정을 변경하지 않음.[^membership]
세부 규칙은 [앱 구성](/docs/apps/membership.md), [시작 메뉴](/docs/apps/start-menu.md) 참조.

### Finder에서 앱을 가져오기

외부 앱 파일을 바에 놓아 고정하는 경로는 제공하지 않음.
시작 메뉴에서 앱을 찾아 작업표시줄 고정을 선택하거나 실행 중인 앱의 메뉴에서 고정.
순서 잠금을 끄면 고정 영역 안에서 드래그로 표시 순서 변경.
창 작업과 시작 메뉴 고정 목록은 유지.[^files]

## 여러 화면에서 사용하기

설정 → 화면 및 창에서 ‘작업표시줄 표시 화면’을 선택.
‘모든 화면’을 선택하면 ‘창 버튼 표시 위치’에서 목록 범위를 별도로 지정.[^displays]

| 원하는 동작 | 작업표시줄 표시 화면 | 창 버튼 표시 위치 |
|---|---|---|
| 포인터가 머문 화면 하단에서 작업표시줄 하나 사용 | 포인터 따라가기 | — |
| 메뉴 막대가 있는 주 화면에 작업표시줄 하나 사용 | 주 화면 | — |
| 지정한 화면에 작업표시줄 하나 사용 | 해당 화면 이름에 고정 | — |
| 각 화면에서 같은 작업 목록 사용 | 모든 화면 | 모든 화면 |
| 주 화면에는 전체 목록, 다른 화면에는 그 화면의 목록 사용 | 모든 화면 | 주 화면과 창이 있는 화면 |
| 각 화면에서 그 화면의 작업 목록 사용 | 모든 화면 | 창이 있는 화면 |

포인터 따라가기에서만 하단 머무름에 따른 화면 이동 허용.[^displays]
고정한 화면 연결이 끊기면 사용 가능한 대체 화면에 표시하되 저장한 UUID 유지.[^displays]
화면을 다시 연결하면 같은 UUID에 재배치.[^displays]

화면별 필터는 모니터 기준이며 별도의 데스크톱 범위 설정과 함께 적용.
새 설치·테마 적용 시 현재 데스크톱만 표시하고, 기존 설치에서 범위를 저장하지 않았으면 모든 데스크톱 사용.
시작 버튼과 고정 앱은 표시 조건을 충족하면 모든 화면에 표시.[^displays]
‘창이 있는 화면’ 범위에서는 창이 없는 실행 항목도 마지막 화면 귀속으로 한 화면에만 표시.[^displays]
화면 귀속이 없거나 분리된 화면이면 기본 화면에 표시.[^displays]
기본 화면 UUID가 없으면 연결된 UUID를 정렬한 첫 화면을 대체 기준으로 사용.
연결 UUID가 하나도 없으면 귀속 불명 항목을 고정 패널에 표시하지 않음.[^displays]
창 카드의 이동·귀속은 [화면 배치](/docs/windows/displays.md) 참조.
전체 화면 진입·전환 예측은 [전체 화면](/docs/windows/fullscreen.md) 참조.

작업표시줄 자동 숨김과 시스템 Dock 자동 숨김은 독립 설정.[^settings]
작업표시줄이 숨겨져 있을 때는 해당 화면 하단 호출 조건으로 다시 표시.[^visibility]
전체 화면 판정과 전환 중 숨김 사유는 가장자리 자동 숨김과 별도로 관리.[^visibility]
따라서 자동 숨김을 껐다는 사실만으로 전체 화면에서 항상 표시되는 상태를 뜻하지 않음.[^visibility]

## 설정 변경과 문제 전달

작업표시줄 지연은 선택 즉시 저장.
시스템 Dock은 숨기기 토글로 적용하며, 끄면 숨기기 전에 저장한 설정 복원.
Dock 숨기기를 끈 상태에서는 왼쪽·아래·오른쪽 위치를 선택하며 종료 후에도 유지.
Dock 설정 적용에는 Dock 재시작 포함.[^settings]
언어·단축키·자동 실행 등의 적용 시점은 [설정](/docs/system/settings.md) 참조.

| 설정 동작 | 적용·실패 규칙 |
|---|---|
| 언어 선택 | 앱 언어 값을 저장하고 실제 선택 변경 시 재시작 안내 |
| 활성화 중 단축키 변경 | 입력 검증과 등록 성공 후 저장, 등록 실패 시 기존 저장값 유지 |
| 일시 정지 중 단축키 변경 | 입력 검증 후 저장하고 다시 켤 때 등록 |
| 로그인 시 실행 변경 | 시스템 쓰기 성공 후 로컬 선택 저장, 실제 시스템 상태 재조회 |
| 로그인 실행 승인 대기 | 승인 대기 상태와 시스템 설정 진입점 제공 |
| 시스템 Dock 숨김 변경 | 숨기기 전에 원래 설정 저장. 끄기·일시 정지·종료·권한 상실 시 앱이 쓴 값만 복원하고 외부 변경 유지. 성공한 숨김 선택은 다음 실행에 유지 |

설정 저장과 시스템 API 성공을 분리하는 규칙.[^settings]

진단 수집 → 보고서 확인·복사 흐름.
수집과 복사는 로컬에서 처리.[^diagnostics]
창 제목 포함 선택은 기본적으로 꺼짐.
선택을 바꾸면 기존 보고서를 폐기하고 새 수집 필요.[^diagnostics]
설정 창을 닫으면 진단 보고서 폐기.
자세한 수집 범위는 [진단](/docs/system/diagnostics.md) 참조.

## 일시 정지와 다시 시작

설정 사이드바에서 활성화를 끄면 정지 선택 저장 후 단축키·안내 창·작업표시줄·관련 감시 중단.
설정 창은 유지하며 손쉬운 사용 권한을 확인한 뒤 창 위치를 복원하고 Dock 복원 결과를 기다림.
메뉴 막대 아이콘 표시 선택은 그대로 유지.[^startup][^settings]

다시 켜면 권한 확인 → Dock 세션 재개 → 권한·종료 상태 재확인 → 표시 전환 단축키와 설정한 시작 메뉴 단축키 등록 → 작업표시줄 시작 순서.
실패하면 활성화 선택은 끄기로 유지하며, 등록 실패 시 단축키 해제와 Dock 복원 후 오류 표시.[^startup][^settings]

## 업데이트

| 사용자 동작 또는 조건 | 현재 결과 |
|---|---|
| 정상 설치 위치에서 앱 시작 | 배포 번들에 유효한 피드·공개키가 있으면 Sparkle 시작 |
| 자동 확인·다운로드 설정 허용 | Sparkle의 백그라운드 확인·다운로드 경로 사용 |
| 업데이트 확인 명령 | 가능 상태에서 Sparkle 확인 UI 호출 |

자동 확인·다운로드의 최초 값은 켜짐이며 설정에서 변경 가능.[^integrations][^settings]
기본 번들에는 피드·공개키가 없고 Debug에서는 업데이트 비활성화.
상태와 오류 처리는 [외부 연동](/docs/system/integrations.md) 참조.

## 실행 중 권한이 사라진 경우

권한 상실의 첫 불확실 판정에서는 창 겹침 방지의 변경을 동결.[^startup]
권한 상실 확정 시 작업표시줄·추적·관련 스토어 중단 후 시스템 Dock 복원을 시작하고 복구 안내 표시.[^startup]
설정 창과 최초 권장 설정 안내도 함께 닫음.[^startup]

1. 안내에서 설정 열기를 선택하고 macOS에서 손쉬운 사용 권한 다시 허용.
   시스템 요청은 이 사용자 동작에서만 표시.
2. 권한 회복 확인 후 앱이 조정한 창 복원.
3. 전역 단축키 등록 해제 후 새 인스턴스 시작 요청.
4. 새 인스턴스 시작 성공 시 기존 인스턴스 종료.

새 인스턴스 시작 실패 시 기존 인스턴스를 유지하고 단축키 재등록·실패 안내 제공.[^startup]
재시도는 단축키를 다시 해제한 뒤 새 인스턴스 시작 단계 수행.[^startup]
초기 권한 부여는 현재 프로세스에서 계속 실행하지만 실행 중 권한 복구는 재시작 흐름 사용.[^startup]
재확인·지연 판정·권한 종류별 차이는 [권한](/docs/system/permissions.md) 참조.

## 앱 종료

종료 요청 시 시작 권한 조회·전역 단축키·진행 중 권한 복구 중단.
활성화 변경이 진행 중이면 완료를 기다린 뒤 창·Dock 복원 수행.[^startup]
창 겹침 방지 컨트롤러가 있고 비동기 재확인에서 손쉬운 사용 권한도 유효하면 창 복원 완료 뒤 종료.[^startup]
권한이 없으면 AX 창 복원은 생략.
정상 설치본은 진행 중인 Dock 쓰기 완료와 소유 중인 Dock 설정 복원 결과를 기다린 뒤 종료.[^startup]
종료 단계에서 문제 로그 기록 마무리, 최근 앱 감시·설치 앱 카탈로그·창 추적 중단.[^startup]
설정·앱 소속·파일 참조의 재실행 보존 범위는 [로컬 저장](/docs/system/storage.md) 참조.

## 테스트가 확인하는 흐름

| 테스트 | 확인하는 계약 |
|---|---|
| `WelcomeGuideDecisionTests` | 표시·영구 생략·이번만 생략, 선택한 Dock 변경만 전달 |
| `LaunchGateDecisionTests` | 실행 대기 해제 우선순위, 중복 시작과 오래된 콜백 거부 |
| `StartMenuInteractionTests` | 시작 메뉴 클릭·키보드·IME·배치 |
| `StripDisplayFilterTests` | 화면 귀속, 연결 해제, 기본 화면 부재 |
| `SettingsCoordinatorTests` | 로그인·단축키 실패 시 저장 방지, Dock 설정 결과 재조회 |

테스트의 범위는 주입한 입력과 상태 전이 계약.[^tests]
실제 OS 권한·앱별 창 생성·외부 서버 응답의 확인과 구분.
검증 실행 범위는 [개발과 검증](/docs/development/verification.md) 참조.

[^startup]: [앱 진입점](/App/Entry/TaskbarApp.swift), [앱 시작](/App/Entry/AppDelegate.swift), [자동 구성](/App/Composition/StartupConfiguration.swift), [신규 설치 판정](/Core/Support/InstallLineage.swift), [권한 상태 전이](/Platform/Permissions/PermissionRecoveryMachine.swift).
[^clicks]: [창 동작 계획](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift), [창 카드 메뉴](/App/Scenes/ChipView.swift), [실행 아이콘](/App/Scenes/LauncherChip.swift), [공통 메뉴](/App/Scenes/AppMenuFragments.swift), [닫기 대상 확인](/App/Scenes/WindowTitleTooltip.swift).
[^welcome]: [안내 표시 판단](/Core/Support/WelcomeGuideDecision.swift), [권장 설정 선택](/Core/Support/WelcomeGuideSelection.swift).
[^launch]: [앱 실행과 동작 조정](/App/Composition/AppComposition.swift), [실행 대기 판단](/Core/Support/LaunchGateDecision.swift).
[^membership]: [작업표시줄 고정](/App/Composition/KeptAppStore.swift), [시작 메뉴 고정](/App/Composition/DrawerStore.swift).
[^files]: [고정 명령](/App/Scenes/LauncherMembershipItem.swift), [내부 드래그](/App/Composition/DragController.swift).
[^displays]: [화면 모드](/Core/Support/TaskbarScreenPlacement.swift), [화면 필터](/Core/Support/StripDisplayFilter.swift), [화면 설정](/App/Scenes/DisplaySettingsView.swift), [표시 구성](/App/Scenes/DockStripView+Projection.swift).
[^settings]: [설정 조정](/App/Composition/SettingsCoordinator.swift), [로그인 항목](/App/Composition/LaunchAtLoginService.swift), [상태 메뉴](/App/Entry/StatusMenuController.swift), [설정 화면](/App/Scenes/SettingsWindowView.swift), [작업표시줄 설정](/App/Scenes/TaskbarSettingsView.swift).
[^diagnostics]: [설정 세션](/App/Scenes/SettingsTab.swift), [정보 탭](/App/Scenes/InformationSettingsView.swift), [진단 수집](/App/Composition/DiagnosticSnapshotCollector.swift).
[^visibility]: [작업표시줄 표시·숨김](/App/Entry/PanelCoordinator+Visibility.swift), [전체 화면 처리](/App/Entry/PanelCoordinator+Fullscreen.swift).
[^integrations]: [업데이트](/App/Composition/SparkleUpdateService.swift), [업데이트 초기 설정](/Resources/Info.plist).
[^tests]: [최초 안내 테스트](/Tests/Unit/WelcomeGuideDecisionTests.swift), [실행 대기 테스트](/Tests/Unit/LaunchGateDecisionTests.swift), [시작 메뉴 입력 테스트](/Tests/Unit/StartMenuInteractionTests.swift), [화면별 표시 테스트](/Tests/Unit/StripDisplayFilterTests.swift), [설정 조정 테스트](/Tests/Unit/SettingsCoordinatorTests.swift), [Dock 적용 테스트](/Tests/Unit/SettingsCoordinatorTests+NativeDock.swift).
