---
type: Reference
title: 왼쪽 고정과 메신저
description: 왼쪽 고정 앱의 자동 등록·주 창 선택·배지 읽기와 저장 조건.
tags: [apps, messaging, badges]
sources:
  - id: messaging-store
    resource: taskbar 저장소의 App/Composition/MessagingAppStore.swift
    title: 메신저 분류·왼쪽 고정·자동 등록 제외
  - id: admission
    resource: taskbar 저장소의 Core/Support/MessagingZoneAdmission.swift 및 App/Entry/AppDelegate.swift
    title: 자동 등록의 주 창 식별 조건
  - id: app-names
    resource: taskbar 저장소의 Core/Support/AppDisplayNameCache.swift 및 App/Scenes/LauncherChip.swift 및 Tests/Unit/AppNameRegistryTests.swift
    title: 제목과 앱 이름의 일치 및 이름 집합 유지
  - id: main-window
    resource: taskbar 저장소의 Core/Support/MessagingMainWindowDecision.swift
    title: 왼쪽 고정 아이콘의 주 창 선택
  - id: projection
    resource: taskbar 저장소의 App/Scenes/DockStripView+Projection.swift 및 App/Scenes/DockStripView+Actions.swift 및 App/Scenes/DockStripView.swift
    title: 주 창 흡수와 앱 전체 동작
  - id: badge-scope
    resource: taskbar 저장소의 App/Composition/AppMembershipController.swift
    title: 배지 읽기 대상
  - id: badge-reader
    resource: taskbar 저장소의 App/Composition/BadgeStore.swift 및 Core/Support/BadgeReadPlan.swift 및 Platform/Accessibility/DockBadgeReader.swift
    title: 시스템 Dock 배지 읽기와 캐시
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/MessagingAppStoreTests.swift 및 MessagingZoneAdmissionTests.swift 및 MessagingMainWindowDecisionTests.swift 및 AppMembershipProjectionTests.swift 및 BadgeReadPlanTests.swift 및 BadgeStoreTests.swift
    title: 자동 등록·주 창·배지 회귀 테스트
---

# 왼쪽 고정과 메신저

왼쪽 고정 영역은 앱 하나당 아이콘 하나를 유지하고, 식별한 주 창을 그 아이콘에 연결하는 영역.[^projection]
별도 대화창 등 나머지 실제 창은 일반 작업 영역에 표시.[^projection]
앱의 메신저 분류는 배지 읽기 기준이며, 왼쪽 고정 영역의 소속과 별도로 판별.[^messaging-store]

## 두 가지 분류

| 구분 | 판단 기준 | 사용처 |
|---|---|---|
| 왼쪽 고정 소속 | 저장한 `MessagingAppStore.bundleIDs` | 왼쪽 아이콘 표시와 주 창 연결 |
| 메신저 분류 | 왼쪽 고정 소속, 내장 메신저 목록, 소셜 네트워킹 앱 분류 중 하나 | 읽지 않은 메시지 배지 대상 판단 |

소셜 네트워킹 분류는 앱 번들의 `LSApplicationCategoryType`이 `public.app-category.social-networking`인지 확인.[^messaging-store]
내장 목록에는 Messages·Telegram·WhatsApp·Slack·Discord·Signal·LINE·Teams·KakaoTalk 등 앱 번들 ID 포함.[^messaging-store]
목록에 있다는 사실만으로 왼쪽 고정에 자동 등록하지 않음.[^admission]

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

왼쪽 고정 해제는 자동 재등록을 막지만 내장 목록과 소셜 네트워킹 분류를 제거하지 않음.[^messaging-store]
따라서 내장 메신저의 왼쪽 고정을 해제해도 일반 작업 영역에서 배지 대상 유지.[^messaging-store]
별도 분류 근거가 없는 앱은 수동 왼쪽 고정이 메신저 분류의 근거이며, 해제하면 그 근거도 제거.[^messaging-store]

## 자동 등록

다음 조건을 모두 만족하는 새 앱만 자동 등록.[^messaging-store][^admission]

1. 앱이 실행 중인 상태.
2. 아직 왼쪽 고정 소속에 없고 자동 등록 제외 목록에도 없는 상태.
3. 내장 메신저 목록 또는 소셜 네트워킹 앱 분류에 해당.
4. 앱 이름과 제목이 일치하는 실제 창 존재.

앱 단위 대체 항목은 실제 창 식별 근거로 사용하지 않음.[^admission]
자동 등록은 창 스냅샷을 갱신할 때 평가.[^admission]
한 번 등록한 뒤에는 주 창을 닫거나 제목이 달라져도 소속 유지.[^messaging-store]

