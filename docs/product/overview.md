---
type: Reference
title: 제품 범위
description: taskbar의 제품 목표, 현재 제공하는 사용자 기능, 시스템 변경 범위와 실행·배포 제약.
tags: [product, scope]
sources:
  - id: project-policy
    resource: 오너가 지정한 taskbar 프로젝트 방침
    title: 프로젝트 목표와 실행·릴리스 규칙
  - id: app-composition
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift 및 App/Scenes/StripProjection.swift
    title: 앱 구성과 표시 항목
  - id: panel-geometry
    resource: taskbar 저장소의 App/Composition/PanelGeometry.swift
    title: 작업표시줄 폭과 배치 계산
  - id: build-identity
    resource: taskbar 저장소의 Taskbar.xcodeproj/project.pbxproj 및 Resources/Info.plist
    title: 빌드 대상과 앱 식별 정보
  - id: interactions
    resource: taskbar 저장소의 Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift, App/Scenes/ChipView.swift 및 LauncherChip.swift
    title: 창·앱의 클릭과 메뉴 동작
  - id: file-actions
    resource: taskbar 저장소의 App/Scenes/DockStripView+ExternalDrop.swift, App/Composition/FileMover.swift 및 ShelfStore.swift
    title: 앱 등록·파일 참조·실제 파일 변경의 경계
  - id: settings
    resource: taskbar 저장소의 App/Entry/StatusMenuController.swift, App/Scenes/SettingsTab.swift, SettingsWindowView.swift 및 App/Composition/SettingsCoordinator.swift
    title: 설정 진입점과 시스템 설정 적용
  - id: recent-documents
    resource: taskbar 저장소의 App/Scenes/AppMenuFragments.swift 및 App/Composition/DocumentUsageStore.swift
    title: 최근 폴더와 로컬 문서 사용 순위
  - id: permissions
    resource: taskbar 저장소의 Platform/Permissions/PermissionRecoveryMachine.swift 및 Platform/CoreGraphics/ScrollReverserMonitor.swift
    title: 실행 권한과 선택적 입력 처리
  - id: integrations
    resource: taskbar 저장소의 App/Composition/SparkleUpdateService.swift, FeedbackSubmitter.swift, SubscriptionSubmitter.swift 및 LicenseStore.swift
    title: 기존 외부 통신과 오프라인 라이선스
---

# 제품 범위

taskbar의 목표는 화면 하단 전체 폭에 시작 버튼·고정 앱·작업을 표시하는 Windows식 macOS 작업표시줄.[^project-policy]
현재 코드에서 제공하는 기능과 제품 목표를 구분하는 문서.
기능 상세는 [작업표시줄](/docs/taskbar/overview.md)과 각 주제 문서에서 확인.

## 목표와 구현 상태

| 항목 | 목표·운영 조건 | 현재 구현 |
|---|---|---|
| 주요 진입점 | 시작 버튼·고정 앱·작업 | 창 카드·고정 앱·서랍 제공, 별도 시작 버튼 없음 |
| 화면 배치 | 화면 하단 전체 폭 | 내용 너비에 따라 조절되는 하단 중앙 배치 |
| 프로젝트 이름 | taskbar | 앱·프로젝트·리소스에 Taskbar 명칭 사용 |
| 앱 식별 | 다른 앱과 설정·권한 분리 필요 | Release는 `io.github.kimchanhyung98.taskbar`, Debug는 `.debug` 접미사 사용 |
| 배포 | 업데이트 피드·서명·배포 방식 미정 | upstream 피드·공개키 제거, 유효한 배포 설정 전에는 업데이터 비활성화 |

목표와 릴리스 조건의 기준은 프로젝트 지침.[^project-policy]
시작 버튼 유무의 근거는 현재 표시 항목과 앱 구성.[^app-composition]
전체 폭 배치 여부의 근거는 내용 너비를 화면 상한 안으로 제한하는 `PanelGeometry.dockTargetFrame`.[^panel-geometry]
명칭·번들 ID·피드의 근거는 빌드 설정과 `Info.plist`.[^build-identity]

## 현재 제공하는 기능

