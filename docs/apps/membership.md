---
type: Reference
title: 앱 보존과 배치
description: 앱 보존·서랍·왼쪽 고정의 상태 전이, 실행 아이콘·프로세스 추적과 저장 규칙.
tags: [apps, membership, launcher]
sources:
  - id: membership
    resource: taskbar 저장소의 App/Composition/AppMembershipController.swift
    title: 앱 소속 변경과 표시 조건
  - id: kept
    resource: taskbar 저장소의 App/Composition/KeptAppStore.swift
    title: 앱 보존 저장과 초기 등록
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift 및 App/Scenes/DockStripView.swift 및 App/Scenes/DockStripView+Actions.swift 및 Core/Support/FinderTaskbarPolicy.swift
    title: 고정 앱의 작업표시줄 투영
  - id: menus
    resource: taskbar 저장소의 Core/Support/AppMembershipMenuPlan.swift 및 App/Scenes/LauncherMembershipItem.swift 및 Core/Support/LauncherMenuPlan.swift
    title: 소속 메뉴와 실행 아이콘 메뉴
  - id: click
    resource: taskbar 저장소의 App/Scenes/LauncherChip.swift
    title: 실행 아이콘 클릭과 Finder 예외
  - id: names
    resource: taskbar 저장소의 App/Scenes/LauncherChip.swift 및 Core/Support/AppDisplayNameCache.swift
    title: 앱 표시 이름과 이름 캐시
  - id: running-state
    resource: taskbar 저장소의 App/Composition/RunningApplicationStore.swift 및 Core/Support/RunningStateSweepDecision.swift
    title: 실행 프로세스·숨김 상태의 세대별 추적
  - id: running-tests
    resource: taskbar 저장소의 Tests/Unit/RunningStateSweepDecisionTests.swift
    title: 실행 상태 재조정의 유지·제거 계약
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/AppMembershipControllerTests.swift 및 AppMembershipProjectionTests.swift 및 AppMembershipInvariantTests.swift 및 KeptAppStoreTests.swift 및 AppMembershipMenuPlanTests.swift 및 LauncherMenuPlanTests.swift
    title: 소속 전환·표시·저장·메뉴 회귀 테스트
---

# 앱 보존과 배치

앱을 종료한 뒤 아이콘을 남기는 **앱 보존**, 앱을 놓는 **서랍 배치**, 앱의 주 창을 대표하는 **왼쪽 고정**을 별도 상태로 관리.[^membership]
표시 이름이나 창 제목 대신 앱의 번들 ID로 소속 판별.[^membership][^kept]
같은 앱에 세 상태가 동시에 존재할 수 있으며, 화면 표시 때 서랍 배치를 우선 적용.[^membership]

## 상태와 표시

| 상태 | 의미 | 다른 상태에 미치는 영향 |
|---|---|---|
| 앱 보존 | 앱 종료 후에도 실행 아이콘 유지 | 서랍 배치·왼쪽 고정 유지 |
| 서랍 배치 | 앱의 표시 위치를 서랍으로 지정 | 왼쪽 고정 유지 |
| 왼쪽 고정 | 주 창을 왼쪽 앱 아이콘으로 대표 | 새로 등록할 때 앱 보존 활성화 |

위 상태 변경은 `AppMembershipController`에서 처리.[^membership]

| 표시 위치 | 표시 조건 |
|---|---|
| 서랍 | 서랍 소속이면서 실행 중 또는 앱 보존 활성화 |
| 왼쪽 고정 영역 | 왼쪽 고정 소속이고 서랍 밖이며, 실행 중 또는 앱 보존 활성화 |
| 일반 작업 영역 | 서랍 밖의 실제 창, 창 없는 실행 앱의 대체 항목, 보존 앱의 실행 아이콘 |

서랍과 왼쪽 고정 영역은 표시 대상에서 빈 번들 ID와 중복 항목 제외.[^membership]
왼쪽 고정 소속만으로 앱 종료 후 표시를 유지하지 않음.[^membership]
보존을 해제한 앱이 종료되면 아이콘이 사라질 수 있으나, 서랍 배치와 왼쪽 고정 소속은 유지.[^membership]
창별 표시 방식은 [작업표시줄 구성](/docs/taskbar/overview.md), 각 영역의 동작은 [서랍](/docs/apps/drawer.md)과 [왼쪽 고정·메신저](/docs/apps/messaging.md) 참조.

