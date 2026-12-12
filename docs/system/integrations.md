---
type: Reference
title: 외부 연동과 업데이트
description: 업데이트 피드의 시작 조건과 동의한 진단 요약의 전송 계약.
tags: [integrations, updates]
sources:
  - id: updater
    resource: taskbar 저장소의 Resources/Info.plist, App/Composition/SparkleUpdateService.swift 및 Core/Support/ScheduledUpdatePresentation.swift
    title: 업데이트 피드와 상태 관리
  - id: app-entry
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift
    title: 업데이트 서비스 시작 조건
  - id: settings-flow
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift, App/Scenes/InformationSettingsView.swift 및 App/Entry/StatusMenuController.swift
    title: 업데이트 사용자 흐름
  - id: telemetry
    resource: taskbar 저장소의 App/Composition/PostHogTelemetryTransport.swift, TelemetryRecorder.swift 및 Core/Support/TelemetryEvent.swift
    title: 동의한 요약의 전송 경계
  - id: integration-tests
    resource: taskbar 저장소의 Tests/Unit/ScheduledUpdatePresentationTests.swift 및 SettingsCoordinatorTests.swift
    title: 업데이트 선택·상태 전이의 단위 테스트
  - id: telemetry-tests
    resource: taskbar 저장소의 Tests/Unit/PostHogTelemetryTransportTests.swift 및 TelemetryRecorderTests.swift
    title: 진단 전송·응답·재시도의 단위 테스트
---

# 외부 연동과 업데이트

아래 내용은 현재 코드의 계약이며 공개 업데이트 서버의 운영 상태를 보장하지 않음.
제품 결정 범위는 [제품 개요](/docs/product/overview.md) 참조.

## 구성 요소와 목적지

| 구성 요소 | 목적지·처리 | 사용자 입구 |
|---|---|---|
| `SparkleUpdateService` | 배포 번들의 HTTPS 피드·32바이트 공개키를 확인한 뒤 업데이트 시작 | 설정 → 정보 → 업데이트 확인, 메뉴 막대 아이콘에 대기 버전이 있으면 점 표시 |
| `TelemetryRecorder`·`PostHogTelemetryTransport` | 동의한 경우에만 진단 요약을 PostHog를 통해 개발자에게 전송 | 설정 → 정보 → 개발자와 진단 정보 공유 |

`AppDelegate`는 업데이트 서비스를 `SettingsCoordinator`에 주입해 메뉴 막대와 설정 창에서 상태를 공유.
진단 기록기는 설정 창에 직접 전달.[^app-entry][^settings-flow]

## 진단 전송

Release는 포함된 프로젝트 쓰기 전용 토큰과 `https://us.i.posthog.com/i/v1/analytics/events` 사용.
Debug 또는 버전에 `dev`가 포함된 개발 빌드는 `TASKBAR_POSTHOG_TEST_TOKEN`이 없으면 전송 미구성 상태.
`TASKBAR_POSTHOG_HOST`로 지정하는 주소도 HTTPS 루트만 허용.
개인 API 키·사용자 정보·쿼리·fragment·추가 경로는 구성에서 거부.[^telemetry]

사용자 동의 이후에만 전용 세션 생성.
쿠키·자격증명 저장소·캐시를 비활성화하고 리다이렉트를 거부.
요청 제한 시간은 10초.
HTTP 200 응답은 이벤트별로 `ok`·`warning`을 성공으로, `retry`를 재시도 대상으로 처리하고 나머지는 폐기.
HTTP 404·408·429·5xx와 취소를 제외한 네트워크 오류도 재시도 대상.
공유를 끄면 진행 요청을 취소하고 이전 세대의 응답을 무시.[^telemetry]

전송 항목·횟수·보존 제한은 [진단과 로그](/docs/system/diagnostics.md) 참조.
단위 테스트는 격리된 URLProtocol 대역으로 검증하며 실제 서버 수집 상태를 입증하지 않음.[^telemetry-tests]

## 업데이트 시작과 선택

