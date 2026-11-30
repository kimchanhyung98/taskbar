---
type: Reference
title: 도메인 용어와 상태
description: 앱·프로세스·창 카드의 식별자, 보존과 배치, 화면 귀속, 실행·관찰·파일 상태의 공통 용어.
tags: [product, domain, state]
sources:
  - id: window-model
    resource: taskbar 저장소의 Core/Model/WindowModels.swift 및 DockSnapshot.swift
    title: 창 상태와 스냅샷 계약
  - id: display-model
    resource: taskbar 저장소의 UI/ReadModel/StripItem.swift 및 App/Scenes/StripProjection.swift
    title: 창 기록과 표시 항목의 구분
  - id: tracking
    resource: taskbar 저장소의 Platform/AppTracking/AppTracker.swift
    title: 실제 창 자리와 스냅샷 직렬화
  - id: membership
    resource: taskbar 저장소의 App/Composition/AppMembershipController.swift
    title: 앱 보존·배치·왼쪽 고정의 관계
  - id: running
    resource: taskbar 저장소의 App/Composition/RunningApplicationStore.swift 및 Core/Support/LaunchGateDecision.swift
    title: 실행 상태와 실행 대기
  - id: files
    resource: taskbar 저장소의 App/Composition/PinnedFolderStore.swift 및 ShelfStore.swift
    title: 폴더 고정과 파일 참조
  - id: screens
    resource: taskbar 저장소의 Core/Support/StripDisplayFilter.swift 및 TaskbarScreenPlacement.swift
    title: 디스플레이 배치와 표시 범위
  - id: runtime-state
    resource: taskbar 저장소의 App/Composition/AppComposition.swift 및 IntentPipeline/IntentPipeline.swift
    title: 실행 세션·예상 상태·실행 피드백
  - id: settings-state
    resource: taskbar 저장소의 App/Scenes/SettingsTab.swift, App/Composition/LicenseStore.swift 및 LaunchAtLoginService.swift
    title: 진단·피드백·라이선스·로그인 항목 상태
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/AppMembershipInvariantTests.swift 및 LaunchGateDecisionTests.swift
    title: 앱 소속·실행 판정의 불변 조건
---

# 도메인 용어와 상태

작업표시줄에 보이는 항목과 시스템에서 관찰한 객체를 구분하는 공통 용어.
같은 앱이라도 창·실행 아이콘·서랍 항목이 서로 다른 단위로 나타날 수 있음.[^display-model]

## 객체와 식별자

| 용어 | 의미 | 코드상 대응 |
|---|---|---|
| 앱 | 보존·배치·메신저 설정의 대상 | bundle ID |
| 프로세스 | 현재 실행 중인 앱 인스턴스 | PID와 프로세스 시작 시각 |
| 창 기록 | 수집한 창의 상태·위치·동작 대상 | `WindowRecord` |
| 물리 창 자리 | 탭을 바꾸더라도 같은 카드를 유지할 추적 단위 | `WindowEntry.token` |
| 탭 그룹 | 하나의 카드로 묶는 네이티브 탭의 공통 식별 | `WindowRecord.groupID` |
| 창 카드 | 작업표시줄에서 사용자가 클릭하는 창 항목 | `StripItem` |
| 앱 단위 대체 기록 | 실제 창 자리가 없는 앱을 표시하기 위한 스냅샷 기록 | `app-*` ID의 `WindowRecord` |
| 보존 앱 실행 아이콘 | 창 카드 대신 앱 실행 진입점을 제공하는 표시 항목 | `StripEntry.keptApp` |
| 창 스냅샷 | 창 ID별 기록과 순서의 한 시점 상태 | `DockSnapshot` |
| 표시 구성 | 스냅샷에 앱 배치·설정·화면 조건을 적용한 결과 | `StripProjection` |
| 화면 귀속 | 창이 표시될 모니터의 식별 정보 | `displayUUID` |

식별자·표시 단위의 근거는 창 모델·표시 모델·실제 추적 경로.[^window-model][^display-model][^tracking]
프로세스 세대는 같은 PID가 다른 프로세스에 재사용되는 경우를 구분.[^running]
창의 물리적 식별과 탭 병합은 [창 추적](/docs/windows/tracking.md) 참조.

### 카드 ID와 동작 대상