자격 검사 입력은 번들 ID·창 제목·앱 단위 대체 여부의 창 사실 배열.[^admission]
출력은 제목 일치 실제 창이 하나 이상 있는 번들 ID 집합.[^admission]
같은 앱의 첫 일치 후에는 나머지 창 검사를 생략.[^admission]
자동 등록은 실행 중 집합을 순회하며 자격을 갖춘 새 ID를 기존 소속 끝에 추가.[^messaging-store]
집합 순회이므로 같은 갱신에서 여러 앱이 처음 등록될 때 가나다순·실행순을 보장하지 않음.[^messaging-store]
새 ID가 하나 이상일 때만 소속 저장하고, 새 ID 배열을 호출자에게 반환하여 보존 활성화.[^messaging-store]

**Pin to Left Side of Taskbar**를 통한 수동 등록은 제목 일치 조건을 요구하지 않음.[^messaging-store]
Finder 등록 제한과 새 소속의 보존 활성화는 [앱 보존과 배치](/docs/apps/membership.md) 참조.

## 해제와 다시 등록

- 왼쪽 고정 해제 시 소속 제거와 자동 재등록 제외 상태 저장.[^messaging-store]
- 이후 자동 탐지로 같은 앱을 다시 추가하지 않음.[^messaging-store]
- 수동 등록 시 자동 재등록 제외 상태 해제.[^messaging-store]
- 서랍으로 옮기는 동작은 왼쪽 고정 소속을 해제하지 않음.[^projection]
- 서랍에 있는 동안 왼쪽 고정 아이콘을 숨기고, 꺼내면 공통 표시 조건에 따라 다시 표시.[^projection]

서랍·보존과의 우선순위는 [앱 보존과 배치](/docs/apps/membership.md)의 표시 조건 적용.

## 제목과 앱 이름 비교

제목 비교는 앞뒤 공백 제거 후 소문자로 바꾼 정확한 문자열 일치.[^app-names]
부분 문자열·유사도·읽지 않은 메시지 수 제거 방식은 사용하지 않음.[^app-names]
비교할 제목이 비어 있으면 항상 불일치.[^app-names]

앱별 허용 이름 집합은 다음 합집합.[^app-names]

- 현지화·기본 번들 정보의 `CFBundleDisplayName`과 `CFBundleName`.
- 앱 URL의 `.app` 확장자를 제외한 마지막 경로 이름.
- 성공적으로 관측한 실행 앱의 `localizedName`.
- 제품별 명시적 별칭.

현재 제품 별칭은 `com.tencent.xinWeChat`의 `weixin` 하나.[^app-names]
이 별칭은 다른 앱의 같은 제목에는 적용하지 않음.[^app-names]
번들 이름은 캐시 항목 생성 때 읽고, 실행 이름을 아직 얻지 못했으면 이후 조회마다 재시도.[^app-names]
비어 있지 않은 실행 이름을 한 번 얻으면 일반 조회에서 같은 실행 이름을 다시 요청하지 않음.[^app-names]
알림이나 이름 표시 경로에서 새 이름을 관측하면 기존 집합에 추가.[^app-names]
동시 조회 결과는 덮어쓰기 대신 합집합으로 병합.[^app-names]
앱 시작·종료 알림의 무효화 시에는 집합을 지우고 다음 조회에서 다시 구성.[^app-names]
예: `Weixin`과 ` weixin `은 같은 이름으로 처리하지만 `Weixin (2)`는 이름 집합에 없으면 불일치.[^app-names]

## 주 창 선택

자동 등록의 자격 검사와 이미 등록한 앱의 주 창 선택은 서로 다른 판단.[^admission][^main-window]
등록 자격은 제목 일치를 요구하지만, 표시할 주 창은 다음 순서로 선택.[^main-window]

1. 앱 이름과 제목이 일치하는 실제 창 선택.
2. 같은 제목의 창이 여러 개면 최소화하지 않은 창 우선.
3. 최소화 상태가 같으면 면적이 큰 창 우선.
4. 위 조건까지 같으면 입력 순서상 먼저 나타난 창 유지.
5. 제목 일치가 없으면 명시적 제외 목록을 적용하고, 남은 실제 창이 하나일 때 선택.
6. 남은 창이 없거나 여러 개면 주 창 미식별 처리.

현재 명시적 제외 항목은 WeChat(`com.tencent.xinWeChat`)의 `笔记` 제목.[^main-window]
제외 비교에는 제목 앞뒤 공백 제거와 소문자 변환 적용.[^main-window]
다른 앱의 같은 제목에는 해당 제외 규칙을 적용하지 않음.[^main-window]