임시 실행 위치가 아닌 Release 앱에서 `AppDelegate`가 업데이트 서비스 시작.
손쉬운 사용 권한 승인 완료 여부와 별개로 시작 가능.
읽기 전용 볼륨·App Translocation의 임시 복사본에서는 시작 생략.[^app-entry]
설치 위치 판단은 [권한과 복구](/docs/system/permissions.md) 참조.

현재 `Info.plist`의 초기값은 `SUEnableAutomaticChecks: true`, `SUAutomaticallyUpdate: true`, `SUScheduledCheckInterval: 21600`초.
사용자의 이후 선택은 Sparkle에서 보관하며 `AppSettingsStore`에 중복 저장하지 않음.[^updater]
자동 확인을 끄면 설정 창의 `자동 다운로드 및 설치` 항목 비활성화.
이때 저장된 자동 다운로드 선택 자체를 지우거나 이미 준비된 설치를 취소하는 별도 코드는 없음.

- 설정 → 정보 → 업데이트 확인을 선택하면 Sparkle의 수동 확인 화면 표시.
- 설치 준비가 끝나면 같은 버튼이 재시작하여 업데이트로 변경.
- `canCheckForUpdates`가 `false`이면 버튼 비활성화.[^settings-flow]

상태를 비동기로 반영하기 전의 연속 요청은 Sparkle까지 전달될 수 있음.
실제 중복 업데이트 세션의 시작은 Sparkle이 차단.[^updater]

정보 영역의 베타 업데이트 받기는 기본 끄기.
켜면 새 업데이트 확인에서 정식과 `beta` 채널을 함께 허용하고, 끄면 정식 채널만 허용.
선택은 앱 재실행 뒤에도 복원하며 테마 변경·일반 구성 가져오기·설정 초기화로 바꾸지 않음.
변경할 때 자동 확인이 켜져 있으면 다음 확인을 다시 예약.
이미 찾거나 다운로드한 업데이트의 진행·설치는 취소하지 않으므로 설정 화면에도 적용 범위를 안내.[^updater][^settings-flow]

Release는 `SUFeedURL`의 HTTPS 주소와 `SUPublicEDKey`의 Base64 32바이트 Ed25519 키를 함께 검증.
기본 `Info.plist`에는 두 값이 없으므로 업데이터 시작·수동 확인 모두 비활성화.
Debug는 배포 설정 유무와 관계없이 비활성화.
앱 실행 시 환경변수로 피드를 덮어쓰는 기능은 제거.[^updater]
공개 패키징은 서명 전에 번들에 피드와 공개키를 넣음.
입력·검증 조건은 [배포](/docs/development/release.md) 참조.

### 상태와 전이

`start()`는 유효한 피드가 있고 컨트롤러가 없을 때만 한 번 생성.
`canCheckForUpdates`는 초기 `false`에서 Sparkle의 KVO 값을 주 실행 컨텍스트로 전달.[^updater]

| 상태 | 초기값·의미 |
|---|---|
| `pendingUpdateVersion` | `nil`, 사용자 선택을 기다리는 `displayVersionString` |
| `isPendingUpdateDownloaded` | `false`, `.downloaded` 또는 `.installing` 단계 도달 여부 |
| `isPendingUpdateReadyToInstall` | `false`, `.installing` 단계 또는 종료 시 설치 준비 완료 여부 |
| `announcedVersion` | `nil`, 이번 프로세스에서 자동 확인 안내로 전면 표시한 버전 |
| `showsPreparedUpdateAfterCycle` | `false`, 자동 다운로드 주기 종료 뒤 추가 확인 필요 여부 |

위 상태는 서비스 메모리에 보관.
`announcedVersion`은 앱 재실행 시 초기화되므로 같은 버전도 다시 안내 가능.[^updater]
`.downloaded`는 관리자 인증 등이 더 필요할 수 있는 단계로 설치 준비 완료와 구분.[^updater]

