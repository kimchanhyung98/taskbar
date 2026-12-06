---
type: Reference
title: 메신저 배지
description: 메신저 분류, Dock 배지 읽기와 기존 목록의 호환 조건.
tags: [apps, messaging, badges]
sources:
  - id: messaging-store
    resource: taskbar 저장소의 App/Composition/MessagingAppStore.swift
    title: 기존 목록과 앱 분류를 이용한 배지 대상 판별
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift
    title: 일반 작업 영역의 배지 위치
  - id: badge-scope
    resource: taskbar 저장소의 App/Composition/AppMembershipController.swift 및 App/Entry/AppDelegate.swift
    title: 배지 읽기 대상
  - id: badge-reader
    resource: taskbar 저장소의 App/Composition/BadgeStore.swift 및 Core/Support/BadgeReadPlan.swift 및 Platform/Accessibility/DockBadgeReader.swift
    title: 시스템 Dock 배지 읽기와 캐시
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/MessagingAppStoreTests.swift 및 AppMembershipProjectionTests.swift 및 BadgeReadPlanTests.swift 및 BadgeStoreTests.swift
    title: 분류와 배지 회귀 테스트
---

# 메신저 배지

메신저 분류는 배지 읽기 대상의 판단 기준.[^messaging-store]
앱의 창과 고정 아이콘은 [일반 작업 영역](/docs/taskbar/overview.md)에 표시.[^projection]

## 분류 기준

다음 중 하나에 해당하는 비어 있지 않은 번들 ID를 메신저로 분류.[^messaging-store]

- 기존 `messagingBundleIDsV2` 목록에 포함. V2 키가 없으면 `messagingBundleIDs` 사용.
- 내장 메신저 목록에 포함.
- 앱 번들의 `LSApplicationCategoryType`이 `public.app-category.social-networking`.

내장 분류의 정확한 번들 ID는 다음 목록.[^messaging-store]

| 앱 | 번들 ID |
|---|---|
| WeChat·QQ·WeCom | `com.tencent.xinWeChat`, `com.tencent.qq`, `com.tencent.WeWorkMac` |
| DingTalk·Lark | `com.alibaba.DingTalkMac`, `com.electron.lark` |
| Messages | `com.apple.MobileSMS` |
| Telegram | `ru.keepcoder.Telegram`, `org.telegram.desktop` |
| WhatsApp·Slack·Discord | `net.whatsapp.WhatsApp`, `com.tinyspeck.slackmacgap`, `com.hnc.Discord` |
| Signal·LINE·Skype | `org.whispersystems.signal-desktop`, `jp.naver.line.mac`, `com.skype.skype` |
| Teams | `com.microsoft.teams2`, `com.microsoft.teams` |
| KakaoTalk·Messenger | `com.kakao.KakaoTalkMac`, `com.facebook.archon` |
| Mattermost·Rocket.Chat·Element·Viber | `Mattermost.Desktop`, `chat.rocket`, `im.riot.app`, `com.viber.osx` |

소셜 네트워킹 분류는 번들 ID별로 참·거짓 모두 프로세스 메모리에 캐시.[^messaging-store]
앱 URL이나 분류 값을 읽지 못하면 거짓으로 저장하며 이후 분류 조회에서 같은 캐시 사용.[^messaging-store]

## 배지 대상과 표시 위치

배지는 대상 메신저 서버에 조회하지 않고 시스템 Dock의 접근성 항목에서 읽은 문자열 사용.[^badge-reader]
읽기 대상은 메신저로 분류된 실행 중 앱에서 서랍 소속 앱을 제외한 집합.[^badge-scope]
종료된 보존 앱과 서랍 안의 앱은 기본 배지 읽기 대상에서 제외.[^badge-scope]

- 일반 작업 영역에서는 같은 앱의 가장 왼쪽 카드 하나에만 배지 표시.[^projection]
- 같은 앱의 창이 여러 개여도 배지를 모든 창에 반복하지 않음.[^projection]

창과 앱의 실제 표시 위치는 [화면 배치](/docs/windows/displays.md)의 필터 조건을 함께 적용.

일반 영역의 배지 위치는 각 화면의 최종 표시 배열에서 첫 앱 카드·실행 아이콘으로 결정.[^projection]
따라서 여러 화면에 같은 앱이 표시되면 화면마다 배지 위치가 생길 수 있음.[^projection]

