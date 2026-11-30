---
type: Reference
title: 주요 사용 흐름
description: 시작·창 전환·앱 배치·파일 관리·화면 전환·설정·권한 복구·종료의 사용자 흐름과 분기 조건.
tags: [product, flows]
sources:
  - id: startup
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift 및 Platform/Permissions/PermissionRecoveryMachine.swift
    title: 설치·권한별 시작 흐름
  - id: clicks
    resource: taskbar 저장소의 Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift, App/Scenes/ChipView.swift 및 LauncherChip.swift
    title: 창 카드와 실행 아이콘의 클릭
  - id: welcome
    resource: taskbar 저장소의 Core/Support/WelcomeGuideDecision.swift 및 WelcomeGuideSelection.swift
    title: Dock 권장 설정 안내의 표시와 적용 조건
  - id: launch
    resource: taskbar 저장소의 App/Composition/AppComposition.swift 및 Core/Support/LaunchGateDecision.swift
    title: 앱 실행 요청과 중복·시간 초과 처리
  - id: membership
    resource: taskbar 저장소의 App/Composition/AppMembershipController.swift 및 Core/Support/DragConversionPlan.swift
    title: 앱 정리의 상태 변경
  - id: files
    resource: taskbar 저장소의 Core/Support/StripDropRouting.swift, App/Composition/FileMover.swift, App/Scenes/DockStripView+ExternalDrop.swift 및 App/Entry/PanelCoordinator+PanelSetup.swift
    title: 파일 드롭과 실제 이동
  - id: file-access
    resource: taskbar 저장소의 App/Scenes/DockStripView+Actions.swift, FolderGridPopupView.swift, ShelfGridPopupView.swift, AppMenuFragments.swift 및 App/Composition/ShelfStore.swift
    title: 폴더·Shelf·최근 문서 접근
  - id: trash
    resource: taskbar 저장소의 App/Composition/TrashStateStore.swift, TrashStateStore+Live.swift 및 App/Scenes/TrashGridPopupView.swift
    title: 휴지통 조회·비우기·실패 처리
  - id: displays
    resource: taskbar 저장소의 Core/Support/TaskbarScreenPlacement.swift, Core/Support/StripDisplayFilter.swift 및 App/Scenes/DockStripView+Projection.swift
    title: 화면 선택과 표시 범위
  - id: settings
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift, LaunchAtLoginService.swift, App/Entry/StatusMenuController.swift 및 App/Scenes/SettingsWindowView.swift
    title: 설정 적용과 오류 전달
  - id: diagnostics
    resource: taskbar 저장소의 App/Scenes/SettingsTab.swift 및 App/Composition/FeedbackSubmitter.swift
    title: 진단과 명시적 피드백 전송
  - id: visibility
    resource: taskbar 저장소의 App/Entry/PanelCoordinator+Visibility.swift 및 PanelCoordinator+Fullscreen.swift
    title: 화면 하단 호출과 전체 화면 대응
  - id: integrations
    resource: taskbar 저장소의 App/Composition/SparkleUpdateService.swift, SubscriptionSubmitter.swift, LicenseStore.swift 및 Resources/Info.plist
    title: 업데이트·이메일 등록·라이선스의 실행 조건
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/WelcomeGuideDecisionTests.swift, LaunchGateDecisionTests.swift, DrawerAppDropTests.swift, FileMoverTests.swift, StripDisplayFilterTests.swift 및 SettingsCoordinatorTests.swift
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
    Guide -->|허용| Runtime[창 추적과 작업표시줄 시작]
    Permission -->|있음| Runtime
