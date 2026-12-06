---
type: Reference
title: 외부 연동과 라이선스
description: 업데이트·피드백·이메일 등록의 요청 조건, 실패 처리와 오프라인 라이선스 검증 계약.
tags: [integrations, updates, feedback, licensing]
sources:
  - id: project-rules
    resource: 오너가 지정한 taskbar 프로젝트 방침
    title: 릴리스와 외부 전송 제약
  - id: updater
    resource: taskbar 저장소의 Resources/Info.plist, App/Composition/SparkleUpdateService.swift 및 Core/Support/ScheduledUpdatePresentation.swift
    title: 업데이트 피드와 상태 관리
  - id: app-entry
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift
    title: 업데이트 서비스 시작 조건
  - id: feedback
    resource: taskbar 저장소의 App/Composition/FeedbackSubmitter.swift 및 FeedbackAttachment.swift
    title: 피드백 요청과 입력 제한
  - id: subscription
    resource: taskbar 저장소의 App/Composition/SubscriptionSubmitter.swift
    title: 이메일 등록 요청과 결과 해석
  - id: settings-flow
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift 및 App/Scenes/SettingsWindowView.swift
    title: 제출과 업데이트 사용자 흐름
  - id: licensing
    resource: taskbar 저장소의 App/Composition/LicenseStore.swift 및 Core/Support/LicenseVerifier.swift
    title: 로컬 라이선스 상태와 서명 검증
  - id: integration-tests
    resource: taskbar 저장소의 Tests/Unit/FeedbackSubmitterTests.swift, FeedbackAttachmentTests.swift, SubscriptionSubmitterTests.swift, LicenseStoreTests.swift, LicenseVerifierTests.swift, ScheduledUpdatePresentationTests.swift 및 SettingsCoordinatorTests.swift
    title: 요청·응답·상태 전이의 단위 테스트
---

# 외부 연동과 라이선스

현재 클라이언트에는 upstream의 피드백·이메일 등록 주소가 남아 있으며, 업데이트 피드·공개키는 제거한 상태.[^updater][^feedback][^subscription]
taskbar의 릴리스 방식은 미정이며 외부 서버로 데이터를 보내는 기능 추가는 금지.[^project-rules]
아래 내용은 현재 코드의 계약이며 서버 운영·메일 전달·첨부 삭제의 실증 자료가 아님.
제품 결정 범위는 [제품 개요](/docs/product/overview.md) 참조.

## 구성 요소와 목적지

| 구성 요소 | 목적지·처리 | 사용자 입구 |
|---|---|---|
| `SparkleUpdateService` | 배포 번들의 유효한 HTTPS 피드·32바이트 공개키가 있을 때만 시작 | About, 메뉴 막대의 대기 업데이트 |
| `WebsiteFeedbackSubmitter` | `https://tungstenedge.app/api/feedback`에 `POST` | Feedback |
| `WebsiteSubscriptionSubmitter` | `https://tungstenedge.app/api/subscribe`에 `POST` | License의 이메일 등록 |
| `LicenseVerifier` | 내장 공개키로 로컬 서명 검증 | 저장 코드 조회와 활성화 처리 |

`SettingsCoordinator`는 각 서비스를 주입받아 메뉴와 설정 창에 결과 제공.[^settings-flow]

## 업데이트 시작과 선택

임시 실행 위치가 아닌 앱에서 `AppDelegate`가 업데이트 서비스 시작.
손쉬운 사용 권한 승인 완료 여부와 별개로 시작 가능.
읽기 전용 볼륨·App Translocation의 임시 복사본에서는 시작 생략.[^app-entry]
설치 위치 판단은 [권한과 복구](/docs/system/permissions.md) 참조.

현재 `Info.plist`의 초기값은 `SUEnableAutomaticChecks: true`, `SUAutomaticallyUpdate: true`, `SUScheduledCheckInterval: 21600`초.
사용자의 이후 선택은 Sparkle에서 보관하며 `AppSettingsStore`에 중복 저장하지 않음.[^updater]
자동 확인을 끄면 설정 창의 자동 다운로드 항목 비활성화.
이때 저장된 자동 다운로드 선택 자체를 지우거나 이미 준비된 설치를 취소하는 별도 코드는 없음.
수동 확인은 About과 메뉴의 동일한 업데이트 서비스 사용.[^settings-flow]