| 이벤트·조건 | 상태 변경과 처리 |
|---|---|
| 업데이트 화면 표시 직전 | 대기 버전 저장, 도달한 다운로드·설치 준비 플래그를 켜고 추가 확인 예약 해제 |
| 자동 확인의 버전이 `announcedVersion`과 다름 | 표시 직전에 해당 버전을 기록하고 앱을 앞으로 가져오기 |
| 자동 확인에서 같은 버전 재발견 | `shouldProceedWithUpdate`에서 대기 버전을 유지하고 오류를 던져 UI 생성 전 주기 종료 |
| 내려받은 대기 버전과 `announcedVersion` 일치 | `mayPerform`에서 백그라운드 확인 자체 중단 |
| 사용자 직접 확인 | 두 반복 억제 조건을 통과하고 Sparkle 화면 사용 |
| 종료 시 설치 준비 완료 | 대기 버전과 두 플래그 설정, 아직 알리지 않은 버전이면 추가 확인 예약 |
| 설치 또는 건너뛰기 선택 | 대기 버전과 두 플래그 초기화 |
| 업데이트 창 닫기·알 수 없는 선택값 | 현재 대기 상태 유지 |
| 업데이트 없음 | 대기 버전과 두 플래그 초기화 |

버전 판단은 표시 문자열의 같음 여부만 사용하며 버전 대소 비교는 수행하지 않음.
사용자 직접 확인은 `announcedVersion`을 갱신하지 않음.[^updater]
이미 내려받은 업데이트의 반복 확인 억제에는 설치 준비 완료 여부가 아닌 다운로드 여부 사용.[^updater]

자동 다운로드 완료의 `willInstallUpdateOnQuit`는 즉시 설치 콜백을 호출하지 않고 `false` 반환.
이후 `didFinishUpdateCycleFor`는 추가 확인 예약을 먼저 해제한 뒤 자동 확인이 켜져 있을 때만 백그라운드 확인 요청.
해당 완료 콜백은 전달된 오류 유무를 별도 분기 조건으로 사용하지 않음.[^updater]
확인·다운로드 중 확인 버튼의 사용 가능 상태는 Sparkle의 `canCheckForUpdates`에서 전달.
네트워크 오류와 설치 결과의 사용자 화면은 Sparkle 담당.[^updater][^settings-flow]
반복 억제를 위해 던지는 내부 오류는 `io.github.kimchanhyung98.taskbar.update` 도메인의 코드 `1`·`2` 사용.[^updater]

## 관련 테스트가 확인하는 계약

| 테스트 | 확인 계약 |
|---|---|
| `ScheduledUpdatePresentationTests` | 최초·반복·수동 안내, 내려받은 업데이트의 재확인 조건, 베타 참여의 기본값·저장·복원·채널 선택 |
| `SettingsCoordinatorTests` | 공유 업데이트 서비스와 설정 전달 |

테스트는 업데이트 선택과 서비스 전달을 확인하며 실제 외부 서버 성공을 보장하지 않음.[^integration-tests]

[^updater]: [Info.plist](/Resources/Info.plist), [SparkleUpdateService](/App/Composition/SparkleUpdateService.swift), [ScheduledUpdatePresentation](/Core/Support/ScheduledUpdatePresentation.swift).
[^app-entry]: [AppDelegate](/App/Entry/AppDelegate.swift).
[^settings-flow]: [업데이트 상태와 명령](/App/Composition/SettingsCoordinator.swift), [정보 설정](/App/Scenes/InformationSettingsView.swift), [메뉴 막대 표시](/App/Entry/StatusMenuController.swift).
[^integration-tests]: [ScheduledUpdatePresentationTests](/Tests/Unit/ScheduledUpdatePresentationTests.swift), [SettingsCoordinatorTests](/Tests/Unit/SettingsCoordinatorTests.swift).
[^telemetry]: [PostHogTelemetryTransport](/App/Composition/PostHogTelemetryTransport.swift), [TelemetryRecorder](/App/Composition/TelemetryRecorder.swift), [TelemetryEvent](/Core/Support/TelemetryEvent.swift).
[^telemetry-tests]: [PostHogTelemetryTransportTests](/Tests/Unit/PostHogTelemetryTransportTests.swift), [TelemetryRecorderTests](/Tests/Unit/TelemetryRecorderTests.swift).