```

정상 위치의 앱은 권한 안내 중에도 메뉴·단축키·업데이트 서비스의 시작 경로 존재.
권한 부여 전 모든 서비스가 정지해 있다고 해석하지 않음.[^startup]
읽기 전용 볼륨·App Translocation의 임시 복사본은 이동 안내만 표시.[^startup]
임시 복사본은 기존 인스턴스 종료·단축키 등록·업데이트 시작·권한 요청·권한 폴링을 수행하지 않음.[^startup]
정상 위치에서 처음 권한을 부여하면 현재 프로세스에서 창 추적과 작업표시줄 시작.[^startup]

신규 설치는 저장된 사용자 선택이 없는 상태를 판정한 뒤 초기 기능 설정 적용.
이 시점에 Downloads 고정, 최대화 창 겹침 방지, 다중 화면 초기 선택의 적용 준비 수행.
시스템 앱 실행기의 기본 고정은 해당 앱이 설치된 경우에만 적용.[^startup]
초기값과 기존 설치의 차이는 [설정](/docs/system/settings.md) 참조.

### 시스템 Dock 권장 설정 안내

작업표시줄 실행이 시작된 뒤 최초 안내의 필요 여부 판정.[^startup]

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
안내 적용·나중에 선택·창 닫기 모두 확인 완료로 저장.[^startup]
적용 오류가 나면 경고 표시하며, 이미 저장한 확인 완료 표시는 유지.[^startup]
설정을 바꾸려면 이후 시스템 Dock 설정 진입점 사용.

## 원하는 창으로 돌아가기

작업표시줄에서 대상 창 카드를 선택하면 현재 상태에 따라 한 가지 동작 결정.[^clicks]

| 선택 시점의 조건 | 동작 |
|---|---|
| 실제 창이 활성 상태이고 앱도 전면 | 해당 창 최소화 |
| 같은 앱의 다른 창 활성화가 아직 진행 중 | 오래된 활성 표시만으로 최소화하지 않고 대상 창 활성화 |
| 실제 창이 비활성·최소화·숨김 상태이거나 앱이 전면이 아님 | 대상 창 활성화·복원 요청 |
| 앱 단위 대체 항목이며 앱이 전면 | 앱 전체 숨기기 |
| 앱 단위 대체 항목이며 앱이 전면이 아님 | 앱 활성화 |
| Finder 앱 단위 항목 | 앱 전면 여부와 관계없이 Finder 활성화 |

앱 전면 여부는 클릭 시점에 다시 조회.[^clicks]
실제 창의 상태 판단에는 직전 활성화·최소화·숨김 요청의 예상 상태 반영.[^clicks]
위 판정은 동작 요청 선택이며 OS 작업 성공의 보장은 아님.[^launch]

같은 앱에 여러 창이 있으면 각각의 카드로 전환.
네이티브 탭 그룹은 카드 하나로 묶일 수 있으므로 카드 수와 탭 수는 다를 수 있음.
표시 단위와 상세 클릭 규칙은 [작업표시줄 표시](/docs/taskbar/overview.md) 및 [작업 실행](/docs/taskbar/interaction.md) 참조.

### 창 메뉴와 앱 실행 아이콘

실제 창 카드의 오른쪽 클릭 메뉴에서 새 창·최소화/복원·앱 숨기기·창 닫기·앱 종료 요청.[^clicks]
묶인 카드의 창 닫기는 현재 `memberWindowIDs`의 각 창에 전달.[^clicks]
앱 단위 항목에는 실제 창이 있을 때 창 목록 제공.[^clicks]
창 목록에서 선택한 행은 해당 대표 창의 활성화 요청으로 연결.[^clicks]

서랍의 실행 중 앱을 선택하면 전면 앱은 숨기고 서랍은 유지.[^clicks]
전면이 아닌 실행 앱은 숨김 해제 후 다시 열기를 요청하며 서랍 닫기 동작 수행.[^clicks]
Finder는 숨기지 않으며 실제 창이 없으면 Finder 새 창 열기 경로 사용.[^clicks]

실행 아이콘의 새 실행 요청은 bundle ID별 실행 세션으로 관리.[^launch]
이미 실행 대기 중이면 같은 아이콘의 중복 클릭과 중복 세션 시작 거부.[^clicks][^launch]
앱 경로를 찾지 못하면 요청 거부 후 서랍 유지.[^clicks][^launch]
요청이 수락되면 서랍을 닫을 수 있지만 새 창 표시를 확인한 결과는 아님.[^clicks][^launch]
새 실제 창, 실행 오류, 프로세스 종료, 창 없는 앱 판정, 20초 시간 초과 중 해당 조건으로 대기 해제.[^launch]
창 없는 앱 판정은 실행 완료와 최소 1.5초 경과 조건을 함께 사용.[^launch]
이미 실행 완료된 메뉴 막대·백그라운드 앱의 재열기는 별도 실행 대기 세션 없이 전달 가능.[^launch]

## 자주 쓰는 앱과 덜 쓰는 앱 정리

| 사용자 의도 | 동작 | 설정 결과 |
|---|---|---|
| 종료 후에도 앱에 접근 | 앱 보존 켜기 | 실행 아이콘 유지 |
| 작업 영역에서 앱 치우기 | 서랍으로 드래그 | 서랍 배치와 앱 보존 활성화 |
| 서랍 앱을 작업 영역에 두기 | 허용된 작업 영역으로 드래그 완료 | 서랍 배치 해제, 보존 선택 유지 |
| 왼쪽에 앱 하나로 표시 | 왼쪽 고정 설정 | 처음 등록할 때 보존 활성화 |
| 왼쪽 고정만 해제 | 해당 설정 끄기 | 보존·서랍 위치 유지 |

앱 위치와 보존은 별개 상태.
서랍으로 이동시키는 내부 API 자체가 보존을 켜는 것은 아니며, 사용자 드래그 완료 규칙에서 보존 활성화.[^membership]
드래그 미리보기·취소에서는 앱 보존을 변경하지 않음.[^membership]
서랍의 왼쪽 고정 앱은 왼쪽 고정 영역으로 돌아오는 전용 착지 조건 적용.[^membership]
해당 앱이 실행 중도 아니고 보존 앱도 아니면 왼쪽 고정 영역으로 꺼내기 거부.[^membership]
임의의 바깥 위치에 놓는 동작을 서랍 해제와 동일하게 처리하지 않음.[^membership]
구체적인 메뉴 노출·드래그 취소·순서 유지 조건은 [앱 보존과 배치](/docs/apps/membership.md), [서랍](/docs/apps/drawer.md) 참조.

### Finder에서 앱을 가져오기

| 앱 번들을 놓는 위치 | 결과 |
|---|---|
| 작업표시줄의 앱 착지 위치 | 앱 보존 활성화, 기존 서랍 소속 해제, 해당 위치에 앱 묶음 배치 |
| 서랍 버튼 | 보존·서랍 활성화, 서랍 앞부분에 등록 |
| 열린 서랍 | 보존·서랍 활성화, 선택한 위치에 등록 |
| 휴지통 아이콘 | 보존 등록이 아닌 휴지통 처리 분기 |

앱 등록 드롭은 앱 실행이나 앱 번들 이동을 수행하지 않음.[^files]
앱과 일반 파일을 함께 놓으면 종류와 대상에 따라 분리 처리.[^files]
잘못된 앱 번들처럼 bundle ID를 읽지 못한 항목은 등록하지 않음.[^files]
정상 등록된 앱만 실제 목록에 반영하므로 드롭 수락만으로 전체 항목 등록 성공을 보장하지 않음.[^files]

## 파일에 접근하거나 전달하기

| 사용자 의도 | 놓는 위치 또는 동작 | 원본에 미치는 영향 |
|---|---|---|
| 폴더를 자주 열기 | 폴더 영역의 빈 위치에 폴더 놓기 | 고정 등록 |
| 나중에 파일을 다른 앱으로 전달 | Shelf에 놓기 | 경로 참조만 보관 |
| 파일을 정해진 폴더로 정리 | 고정 폴더 위에 파일 놓기 | 조건에 따라 이동 또는 복사 |
| 삭제한 항목 확인 | 휴지통 열기 | 확인만으로 삭제 내용 변경 없음 |

드롭 위치와 파일 종류에 따라 처리 대상이 달라짐.[^files]
양쪽 볼륨 ID를 읽었고 값이 같으면 이동.[^files]
볼륨이 다르거나 같음을 확인하지 못하면 원본을 남기는 복사.[^files]
대상에 같은 이름이 있으면 덮어쓰지 않고 해당 항목을 충돌로 처리.[^files]
묶음 작업의 성공 항목은 유지하므로 일부 항목 실패가 전체 취소를 뜻하지 않음.[^files]
현재 고정 폴더 드롭의 충돌·실패 알림은 경고음만 사용.[^files]
이름 충돌·권한 오류·부분 실패는 [파일 이동과 드롭](/docs/files/file-transfer.md) 참조.

### 폴더·Shelf·최근 문서 열기

고정 폴더의 기본 클릭은 내용 미리보기 열기·닫기.[^file-access]
미리보기의 폴더는 내부 탐색으로, 파일은 기본 앱 열기로 연결.[^file-access]
Finder에서 폴더를 열려면 폴더 메뉴의 해당 명령 사용.[^file-access]
실제 Finder 창 카드의 내용 미리보기는 창을 폴더 경로로 유일하게 연결할 수 있어야 표시.[^file-access]
권한 거부·유일한 경로 연결 실패·시간 초과 시 빈 미리보기 대신 경고음과 로그 처리.[^file-access]

Shelf 항목을 클릭하면 파일의 기본 앱 또는 폴더의 Finder 열기.[^file-access]
Shelf에서 바깥 앱으로 드래그할 때는 원본 경로를 전달하며 최종 복사·이동은 받는 대상의 동작에 종속.[^file-access]
Shelf 항목 제거·전체 비우기는 참조 목록만 변경.[^file-access]
원본이 사라진 경로는 정리하지만 접근 권한이 없는 경로는 목록 유지.[^file-access]

앱 메뉴의 자주 쓰는 파일은 시스템 최근 목록과 로컬 사용 기록으로 구성.[^file-access]
선택한 문서는 해당 앱으로 열기를 요청하고 앱 경로 조회·열기 실패 시 기본 앱으로 재시도.[^file-access]
Finder의 최근 폴더 메뉴는 폴더 열기로 연결.[^file-access]

### 휴지통·앱 삭제·볼륨 추출

휴지통 클릭은 목록 확인이며 목록 항목 선택은 Finder에서 해당 항목 표시.[^trash]
일반 파일의 휴지통 드롭은 실제 삭제 위치 이동 요청.[^files][^trash]
실행 중인 앱 번들의 휴지통 드롭은 거부하고 종료 후 재시도 안내.[^files][^trash]
앱 번들 자체의 이동 성공 항목만 앱 보존과 서랍 소속 해제.[^files]
앱을 가리키는 별칭·심볼릭 링크 삭제는 원본 앱의 등록 해제와 별개.[^files]
볼륨 루트 드롭은 파일 삭제 대신 볼륨 추출 요청.[^files][^trash]
휴지통 내부 항목을 작업표시줄에 다시 놓는 경로는 거부.[^files]
휴지통 비우기는 영구 삭제 확인 후 진행.[^trash]
Finder 자동화 권한·열거 실패·파일별 결과는 [휴지통](/docs/files/trash.md) 참조.

## 여러 화면에서 사용하기

| 원하는 동작 | 선택 모드 |
|---|---|
| 포인터가 머문 화면 하단에서 작업표시줄 하나 사용 | 포인터 따라가기 |
| 지정한 화면에서 작업표시줄 하나 사용 | 화면 고정 |
| 각 화면에서 같은 작업 목록 사용 | 모든 화면 |
| 각 화면에서 그 화면의 작업 목록 사용 | 화면별 작업 목록 |

포인터 따라가기에서만 하단 머무름에 따른 화면 이동 허용.[^displays]
고정한 화면 연결이 끊기면 사용 가능한 대체 화면에 표시하되 저장한 UUID 유지.[^displays]
화면을 다시 연결하면 같은 UUID에 재배치.[^displays]

화면별 필터는 모니터 기준이며 가상 데스크톱인 Space 기준이 아님.
왼쪽 고정 앱과 파일 접근 영역은 표시 조건을 충족하면 모든 화면에 표시.[^displays]
창이 없는 실행 항목도 마지막 화면 귀속으로 한 화면에만 표시.[^displays]
화면 귀속이 없거나 분리된 화면이면 기본 화면에 표시.[^displays]
기본 화면 식별도 없으면 귀속 불명 항목을 어느 화면에도 표시하지 않음.[^displays]
창 카드의 이동·귀속은 [화면 배치](/docs/windows/displays.md) 참조.
전체 화면 진입·전환 예측은 [전체 화면](/docs/windows/fullscreen.md) 참조.

작업표시줄 자동 숨김과 시스템 Dock 자동 숨김은 독립 설정.[^settings]
작업표시줄이 숨겨져 있을 때는 해당 화면 하단 호출 조건으로 다시 표시.[^visibility]
전체 화면 판정과 전환 중 숨김 사유는 가장자리 자동 숨김과 별도로 관리.[^visibility]
따라서 자동 숨김을 껐다는 사실만으로 전체 화면에서 항상 표시되는 상태를 뜻하지 않음.[^visibility]

## 설정 변경과 문제 전달

작업표시줄 지연은 선택을 저장하지만 시스템 Dock 지연은 확인 후 적용.
Dock 지연 적용에는 Dock 재시작이 포함되므로 두 슬라이더의 결과를 구분.[^settings]
언어·단축키·자동 실행 등의 적용 시점은 [설정](/docs/system/settings.md) 참조.

| 설정 동작 | 적용·실패 규칙 |
|---|---|
| 언어 선택 | 앱 언어 값을 저장하고 실제 선택 변경 시 재시작 안내 |
| 전역 단축키 변경 | 입력 검증과 실제 등록 성공 후 저장 |
| 단축키 등록 실패 | 새 선택을 저장하지 않고 실패 표시 |
| 로그인 시 실행 변경 | 시스템 쓰기 성공 후 로컬 선택 저장, 실제 시스템 상태 재조회 |
| 로그인 실행 승인 대기 | 승인 대기 상태와 시스템 설정 진입점 제공 |
| 시스템 Dock 숨김·지연 변경 | 쓰기·Dock 재시작 뒤 실제 값을 다시 읽어 표시 상태 조정 |

설정 저장과 시스템 API 성공을 분리하는 규칙.[^settings]

진단 수집 → 보고서 확인·복사 → 필요하면 피드백에 첨부하는 흐름.
진단 수집 자체는 피드백 전송이 아님.
보고서에 창 제목을 포함할지와 피드백에 진단을 첨부할지는 별도 선택.[^diagnostics]
두 선택은 기본적으로 꺼짐.[^diagnostics]
창 제목 포함 선택을 바꾸면 기존 보고서를 폐기하고 새 수집 필요.[^diagnostics]
진단 첨부를 선택했다면 수집 중·수집 실패·보고서 없음 상태에서는 전송 불가.[^diagnostics]
설정 창을 닫으면 진단 보고서는 폐기하지만 피드백 초안은 같은 프로세스 안에서 유지.[^diagnostics]
피드백 전송 실패는 메시지·연락처·첨부 선택을 유지하고 성공 시 초안 초기화.[^diagnostics]
진단 데이터와 실제 전송 조건은 [진단](/docs/system/diagnostics.md) 및 [외부 연동](/docs/system/integrations.md) 참조.

## 업데이트·이메일 등록·라이선스

| 사용자 동작 또는 조건 | 현재 결과 |
|---|---|
| 정상 설치 위치에서 앱 시작 | Sparkle 업데이트 서비스 시작 |
| 자동 확인·다운로드 설정 허용 | Sparkle의 백그라운드 확인·다운로드 경로 사용 |
| 업데이트 확인 명령 | 가능 상태에서 Sparkle 확인 UI 호출 |
| 이메일 등록 전송 | 입력 검증 뒤 기존 등록 엔드포인트로 요청 |
| 이메일 등록 성공 | 로컬 `hasSubscribed` 표시 설정 저장 |
| License 탭 진입 | 미활성 상태에서 안내만 표시, 코드 입력·활성화 버튼 비노출 |

자동 확인·다운로드의 최초 값은 켜짐이며 설정에서 변경 가능.[^integrations][^settings]
이메일 등록 성공은 응답 수락을 뜻하며 실제 메일 도착·확인·라이선스 발급 완료를 보장하지 않음.[^integrations][^settings]
저장한 라이선스 코드가 있으면 시작 시 오프라인으로 다시 검증.[^integrations]
현재 주소·안내 문구·검증 구현과 taskbar의 확정 운영 정책은 별개.
요청 본문·오류·업데이트 상태는 [외부 연동](/docs/system/integrations.md) 참조.

## 실행 중 권한이 사라진 경우

권한 상실의 첫 불확실 판정에서는 창 겹침 방지의 변경을 동결.[^startup]
권한 상실 확정 시 작업표시줄·추적·관련 스토어 중단 후 복구 안내 표시.[^startup]
설정 창과 최초 권장 설정 안내도 함께 닫음.[^startup]

1. macOS에서 손쉬운 사용 권한 다시 허용.
2. 권한 회복 확인 후 앱이 조정한 창 복원.
3. 전역 단축키 등록 해제 후 새 인스턴스 시작 요청.
4. 새 인스턴스 시작 성공 시 기존 인스턴스 종료.

새 인스턴스 시작 실패 시 기존 인스턴스를 유지하고 단축키 재등록·실패 안내 제공.[^startup]
재시도는 단축키를 다시 해제한 뒤 새 인스턴스 시작 단계 수행.[^startup]
초기 권한 부여는 현재 프로세스에서 계속 실행하지만 실행 중 권한 복구는 재시작 흐름 사용.[^startup]
재확인·지연 판정·권한 종류별 차이는 [권한](/docs/system/permissions.md) 참조.

## 앱 종료

종료 요청 시 전역 단축키·마우스 휠 이벤트 처리·진행 중 권한 복구 중단.[^startup]
창 겹침 방지 컨트롤러가 있고 손쉬운 사용 권한도 유효하면 창 복원 완료 뒤 종료.[^startup]
권한이 없으면 AX로 창을 복원할 수 없으므로 복원 대기 없이 종료.[^startup]
종료 단계에서 문제 로그 기록 마무리, 휴지통·문서 기록 감시·창 추적 중단.[^startup]
설정·앱 소속·파일 참조의 재실행 보존 범위는 [로컬 저장](/docs/system/storage.md) 참조.

## 테스트가 확인하는 흐름

| 테스트 | 확인하는 계약 |
|---|---|
| `WelcomeGuideDecisionTests` | 표시·영구 생략·이번만 생략, 선택한 Dock 변경만 전달 |
| `LaunchGateDecisionTests` | 실행 대기 해제 우선순위, 중복 시작과 오래된 콜백 거부 |
| `DrawerAppDropTests` | 외부 앱의 서랍 착지·순서와 미리보기 순서 |
| `FileMoverTests` | 이동·복사 분기, 충돌·실패·부분 성공 |
| `StripDisplayFilterTests` | 화면 귀속, 연결 해제, 기본 화면 부재 |
| `SettingsCoordinatorTests` | 로그인·단축키 실패 시 저장 방지, Dock 설정 결과 회독 |

테스트의 범위는 주입한 입력과 상태 전이 계약.[^tests]
실제 OS 권한·앱별 창 생성·외부 서버 응답의 확인과 구분.
검증 실행 범위는 [개발과 검증](/docs/development/verification.md) 참조.

[^startup]: [앱 시작](/App/Entry/AppDelegate.swift), [권한 상태 전이](/Platform/Permissions/PermissionRecoveryMachine.swift).
[^clicks]: [창 동작 계획](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift), [창 카드 메뉴](/App/Scenes/ChipView.swift), [실행 아이콘](/App/Scenes/LauncherChip.swift).
[^welcome]: [안내 표시 판단](/Core/Support/WelcomeGuideDecision.swift), [권장 설정 선택](/Core/Support/WelcomeGuideSelection.swift).
[^launch]: [앱 실행과 동작 조정](/App/Composition/AppComposition.swift), [실행 대기 판단](/Core/Support/LaunchGateDecision.swift).
[^membership]: [앱 소속 조정](/App/Composition/AppMembershipController.swift), [드래그 전환 규칙](/Core/Support/DragConversionPlan.swift).
[^files]: [드롭 분기](/Core/Support/StripDropRouting.swift), [파일 이동](/App/Composition/FileMover.swift), [외부 드롭](/App/Scenes/DockStripView+ExternalDrop.swift), [파일 이동·서랍 등록 연결](/App/Entry/PanelCoordinator+PanelSetup.swift).
[^file-access]: [폴더 클릭과 Finder 미리보기](/App/Scenes/DockStripView+Actions.swift), [폴더 탐색](/App/Scenes/FolderGridPopupView.swift), [Shelf 파일 접근](/App/Scenes/ShelfGridPopupView.swift), [최근 문서 메뉴](/App/Scenes/AppMenuFragments.swift), [Shelf 목록](/App/Composition/ShelfStore.swift).
[^trash]: [휴지통 상태와 작업](/App/Composition/TrashStateStore.swift), [휴지통 확인과 시스템 연결](/App/Composition/TrashStateStore+Live.swift), [휴지통 목록](/App/Scenes/TrashGridPopupView.swift).
[^displays]: [화면 모드](/Core/Support/TaskbarScreenPlacement.swift), [화면 필터](/Core/Support/StripDisplayFilter.swift), [표시 구성](/App/Scenes/DockStripView+Projection.swift).
[^settings]: [설정 조정](/App/Composition/SettingsCoordinator.swift), [로그인 항목](/App/Composition/LaunchAtLoginService.swift), [상태 메뉴](/App/Entry/StatusMenuController.swift), [설정 화면](/App/Scenes/SettingsWindowView.swift).
[^diagnostics]: [설정 세션](/App/Scenes/SettingsTab.swift), [피드백 전송](/App/Composition/FeedbackSubmitter.swift).
[^visibility]: [작업표시줄 표시·숨김](/App/Entry/PanelCoordinator+Visibility.swift), [전체 화면 처리](/App/Entry/PanelCoordinator+Fullscreen.swift).
[^integrations]: [업데이트](/App/Composition/SparkleUpdateService.swift), [이메일 등록](/App/Composition/SubscriptionSubmitter.swift), [라이선스](/App/Composition/LicenseStore.swift), [업데이트 초기 설정](/Resources/Info.plist).
[^tests]: [최초 안내 테스트](/Tests/Unit/WelcomeGuideDecisionTests.swift), [실행 대기 테스트](/Tests/Unit/LaunchGateDecisionTests.swift), [서랍 앱 드롭 테스트](/Tests/Unit/DrawerAppDropTests.swift), [파일 이동 테스트](/Tests/Unit/FileMoverTests.swift), [화면별 표시 테스트](/Tests/Unit/StripDisplayFilterTests.swift), [설정 조정 테스트](/Tests/Unit/SettingsCoordinatorTests.swift).
