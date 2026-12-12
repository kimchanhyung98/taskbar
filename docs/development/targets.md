---
type: Reference
title: 타깃별 소스 구성
description: 앱·검사·WindowLab 타깃을 재구성하는 정확한 소스 포함·제외 규칙.
tags: [build, targets]
sources:
  - id: project
    resource: taskbar 저장소의 Taskbar.xcodeproj/project.pbxproj
    title: Sources Build Phase
  - id: debug-console
    resource: taskbar 저장소의 App/Scenes/InformationSettingsView.swift, ContentView.swift 및 App/Entry/AppDelegate.swift
    title: 개발 콘솔 실행 경로
---

# 타깃별 소스 구성

현재 Xcode `PBXSourcesBuildPhase` 기준의 소스 조합 명세.[^project]
빌드 설정·의존성·리소스는 [빌드와 리소스 구성](/docs/development/build.md) 참조.
아래 수치는 소스 파일 수이며 테스트 메서드 수와 별개.

## 타깃 구성표

| 타깃 | App | Core | Platform | UI | Tests | Tools | 합계 |
|---|---:|---:|---:|---:|---:|---:|---:|
| 앱 | 93 | 63 | 42 | 1 | 0 | 0 | 199 |
| 검사 | 54 | 61 | 36 | 1 | 111 | 2 | 265 |
| WindowLab | 0 | 20 | 12 | 0 | 0 | 4 | 36 |

각 타깃에서 같은 소스를 직접 컴파일하는 구성.[^project]
디렉토리별 Swift 패키지나 공통 framework로 자동 분리되는 구조는 아님.
앱·검사·CLI의 진입점을 분리하는 계약.

## 앱 타깃

`App/`, `Core/`, `Platform/`, `UI/` 아래 현재 저장소에 등록된 모든 `.swift`·`.m` 파일 포함.
이 네 경로 안에서 제외되는 해당 확장자 파일 없음.[^project]
헤더·리소스·테스트·WindowLab 소스는 이 199개 목록에 포함하지 않음.
컴파일 포함 여부와 실제 UI 실행 경로는 별도로 확인.
`ContentView`는 Debug 설정창의 Debug Console 버튼에서 `AppDelegate.showDebugConsole`과 `DebugConsoleView`를 거쳐 열림.[^debug-console]

## 검사 타깃

1. 앱 소스 집합을 기준으로 아래 제외 목록 제거.
2. `Tests/`의 모든 `.swift` 파일 111개 추가.
3. 아래 WindowLab 지원 파일 2개 추가.

추가 지원 파일:

```text
Tools/WindowLab/Pipeline/DockState.swift
Tools/WindowLab/Pipeline/ObservationAdmissionGate.swift
```

제외 파일 목록:

```text
App/Composition/AppComposition.swift
App/Composition/DiagnosticSnapshotCollector.swift
App/Composition/FrontmostWindowGeometryObserver.swift
App/Composition/SparkleUpdateService.swift
App/Composition/SystemArrowCursor.swift
App/Composition/TaskbarDebugSnapshot.swift
App/Composition/WindowLiftAvoidanceController.swift
App/Composition/WindowLiftAvoidanceController+Accessibility.swift
App/Entry/AppDelegate.swift
App/Entry/ConfigurationCommand.swift
App/Entry/PanelCoordinator+Fullscreen.swift
App/Entry/PanelCoordinator+Layout.swift
App/Entry/PanelCoordinator+PanelSetup.swift
App/Entry/PanelCoordinator+Spaces.swift
App/Entry/PanelCoordinator+StartMenu.swift
App/Entry/PanelCoordinator+Tooltip.swift
App/Entry/PanelCoordinator+Visibility.swift
App/Entry/PanelCoordinator+WindowPreview.swift
App/Entry/PanelCoordinator.swift
App/Entry/SettingsWindowController.swift
App/Entry/TaskbarApp.swift
App/Entry/TaskbarScreenOrchestrator.swift
App/Scenes/ChipView.swift
App/Scenes/ConfigurationFileControls.swift
App/Scenes/ContentView.swift
App/Scenes/DisplaySettingsView.swift
App/Scenes/DockSettingsView.swift
App/Scenes/DockStripView+Projection.swift
App/Scenes/DockStripView.swift
App/Scenes/GeneralSettingsView.swift
App/Scenes/InformationSettingsView.swift
App/Scenes/PermissionOnboardingView.swift
App/Scenes/SettingsWindowView.swift
App/Scenes/StartButtonIcon.swift
App/Scenes/StartMenuSettingsView.swift
App/Scenes/StripFramePreferenceKeys.swift
App/Scenes/StripProjectionRegistry.swift
App/Scenes/TaskbarSettingsView.swift
App/Scenes/WelcomeGuideView.swift
Core/Lifecycle/Transitions/LifecycleTransitionEngine.swift
Core/Placement/PlacementEngine.swift
Platform/Accessibility/WindowLiftFrameWriter.swift
Platform/CoreGraphics/CoreGraphicsSource.swift
Platform/CoreGraphics/DisplayIdentity.swift
Platform/CoreGraphics/FullscreenIntentMonitor.swift
Platform/CoreGraphics/OverlaySpaceHost.swift
Platform/Finder/FinderSource.swift
```