주 창을 왼쪽 아이콘에 연결하면 같은 창을 일반 작업 영역에 중복 표시하지 않음.[^projection]
그 앱의 창 없는 대체 항목도 왼쪽 아이콘이 대신 표현.[^projection]
나머지 실제 창은 각자 [작업 카드](/docs/taskbar/overview.md)로 유지.[^projection]

주 창 선택 입력은 앱별 실제 카드의 ID·제목·최소화 여부·면적이며 출력은 카드 ID 하나 또는 없음.[^main-window][^projection]
면적은 대표 창 프레임의 너비×높이이며 프레임이 없으면 0.[^projection]
숨김 여부는 같은 제목 후보끼리의 우선순위에 직접 사용하지 않음.[^main-window]
제목 일치 경로를 먼저 평가하므로 제외 제목 목록은 제목 불일치 후보에 대한 단일 창 대체 선택에만 적용.[^main-window]
예: WeChat에 `笔记` 하나만 남으면 주 창 없음, 다른 앱에 같은 제목 하나만 남으면 단일 창으로 선택 가능.[^main-window]
예: 제목 일치 창이 두 개이고 큰 창만 최소화되어 있으면 작더라도 비최소화 창 선택.[^main-window]

## 주 창이 없을 때 클릭

| 상태 | 동작 |
|---|---|
| 주 창 식별 성공 | 해당 창의 작업 전환 동작 |
| 주 창 미식별·앱 미실행 | 일반 런치 세션으로 앱 실행 |
| 주 창 미식별·앱 실행 중·실제 창 없음 | 숨김 해제 후 앱 다시 열기 요청 |
| 주 창 미식별·앱 실행 중·실제 창 있음 | 앱 전체 표시·숨기기 동작 |

앱 전체 표시·숨기기에는 [실행 아이콘 기본 클릭](/docs/apps/membership.md) 규칙 사용.[^projection]
독립 대화창이 있는 앱은 이 동작에서 대화창도 함께 숨겨질 수 있음.[^projection]
앱 다시 열기 요청은 앱에 전달하는 명령이며, 주 창 생성 여부는 대상 앱의 처리에 따름.[^projection]