표시 계산의 입력은 보존 ID 배열 `K`, 서랍 ID 배열 `D`, 왼쪽 고정 ID 배열 `M`, 실행 중 ID 집합 `R`.[^membership]
서랍 출력은 `D`의 첫 등장 순서를 유지한 뒤 `K ∪ R`에 없는 ID 제외.[^membership]
왼쪽 고정 출력은 `M`의 첫 등장 순서를 유지한 뒤 `D` 소속과 `K ∪ R`에 없는 ID 제외.[^membership]
배지 대상은 `R` 중 메신저로 분류되고 `D`에 없는 비어 있지 않은 ID를 사전순으로 정렬.[^membership]
이 투영은 저장 배열을 바꾸지 않으며 표시할 때만 빈 ID와 중복을 제외.[^membership]
서랍 미리보기는 같은 표시 계산 결과에서 `max(0, 요청 개수)`개까지 선택.[^membership]

예: 보존하지 않은 앱 A가 서랍·왼쪽 고정에 동시에 속하고 실행 중이면 서랍에만 표시.[^membership]
A가 종료되면 두 영역에서 모두 숨기며, 다시 실행하면 기존 서랍 위치에 표시.[^membership]
앱 보존을 켜면 같은 상태에서 종료해도 서랍 실행 아이콘 유지.[^membership]

## 상태 변경

- **Keep in Dock** 변경은 앱 보존만 변경.[^membership][^menus]
- 서랍 이동 API는 배치만 변경하며 앱 보존을 직접 바꾸지 않음.[^membership]
- 작업 영역 또는 왼쪽 고정 영역에서 서랍으로 드래그를 완료하면 앱 보존 활성화.[^membership]
- 보존을 수동 해제한 뒤 다시 드래그해 넣어도 보존 활성화.[^membership]
- 서랍에서 꺼내는 동작은 앱 보존 유지.[^membership]
- 왼쪽 고정에 새로 등록하면 앱 보존 활성화.[^membership]
- 이미 왼쪽 고정에 등록한 앱을 다시 등록하는 호출은 사용자가 해제한 보존을 재활성화하지 않음.[^membership]
- 왼쪽 고정 해제는 해당 소속과 자동 재등록 제외 상태만 변경.[^membership]

드래그 도중의 배치 전환과 완료 처리는 [순서와 드래그](/docs/taskbar/ordering.md)에서 관리.

| 입력 명령 | 보존 K | 서랍 D | 왼쪽 고정 M | 자동 등록 제외 |
|---|---|---|---|---|
| 보존 켜기·끄기 | 지정한 값으로 변경 | 유지 | 유지 | 유지 |
| 서랍 배치 API | 유지 | 추가 | 유지 | 유지 |
| 서랍에서 꺼내기 API | 유지 | 제거 | 유지 | 유지 |
| 작업·왼쪽 영역에서 서랍 드래그 완료 | 추가 | 최종 배치 유지 | 유지 | 유지 |
| 서랍에서 드래그 시작·완료 | 유지 | 최종 배치 적용 | 유지 | 유지 |
| 왼쪽 고정 첫 수동 등록 | 추가 | 유지 | 추가 | 제거 |
| 기존 왼쪽 고정 앱 재등록 | 유지 | 유지 | 유지 | 제거 |
| 왼쪽 고정 해제 | 유지 | 유지 | 제거 | 추가 |
| 자동 등록 성공 | 새 등록 앱만 추가 | 유지 | 새 등록 앱 추가 | 유지 |

왼쪽 고정 수동 등록은 빈 ID와 Finder를 거부.[^membership]
보존 명령은 앞뒤 공백 제거 후 빈 ID를 거부하며, 서랍 명령은 빈 문자열 여부만 검사.[^membership][^kept]
세 저장소 전체에 같은 문자열 정규화를 일괄 적용하지 않음.[^membership][^kept]
저장·표시 비교는 정규화된 보존 ID를 제외하면 전달된 번들 ID의 정확한 문자열 일치 기준.[^membership]

## 소속 메뉴

소속 메뉴는 아이콘이 있는 위치와 앱 종류에 따라 구성.[^menus]

| 위치·앱 | Keep in Dock | Pin to Left Side of Taskbar |
|---|---|---|
| 작업표시줄의 일반 앱 | 현재 보존 상태 표시 | 등록·해제 가능 |
| 서랍의 일반 앱 | 현재 보존 상태 표시 | 미등록 상태에서는 제공하지 않음 |
| 서랍의 왼쪽 고정 앱 | 현재 보존 상태 표시 | 등록 상태로 표시하고 해제 가능 |
| Finder | 현재 보존 상태 표시 | 제공하지 않음 |

