---
type: Reference
title: 작업 순서와 드래그
description: 작업 카드의 배치 우선순위, 순서 저장과 시작 메뉴 고정의 독립성.
tags: [taskbar, ordering, drag, persistence]
sources:
  - id: ordering
    resource: taskbar 저장소의 UI/ReadModel/StripItem.swift
    title: 작업 순서 계산
  - id: order-store
    resource: taskbar 저장소의 App/Composition/StripOrderStore.swift 및 App/Composition/KeptAppStore.swift
    title: 고정·일반·묶음 순서 저장
  - id: drag
    resource: taskbar 저장소의 App/Composition/DragController.swift 및 App/Scenes/DockStripView.swift
    title: 내부 드래그와 화면 이동
  - id: chip-input
    resource: taskbar 저장소의 App/Scenes/ChipView.swift, ChipPressFeedback.swift 및 LauncherChip.swift
    title: 카드 드래그 시작과 눌림 피드백
  - id: landing
    resource: taskbar 저장소의 Core/Support/StripBlockLanding.swift
    title: 삽입 위치 계산
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/TaskOrderReconciliationTests.swift, KeptAppPositionTests.swift, TaskbarPinOrderTests.swift, StripBlockLandingTests.swift, DragControllerTests.swift 및 ChipPressFeedbackTests.swift
    title: 순서·이관·드래그 정책과 네이티브 입력 검사
---

# 작업 순서와 드래그

고정 앱과 창 작업의 순서는 독립 저장.
시작 메뉴 고정 순서도 별도 관리.[^order-store]

## 새 카드의 배치 순서

기억한 작업의 상대 순서를 먼저 보존.
새 작업은 같은 앱의 마지막 작업 뒤, 보존된 앱 순위, 목록 끝 순으로 배치.
앱 키가 없으면 같은 앱 순위는 적용하지 않음.
표시할 화면과 데스크톱을 거르기 전에 모든 작업의 순서를 계산하므로 화면별 바가 같은 전역 순서를 공유.
다른 데스크톱의 창을 숨겨도 저장 순서와 앱 연결은 유지.[^ordering]

## 드래그 시작과 눌림 피드백