Release는 `SUFeedURL`의 HTTPS 주소와 `SUPublicEDKey`의 Base64 32바이트 Ed25519 키를 함께 검증.
기본 `Info.plist`에는 두 값이 없으므로 업데이터 시작·수동 확인 모두 비활성화. Debug는 배포 설정 유무와 관계없이 비활성화.
환경변수로 피드를 덮어쓰는 기능은 제거. 업데이트 검증키와 라이선스 검증키는 별개.[^updater][^licensing]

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

## 피드백 작성과 전송

1. Feedback에서 오류·제안·기타 유형 선택.
2. 본문과 필요한 연락처 입력.
3. 필요한 이미지·동영상 첨부 선택.
4. 진단이 필요하면 첨부를 켜고 수집 결과 확인.
5. Send로 전송.[^settings-flow]

`FeedbackComposition`은 입력 본문의 앞뒤 공백·줄바꿈을 제거한 뒤 빈 문자열이면 제출 생략.
내용이 있으면 `【현재 언어의 유형 이름】\n정리한 본문`으로 조립.
유형 raw value는 `bug`·`suggestion`·`other`이며 JSON의 별도 필드로 전송하지 않음.[^feedback]
`FeedbackDraftCheck`의 거부 순서는 빈 본문, 조립한 본문 2,000자 초과, 연락처 120자 초과.
문자 수는 Swift `String.count` 기준이며 UTF-8 바이트 수가 아님.
본문·연락처 길이 판정에는 앞뒤 공백·줄바꿈 제거 적용.[^feedback]
`SettingsCoordinator`는 거부 시 HTTP 전송 없이 안내 반환.
통과 시 정리된 본문과 연락처를 사용하며 빈 연락처는 `nil`로 변환.[^settings-flow]

### JSON과 multipart 계약

모든 요청은 `POST`와 `X-Tungsten-Client: app` 사용.
해당 헤더는 요청 출처 표기이며 비밀 인증정보가 아님.[^feedback][^subscription]

| JSON 필드 | 타입 | 값·생략 조건 |
|---|---|---|
| `message` | 문자열, 필수 | 유형과 본문을 조립한 값 |
| `lang` | 문자열, 필수 | 첫 번째 `preferredLocalizations`, 없으면 `en` |
| `appVersion` | 문자열, 선택 | 빌드 출처를 포함할 수 있는 `versionTitle`, `nil`이면 생략 |
| `macosVersion` | 문자열, 선택 | `operatingSystemVersionString`, 자료형상 `nil`이면 생략 |
| `contact` | 문자열, 선택 | 정리한 연락처, `nil`이면 생략 |
| `diagnostics` | 문자열, 선택 | 수집된 보고서 원문, `nil`이면 생략 |

JSON은 `JSONEncoder`의 `.sortedKeys`로 인코딩.
선택 필드의 `nil`만 생략하며 인코더가 빈 문자열을 추가로 제거하지 않음.[^feedback]
`WebsiteFeedbackSubmitter`는 본문 길이를 다시 검사하지 않고 전달받은 `FeedbackDraft` 인코딩 담당.[^feedback]

| 전송 형태 | Content-Type | 본문 | 제한 시간 |
|---|---|---|---|
| 첨부 없음 | `application/json` | JSON 바이트 | 15초 |
| 첨부 있음 | `multipart/form-data; boundary=<경계>` | `payload` 텍스트와 선택 순서의 파일 | 300초 |

multipart 경계 기본값은 `TungstenEdge-<UUID>`.
첫 부분은 `Content-Disposition: form-data; name="payload"`와 UTF-8 JSON 텍스트이며 별도 Content-Type 없음.
파일 부분 이름은 `file0`부터 연속 증가하며 파일명과 MIME 헤더, 원본 바이트 포함.
진단은 파일 부분이 아닌 JSON 필드에 유지.[^feedback]

각 부분은 `--<경계>\r\n`으로 시작.
헤더와 내용 사이는 `\r\n\r\n`, 각 내용 뒤는 `\r\n`, 전체 마지막은 `--<경계>--\r\n`.
부분 이름과 파일명은 역슬래시·큰따옴표를 `_`로 바꾸고 CR·LF 제거.
그 밖의 파일명 문자는 UTF-8로 보존.[^feedback]

### 첨부 선택과 제출 상태

| 확장자 | MIME | 파일 하나의 한도 |
|---|---|---|
| `png` | `image/png` | 10MiB |
| `jpg`, `jpeg` | `image/jpeg` | 10MiB |
| `gif` | `image/gif` | 10MiB |
| `heic` | `image/heic` | 10MiB |
| `mp4` | `video/mp4` | 30MiB |
| `mov` | `video/quicktime` | 30MiB |