소속 메뉴에는 서랍으로 옮기는 명령 없음.[^membership]
서랍 진입은 드래그로 수행.[^membership]

## 보존 앱의 실행 아이콘

일반 보존 앱에 실제 창이 있으면 창 카드로 표시.[^projection]
실제 창이 없으면 앱 실행용 아이콘을 하나 표시.[^projection]
보존한 일반 앱의 창 없는 대체 항목은 같은 ID의 실행 아이콘으로 교체.[^projection]
보존하지 않은 일반 앱의 대체 항목은 작업 카드 경로 유지.[^projection]
서랍 또는 왼쪽 고정 영역에 표시되는 앱에는 일반 작업 영역의 보존 아이콘을 추가하지 않음.[^projection]

기본 실행 아이콘의 왼쪽 클릭 동작은 다음과 같음.[^click]

| 상태 | 동작 |
|---|---|
| 앱 미실행 | 앱 실행 요청 |
| 앱 실행 중이며 전면 | 같은 번들 ID의 일반 앱 프로세스 숨기기 |
| 앱 실행 중이며 전면이 아님 | 숨김 해제 후 앱 열기 요청 |
| Finder에 실제 창 있음 | Finder 숨김 해제·활성화 |
| Finder에 실제 창 없음 | Finder의 새 창 열기 설정을 사용해 창 열기 |
| 실행 처리 중 | 중복 클릭 무시 |

이 표는 별도 클릭 동작을 주입하지 않은 기본 실행 아이콘의 규칙이며 서랍에서 사용.[^click]
일반 작업 영역의 보존 실행 아이콘은 실행 중이고 실제 창이 없으면 전용 다시 열기 동작 주입.[^projection]
이 경우 전면 앱이어도 숨기기 대신 일반 앱 프로세스 숨김 해제 후 앱 열기 요청.[^projection]
종료된 보존 실행 아이콘은 일반 런치 세션 사용.[^projection]
실행 대기 차단은 주입된 다시 열기 경로에도 먼저 적용.[^click]

Finder 클릭은 앱 숨기기를 수행하지 않음.[^click]
클릭 대상 프로세스는 일반 앱 활성화 정책이며 생존이 확인된 프로세스로 제한.[^click]
왼쪽 고정 아이콘에 연결한 주 창의 클릭은 [메신저 주 창 규칙](/docs/apps/messaging.md) 적용.
실제 창 카드의 클릭은 [작업 전환](/docs/taskbar/interaction.md) 참조.