| 영역 | 사용자 기능 | 상세 |
|---|---|---|
| 창 전환 | 창별 선택·최소화·복원, 앱 숨기기, 새 창·닫기·앱 종료 | [작업 실행](/docs/taskbar/interaction.md) |
| 앱 정리 | 앱 고정, 서랍 보관, 메시지 앱 표시 | [고정 앱과 서랍](/docs/apps/membership.md) |
| 문서 다시 열기 | 앱별 사용 빈도 순위, Finder 최근 폴더 | [파일과 폴더](/docs/files/folders.md) |
| 파일 접근 | 고정 폴더 내용 탐색, Shelf 참조 보관, 휴지통 조회 | [파일 영역](/docs/files/index.md) |
| 파일 변경 | 폴더로 이동·복사, 휴지통 이동·비우기, 볼륨 추출 | [파일 드롭](/docs/files/file-transfer.md) |
| 화면 관리 | 단일·다중 디스플레이, 자동 숨김, 전체 화면 대응, 최대화 창 겹침 방지 | [화면 배치](/docs/windows/displays.md) |
| 환경 설정 | 언어, 단축키, 로그인 시 실행, 시스템 Dock 설정, 마우스 휠 반전 | [설정](/docs/system/settings.md) |
| 권한 연동 | 손쉬운 사용 권한, Finder 자동화, 실행 중 권한 상실 복구 | [권한](/docs/system/permissions.md) |
| 문제 확인 | 로컬 문제 목록, 진단 수집·복사, 선택적 피드백 전송 | [진단](/docs/system/diagnostics.md) |
| 배포 관련 기능 | Sparkle 업데이트, 이메일 등록, 오프라인 라이선스 검증 코드 | [외부 연동](/docs/system/integrations.md) |

기능 구성의 근거는 `AppDelegate`에서 생성하는 서비스·스토어와 `StripEntry`의 표시 항목.[^app-composition]
창 동작은 실제 창과 앱 단위 항목을 구분하여 실행.[^interactions]
파일 등록·이동·삭제는 서로 다른 명령으로 처리.[^file-actions]
최근 문서 순위는 로컬 사용 기록과 읽을 수 있는 시스템 최근 문서 목록으로 구성.[^recent-documents]
설정·진단·외부 연동은 각 서비스의 조건과 실패 처리에 종속.[^settings][^permissions][^integrations]

## 사용자 진입점

| 진입점 | 제공하는 동작 | 범위 |
|---|---|---|
| 작업표시줄의 실제 창 카드 | 클릭으로 전환·최소화, 오른쪽 클릭으로 창·앱 명령 | 현재 추적한 대상 창 |
| 앱 단위 아이콘 | 실행·다시 열기·표시·숨김, 창 목록과 보존 설정 | 해당 bundle ID의 앱 |
| 서랍 | 배치한 앱 접근과 순서 변경 | 현재 실행 중이거나 보존한 서랍 앱 |
| 폴더·Shelf·휴지통 | 내용 확인, 파일 열기·전달·관리 | 등록 경로 또는 Finder가 제공하는 휴지통 |
| 메뉴 막대와 작업표시줄의 설정 메뉴 | 표시 위치·자동 숨김·설정 창·종료 | 앱 실행과 표시 설정 |
| 설정 창 | General·Advanced·License·Feedback·Diagnostics·About | 6개 탭 |

창·앱 메뉴의 근거는 클릭 계획과 카드 메뉴.[^interactions]
서랍·파일 진입점의 구성은 앱 조립과 표시 항목.[^app-composition]
설정 창의 탭 수는 주석 설명이 아닌 `SettingsTab`의 실제 case 기준.[^settings]

## 변경 대상과 데이터 경계

| 구분 | 현재 범위 | 구분해야 할 상태 |
|---|---|---|
| 창과 앱 | OS 창 추적, 활성화·최소화·숨김·닫기·종료 요청 | 요청 수락과 실제 OS 결과 |
| 앱 배치 | 보존·왼쪽 고정·서랍·순서의 로컬 저장 | 앱 설치·실행·삭제와 배치 변경 |
| 파일 참조 | 폴더 고정, Shelf 경로 목록 | 참조 제거와 원본 파일 삭제 |
| 파일 시스템 | 명시적 드롭·메뉴로 이동·복사·삭제·추출 | 전체 성공과 부분 실패 |
| 시스템 설정 | Dock 설정 변경, 로그인 항목, 선택적 휠 이벤트 반전 | 앱 내부 설정과 macOS 상태 |
| 외부 요청 | 기존 업데이트·피드백·이메일 등록 경로 | 로컬 진단 수집과 네트워크 전송 |

폴더와 Shelf의 등록만으로 원본 파일 이동·복제 없음.[^file-actions]
외부 앱을 작업표시줄에 놓는 동작은 보존·배치 변경이며, 휴지통에 놓는 동작은 별도 삭제 경로.[^file-actions]
시스템 Dock 숨김·지연 변경은 사용자 적용 동작 뒤 쓰기·재시작·회독으로 결과 확인.[^settings]
마우스 휠 반전은 활성화 시 전역 이벤트 탭으로 처리.[^permissions]
저장 파일·설정 키·진단 데이터의 상세 범위는 [로컬 저장](/docs/system/storage.md)과 [진단](/docs/system/diagnostics.md) 참조.

## 구현과 운영 정책의 경계