기본값은 고정 앱 순서 잠금 해제.
작업표시줄 설정과 고정 아이콘의 오른쪽 클릭 메뉴에서 모든 화면에 같은 잠금 적용.
잠그면 고정 위치의 `LauncherChip`과 결합된 `ChipView`에 재정렬용 `.onDrag`를 등록하지 않음.
잠근 아이콘에서는 4pt 이상 끌면 탭을 취소하고, 원래 위치로 돌아와 놓아도 클릭으로 처리하지 않음.
진행 중인 고정 앱 드래그는 잠그는 순간 취소하고 드롭 처리 직전에도 잠금 확인.
클릭·우클릭·고정·해제·[Dock에서 추가](/docs/apps/membership.md#dock에서-작업표시줄로-가져오기)·작업 카드 이동·시작 메뉴 순서는 그대로 유지.[^drag][^chip-input]

순서 변경이 가능한 작업 카드와 고정 영역의 `ChipView`는 클릭·드래그 콜백을 `chipPressGesture`에 전달.
`chipPressGesture`는 네이티브 `.onDrag`, 클릭 `.onTapGesture`, 눌림 표시 순서로 적용.[^chip-input]
`DockStripView`는 원본 영역·ID·앱·화면 정보를 담은 시작 콜백을 전달.
콜백이 호출되면 `DragController.begin`에 payload를 등록하고 드롭용 provider 반환.
`LauncherChip`도 버튼 라벨에 같은 `chipActivation`을 적용해 재정렬용 드래그를 탭보다 먼저 등록.[^drag][^chip-input]

누르는 동안의 축소 표시, 짧은 클릭의 최소 유지 시간과 종료 이벤트 누락에 대비한 해제 타이머 유지.[^chip-input]

## 작업 영역 안의 재정렬

드래그 중에는 삽입 위치만 표시하고, 유효한 드롭을 완료할 때 저장 순서 변경.
포인터의 가로 좌표와 중심이 가장 가까운 항목을 선택하고, 거리가 같으면 ID 오름차순으로 첫 항목 선택.
중심 또는 그 왼쪽이면 앞에 삽입하고 오른쪽이면 뒤에 삽입.
자기 자신이나 사라진 대상은 변경하지 않음.[^drag][^landing]
같은 앱 인접 배치 또는 결합이 켜져 있으면 다른 앱으로 옮길 때 원본 앱의 작업 묶음 전체 이동.
이때 삽입 기준은 대상 앱의 첫 항목 왼쪽 끝과 마지막 항목 오른쪽 끝 사이의 중점.[^landing]
같은 앱 안에서는 창 하나의 순서 변경.
다른 앱의 상대 순서는 유지.[^ordering]

일반 수동 순서와 묶음 순서는 별도 보관.
드롭으로 순서가 달라졌을 때만 별도 묶음 순서를 만들고 이후 작업 목록 변경을 반영.[^order-store]
인접 배치가 켜져 있거나 버튼이 실제로 결합된 동안에는 묶음 순서로 표시.
인접 배치를 끄고 결합도 해제된 경우에만 일반 수동 순서로 복귀.[^ordering][^drag]

## 카드가 잠시 사라질 때

전체 작업 목록에서 처음 빠진 시점부터 5초까지는 해당 작업을 숨기고 순서 계산에만 사용.
이 기간에 같은 작업이 돌아오거나 같은 앱의 창 없는 항목으로 바뀌면 기억한 위치를 인계.
묶음 이동에도 잠시 사라진 같은 앱 작업의 위치를 함께 반영.
5초를 초과하면 중간에 목록 갱신이 없어도 일반·묶음 순서에서 해당 위치를 제외.
같은 ID가 다시 들어오면 새 작업의 배치 규칙을 적용하며, 고정 앱의 순위는 유지.[^order-store][^tests]

## 저장 경계

| 키 | 내용 | 복원 경계 |
|---|---|---|
| `keptAppBundleIDsV3` | 고정 앱과 표시 순서 | 부팅과 무관 |
| `taskbarPinOrderMigratedV1` | 기존 V3 고정 순서의 일회 이전 완료 | 사용자 재정렬 후 재이전 방지 |
| `stripLiveOrder` | 일반 작업 순서 | 같은 부팅에서만 창 토큰 복원 |
| `stripGroupedLiveOrder` | 사용자가 바꾼 묶음 작업 순서 | 일반 순서와 독립, 새 부팅에서 제거 |
| `stripLiveOrderBootTime` | `kern.boottime` 초 값 | 부팅 경계 판정 |
| `stripKeptAppOrderV1` | 작업 배치를 위한 안정 앱 순위 | 고정 아이콘 표시 순서와 독립 |

작업 순서는 비어 있지 않은 `tabgrp-*`·`app-*`만 저장하고 임시 `cgw-*`는 제외.
Finder를 제외한 창 없는 앱은 고정 여부와 관계없이 작업 순서에 남김.[^ordering][^order-store]
기존 V3 목록의 첫 이전은 이전 메신저 앱 목록 순서·안정 앱 순서에서 현재 고정 앱만 고른 뒤 나머지 고정 앱을 붙임.
빈 V3 목록도 이전 버전의 앱으로 채우지 않으며 기존 키를 삭제하지 않음.
Finder 최초 고정과 새 설치의 시스템 Apps 추가 조건은 [앱 보존과 배치](/docs/apps/membership.md) 참조.[^order-store]

## 시작 메뉴와 드래그의 경계

내부 드래그는 프로세스 한정의 고정·작업 두 형식 사용.
고정 앱을 작업 영역에 떨어뜨리거나 그 반대는 거절.
고정 영역의 드롭은 고정 순서만 변경하고 창을 다른 화면으로 옮기지 않음.
작업은 전체 작업 목록에서 유효한 ID인지 확인한 뒤 재정렬하고 필요하면 화면 이동 요청.
여러 창을 대표하는 결합 항목은 다른 화면으로 이동하지 않음.
가운데 정렬의 빈 여백에는 다른 화면의 단일 작업만 받으며 순서 변경 없이 화면 이동 요청.[^drag]

드롭 완료·취소 때 payload와 감시 타이머 제거.
바 밖에서 취소된 드래그는 0.25초 감시에서 마우스 해제를 두 번 관측한 뒤 정리.
시작 메뉴 고정 드래그는 자체 토큰과 저장소를 계속 사용.[^drag]
실제 창 이동·실패 처리는 [화면 배치](/docs/windows/displays.md) 참조.

## Finder에서 앱 고정

외부 파일 URL 드롭은 작업표시줄의 입력 경로에서 제거.
앱 고정·해제는 앱 메뉴 또는 시작 메뉴의 작업표시줄에 고정 명령으로 수행.
원본 파일을 이동·복사하지 않음.[^drag]

## 구성 요소와 테스트

| 테스트 | 확인 범위 |
|---|---|
| `KeptAppPositionTests` | 종료·재실행·부팅 경계의 위치 복원 |
| `TaskOrderReconciliationTests` | 일반·묶음 순서의 독립, 묶음 드롭, 잠시 사라진 작업 |
| `TaskbarPinOrderTests` | 고정 순서·멤버십 보존과 일회 이전 |
| `StripBlockLandingTests` | 카드·묶음의 삽입 경계 |
| `DragControllerTests` | 영역 분리, 빈 화면 드롭, 결합 항목 이동 거절, 잠근 뒤의 드롭 거절, 취소 |
| `ChipPressFeedbackTests` | 눌림 최소 유지 시간 계산·배율·해제 시간 상한의 관계 |
| `ChipPressGestureTests` | 앱 내부 `NSEvent`로 클릭·드래그 콜백, 잠금 중 클릭과 끌기 구분, 누름 직후의 눌림 상태·해제 |

정책 단위 테스트는 계산과 상태 전이의 계약을 확인.
`ChipPressGestureTests`는 제품의 `chipPressGesture`를 `NSHostingView`에 적용하고 앱 내부 합성 `NSEvent`로 클릭·드래그 두 경로 검사.
기대값은 클릭 활성화 1회·드래그 시작 0회, 드래그 시작 1회·클릭 활성화 0회.
두 입력 모두 누름 직후의 눌림 상태와 입력 종료 후 해제를 검사.[^tests][^chip-input]
이 검사의 provider는 검사 전용이며 제품 payload·드롭·순서 저장·화면 이동은 확인하지 않음.
물리 포인터로 제품 UI를 조작할 때의 시작·드롭·순서 저장·취소 후 payload 해제·화면 이동은 별도 실행 검증 대상.[^tests][^drag]

[^ordering]: [StripOrdering](/UI/ReadModel/StripItem.swift).
[^order-store]: [StripOrderStore](/App/Composition/StripOrderStore.swift), [KeptAppStore](/App/Composition/KeptAppStore.swift).
[^drag]: [DragController](/App/Composition/DragController.swift), [DockStripView](/App/Scenes/DockStripView.swift).
[^chip-input]: [ChipView](/App/Scenes/ChipView.swift), [ChipPressFeedback](/App/Scenes/ChipPressFeedback.swift), [LauncherChip](/App/Scenes/LauncherChip.swift).
[^landing]: [StripBlockLanding](/Core/Support/StripBlockLanding.swift).
[^tests]: [TaskOrderReconciliationTests](/Tests/Unit/TaskOrderReconciliationTests.swift), [KeptAppPositionTests](/Tests/Unit/KeptAppPositionTests.swift), [TaskbarPinOrderTests](/Tests/Unit/TaskbarPinOrderTests.swift), [StripBlockLandingTests](/Tests/Unit/StripBlockLandingTests.swift), [DragControllerTests](/Tests/Unit/DragControllerTests.swift), [ChipPressFeedbackTests·ChipPressGestureTests](/Tests/Unit/ChipPressFeedbackTests.swift).