실행 여부는 아이콘에 전달된 실행 표시 상태 사용.[^click]
실행 중 분기 안에서 현재 같은 번들 ID의 프로세스를 다시 조회하고, `.regular`이며 생존한 프로세스만 선택.[^click]
그중 하나라도 전면이면 선택한 프로세스 전체에 숨기기 요청.[^click]
전면 프로세스가 없으면 앱 URL을 확인한 뒤 선택한 프로세스 전체의 숨김을 해제하고 앱 열기 요청.[^click]
앱 URL을 찾지 못하면 이 분기의 숨김 해제·열기·서랍 닫기 콜백 모두 수행하지 않음.[^click]
숨기기와 일반 다시 열기 경로는 OS 반환값을 완료까지 기다리지 않음.[^click]
일반 실행 요청의 중복 차단·실패·시간 제한은 [서랍의 앱 실행 세션](/docs/apps/drawer.md#실행-중-표시)에서 정의.

Finder 실행 아이콘은 실제 창이 있으면 선택한 프로세스의 숨김을 모두 해제한 뒤 첫 프로세스 활성화.[^click]
실제 창이 없으면 사용자 Finder 새 창 설정을 따르는 `FinderNewWindowOpener`를 작업 큐에서 호출.[^click]
두 Finder 분기 모두 실행 아이콘의 열기 콜백 호출.[^click]
작업표시줄의 Finder 앱 단위 카드는 별도 카드 경로이므로 이 실행 아이콘 분기와 혼동하지 않음.[^projection][^click]

실행 아이콘 메뉴는 아이콘의 실행 표시 상태를 기준으로 구성.[^menus][^click]
미실행 상태는 열기, 실행 상태는 표시·숨기기와 종료 제공.[^menus]
실제 창이 있으면 창 목록을 앞에 배치하고, 종료는 항상 마지막 명령으로 배치.[^menus]
최근 문서는 앱별 조회를 사용하며 Finder는 최근 폴더 사용.[^click]

메뉴 순서 계산 입력은 실행 중 표시·숨김 표시·실제 창 목록 유무·소속 메뉴 유무.[^menus]
미실행이면 열기를 먼저 추가하고, 실행 중이며 실제 창이 있으면 창 목록을 먼저 추가.[^menus]
실행 중이거나 소속 메뉴가 있으면 최근 문서 영역 추가.[^menus]
그 뒤 실행 중 앱의 표시 또는 숨기기, 소속 항목, 종료 순서로 구성.[^menus]
실행 중으로 표시했어도 현재 일반 앱 프로세스가 없으면 표시·숨기기·종료 항목은 실제 메뉴에서 생략.[^click]
표시 명령은 일반 앱 전체 숨김 해제와 첫 프로세스 활성화, 숨기기는 전체 숨기기, 종료는 전체 `terminate` 요청.[^click]
Option을 누른 종료 대체 명령은 같은 일반 프로세스들에 `forceTerminate` 요청.[^click]
공통 종료 메뉴 조건은 [작업 카드 메뉴](/docs/taskbar/interaction.md#오른쪽-클릭-메뉴) 참조.

## 앱 표시 이름

이름은 번들 ID별 캐시를 사용하며 다음 우선순위로 결정.[^names]

1. 실행 중 인스턴스의 비어 있지 않은 `localizedName`.
2. 설치된 앱 URL의 Spotlight `kMDItemDisplayName`.
3. 앱 번들의 현지화 정보에서 `CFBundleDisplayName`, `CFBundleName` 순서.
4. 앱 번들의 기본 정보에서 같은 두 키 순서.
5. 앱 URL의 확장자를 제외한 마지막 경로 이름.
6. 앱 URL도 없으면 번들 ID.

설치된 앱에서 얻은 이름은 앞뒤 공백을 제거하고 끝의 `.app`을 제거.[^names]
빈 결과나 번들 ID 자체로의 대체 결과는 이름 캐시에 저장하지 않으므로 이후 조회에서 재시도.[^names]
앱 시작·종료 알림을 받으면 해당 번들 ID의 표시 이름 캐시 무효화.[^names]
창 제목과 앱 이름의 일치 여부는 표시 이름 한 개가 아닌 [메신저의 이름 집합](/docs/apps/messaging.md#제목과-앱-이름-비교)으로 판단.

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
숨김·해제 알림은 같은 세대의 상태만 갱신.[^running-state]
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

Finder는 서랍에 놓을 수 있지만 왼쪽 고정에는 등록 불가.[^membership]
시작 시 Finder의 잘못된 왼쪽 고정 소속만 제거하며, 서랍 배치와 보존은 유지.[^membership]
Finder 보존 해제 후 모든 창이 닫히면 앱 단위 항목을 숨기되, 창 추적은 계속 유지.[^projection]

## 저장과 호환 조건

`KeptAppStore`는 보존 ID를 `keptAppBundleIDsV3`에 저장하고, 화면 순서는 직접 관리하지 않음.[^kept]
화면 순서 계약은 [순서와 드래그](/docs/taskbar/ordering.md), 저장소 전체 구성은 [로컬 저장](/docs/system/storage.md) 참조.

- 현재 보존 키가 있으면 빈 배열이어도 기존 저장값으로 인정하고 재이관하지 않음.[^kept]
- 현재 보존 키가 없고 V2 키가 있으면 V2 목록과 메신저 목록을 합쳐 초기화.[^kept]
- V2 키도 없으면 V1·이전 고정·서랍·메신저 목록을 합쳐 초기화.[^kept]
- 메신저 V2 키가 있으면 빈 배열이어도 이전 메신저 키보다 우선.[^kept]
- 이전 보존·고정 키는 읽기 전용으로 유지.[^kept]
- 번들 ID 앞뒤 공백 제거와 중복 제거 후 저장.[^kept]
- Finder의 일회 등록 여부는 별도 키 `keptAppFinderSeededV1`로 관리.[^kept]

이관 입력 키의 우선순위와 결합 순서는 다음과 같음.[^kept]

| 조건 | 보존 목록 초기값 |
|---|---|
| `keptAppBundleIDsV3` 존재 | V3만 정리하여 사용 |
| V3 없음·`keptAppBundleIDsV2` 존재 | V2 뒤에 권위 있는 메신저 목록 추가 |
| V3·V2 없음 | `keptAppBundleIDs` → `pinnedAppBundleIDs` → `drawerBundleIDs` → 메신저 목록 순서로 결합 |

권위 있는 메신저 목록은 `messagingBundleIDsV2` 존재 시 해당 값, 없을 때만 `messagingBundleIDs` 사용.[^kept]
현재 키가 있지만 문자열 배열로 읽지 못하면 해당 경로의 입력을 빈 배열로 처리.[^kept]
결합한 목록은 앞뒤 공백 제거, 빈 값 제거, 첫 등장만 유지 순서로 정리.[^kept]
V3 최초 이관은 결과가 비어 있어도 키를 저장하여 이관 완료 표시.[^kept]
이관 완료 후 Finder 일회 등록을 적용하므로 이관 결과와 최종 보존 목록은 다를 수 있음.[^kept]
Finder 등록은 완료 표시를 먼저 저장하고, 아직 없는 Finder만 목록 끝에 추가.[^kept]
보존 추가는 이미 있으면 쓰기 생략, 제거는 실제 개수가 바뀔 때만 쓰기 수행.[^kept]

## 구성 요소와 회귀 테스트

| 구성 요소 | 책임 | 관련 테스트가 확인하는 조건 |
|---|---|---|
| `AppMembershipController` | 세 소속 상태의 변경 경계 | 한 상태 변경이 다른 상태를 지우지 않는지, 드래그 완료 시 보존 활성화 |
| `AppMembershipProjection` | 저장 소속에서 표시 대상 계산 | 실행·보존의 합집합, 서랍 우선순위, 중복 제거 |
| `KeptAppStore` | 보존 저장과 초기 등록 | 빈 현재 키의 우선순위, 이전 키 보존, Finder 재등록 방지 |
| `AppMembershipMenuPlan` | 위치별 소속 메뉴 | Finder 예외, 서랍의 미등록 왼쪽 고정 명령 제외 |
| `LauncherMenuPlan` | 실행 아이콘 메뉴 순서 | 창 목록·열기·숨기기 분기와 종료의 마지막 배치 |

공개 상태 변경 뒤 Finder 제외, 소속 중복 방지, 이전 저장 키 보존 조건은 `AppMembershipInvariantTests`에서 함께 확인.[^tests]
이 표는 테스트의 검증 범위이며 실제 앱 클릭·OS 동작의 실행 결과는 [검증 기준](/docs/development/verification.md)에서 구분.

[^membership]: [AppMembershipController.swift](/App/Composition/AppMembershipController.swift).
[^kept]: [KeptAppStore.swift](/App/Composition/KeptAppStore.swift).
[^projection]: [DockStripView+Projection.swift](/App/Scenes/DockStripView+Projection.swift), [DockStripView.swift](/App/Scenes/DockStripView.swift), [DockStripView+Actions.swift](/App/Scenes/DockStripView+Actions.swift), [FinderTaskbarPolicy.swift](/Core/Support/FinderTaskbarPolicy.swift).
[^menus]: [AppMembershipMenuPlan.swift](/Core/Support/AppMembershipMenuPlan.swift), [LauncherMembershipItem.swift](/App/Scenes/LauncherMembershipItem.swift), [LauncherMenuPlan.swift](/Core/Support/LauncherMenuPlan.swift).
[^click]: [LauncherChip.swift](/App/Scenes/LauncherChip.swift).
[^names]: [LauncherChip의 AppDisplayNameResolver](/App/Scenes/LauncherChip.swift), [AppDisplayNameCache.swift](/Core/Support/AppDisplayNameCache.swift).
[^running-state]: [RunningApplicationStore.swift](/App/Composition/RunningApplicationStore.swift), [RunningStateSweepDecision.swift](/Core/Support/RunningStateSweepDecision.swift).
[^running-tests]: [RunningStateSweepDecisionTests.swift](/Tests/Unit/RunningStateSweepDecisionTests.swift).
[^tests]: [AppMembershipControllerTests.swift](/Tests/Unit/AppMembershipControllerTests.swift), [AppMembershipProjectionTests.swift](/Tests/Unit/AppMembershipProjectionTests.swift), [AppMembershipInvariantTests.swift](/Tests/Unit/AppMembershipInvariantTests.swift), [KeptAppStoreTests.swift](/Tests/Unit/KeptAppStoreTests.swift), [AppMembershipMenuPlanTests.swift](/Tests/Unit/AppMembershipMenuPlanTests.swift), [LauncherMenuPlanTests.swift](/Tests/Unit/LauncherMenuPlanTests.swift).
