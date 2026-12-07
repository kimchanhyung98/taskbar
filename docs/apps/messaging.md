---
type: Reference
title: 앱 배지와 알림 강조
description: 표시 중인 앱의 Dock 배지 조회, 화면별 표시와 알림 강조 조건.
tags: [apps, badges, notifications]
sources:
  - id: scope
    resource: taskbar 저장소의 App/Scenes/DockStripView.swift 및 App/Entry/TaskbarScreenOrchestrator.swift 및 App/Entry/AppDelegate.swift
    title: 화면별 조회 대상과 표시 위치
  - id: reader
    resource: taskbar 저장소의 App/Composition/BadgeStore.swift 및 Core/Support/BadgeReadPlan.swift 및 Platform/Accessibility/DockBadgeReader.swift
    title: 배지 조회와 강조 상태
  - id: view
    resource: taskbar 저장소의 App/Scenes/ChipBadgeView.swift 및 ChipView.swift 및 LauncherChip.swift
    title: 배지와 강조 표시
  - id: settings
    resource: taskbar 저장소의 App/Composition/AppSettingsStore.swift 및 App/Scenes/SettingsWindowView.swift
    title: 독립된 배지와 강조 설정
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/BadgeReadPlanTests.swift 및 BadgeStoreTests.swift
    title: 순환 조회, 실패와 강조 회귀 테스트
---

# 앱 배지와 알림 강조

시스템 Dock의 접근성 항목에서 앱의 배지 문자열을 읽는다. 메신저 분류와 관계없이 보이는 작업표시줄에 표시된 실행 앱을 대상으로 한다. 앱 서버에 직접 요청하지 않는다.[^scope][^reader]

## 조회 대상과 표시 위치

각 작업표시줄은 최종 표시 목록의 앱 ID를 등록한다. 조회 대상은 논리적으로 보이는 표면의 표시 앱과 실행 앱의 교집합이다. 여러 화면에 같은 앱이 표시되어도 읽기는 중복하지 않는다.[^scope]

- 같은 화면에서는 앱의 가장 왼쪽 작업 카드 또는 실행 아이콘 한 곳에만 표시한다.
- 작업표시줄에 표시되지 않거나 실행 중이 아닌 앱은 조회하지 않는다. 시작 메뉴 고정 여부는 조회 자격에 영향을 주지 않는다.
- 화면별 목록은 [화면 배치](/docs/windows/displays.md)의 표시 범위를 따른다.
- 배지와 강조를 모두 끄면 해당 표면의 조회 대상을 비운다.[^scope]

숫자 없는 `•`는 작은 점으로 표시한다. 그 밖의 문자열은 제한된 폭 안에서 축소·말줄임하며, 원문은 부모 카드의 도움말과 접근성 값에 유지한다. 배지는 아이콘 크기와 함께 확대하고 클릭을 가로채지 않는다.[^view]

## 순환 조회와 오류 처리

조회 대상이 있으면 0.5초 간격으로 최대 네 앱을 읽는다. 정렬된 ID를 마지막 조회 위치 다음부터 순환한다. 이전 읽기가 끝나지 않았으면 그 차례를 건너뛴다. 대상이 없으면 타이머를 멈추고, 다시 대상이 생기면 즉시 한 번 읽는다.[^reader]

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

앱은 타일의 `AXURL`에 있는 번들 ID로 식별한다. 배지 문자열은 `AXStatusLabel`에서 읽고 앞뒤 공백을 제거한다. AX 통신 제한 시간은 0.25초이다. 값이 바뀐 타일은 URL과 번들 ID를 다시 확인한다.[^reader]

전체 탐색의 자식·URL·배지 읽기가 실패하거나 자식·URL 값의 형식이 잘못되면 부분 결과를 게시하지 않는다. 빈 자식 목록과 URL 속성 미지원은 정상적인 부재이다. 배지의 빈 문자열·비문자열·`noValue`·`attributeUnsupported`는 확인된 배지 없음으로 처리한다.[^reader]

