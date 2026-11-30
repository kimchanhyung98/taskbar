---
type: Playbook
title: 프로젝트 재구성 기준
description: 문서 기반 구현의 작업 순서, 전체 기능 대응표, 입력별 기대 결과와 외부 입력 경계.
tags: [reconstruction, acceptance, specification]
sources:
  - id: policy
    resource: 오너가 지정한 taskbar 프로젝트 방침
    title: 제품 목표·문서·실행 제약
  - id: composition
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift 및 App/Composition/AppComposition.swift
    title: 실제 제품 구성과 수명
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift 및 UI/ReadModel/StripItem.swift
    title: 표시 구성 계약
  - id: build
    resource: taskbar 저장소의 macos-dock-cc-v2.xcodeproj/project.pbxproj, Resources 및 Makefile
    title: 빌드·리소스·검사 입력
  - id: tests
    resource: taskbar 저장소의 Tests/Unit 및 Tools/WindowLab/Scenarios
    title: 기능별 입력과 기대 결과
---

# 프로젝트 재구성 기준

문서의 계약으로 구성 요소를 구현하고, 입력별 기대 결과로 동작을 확인하는 절차.
제품 목표·현재 구현·미정 사항을 분리하는 기준은 [제품 범위](/docs/product/overview.md).
현재 구현에 없는 시작 버튼·시작 메뉴를 기존 기능으로 추가하지 않는 범위.[^policy][^composition]

문서별 책임:

- 제품 문서: 사용자 목적·용어·기능 진입점.
- 도메인 문서: 상태·분기·우선순위·저장·실패 처리.
- 데이터 계약: 필드·타입·식별자·좌표·상태 소유권.
- 빌드 문서: 타깃·의존성·리소스·검사·서명 조건.
- 이 문서: 구현 순서와 기능 간 연결·완료 기준.

문서 안의 코드 링크는 근거 추적용.
핵심 판단을 소스 링크나 테스트 이름만으로 대신하지 않는 작성 기준.

## 선행 결정과 외부 입력

| 항목 | 현재 조건 | 재구성 시 필요한 입력 |
|---|---|---|
| 제품 기능 | 창 전환·앱 보존·서랍·파일·다중 화면 등 현재 구현 | 아래 도메인 명세 |
| 앱 식별 | 기존 bundle ID `com.caye.macosdockcc.v2`의 실행 금지 | 독립 실행을 위한 식별자·서명 결정 |
| 최소 OS·SDK | 실행 대상 macOS 12, 현재 CI Xcode 26 | 같은 SDK 또는 호환성을 확인한 빌드 환경 |
| 아이콘·이미지 | `Resources` 원본 사용 | 리소스 파일, 시각 디자인 세부는 문서 범위에서 제외 |
| 번역 | 영어 원문 키·16개 언어 카탈로그 | 동일 문구가 필요하면 카탈로그 원본 |
| 업데이트 | 기존 Sparkle feed·공개키 설정 | taskbar 배포 목적지·서명 키·업데이트 정책 결정 |
| 피드백·이메일 | 기존 외부 웹사이트 요청 구현 | 해당 서버 계약과 실제 운영 권한 |
| 서명·공증 | 개발·배포 인증서와 Keychain 자격 필요 | 인증서 개인키·공증 자격 |
| 라이선스 | 로컬 검증기 존재, UI 기능 플래그 비활성 | 기능 활성화 결정과 발급 개인키 |

외부 자격·리소스 원본은 문서의 텍스트로 복구할 수 없는 입력.[^build]
서버 내부 구현은 이 저장소에 포함되지 않는 범위.
요청·응답·실패 계약은 [외부 연동](/docs/system/integrations.md)에서 관리.
taskbar 릴리스 방식은 미정이며 기존 스크립트·도메인의 운영 상태를 추정하지 않는 기준.[^policy]

## 구현 순서