일반 창·앱·파일 기능은 로컬 macOS API와 저장소를 사용하는 구조.[^app-composition][^file-actions]
기존 외부 통신 경로가 있으므로 앱 전체를 네트워크 요청이 없는 제품으로 정의하지 않음.[^integrations]
Sparkle의 초기 자동 확인·자동 다운로드 값은 모두 켜짐이며 사용자 변경은 별도 저장.[^build-identity][^integrations]
피드백과 이메일 등록은 사용자의 전송 동작으로 시작.[^settings][^integrations]
라이선스 검증은 오프라인이며 `LicenseStore.isIssuingLicenses = false`로 입력·활성화 UI 비노출.[^settings][^integrations]
라이선스 안내 문구와 서비스 주소의 존재는 taskbar의 가격·발급·보관·배포 정책 확정을 뜻하지 않음.[^project-policy][^settings]

## 문서의 읽는 순서

1. 이 페이지에서 제품 목표와 구현 범위 확인.
2. [도메인 용어와 상태](/docs/product/glossary.md)에서 앱·창·카드·보존·배치 구분.
3. [주요 사용 흐름](/docs/product/user-flows.md)에서 기능 사이의 연결 확인.
4. 각 도메인의 개별 문서에서 상태·예외·저장·구성 요소 확인.

## 도메인 경계

| 도메인 | 주요 질문 | 담당 범위 |
|---|---|---|
| [작업표시줄](/docs/taskbar/index.md) | 어떤 카드를 표시하고 클릭하면 무엇을 하는가 | 표시 구성·사용자 동작·순서·드래그 |
| [앱](/docs/apps/index.md) | 앱을 어디에 보관하고 종료 후에도 남길 것인가 | 보존·서랍·왼쪽 고정·배지 |
| [파일](/docs/files/index.md) | 파일을 참조할 것인가, 실제로 옮길 것인가 | 폴더·Shelf·휴지통·파일 이동 |
| [창과 화면](/docs/windows/index.md) | 어떤 창을 같은 작업으로 보고 어느 화면에 둘 것인가 | 창 추적·화면 귀속·전체 화면 |
| [시스템](/docs/system/index.md) | 어떤 설정·권한·데이터가 필요한가 | 설정·권한·저장·진단·외부 연동 |
| [개발](/docs/development/index.md) | 어떤 구성 요소를 변경하고 어떻게 검증하는가 | 실제 실행 경로·개발 절차·검증 경계 |

동작의 상세 규칙은 해당 도메인 문서에서 관리.
이 페이지는 기능 목록과 제품 범위의 입구.

## 실행·배포 제약

- 최소 실행 대상은 macOS 12.0.[^build-identity]
- 현재 번들 ID가 유지되는 동안 앱 실행 금지.[^project-policy]
- 앱 실행이 가능해진 뒤에도 `/Applications/Taskbar.app` 종료 후 실행 필요.[^project-policy]
- 서명 없이 빌드한 산출물은 컴파일 확인용이며 직접 실행 금지.[^project-policy]
- 태그 생성과 릴리스 전에 버전 번호 제안 및 오너의 명시적 승인 필요.[^project-policy]
- 외부 서버로 데이터를 보내는 신규 기능 추가 금지.[^project-policy]

현재 존재하는 외부 통신 경로는 [외부 연동](/docs/system/integrations.md)에 별도 명시.
해당 코드의 존재는 taskbar의 배포 방식이나 서비스 운영이 확정되었다는 뜻이 아님.

[^project-policy]: 오너가 지정한 taskbar 프로젝트 방침.
[^app-composition]: [앱 구성](/App/Entry/AppDelegate.swift), [표시 항목](/App/Scenes/StripProjection.swift).
[^panel-geometry]: [패널 배치 계산](/App/Composition/PanelGeometry.swift).
[^build-identity]: [Xcode 프로젝트 설정](/Taskbar.xcodeproj/project.pbxproj), [앱 정보](/Resources/Info.plist).
[^interactions]: [창 동작 계획](/Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift), [카드 메뉴](/App/Scenes/ChipView.swift), [앱 실행 아이콘](/App/Scenes/LauncherChip.swift).
[^file-actions]: [외부 드롭 처리](/App/Scenes/DockStripView+ExternalDrop.swift), [파일 이동](/App/Composition/FileMover.swift), [Shelf 저장](/App/Composition/ShelfStore.swift).
[^settings]: [상태 메뉴](/App/Entry/StatusMenuController.swift), [설정 탭과 세션](/App/Scenes/SettingsTab.swift), [설정 화면](/App/Scenes/SettingsWindowView.swift), [설정 조정](/App/Composition/SettingsCoordinator.swift).
[^recent-documents]: [앱별 문서 메뉴](/App/Scenes/AppMenuFragments.swift), [로컬 문서 사용 기록](/App/Composition/DocumentUsageStore.swift).
[^permissions]: [권한 상태 전이](/Platform/Permissions/PermissionRecoveryMachine.swift), [마우스 휠 이벤트 처리](/Platform/CoreGraphics/ScrollReverserMonitor.swift).
[^integrations]: [업데이트](/App/Composition/SparkleUpdateService.swift), [피드백](/App/Composition/FeedbackSubmitter.swift), [이메일 등록](/App/Composition/SubscriptionSubmitter.swift), [라이선스](/App/Composition/LicenseStore.swift).