실제 창 없음 경로는 현재 살아 있는 같은 번들 ID의 일반 앱들을 먼저 숨김 해제.[^projection]
그 뒤 앱 URL이 있으면 `NSWorkspace.openApplication` 호출.[^projection]
URL을 찾지 못하면 숨김 해제까지만 수행하며 새 창 성공을 보고하지 않음.[^projection]
이 경로는 완료 콜백이나 일반 실행 세션을 생성하지 않음.[^projection]
미실행 분기의 일반 실행 세션은 [서랍의 실행 상태](/docs/apps/drawer.md#실행-중-표시)와 공유.[^projection]
주 창 없는 아이콘은 활성 런치 세션이 있으면 클릭 무시.[^projection]

## 배지 대상과 표시 위치

배지는 대상 메신저 서버에 조회하지 않고 시스템 Dock의 접근성 항목에서 읽은 문자열 사용.[^badge-reader]
읽기 대상은 메신저로 분류된 실행 중 앱에서 서랍 소속 앱을 제외한 집합.[^badge-scope]
종료된 보존 앱과 서랍 안의 앱은 기본 배지 읽기 대상에서 제외.[^badge-scope]

- 왼쪽 고정 영역에서는 해당 앱 아이콘에 배지 표시.[^projection]
- 일반 작업 영역에서는 같은 앱의 가장 왼쪽 카드 하나에만 배지 표시.[^projection]
- 같은 앱의 창이 여러 개여도 배지를 모든 창에 반복하지 않음.[^projection]

창과 앱의 실제 표시 위치는 [화면 배치](/docs/windows/displays.md)의 필터 조건을 함께 적용.

일반 영역의 배지 위치는 각 화면의 최종 표시 배열에서 첫 앱 카드·실행 아이콘으로 결정.[^projection]
왼쪽 고정 아이콘이 있는 앱은 별도 창 카드의 배지 후보에서 제외.[^projection]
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

## 저장과 구성 요소

왼쪽 고정 소속과 순서는 `messagingBundleIDsV2`, 자동 등록 제외는 `messagingOptOutBundleIDsV2`에 저장.[^messaging-store]
두 키는 각각 이전 키에서 이관하며, 현재 키가 있으면 빈 목록이어도 현재 값 사용.[^messaging-store]
이전 메신저 키는 변경하지 않음.[^messaging-store]
영역 내 순서 변경은 숨겨진 소속도 포함한 전체 배열에서 수행하므로, 서랍 이동이나 앱 종료 뒤에도 상대 순서 유지.[^messaging-store]
저장소 전체 책임은 [로컬 저장](/docs/system/storage.md) 참조.

현재 소속 키가 없으면 `messagingBundleIDs`, 현재 제외 키가 없으면 `messagingOptOutBundleIDs`에서 각각 독립 이관.[^messaging-store]
현재 키가 존재하지만 문자열 배열로 읽지 못하면 빈 목록 사용.[^messaging-store]
소속 로드는 원래 배열을 유지하며 일괄 공백 정리·중복 제거는 표시 투영의 책임.[^messaging-store]
수동 등록은 빈 문자열만 거부하고, 제외 상태를 먼저 지운 뒤 기존 소속 여부 검사.[^messaging-store]
새 소속은 끝에 추가하며 기존 소속 재등록은 순서를 바꾸지 않음.[^messaging-store]
해제는 해당 ID를 모두 제거하고 제외 집합에 넣은 뒤 두 값을 저장.[^messaging-store]
영역 정렬은 출발 ID를 전체 배열에서 제거한 뒤 기준 ID 앞·뒤에 삽입.[^messaging-store]
출발과 기준이 같거나 어느 한 ID가 없으면 저장값 변경 없음.[^messaging-store]

| 구성 요소 | 책임 |
|---|---|
| `MessagingAppStore` | 메신저 분류, 소속·제외·순서 저장 |
| `MessagingZoneAdmission` | 자동 등록에 필요한 제목 일치 창 확인 |
| `MessagingMainWindowDecision` | 이미 등록한 앱의 주 창 선택 |
| `DockStripView` 투영 | 주 창 중복 제외와 배지 표시 위치 |
| `BadgeStore`·`BadgeReadPlan` | 조회 수명, 재탐색 조건, 결과 게시 |
| `DockBadgeReader` | 시스템 Dock 접근성 항목 읽기 |

각 책임은 분류·주 창·투영·배지 읽기의 단계로 연결.[^messaging-store][^admission][^main-window][^projection][^badge-reader]

## 회귀 테스트의 의미

- `MessagingAppStoreTests`: 자동 등록 제외, 수동 등록, 소속 유지, 메신저 분류와 고정 소속의 분리.[^tests]
- `MessagingZoneAdmissionTests`: 실제 창과 제목 일치만 등록 근거로 인정.[^tests]
- `MessagingMainWindowDecisionTests`: 제목·최소화·면적 우선순위, 단일 창 선택, WeChat 제외, 모호한 여러 창 거부.[^tests]
- `AppMembershipProjectionTests`: 메신저 분류 기준의 배지 대상과 서랍 제외.[^tests]
- `BadgeReadPlanTests`·`BadgeStoreTests`: 숨김·빈 대상 일시 정지, 재개 즉시 조회, 10초 재탐색, 캐시 무효 때 직전 값 유지.[^tests]

[^messaging-store]: [MessagingAppStore.swift](/App/Composition/MessagingAppStore.swift).
[^admission]: [MessagingZoneAdmission.swift](/Core/Support/MessagingZoneAdmission.swift), [AppDelegate.swift](/App/Entry/AppDelegate.swift).
[^app-names]: [AppDisplayNameCache.swift](/Core/Support/AppDisplayNameCache.swift), [LauncherChip.swift](/App/Scenes/LauncherChip.swift), [AppNameRegistryTests.swift](/Tests/Unit/AppNameRegistryTests.swift).
[^main-window]: [MessagingMainWindowDecision.swift](/Core/Support/MessagingMainWindowDecision.swift).
[^projection]: [DockStripView+Projection.swift](/App/Scenes/DockStripView+Projection.swift), [DockStripView+Actions.swift](/App/Scenes/DockStripView+Actions.swift), [DockStripView.swift](/App/Scenes/DockStripView.swift).
[^badge-scope]: [AppMembershipController.swift](/App/Composition/AppMembershipController.swift).
[^badge-reader]: [BadgeStore.swift](/App/Composition/BadgeStore.swift), [BadgeReadPlan.swift](/Core/Support/BadgeReadPlan.swift), [DockBadgeReader.swift](/Platform/Accessibility/DockBadgeReader.swift).
[^tests]: [MessagingAppStoreTests.swift](/Tests/Unit/MessagingAppStoreTests.swift), [MessagingZoneAdmissionTests.swift](/Tests/Unit/MessagingZoneAdmissionTests.swift), [MessagingMainWindowDecisionTests.swift](/Tests/Unit/MessagingMainWindowDecisionTests.swift), [AppMembershipProjectionTests.swift](/Tests/Unit/AppMembershipProjectionTests.swift), [BadgeReadPlanTests.swift](/Tests/Unit/BadgeReadPlanTests.swift), [BadgeStoreTests.swift](/Tests/Unit/BadgeStoreTests.swift).