검사 소스 구성의 기준은 Xcode 프로젝트.[^project]
OS 작업의 대역·주입 경계는 각 테스트에서 결정.
검사에 같은 소스를 컴파일하더라도 앱 실행 전체 수명을 검사한다는 의미는 아님.

## WindowLab 타깃

다음 36개 파일만 포함.[^project]
CLI 전용 `main.swift` 사용.

```text
Core/Identity/Rules/IdentityRuleEngine.swift
Core/Identity/WindowIdentityEngine.swift
Core/Lifecycle/ActionPlanning/LifecycleActionPlanner.swift
Core/Lifecycle/Transitions/AppFallbackRetentionPolicy.swift
Core/Lifecycle/Transitions/LifecycleTransitionEngine.swift
Core/Model/Decisions.swift
Core/Model/DockSnapshot.swift
Core/Model/Identifiers.swift
Core/Model/ObservationKindMergeRule.swift
Core/Model/SystemBoundaryModels.swift
Core/Model/WindowFrameMatchPolicy.swift
Core/Model/WindowModels.swift
Core/Placement/PlacementEngine.swift
Core/Support/AppLaunchTargetDecision.swift
Core/Support/ClickLatencyTrace.swift
Core/Support/DebugSwitch.swift
Core/Support/FinderNewWindowTarget.swift
Core/Support/FinderTaskbarPolicy.swift
Core/Support/MinimizeHandoffTarget.swift
Core/Support/TaskbarIdentity.swift
Platform/Accessibility/AXElementCache.swift
Platform/Accessibility/AXWindowMatchPolicy.swift
Platform/Accessibility/AXWindowReader.swift
Platform/Accessibility/AccessibilitySource.swift
Platform/Accessibility/AccessibilityWindowActionExecutor.swift
Platform/AppTracking/ProcessLiveness.swift
Platform/CoreGraphics/CoreGraphicsSource.swift
Platform/CoreGraphics/DockWindowEligibilityPolicy.swift
Platform/Finder/FinderNewWindowOpener.swift
Platform/Finder/FinderSource.swift
Platform/Finder/FinderWindowRules.swift
Platform/Permissions/PermissionService.swift
Tools/WindowLab/Entry/main.swift
Tools/WindowLab/Pipeline/DockState.swift
Tools/WindowLab/Pipeline/ObservationPipeline.swift
Tools/WindowLab/Pipeline/PendingCloseTracker.swift
```

AppKit 앱 구성 루트·설정 화면·패널 소스는 포함하지 않음.
관찰 파이프라인과 JSON 명령의 동작은 [WindowLab](/docs/development/window-lab.md) 참조.

## 재구성 확인 기준

- 앱 진입점과 CLI `main.swift`의 중복 편입 없음.
- 테스트·실제 앱의 소스 조합 구분.
- 앱의 Sparkle 링크와 여섯 리소스 항목 연결.
- 공통 모델의 같은 타입 이름을 중복 선언하지 않는 구성.
- `make build`와 `make test`의 각 타깃 컴파일 성공.

소스 추가·삭제 또는 타깃 멤버십 변경 시 이 목록과 Xcode Sources Build Phase 함께 갱신.[^project]

[^project]: [Xcode 프로젝트](/Taskbar.xcodeproj/project.pbxproj).
[^debug-console]: [정보 설정](/App/Scenes/InformationSettingsView.swift), [앱 연결](/App/Entry/AppDelegate.swift), [개발 콘솔](/App/Scenes/ContentView.swift).