| 값 | 의미 | 실제 경로의 값 |
|---|---|---|
| `WindowRecord.id` | 현재 OS 동작을 보낼 창 기록 | 실제 창은 `cgw-<CGWindowID>` |
| `WindowRecord.groupID` | 물리 창 자리의 안정적인 표시 식별 | 추적기가 부여한 자리 token |
| `StripItem.id` | 카드 식별과 순서 관리의 기준 | 그룹의 `groupID` |
| `StripItem.actionWindowID` | 클릭·활성화에 사용할 대표 창 | 선택한 대표의 `WindowRecord.id` |
| `StripItem.memberWindowIDs` | 카드에 들어온 전체 창 기록 | 입력 구성원의 창 ID 배열 |
| `WindowRecord.appID` | 스냅샷의 앱 묶음 식별 | bundle ID, 없으면 앱 이름 |

실제 `AppTracker`는 물리 창 자리마다 현재 동작 대상 창 한 개를 직렬화.[^tracking]
표시 모델은 같은 그룹의 여러 기록을 받아 하나의 카드로 병합하는 입력도 지원.[^display-model]
따라서 모든 네이티브 탭이 동시에 `memberWindowIDs`에 포함된다는 보장은 없음.[^tracking][^display-model]
대표 창은 활성 창 → 최소화·숨김이 아닌 창 → 가장 작은 CG 창 ID의 창 순으로 선택.[^display-model]
탭 전환으로 현재 CG 창 ID가 바뀌어도 자리 token을 유지하는 구조.[^tracking]
CG 창 ID·자리 token·창 카드 순서를 재실행을 넘는 영구 창 식별자로 해석하지 않음.[^tracking]

## 창 상태와 앱 상태

| 구분 | 의미 | 다른 상태와의 관계 |
|---|---|---|
| 앱 실행 표시 | 실행 상태 저장소가 일반 앱 프로세스를 추적하는 상태 | 실제 창 존재를 보장하지 않음 |
| 앱 숨김 | 앱 전체의 창을 숨긴 상태 | 창별 최소화와 별개 |
| 창 활성 | 관찰된 포커스 창 상태 | 클릭 판단에서 앱 전면 여부도 확인 필요 |
| 창 비활성 | 창은 있으나 활성 창이 아님 | 현재 Space에서 보이지 않는 상태와 동일하지 않음 |
| 창 최소화 | 특정 창이 최소화된 상태 | 앱의 다른 창은 계속 표시 가능 |
| 창 숨김 | 앱 숨김에 따라 창이 숨겨진 상태 | 해당 창이 닫혔다는 의미가 아님 |
| 창 목록 없음 | 현재 추적 결과에 적격 창이 없음 | 앱 종료와 동일하지 않음 |

창 상태는 `WindowStatus`, 실행·숨김 앱 집합은 `RunningApplicationStore`에서 관리.[^window-model][^running]
실행 상태 저장소의 신규 등록 대상은 `activationPolicy == .regular`인 프로세스.[^running]
비일반 프로세스로 전환한 앱은 재확인 뒤 실행 표시에서 제외하므로 프로세스 생존과 실행 표시가 다를 수 있음.[^running]
실제 추적 경로의 상태 선택은 앱 숨김 → 창 최소화 → 포커스이면서 앱 전면 → 비활성 순서.[^tracking]
공통 열거형에는 `closedPending`, `disappeared`도 존재.[^window-model]
현재 `AppTracker.windowStatus`가 실제 창에 발행하는 값은 `hidden`, `minimized`, `active`, `inactive` 네 가지.[^tracking]
열거형에 상태가 있다는 사실만으로 실제 추적 경로에서 그 상태를 발행한다고 해석하지 않음.

최소화·숨김·다른 Space·조회 실패는 각각 다른 조건.
목록에서 한 번 빠진 관측만으로 모든 창의 닫힘을 확정하지 않음.[^tracking]
구체적인 부재 판정은 [창 추적](/docs/windows/tracking.md)에서 관리.

`isOnDesktop`은 가상 데스크톱 Space의 소속 ID가 아님.[^window-model][^tracking]
현재 실제 창 기록에서는 `최소화 아님 && 앱 숨김 아님`, 앱 단위 대체 기록에서는 앱 전면 여부로 계산.[^tracking]
`displayUUID`는 물리 디스플레이 귀속이며 Space 전환과 별개.[^screens]

앱 단위 대체 기록은 실제 창 ID·위치를 가진 창과 별개.[^tracking]
보존 아이콘과 같은 `app-<bundle ID>` 형태를 사용하더라도 실창 존재의 근거로 사용 불가.[^display-model]
앱 단위 대체 카드는 개별 창 최소화·닫기 대상에서 제외.[^display-model]