선택 시 최대 3개와 전체 40MiB 한도 적용.
확장자는 소문자로 비교하며 MIME 판단에 파일 내용 검사는 사용하지 않음.[^feedback]
첨부 거부 우선순위는 기존 3개, 미지원 확장자, 크기 0 이하, 개별 크기 초과, 합계 크기 초과.
한도와 같은 값은 허용.[^feedback]
여러 파일 선택 중 처음 거부된 파일에서 처리를 멈추며 앞서 추가된 파일은 유지.[^settings-flow]

파일 내용은 전송 시점에 다시 읽으며 읽기 실패·빈 파일이면 네트워크 호출 없이 전체 실패.
크기·형식·개수의 선택 시 검증을 제출기에서 반복하지 않음.
따라서 선택 후 커진 파일의 크기 상한을 전송 직전에 다시 보장하는 구현은 아님.[^feedback]

`FeedbackSubmitState.begin()`은 제출 중이면 `false` 반환.
UI는 성공적으로 시작한 요청마다 완료 후 `finish()`로 제출 상태 해제.
별도 자동 재시도·대기열은 없음.[^feedback][^settings-flow]

진단 첨부 선택 상태에서 보고서가 없거나 수집 중·실패 상태이면 전송 차단.
사용자가 보고 있는 보고서를 제출 시작 시 고정해 요청에 포함.[^settings-flow]
창 제목과 보고서 수명은 [진단과 로그](/docs/system/diagnostics.md) 참조.

### 응답과 실패 우선순위

응답은 먼저 HTTP 여부 확인.
HTTP 200–299는 본문이 비어 있거나 해석 불가능해도 성공.
실패 HTTP 응답만 JSON의 선택 문자열 `code`를 해석하며 빈 값·타입 불일치·해석 실패는 코드 없음으로 처리.[^feedback]

| 실패 조건 | 결과 | 안내하는 조치 |
|---|---|---|
| `attachmentUnreadable` | `attachmentUnreadable` | 첨부 제거 후 다시 선택 |
| 비HTTP 응답 | `serverUnavailable` | 나중에 재시도 또는 지원 이메일 |
| 비2xx와 `code == feedback_attachment_quota` | `attachmentQuota` | 첨부 없이 전송·다음 날 재시도·지원 이메일 |
| 비2xx의 나머지 HTTP 429 | `rateLimited` | 잠시 후 재시도 |
| 비2xx의 나머지 HTTP 400·413 | `rejected` | 본문 단축·파일 교체·지원 이메일 |
| 나머지 HTTP 실패 | `serverUnavailable` | 나중에 재시도 또는 지원 이메일 |
| `URLError` | `offline` | 네트워크 확인 후 재시도 |
| 그 밖의 오류 | `serverUnavailable` | 나중에 재시도 또는 지원 이메일 |

첨부 한도 코드는 HTTP 429뿐 아니라 모든 비2xx에서 상태 코드보다 우선.
UI의 일일 한도 안내는 서버 응답 코드를 해석한 결과이며 클라이언트의 독립적인 일일 사용량 계산은 없음.[^feedback]
성공 시 초안 초기화, 실패 시 본문·연락처·첨부 선택 유지.[^settings-flow]
화면의 첨부 보관 안내는 최대 90일이며 서버 삭제 동작은 이 저장소의 확인 범위 밖.[^settings-flow]

## 이메일 등록

License에서 사용자가 주소를 제출할 때만 이메일 등록 요청 생성.
앞뒤 공백·줄바꿈 제거 후 비어 있지 않고 `String.count <= 254`인 값 필요.
중간의 일반 공백 ` `, `@`가 없거나 둘 이상인 주소, 빈 로컬 부분·도메인 거부.
도메인은 점을 포함하고 점으로 시작하거나 끝나지 않아야 함.
그 밖의 주소 규칙은 검사하지 않는 제한적인 형식 확인이며 거부 시 네트워크 요청 생략.[^subscription]

| JSON 필드 | 타입 | 값·생략 조건 |
|---|---|---|
| `email` | 문자열, 필수 | 앞뒤 공백·줄바꿈을 제거한 주소 |
| `source` | 문자열, 필수 | 고정값 `app` |
| `firstLaunch` | 문자열, 선택 | 첫 실행 기록의 `yyyy-MM-dd`, 기록이 없으면 생략 |