1. [빌드 구성](/docs/development/build.md)과 [소스 타깃](/docs/development/targets.md)에 맞는 앱·검사·CLI 경계 생성.
2. [공통 데이터 계약](/docs/development/data-contracts.md)의 창·스냅샷·요청·표시 타입 정의.
3. [저장 계약](/docs/system/storage.md)에 맞는 defaults·파일 저장소 구현.
4. [설정](/docs/system/settings.md)의 기본값·보정·초기 설치 처리 연결.
5. [권한 상태기계](/docs/system/permissions.md)와 앱 시작·중단 경계 구현.
6. [AX 읽기·제어](/docs/windows/accessibility.md)와 [창 추적](/docs/windows/tracking.md) 구현.
7. [앱 소속](/docs/apps/membership.md)과 실행 앱 상태를 창 목록과 별도로 구성.
8. [카드 투영](/docs/taskbar/overview.md)과 [작업 실행](/docs/taskbar/interaction.md) 연결.
9. [순서·드래그](/docs/taskbar/ordering.md)와 [서랍](/docs/apps/drawer.md) 연결.
10. [왼쪽 고정·메신저](/docs/apps/messaging.md)와 배지 감시 연결.
11. [화면 배치](/docs/windows/displays.md), [패널](/docs/taskbar/panels.md), [전체 화면](/docs/windows/fullscreen.md) 연결.
12. [폴더](/docs/files/folders.md)·[Shelf](/docs/files/shelf.md)·[휴지통](/docs/files/trash.md)에 [파일 이동](/docs/files/file-transfer.md) 연결.
13. [입력](/docs/system/input.md)·[진단](/docs/system/diagnostics.md)·[외부 연동](/docs/system/integrations.md) 연결.
14. [WindowLab](/docs/development/window-lab.md)의 별도 관찰·시나리오 경로 구성.
15. 아래 입력별 기대 결과와 [검증 절차](/docs/development/verification.md) 확인.

전체 연결과 생성·종료 순서는 [아키텍처](/docs/development/architecture.md) 기준.[^composition]
순수 판단·파일 작업·OS 경계의 테스트를 분리해 실패 지점을 구분하는 구성.[^tests]

## 기능과 구성 요소 대응

| 구현 단위 | 필요한 책임 | 기준 문서 |
|---|---|---|
| 앱 진입·수명 | `MacOSDockCCV2App`, `AppDelegate`, 서비스 생성·시작·중단·종료 | [아키텍처](/docs/development/architecture.md) |
| 공통 상태 | 원본 창·카드·슬롯·예상 상태·동작 요청 | [데이터 계약](/docs/development/data-contracts.md) |
| 프로세스·창 수집 | `AppTracker`, `AppWindowObserver`, CG 목록, PID 세대·이벤트·주기 조정 | [창 추적](/docs/windows/tracking.md) |
| OS 창 실행 | `AXWindowReader`, `AXElementCache`, `PlatformActionExecutor`, Finder 창 열기 | [손쉬운 사용](/docs/windows/accessibility.md) |
| 동작 계획·피드백 | `LifecycleActionPlanner`, `IntentPipeline`, 예상 상태·중복 요청·실행 대기 | [작업 실행](/docs/taskbar/interaction.md) |
| 앱 소속·실행 상태 | `AppMembershipController`, 보존·서랍·왼쪽 고정 저장소, `RunningApplicationStore` | [앱 보존과 배치](/docs/apps/membership.md) |
| 앱 이름·주 창·배지 | 앱 이름 캐시, 메신저 등록, 주 창 흡수, Dock 배지 읽기 | [왼쪽 고정과 메신저](/docs/apps/messaging.md) |
| 일반 표시 | `StripItem`, `StripProjection`, 제목·전면 표시·흡수·필터 | [카드와 영역](/docs/taskbar/overview.md) |
| 순서·드래그 | 순서 저장소, `DragController`, 블록 착지·교차 화면·외부 드롭 | [순서와 드래그](/docs/taskbar/ordering.md) |
| 서랍·앱 실행 | 검색·정렬·앱 메뉴·실행 URL 선택·창 생성 대기 | [서랍](/docs/apps/drawer.md) |
| 화면 구성 | `DisplayTopologyStore`, `TaskbarScreenOrchestrator`, 화면 귀속·이동·창 피하기 | [화면 배치](/docs/windows/displays.md) |
| 패널 수명 | `PanelCoordinator`, 숨김 이유·입력 감시·서랍·팝업·커서·툴팁 | [패널과 자동 숨김](/docs/taskbar/panels.md) |
| 전체 화면 | 입력 의도·CG/AX 분류·Space 전환·별도 overlay Space | [전체 화면](/docs/windows/fullscreen.md) |
| 폴더 | 경로·정렬·표시 방식 저장, 내용 읽기·감시·탐색·메뉴 | [고정 폴더](/docs/files/folders.md) |
| Shelf | 임시 참조·중복·부팅 세션·원본 열기·삭제·외부 드래그 | [Shelf](/docs/files/shelf.md) |
| 휴지통 | 권한별 상태·열기·비우기·감시·Finder 카드 흡수 | [휴지통](/docs/files/trash.md) |
| 파일 작업 | 제공자 읽기·정규화·동일 볼륨 이동·다른 볼륨 복사·충돌 | [파일 이동](/docs/files/file-transfer.md) |
| 설정 화면 | 6개 탭·메뉴·세션 상태·부작용 조정·로그인 항목·원래 Dock | [설정](/docs/system/settings.md) |
| 입력·첫 실행 | Carbon 단축키·휠 반전·환경 정리·설치 이력·안내 | [입력과 첫 실행](/docs/system/input.md) |
| 권한 복구 | 설치 위치·AX 권한·watchdog·복구 세대·재실행 | [권한과 복구](/docs/system/permissions.md) |
| 저장 | defaults 키·JSON 필드·파일 경로·오류·마이그레이션 | [저장](/docs/system/storage.md) |
| 진단 | 문제 로그·인벤토리 로그·스냅샷·보고서·세션·개인정보 | [진단](/docs/system/diagnostics.md) |
| 외부 연동 | 업데이트·피드백·이메일 요청·오프라인 라이선스 | [외부 연동](/docs/system/integrations.md) |
| 진단 CLI | 독립 파이프라인·JSON 재생·실제 창 제어 명령 | [WindowLab](/docs/development/window-lab.md) |
| 개발 도구 | lint·포맷·단위 테스트·가용성·패키징 | [빌드](/docs/development/build.md), [검증](/docs/development/verification.md) |