## 보존과 배치

| 용어 | 설정의 목적 | 종료한 앱의 표시 |
|---|---|---|
| 앱 보존 | 앱 종료 후에도 실행 아이콘 유지 | 켜져 있으면 유지 |
| 일반 고정 앱 | 작업 영역에 배치된 보존 앱 | 작업 영역의 실행 아이콘 |
| 왼쪽 고정 앱 | 왼쪽 영역의 앱별 아이콘으로 통합 | 보존 설정이 켜진 경우 유지 |
| 서랍 배치 | 앱을 서랍 목록에 배치 | 보존 설정이 켜진 경우 유지 |
| 메신저 분류 | 메신저 감지와 배지 대상 판단 | 분류만으로 종료 후 아이콘을 유지하지 않음 |

보존·왼쪽 고정·서랍 소속은 동시에 설정 가능.[^membership]
서랍 배치는 작업표시줄 표시보다 우선.[^membership]
왼쪽 고정을 해제해도 보존과 서랍 소속은 유지.[^membership]
서랍의 표시 대상은 `서랍 소속 ∩ (보존 앱 ∪ 실행 앱)`.[^membership]
왼쪽 영역의 표시 대상은 `(왼쪽 고정 소속 − 서랍 소속) ∩ (보존 앱 ∪ 실행 앱)`.[^membership]
배지 조회 대상은 `실행 앱 − 서랍 소속` 중 메신저로 분류한 앱.[^membership]
배지 조회 자격과 왼쪽 영역의 배치는 동일한 집합이 아님.[^membership]
Finder는 보존·서랍 배치가 가능하지만 왼쪽 고정 등록에서는 제외.[^membership]
메뉴와 드래그의 설정 변경 차이는 [앱 보존과 배치](/docs/apps/membership.md) 참조.

## 화면 배치와 표시 범위

| 용어 | 의미 |
|---|---|
| 포인터 따라가기 | 하나의 작업표시줄을 화면 하단 머무름에 따라 옮기는 배치 |
| 화면 고정 | 선택한 디스플레이 UUID에 작업표시줄 하나를 배치 |
| 모든 화면 | 연결된 각 화면에 같은 작업 목록 표시 |
| 화면별 작업 목록 | 연결된 각 화면에 해당 화면의 창·실행 항목 표시 |
| 표시 범위 `scope` | 특정 작업표시줄 단위에 적용하는 디스플레이 UUID |
| 귀속 불명 | 창의 UUID가 없거나 현재 연결 화면 목록에 없음 |

화면별 필터에서 실행하지 않은 앱 실행 아이콘은 모든 화면에 표시.[^screens]
실제 창과 창 없는 실행 항목은 귀속 화면 한 곳에 표시.[^screens]
귀속 불명 항목은 기본 화면 UUID와 일치하는 범위에 표시.[^screens]
기본 화면 UUID도 없으면 귀속 불명 항목을 어느 화면에도 표시하지 않음.[^screens]
고정할 화면의 이름은 설명용 값이며 실제 화면 매칭은 UUID 사용.[^screens]
화면 배치의 전환·연결 해제·복귀는 [화면 배치](/docs/windows/displays.md) 참조.

## 작업 실행 중의 상태

실행 아이콘의 실행 대기와 창 동작의 예상 상태는 서로 다른 개념.[^running][^window-model]

- 실행 대기: bundle ID별 앱 실행 세션이 유지되는 상태.[^running][^runtime-state]
- 예상 상태: 활성화·최소화·숨김 요청 직후의 표시와 다음 클릭 판단에 쓰는 상태.[^window-model]
- 관찰 상태: OS에서 다시 수집한 창 기록.[^window-model]
- 실행 피드백: 개별 창 의도의 처리 중·성공·실패 상태.[^runtime-state]

예상 상태는 OS 작업의 성공 증명이나 영구 저장값이 아님.
정해진 충돌 조건이나 실제 상태 일치를 확인하거나 생성 후 4초를 초과하면 조정.[^window-model][^runtime-state]
실행 대기의 종료 사유에는 시간 초과도 있으므로 대기 종료가 창 표시 성공을 보장하지 않음.[^running]
앱 실행 세션은 실행 실패·새 실제 창·프로세스 종료·창 없는 앱 판정·20초 시간 초과로 종료 가능.[^running]
기존 창과 앱 단위 대체 기록의 존재만으로 새 창 생성 성공을 판정하지 않음.[^running][^runtime-state]
실행 피드백의 성공도 해당 동작의 반환값·후속 관찰 규칙에 따른 내부 상태.[^runtime-state]
실제 화면 결과와 전체 앱 종료를 항상 보장하는 상태로 해석하지 않음.