`Content-Type: application/json`, `X-Tungsten-Client: app`, `.sortedKeys` 인코딩 사용.
날짜 포매터는 `en_US_POSIX` 로케일과 시스템 기본 시간대를 사용하며 시·분·초 제외.
제한 시간은 15초이며 `SubscriptionSubmitState`가 동시 제출 차단.[^subscription]

HTTP 2xx의 `status: existing`은 이미 등록된 주소로 처리.
다른 2xx 응답은 본문 해석 실패를 포함해 신규 접수 결과로 처리.
비2xx와 비HTTP 응답은 실패.[^subscription]
신규 접수 결과는 확인 메일의 링크를 눌러야 한다는 안내 표시.
클라이언트의 접수 성공은 메일 도착이나 최종 확인의 증명이 아님.[^subscription]
성공 결과에서만 로컬 `hasSubscribed` 저장.
이 값이 켜지면 이메일 입력 대신 등록 완료 안내 표시.
이 값은 메일 확인이나 서버 등록 상태를 주기적으로 조회한 결과가 아님.[^settings-flow]
형식 오류는 주소 확인 안내, 나머지 오류는 등록 불가 안내로 반환.
실패 때 `hasSubscribed`는 변경하지 않으며 요청 완료 후 제출 중 상태 해제.[^settings-flow]

## 오프라인 라이선스

`LicenseStore.isIssuingLicenses`는 현재 `false`.
미활성 상태의 입력란과 활성화 버튼은 표시하지 않으며 안내와 이메일 등록 입구 제공.[^licensing][^settings-flow]
코드에 있는 발급 예정·무료 제공 문구는 taskbar의 확정된 과금 정책을 뜻하지 않음.[^project-rules]

### 코드와 페이로드 형식

라이선스 코드는 `base64url(JSON 원본 바이트).base64url(서명 바이트)`의 두 부분.
서명 대상은 디코딩한 JSON 원본 바이트이며 JSON의 재정렬·재인코딩 없이 검증.
서명은 Ed25519의 64바이트, 공개키는 32바이트 raw 형식.[^licensing]
현재 공개키의 base64 값은 `Fn8rCKO1xyQ3Tn/ea77j1iY1DbJGG5TczIPmXBwdSwM=`.
이 값은 공개된 검증키이며 업데이트의 `SUPublicEDKey`와 교환 불가.[^licensing][^updater]

| JSON 필드 | 타입 | 검사와 변환 |
|---|---|---|
| `v` | `Int`, 필수 | `1`만 허용하며 모델의 `version`으로 전달 |
| `id` | 문자열, 필수 | 모델에 그대로 보관 |
| `email` | 문자열, 필수 | 모델에 그대로 보관하고 활성화 상태에 표시 |
| `kind` | 문자열, 필수 | `founding` 또는 `paid` |
| `plan` | 문자열, 필수 | `lifetime` |
| `issued_at` | `Int`, 필수 | Unix epoch 이후 초를 `Date`로 변환 |

미지의 추가 필드는 무시.
필수 필드 누락·JSON `null`·디코딩할 수 없는 타입은 `malformedPayload`.[^licensing]
`id`의 UUID 여부·문자열 길이와 `email`의 주소 형식·빈 값은 별도로 검사하지 않음.
`issued_at`의 과거·미래 범위, 만료·기기 바인딩·서버 철회 여부 검사 없음.[^licensing]

### 검증 순서와 오류

1. 코드 전체에서 Swift `Character.isWhitespace`에 해당하는 문자 제거.
2. 빈 부분을 보존해 `.`으로 분리하고 비어 있지 않은 두 부분인지 확인.
3. 두 부분의 `-`를 `+`, `_`를 `/`로 바꾼 뒤 base64 디코딩.
4. 서명 길이가 64바이트인지 확인.
5. 공개키 바이트로 `Curve25519.Signing.PublicKey` 생성.
6. 디코딩한 JSON 바이트에 대한 서명 확인.
7. JSON 필수 필드 디코딩.
8. `v`, `kind`, `plan` 순서로 허용값 확인.
9. 발급 시각을 변환해 `LicensePayload` 반환.[^licensing]

base64 변환 후 문자 수를 4로 나눈 나머지가 1이면 디코딩 실패.
나머지가 2·3이면 길이를 맞추는 `=`를 추가하며 이미 패딩이 있는 값도 허용.
URL 전용 알파벳만 별도 제한하지 않으므로 Foundation이 받아들이는 일반 base64 문자도 디코딩 가능.[^licensing]