현재 구성 루트와 표시 소비 지점의 책임을 기준으로 한 대응표.[^composition][^projection]
시각 효과·색상·아이콘 형태는 프로젝트 문서 범위에서 제외.[^policy]
행동에 영향을 주는 패널 활성화·Space 소속·좌표·히트 테스트·드래그 경계는 기능 문서에 포함.

## 입력별 기대 결과

재구성한 구현이 충족해야 할 대표 계약.
상세 수치·추가 예외는 연결한 도메인 문서의 판단표를 함께 적용.[^tests]

| 입력·전제 | 기대 결과 | 확인 계층 |
|---|---|---|
| 실행 중인 앱에 서로 다른 안정 그룹의 적격 창 2개 | 같은 앱의 두 카드 구성, 앱별 카드 수 2 | 모델·투영 |
| 같은 안정 그룹의 네이티브 탭 2개 | 카드 1개, 탭 변경 후 카드 ID 유지 | 추적·투영 |
| 그룹 대표 탭 전환 | 제목·동작 대상 갱신, 그룹 닫기는 모든 구성원 대상 | 모델·실행 |
| 실제 전면 창의 카드 클릭 | 형제 창 활성화 진행 등 예외가 없으면 최소화 요청 | 계획 |
| 다른 앱이 전면인 동안 원본에 `active`가 남은 카드 클릭 | 현재 전면 여부를 다시 확인해 활성화 요청 | 계획 |
| 일반 앱 대체 카드 클릭 | 전면 앱이면 숨기기, 아니면 활성화 | 계획 |
| Finder 대체 카드 클릭 | 숨기기 대신 창 열기·포커스 경로 | 계획·OS |
| 최소화·활성화 연속 요청 | 예상 상태로 다음 클릭 계획, 닫기·종료의 중복 잠금과 분리 | 실행 |
| 보존 앱의 마지막 창 닫힘·프로세스 유지 | 실행 표시를 창 목록 부재만으로 종료 처리하지 않음 | 실행 앱 상태 |
| 보존 앱 종료·재실행 | 종료 아이콘 유지 후 실제 카드로 전환, 사용자 앱 순서 유지 | 소속·순서 |
| 보존·서랍·왼쪽 고정이 모두 켜진 앱 | 서랍 표시 우선 | 소속·투영 |
| 왼쪽 고정 해제 | 보존·서랍 설정 유지 | 소속 |
| 서랍 미보존 앱 종료 | 표시 대상에서 제외, 설정 소속과 표시 집합 구분 | 서랍 |
| 메신저 자동 등록 조건 충족 | 주 창 식별 가능 시 최초 등록·보존 초기화 | 메신저 |
| 메신저의 추가 창 생성 | 주 창만 왼쪽 고정으로 흡수, 추가 창은 일반 영역 | 투영 |
| 화면별 분리 모드에서 유효 화면 UUID가 있는 창 분산 | 각 귀속 화면에 표시 | 화면·투영 |
| 실행 중인 창 없는 일반 보존 앱, 화면별 분리 모드 | 하나의 화면에 표시 | 화면·투영 |
| 종료한 일반 보존 앱, 여러 작업표시줄 표시 | 종료 아이콘을 모든 작업표시줄에 표시 | 화면·투영 |
| 최소화·숨김 중 화면 프레임 조회 불가 | 마지막 유효 화면 귀속 유지 | 추적·화면 |
| 화면 연결 해제 | 화면 집합 재계산, 해제된 패널 정리 | 패널 |
| 자동 숨김 중 서랍·팝업 열림 | 해당 상호작용 동안 edge 자동 숨김 억제 | 패널 |
| 전체 화면 진입 직전 입력 의도 | 예측·확정·취소 조건에 따라 패널 숨김 조정 | 전체 화면 |
| AX 창 목록 읽기 실패 | 성공한 빈 목록과 구분, 해당 실패 경로의 기존 상태 보존 | 추적 |
| 창 추적·권한 복구에서 오래된 PID·세대의 비동기 결과 도착 | 현재 상태 적용 제외 | 추적·권한 |
| 앱 재실행 | 영구 저장값 복원, 창 스냅샷·예상 상태는 새 관찰로 구성 | 저장·수명 |
| 같은 부팅 세션에서 Shelf 재실행 | 존재하는 경로 참조 복원 | 파일·저장 |
| Mac 재부팅 후 Shelf 시작 | 이전 부팅의 임시 참조 제거 | 파일·저장 |
| 같은 볼륨의 일반 파일 드롭 | 충돌 조건을 통과하면 이동 | 파일 |
| 다른 볼륨으로 파일 드롭 | 임시 복사 후 확정, 원본 유지 | 파일 |
| 대상에 같은 이름 존재 | 덮어쓰지 않고 실패 결과 반환 | 파일 |
| 권한 상실 확인 | 패널·관련 감시 중단, 복구 안내와 재실행 상태 전이 | 권한 |
| 임시 DMG 복사본 시작 | 설치 안내, 기존 인스턴스 종료·단축키·업데이트 생략 | 시작 수명 |
| 진단 보고서의 제목 포함 옵션 꺼짐 | 보고서의 창 제목 제거, 다른 로그의 정책과 별도 | 진단 |
| 잘못된 라이선스 문자열 | 서명·페이로드 검증 단계에 맞는 오류, 네트워크 검증 없음 | 순수 검증·저장 |
| 업데이트 다운로드 완료 | 다운로드 상태와 설치 시작 상태 구분 | 업데이트 |