## 배지 갱신과 실패

기본 설정에서 읽을 앱이 있고 작업표시줄이 논리적으로 표시된 동안 0.5초 간격으로 조회.[^badge-reader]
이전 읽기가 진행 중이면 다음 조회를 겹쳐 실행하지 않음.[^badge-reader]
읽을 앱이 없거나 작업표시줄이 숨겨지면 타이머를 멈추고, 조건 복귀 시 즉시 한 번 조회.[^badge-reader]

| 조건 | 처리 |
|---|---|
| 캐시 없음 | Dock 항목 전체 탐색 |
| 대상 목록 변경 또는 캐시 무효 | 전체 탐색 요청 |
| 캐시 생성 후 10초 이상 | 전체 탐색으로 갱신 |
| 유효한 캐시 보유 | 대상 앱의 캐시 항목만 읽기 |
| 대상 읽기에서 캐시 무효 감지 | 직전 배지 유지 후 다음 조회에서 전체 탐색 |
| 작업표시줄 숨김 | 직전 배지 유지 |
| 읽을 앱 없음 | 배지 사전 비우기 |

판정 우선순위는 대상 없음·숨김, 캐시 없음, 재탐색 요청, 캐시 나이 10초 이상, 캐시 항목 읽기.[^badge-reader]
캐시 나이는 시스템 단조 시계로 계산하며 전체 탐색 완료 시각부터 측정.[^badge-reader]
타이머 허용 오차는 0.05초이며 이전 읽기 완료를 기다리는 동안 건너뛴 조회를 누적 실행하지 않음.[^badge-reader]
읽을 ID 배열이 달라지면 재탐색 표시를 켜고 타이머 조건 재검사.[^badge-reader]
이미 타이머가 실행 중이면 다음 0.5초 조회에서 재탐색하고, 멈춘 타이머를 재개하면 즉시 조회.[^badge-reader]
전체 탐색 시작 때 재탐색 표시를 먼저 지우므로 탐색 도중 대상 변경이 생기면 다음 조회에 다시 탐색 가능.[^badge-reader]

### Dock 읽기의 입력과 실패 의미

전체 탐색은 `com.apple.dock` 프로세스의 접근성 트리에서 자식 목록 → Dock 항목 순서로 순회.[^badge-reader]
앱 연결은 표시 이름이 아닌 항목의 `AXURL`에서 읽은 앱 번들 ID 사용.[^badge-reader]
배지 문자열은 `AXStatusLabel`에서 읽고 앞뒤 공백 제거.[^badge-reader]
숫자 변환은 하지 않으므로 `3`, `99+`, `•` 같은 문자열 그대로 유지.[^badge-reader]
Dock 애플리케이션과 캐시 항목의 AX 통신 제한 시간은 0.25초.[^badge-reader]

전체 탐색 출력은 배지 사전·Dock PID와 앱별 AX 항목 캐시·앱 경로→번들 ID 캐시.[^badge-reader]
같은 번들 ID를 여러 Dock 항목에서 읽으면 나중에 탐색한 항목으로 덮어쓰기.[^badge-reader]
앱 경로 캐시는 전체 탐색 사이에 재사용하며 읽을 수 없는 번들 ID는 새 캐시에 추가하지 않음.[^badge-reader]
전체 탐색 결과는 완료 시점의 읽기 대상 집합으로 필터한 뒤 게시.[^badge-reader]

| 읽기 결과 | 의미와 다음 처리 |
|---|---|
| Dock 프로세스 없음 | 빈 배지와 캐시 없음 반환, 다음 조회에서 전체 탐색 재시도 |
| 전체 탐색의 자식·URL·배지 속성 읽기 실패 | 해당 목록·항목 제외, 남은 빈/부분 결과 게시 가능 |
| 캐시 읽기 중 Dock PID 변경·소멸 | 캐시 무효 반환 |
| 캐시 항목의 빈 문자열·비문자열·`noValue`·`attributeUnsupported` | 정상적인 배지 없음 |
| 캐시 항목의 나머지 AX 오류 | 전체 캐시 무효 반환 |
| 값이 바뀐 항목의 URL·번들 ID 재확인 실패 | 전체 캐시 무효 반환 |
| 모든 읽기와 필요한 재확인 성공 | 읽은 배지 사전 게시 |