| 먼저 실패한 단계 | 반환 오류 |
|---|---|
| 두 부분의 구조 | `malformedFormat` |
| base64 또는 서명 길이 | `malformedEncoding` |
| 공개키 구성 | `invalidPublicKey` |
| 서명 | `badSignature` |
| JSON 필드 | `malformedPayload` |
| `v` | `unsupportedVersion(값)` |
| `kind` | `unsupportedKind(값)` |
| `plan` | `unsupportedPlan(값)` |

서명이 잘못된 코드는 JSON 내용이나 필드 오류보다 `badSignature`를 먼저 반환.[^licensing]

### 저장과 사용자 표시

`activate(code:)`는 검증 성공 시에만 공백을 제거한 코드를 `UserDefaults`의 `io.github.kimchanhyung98.taskbar.licenseKey`에 저장.
원문 JSON의 필드 순서나 패딩 형태를 다시 쓰지 않으며 상태를 `.activated(payload)`로 전환.
활성화 실패는 기존 저장값과 상태를 유지.[^licensing]
초기화할 때 저장 코드를 재검증하고 없거나 실패하면 `.unactivated` 선택.
이때 실패한 저장 코드 자체는 삭제하지 않음.[^licensing]
활성화 UI 경로는 성공 시 입력 비우기, 실패 시 오류 종류와 무관하게 전체 코드를 다시 붙여 넣도록 안내.[^settings-flow]
저장값의 수명과 다른 설정은 [로컬 저장](/docs/system/storage.md) 참조.

## 관련 테스트가 확인하는 계약

| 테스트 | 확인 계약 |
|---|---|
| `FeedbackSubmitterTests` | 공개된 요청 필드, 선택 필드 생략, 2xx 판정, 진단 세대와 실패 구분 |
| `FeedbackAttachmentTests` | 형식·개수·크기 경계, multipart 구성과 읽기 실패 |
| `SubscriptionSubmitterTests` | 날짜 단위, 잘못된 입력의 요청 차단, 2xx 본문 해석 실패와 중복 제출 |
| `ScheduledUpdatePresentationTests` | 최초·반복·수동 안내와 내려받은 업데이트의 재확인 조건 |
| `SettingsCoordinatorTests` | 공유 업데이트 서비스와 설정 전달 |
| `LicenseVerifierTests`, `LicenseStoreTests` | 변조·지원하지 않는 필드값 거부, 검증 후 저장과 재실행 검증 |

요청·응답 테스트는 주입한 로더 사용이며 실제 외부 서버 성공을 보장하지 않음.[^integration-tests]

[^project-rules]: 오너가 지정한 taskbar 프로젝트 방침.
[^updater]: [Info.plist](/Resources/Info.plist), [SparkleUpdateService](/App/Composition/SparkleUpdateService.swift), [ScheduledUpdatePresentation](/Core/Support/ScheduledUpdatePresentation.swift).
[^app-entry]: [AppDelegate](/App/Entry/AppDelegate.swift).
[^feedback]: [FeedbackSubmitter](/App/Composition/FeedbackSubmitter.swift), [FeedbackAttachment](/App/Composition/FeedbackAttachment.swift).
[^subscription]: [SubscriptionSubmitter](/App/Composition/SubscriptionSubmitter.swift).
[^settings-flow]: [SettingsCoordinator](/App/Composition/SettingsCoordinator.swift), [SettingsWindowView](/App/Scenes/SettingsWindowView.swift).
[^licensing]: [LicenseStore](/App/Composition/LicenseStore.swift), [LicenseVerifier](/Core/Support/LicenseVerifier.swift).
[^integration-tests]: [FeedbackSubmitterTests](/Tests/Unit/FeedbackSubmitterTests.swift), [FeedbackAttachmentTests](/Tests/Unit/FeedbackAttachmentTests.swift), [SubscriptionSubmitterTests](/Tests/Unit/SubscriptionSubmitterTests.swift), [ScheduledUpdatePresentationTests](/Tests/Unit/ScheduledUpdatePresentationTests.swift), [SettingsCoordinatorTests](/Tests/Unit/SettingsCoordinatorTests.swift), [LicenseVerifierTests](/Tests/Unit/LicenseVerifierTests.swift), [LicenseStoreTests](/Tests/Unit/LicenseStoreTests.swift).