조회에서 찾은 타일만 배지 결과에 병합한다. 타일을 찾지 못한 앱의 직전 값은 유지한다. 정지한 저장소는 이미 예약된 타이머 작업도 실행하지 않으며, 같은 사전은 다시 게시하지 않는다.[^reader]

`DOCK_BADGE_TARGETED=0`은 화면 필터 없이 전체 Dock 배지를 읽는 진단 경로이다. `DOCK_BADGE_PAUSE=0`은 빈 대상일 때도 타이머를 유지한다. 진단 스위치는 [진단과 로그](/docs/system/diagnostics.md) 참조.[^reader]

## 새 알림 강조

배지 표시와 강조는 독립 설정이다. 배지는 기본으로 표시하고, 저장된 강조 설정이 없으면 강조를 끈다. 설정 초기화만으로 강조 값을 새로 저장하지 않는다.[^settings]

첫 조회는 기준값으로만 사용한다. 이후 백그라운드 앱에 배지가 새로 생기거나 정수 개수가 증가하면 두 번 점멸한 뒤 강조를 유지한다. `0`에서 양수로 늘면 강조하지만 `0` 자체의 출현은 강조하지 않는다. `•`·`99+`·`paused` 같은 비정수 문자열은 배지가 없던 상태에서 생긴 경우만 강조하며, 문자열 사이의 변경을 숫자 증가로 추정하지 않는다.[^reader]

점멸 주기는 0.8초이고 전체 점멸은 1.6초이다. 강조 중에 새 변경이 와도 점멸을 다시 시작하지 않는다. 동작 줄이기가 켜져 있으면 점멸 없이 강조만 유지한다.[^reader][^view]

앱을 활성화하거나 배지가 실제로 사라지면 해당 앱의 강조를 해제한다. 활성화가 바뀌면 이전·새 전면 앱의 기준값을 다시 잡으므로, 조회 사이에 확인한 알림과 지연 결과를 다시 강조하지 않는다. 숨김·재표시, 읽기 실패, Dock 교체 뒤에는 기준값을 다시 잡아 관찰하지 못한 변경을 재생하지 않는다.[^reader]

## 저장 호환성과 검증

메신저 분류 목록은 더 이상 배지 대상을 정하지 않는다. 과거 메신저 목록을 고정 앱으로 이전하는 `KeptAppStore` 규칙과 원래 저장값은 유지한다. [앱 보존과 배치](/docs/apps/membership.md#저장과-호환-조건) 참조.

전용 테스트는 네 앱 단위 순환, 다중 표면, 정지 후 늦은 결과, AX 실패와 정상적인 부재, 강조 기준값·증가·앱 활성화·동작 줄이기를 검증한다. 제어된 reader를 사용하는 테스트이므로 실제 앱의 Dock 배지 제공 여부까지 보장하지 않는다.[^tests]

[^scope]: [DockStripView](/App/Scenes/DockStripView.swift), [TaskbarScreenOrchestrator](/App/Entry/TaskbarScreenOrchestrator.swift), [AppDelegate](/App/Entry/AppDelegate.swift).
[^reader]: [BadgeStore](/App/Composition/BadgeStore.swift), [BadgeReadPlan](/Core/Support/BadgeReadPlan.swift), [DockBadgeReader](/Platform/Accessibility/DockBadgeReader.swift).
[^view]: [ChipBadgeView](/App/Scenes/ChipBadgeView.swift), [ChipView](/App/Scenes/ChipView.swift), [LauncherChip](/App/Scenes/LauncherChip.swift).
[^settings]: [AppSettingsStore](/App/Composition/AppSettingsStore.swift), [SettingsWindowView](/App/Scenes/SettingsWindowView.swift).
[^tests]: [BadgeReadPlanTests](/Tests/Unit/BadgeReadPlanTests.swift), [BadgeStoreTests](/Tests/Unit/BadgeStoreTests.swift).