캐시 항목 읽기는 이전 배지와 값이 바뀐 앱만 URL·번들 ID 재확인.[^badge-reader]
기존 배지가 사라진 경우도 값 변경에 포함.[^badge-reader]
대상 앱의 캐시 항목이 없으면 해당 앱을 이번 결과에서 제외.[^badge-reader]
캐시가 무효이면 부분 결과를 게시하지 않고 직전 사전을 유지한 뒤 다음 조회에 전체 탐색.[^badge-reader]
전체 탐색 실패에는 같은 직전 값 유지 규칙을 적용하지 않음.[^badge-reader]

정지·숨김·대상 변경은 진행 중 비동기 읽기를 취소하지 않음.[^badge-reader]
이미 시작한 읽기의 완료 콜백은 이후에도 도착하여 값을 게시할 수 있음.[^badge-reader]
특히 캐시 항목 읽기는 시작 시점의 대상·이전 배지를 사용하며 완료 시점의 대상 집합으로 재필터하지 않음.[^badge-reader]
읽을 대상이 비어진 직후 이전 캐시 읽기가 완료되면 이전 대상의 결과가 다시 게시될 수 있음.[^badge-reader]
타이머가 멈춘 동안에는 추가 조회가 없으므로 다음 재개·조회까지 그 결과가 남을 수 있음.[^badge-reader]

같은 배지 결과는 다시 게시하지 않음.[^badge-reader]
기존 진단 스위치로 대상 조회·일시 정지를 끄면 위 기본 경로와 다른 동작이 가능.[^badge-reader]
진단 설정은 [진단과 로그](/docs/system/diagnostics.md), 접근성 권한은 [권한](/docs/system/permissions.md) 참조.

## 기존 저장값과 구성 요소

기존 메신저 목록은 배지 분류를 위해 읽기만 함.[^messaging-store]
V2 키가 존재하면 빈 배열이나 잘못된 타입이어도 이전 목록으로 대체하지 않음.[^messaging-store]
저장값을 집합으로 읽으며 앞뒤 공백은 정리하지 않음.[^messaging-store]
목록을 새로 저장하거나 자동 등록·제외 상태를 변경하지 않음.[^messaging-store]
고정 앱 V3의 기존 이관 조건은 [앱 보존과 배치](/docs/apps/membership.md#저장과-호환-조건) 참조.

| 구성 요소 | 책임 |
|---|---|
| `MessagingAppStore` | 기존 목록·내장 목록·앱 카테고리로 메신저 분류 |
| `AppMembershipProjection` | 실행 중 앱에서 서랍 소속을 제외한 배지 대상 계산 |
| `DockStripView.makeProjection` | 화면별 가장 왼쪽 앱 카드에 배지 배치 |
| `BadgeStore`·`BadgeReadPlan`·`DockBadgeReader` | Dock 배지 조회·캐시·게시 |

## 회귀 테스트의 의미

- `MessagingAppStoreTests`: 기존 저장값의 우선순위·보존, 내장 분류, 빈 ID 제외.[^tests]
- `AppMembershipProjectionTests`: 메신저 분류 기준의 배지 대상과 서랍 제외.[^tests]
- `BadgeReadPlanTests`·`BadgeStoreTests`: 숨김·빈 대상 일시 정지, 재개 즉시 조회, 10초 재탐색, 캐시 무효 때 직전 값 유지.[^tests]

[^messaging-store]: [MessagingAppStore.swift](/App/Composition/MessagingAppStore.swift).
[^projection]: [DockStripView+Projection.swift](/App/Scenes/DockStripView+Projection.swift).
[^badge-scope]: [AppMembershipController.swift](/App/Composition/AppMembershipController.swift), [AppDelegate.swift](/App/Entry/AppDelegate.swift).
[^badge-reader]: [BadgeStore.swift](/App/Composition/BadgeStore.swift), [BadgeReadPlan.swift](/Core/Support/BadgeReadPlan.swift), [DockBadgeReader.swift](/Platform/Accessibility/DockBadgeReader.swift).
[^tests]: [MessagingAppStoreTests.swift](/Tests/Unit/MessagingAppStoreTests.swift), [AppMembershipProjectionTests.swift](/Tests/Unit/AppMembershipProjectionTests.swift), [BadgeReadPlanTests.swift](/Tests/Unit/BadgeReadPlanTests.swift), [BadgeStoreTests.swift](/Tests/Unit/BadgeStoreTests.swift).