## 파일 참조

고정 폴더는 폴더 경로와 표시 설정의 등록.
Shelf는 파일·폴더 경로를 저장하는 임시 보관 목록.
두 기능 모두 등록만으로 원본 파일을 복제하지 않음.[^files]
Shelf의 임시 보관은 시간 만료를 뜻하지 않으며 목록은 재실행 뒤에도 유지.[^files]
Shelf에서 항목 제거·목록 비우기는 원본 파일 삭제와 별개.[^files]
`missing`은 실제 경로 부재, 접근 불가는 존재 확인 또는 읽기가 허용되지 않은 상태.[^files]
Shelf의 정리 대상은 확실히 사라진 경로이며 접근 불가 경로는 유지.[^files]
원본 파일을 이동·복사하는 동작은 [파일 이동과 드롭](/docs/files/file-transfer.md)에서 별도 구분.

## 설정·진단·연동 상태

| 용어 | 의미 | 혼동하면 안 되는 결과 |
|---|---|---|
| 로그인 실행 승인 대기 | macOS가 로그인 항목 허용을 요구하는 상태 | 이미 자동 실행이 보장된 상태 |
| 진단 보고서 | 현재 설정 창 세션에서 수집한 로컬 문자열 | 서버에 보낸 피드백 |
| 피드백 초안 | 프로세스 메모리에 보관하는 메시지·연락처·첨부 선택 | 디스크에 저장한 전송 대기열 |
| 라이선스 활성 | 저장한 코드의 오프라인 검증을 통과한 상태 | 서버 로그인 또는 결제 확인 |

진단의 창 제목 포함 선택 변경은 기존 보고서를 무효화.[^settings-state]
설정 창을 닫으면 진단 보고서는 폐기하지만 피드백 초안은 프로세스가 끝날 때까지 유지.[^settings-state]
라이선스 상태는 `unactivated`와 `activated` 두 가지이며 만료·시험 사용·서버 검증 대기 상태 없음.[^settings-state]
현재 라이선스 입력 UI 비노출 조건과 네트워크 요청 계약은 [외부 연동](/docs/system/integrations.md) 참조.

## 상태 계약을 확인하는 테스트

`AppMembershipInvariantTests`는 공개 변경 명령을 반복 적용해도 보존·서랍·왼쪽 고정의 조합 규칙이 유지되는지 확인.
`LaunchGateDecisionTests`는 새 창, 프로세스 종료·재사용, 창 없는 앱, 시간 초과의 판정 우선순위 확인.[^tests]
이 테스트는 실제 앱별 창 생성 성공이나 화면 전환을 증명하지 않음.

[^window-model]: [창 모델](/Core/Model/WindowModels.swift), [스냅샷](/Core/Model/DockSnapshot.swift).
[^display-model]: [카드 모델](/UI/ReadModel/StripItem.swift), [표시 구성](/App/Scenes/StripProjection.swift).
[^tracking]: [실제 창 자리와 스냅샷 생성](/Platform/AppTracking/AppTracker.swift).
[^membership]: [앱 소속 조정](/App/Composition/AppMembershipController.swift).
[^running]: [실행 앱 상태](/App/Composition/RunningApplicationStore.swift), [실행 대기 판단](/Core/Support/LaunchGateDecision.swift).
[^files]: [폴더 저장](/App/Composition/PinnedFolderStore.swift), [Shelf 저장](/App/Composition/ShelfStore.swift).
[^screens]: [화면 필터](/Core/Support/StripDisplayFilter.swift), [화면 배치 모델](/Core/Support/TaskbarScreenPlacement.swift).
[^runtime-state]: [앱 실행과 예상 상태](/App/Composition/AppComposition.swift), [의도 실행 피드백](/App/Composition/IntentPipeline/IntentPipeline.swift).
[^settings-state]: [진단과 피드백 세션](/App/Scenes/SettingsTab.swift), [라이선스 상태](/App/Composition/LicenseStore.swift), [로그인 실행 상태](/App/Composition/LaunchAtLoginService.swift).
[^tests]: [앱 소속 불변 조건](/Tests/Unit/AppMembershipInvariantTests.swift), [실행 대기 판단 테스트](/Tests/Unit/LaunchGateDecisionTests.swift).