표의 `OS`·전체 화면·권한 항목은 실제 앱·다중 화면·시스템 상태 확인 필요.
순수 모델 테스트의 성공을 실제 AX 쓰기 성공으로 해석하지 않는 기준.
AX·CG의 읽기 실패 처리도 동일하다고 일반화하지 않는 기준.
파일 콜백의 세대·취소 검사는 경로별로 다르며, Finder 미리보기·드롭 제공자의 늦은 결과 적용 조건은 [폴더](/docs/files/folders.md)와 [파일 이동](/docs/files/file-transfer.md) 기준.

## 완료 판정

1. 모든 저장 키·필드·enum·기본값을 해당 문서와 대조.
2. 모델 ID·동작 ID·화면 UUID를 혼용하지 않았는지 확인.
3. 기능별 정상·빈 값·실패·재시도·시간 초과 입력 확인.
4. 비동기 결과의 세대·대상·현재 세션 적용 조건 확인.
5. 앱·WindowLab·검사의 각 빌드 타깃 확인.
6. 현지화·디버그 등록 lint 실행.
7. 단위 테스트 실행 개수와 실패 개수 확인.
8. 빌드 로그의 macOS 가용성 경고 확인.
9. 실행 가능한 식별·서명 환경에서 OS 동작 확인.
10. 구현 차이가 있으면 해당 문서의 현재 계약과 미정 사항 구분.

현재 source 분석, 단위 테스트, 실제 GUI 확인, 서버 응답, 배포 검증은 서로 다른 증거 계층.
문서 형식·링크 검사만으로 독립 재구성 성공을 판정하지 않는 기준.
문서만 보고 구현한 별도 앱의 동등성 검증은 별도 실행 결과가 필요한 단계.

[^policy]: 오너가 지정한 taskbar 프로젝트 방침.
[^composition]: [앱 구성 루트](/App/Entry/AppDelegate.swift), [창 런타임](/App/Composition/AppComposition.swift).
[^projection]: [표시 구성](/App/Scenes/DockStripView+Projection.swift), [카드 모델](/UI/ReadModel/StripItem.swift).
[^build]: [Xcode 프로젝트](/macos-dock-cc-v2.xcodeproj/project.pbxproj), [리소스](/Resources), [검사 명령](/Makefile).
[^tests]: [단위 테스트](/Tests/Unit), [WindowLab 시나리오](/Tools/WindowLab/Scenarios).
