---
type: Reference
title: 제품 범위
description: 작업표시줄의 표시 대상, 사용자 진입점과 실행 조건.
tags: [taskbar, product]
sources:
  - id: layout
    resource: taskbar 저장소의 App/Composition/PanelGeometry.swift
    title: 패널 프레임 계산
  - id: strip
    resource: taskbar 저장소의 App/Scenes/DockStripView.swift, ChipView.swift, StartMenuView.swift, UI/ReadModel/StripItem.swift 및 App/Entry/StatusMenuController.swift
    title: 작업표시줄과 메뉴
  - id: prefs
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift, TaskbarTheme.swift 및 App/Entry/AppDelegate.swift
    title: 표시 설정과 앱 시작
---

# 제품 범위

화면 하단에서 열린 창을 찾고 클릭해 전환하는 macOS 앱.
사용 중인 화면의 왼쪽 가장자리에서 오른쪽 가장자리까지 바를 표시하고, 하단에 여백 없이 배치.[^layout]

## 주요 진입점

| 위치 | 사용 목적 |
|---|---|
| 시작 버튼 | 설치된 앱 검색, 고정 앱·전체 앱에서 실행, 테마에 따라 최근 앱·자주 쓰는 앱·최근 파일 열기 |
| 작업표시줄 고정 앱 | 앱을 종료한 뒤에도 같은 위치에서 다시 열기 |
| 작업 목록 | 결합한 앱 또는 창별 버튼 선택, 활성화·최소화, 창 메뉴 열기 |
| 설정 | 작업표시줄과 시작 메뉴 크기, 테마, 자동 숨김과 표시 화면 조절 |
| 메뉴 막대 아이콘 | 설정 열기, 앱 종료 |
| 시작 버튼·작업표시줄 빈 곳의 오른쪽 클릭 메뉴 | 앱 설정 또는 macOS 시스템 설정 열기, 앱 종료 |

메뉴 막대 아이콘을 숨겨도 실행 중인 앱을 Finder에서 다시 열어 설정에 접근 가능.[^prefs]
고정 앱과 작업은 각 영역 안에서 독립적으로 순서 변경.[^strip]
세 구성 모두 앱별 버튼 결합과 제목 숨김을 기본으로 사용한다.
추천 설정은 주 화면에 30pt 바를 두고 시작 버튼을 왼쪽에 표시하며 창 미리보기를 끈다.
Windows 10과 Windows 11은 모든 화면에 작업표시줄을 표시하고 창 미리보기를 켠다.
Windows 10은 30pt 바의 왼쪽에, Windows 11은 40pt 바의 가운데에 시작 버튼을 표시한다.[^prefs]
설정에서 정렬과 결합 방식을 바꿀 수 있다.
제목을 켤 때의 작업 폭은 기본 171pt, 글꼴은 12pt다.[^layout][^prefs]
포커스된 창은 버튼 배경으로 구분한다.
결합하지 않은 버튼에서 제목과 상태 표시를 모두 켜면 최소화한 창은 대괄호, 숨긴 창은 소괄호로 표시한다.[^strip]
작업 클릭·네이티브 탭과 여러 화면에서의 전환 조건은 [사용 흐름](/docs/product/user-flows.md) 참조.

## 요구 사항과 실행 조건

macOS 12 이상에서 창을 조회하고 전환하려면 손쉬운 사용 권한 필요.
실행 중 권한이 사라지는 경우의 복구 절차는 [권한](/docs/system/permissions.md) 참조.
개발 앱은 Debug 번들 ID `io.github.kimchanhyung98.taskbar.debug`를 사용하며 배포 앱과 설정을 따로 저장.
정상 설치 위치에서 앱을 시작하면 Debug·Release 구분 없이 실행 중인 다른 Taskbar 인스턴스에 종료 요청.[^prefs]
컴파일·검사 명령과 서명 조건은 [개발과 검증](/docs/development/verification.md) 참조.

[^layout]: [패널 프레임 계산](/App/Composition/PanelGeometry.swift).
[^strip]: [작업표시줄](/App/Scenes/DockStripView.swift), [창 버튼](/App/Scenes/ChipView.swift), [제목 표시](/UI/ReadModel/StripItem.swift), [시작 메뉴](/App/Scenes/StartMenuView.swift), [상태 메뉴](/App/Entry/StatusMenuController.swift).
[^prefs]: [표시 설정](/App/Composition/AppSettingsStore.swift), [테마 기본값](/App/Composition/TaskbarTheme.swift), [앱 시작과 다시 열기](/App/Entry/AppDelegate.swift).
