---
type: Reference
title: WindowLab 관측과 재생 도구
description: WindowLab의 CLI 계약, 시나리오 형식, 식별·상태 전이·배치 규칙과 실제 창 조작 범위.
tags: [development, window-lab, identity, lifecycle, replay]
sources:
  - id: entry
    resource: taskbar 저장소의 Tools/WindowLab/Entry/main.swift
    title: CLI 모드·인자·시나리오 해석과 판정
  - id: runner
    resource: taskbar 저장소의 Scripts/build_and_run.sh
    title: WindowLab 빌드와 실행 래퍼
  - id: models
    resource: taskbar 저장소의 Core/Model/SystemBoundaryModels.swift, Decisions.swift, WindowModels.swift 및 DockSnapshot.swift
    title: 관측·판정·창 상태·스냅샷 계약
  - id: identity
    resource: taskbar 저장소의 Core/Identity/WindowIdentityEngine.swift 및 Core/Model/WindowFrameMatchPolicy.swift
    title: 식별 순서·기억·프레임 일치
  - id: rules
    resource: taskbar 저장소의 Core/Identity/Rules/IdentityRuleEngine.swift
    title: 앱별 제목 정규화와 대체 식별
  - id: pipeline
    resource: taskbar 저장소의 Tools/WindowLab/Pipeline/ObservationPipeline.swift 및 DockState.swift
    title: 관측 처리와 상태 반영
  - id: lifecycle
    resource: taskbar 저장소의 Core/Lifecycle/Transitions/LifecycleTransitionEngine.swift 및 Tools/WindowLab/Pipeline/PendingCloseTracker.swift
    title: 상태 전이와 닫기 요청 연결
  - id: placement
    resource: taskbar 저장소의 Core/Placement/PlacementEngine.swift
    title: 순서 유지와 닫힌 창 제거
  - id: admission
    resource: taskbar 저장소의 Tools/WindowLab/Pipeline/ObservationAdmissionGate.swift 및 Core/Lifecycle/Transitions/AppFallbackRetentionPolicy.swift
    title: 별도 관측 허용·급증·앱 대체 항목 보존 정책
  - id: platform
    resource: taskbar 저장소의 Platform/CoreGraphics/CoreGraphicsSource.swift, Platform/Accessibility/AccessibilitySource.swift, AccessibilityWindowActionExecutor.swift, AXWindowReader.swift, AXWindowMatchPolicy.swift 및 Platform/Finder/FinderSource.swift
    title: 실제 OS 관측과 AX 창 조작
  - id: scenarios
    resource: taskbar 저장소의 Tools/WindowLab/Scenarios/*.json
    title: 식별·배치·상태 전이 입력 사례
  - id: tests
    resource: taskbar 저장소의 Tests/Unit/WindowIdentityTests.swift
    title: 식별·관측 허용·보존 정책 단위 테스트
---

# WindowLab 관측과 재생 도구

`window-lab`은 OS 관측을 출력하거나 JSON 입력으로 창 식별·상태 전이·순서를 재생하는 별도 CLI.[^entry]
이 페이지의 `ObservationPipeline`은 `transitionReplay`의 상태 처리 경로.[^entry][^pipeline]
실제 앱의 추적·조립 경로는 [아키텍처](/docs/development/architecture.md), 빌드·실행 전제 조건은 [개발과 검증](/docs/development/verification.md) 참조.

## 명령과 부작용

직접 실행 형식은 `window-lab <mode> [selector-or-scenario]`.[^entry]

| 모드 | 두 번째 인자 | 기본값 | OS 관측·변경 |
|---|---|---|---|
| `observe` | 사용하지 않음 | 3회 관측 | 현재 창 읽기 |
| `minimizeRestore` | 대상 선택자 | 표준 입력의 후보 번호 | 실제 창 최소화·복원 |
| `closeTarget` | 대상 선택자 | 표준 입력의 후보 번호 | 실제 창 닫기 |
| `replay` | 시나리오 이름 | `minimize-restore-replay` | JSON과 메모리만 사용 |
| `placementReplay` | 시나리오 이름 | `placement-permanent-hold-replay` | JSON과 메모리만 사용 |
| `transitionReplay` | 시나리오 이름 | `focused-active-replay` | JSON과 메모리만 사용 |

모드 이름은 대소문자까지 일치 필요.[^entry]
첫 인자가 없거나 알 수 없는 값이면 `observe` 선택.[^entry]
알 수 없는 첫 인자도 모드 자리에서 소비하며, 도움말·인자 오류로 처리하지 않음.[^entry]
두 번째 인자 뒤의 추가 값은 각 모드에서 사용하지 않음.[^entry]
재생 모드는 플랫폼 객체를 생성하지만 `observe`나 AX 조작 메서드를 호출하지 않음.[^entry]

| 스크립트 명령 | 전달하는 CLI 명령 |
|---|---|
| `./Scripts/build_and_run.sh --lab [인자...]` | 인자를 그대로 전달 |
| `./Scripts/build_and_run.sh --lab-minimize [선택자]` | `minimizeRestore [선택자]` |
| `./Scripts/build_and_run.sh --lab-close [선택자]` | `closeTarget [선택자]` |
| `./Scripts/build_and_run.sh --lab-replay [이름]` | `replay [이름]` |
| `./Scripts/build_and_run.sh --lab-placement [이름]` | `placementReplay [이름]` |
| `./Scripts/build_and_run.sh --lab-transition [이름]` | `transitionReplay [이름]` |

래퍼는 `--` 없는 동일 이름도 허용.[^runner]
매번 Xcode `window-lab` 스킴을 Debug로 빌드한 뒤 `build/DerivedData/Build/Products/Debug/window-lab` 실행.[^runner]
빌드 로그는 `build/taskbar-debug-build.log`에 기록.[^runner]
CLI 분기에는 앱 종료·앱 실행·별도 재서명 호출 없음.[^runner]

## 시나리오 파일과 공통 입력

시나리오 이름 뒤에 `.json`을 붙여 파일 탐색.[^entry]
첫 경로는 현재 작업 디렉토리 아래 `Tools/WindowLab/Scenarios/<이름>.json`.[^entry]
해당 파일이 없으면 실행 파일 URL에서 마지막 경로 요소를 5회 제거한 위치 아래 동일 상대 경로 사용.[^entry]
이 위치가 `build/`이고 파일이 없으면 한 단계 위의 저장소 루트에서 같은 상대 경로로 재탐색.[^entry][^runner]
파일 읽기·JSON 디코딩 실패는 `unable to load scenario` 메시지를 stderr에 출력하고 종료 코드 1 반환.[^entry]
관측의 `kind`·`source`와 배치 단계의 `newStatus`는 열거형으로 디코딩하며, 지원하지 않는 값도 같은 입력 오류로 처리.[^entry]
전이 단계의 `expectedStatus`는 문자열로 읽고 실제 결과와 비교.[^entry]
배열 순서대로 즉시 처리하며 `atSeconds`에 따른 정렬·실제 대기 없음.[^entry]

### 관측 객체

`replay.steps[].observations[]`와 `transitionReplay.steps[].observation`의 공통 형식.[^entry]

| 필드 | JSON 자료형 | 필수·기본값 | 의미 |
|---|---|---|---|
| `kind` | 문자열 | 필수 | 관측 사건 |
| `source` | 문자열 | 필수 | 관측 출처 |
| `pid` | 정수 | 필수, `Int32` | 프로세스 ID |
| `bundleIdentifier` | 문자열 또는 null | 생략 시 nil | 앱 번들 ID |
| `cgWindowID` | 정수 또는 null | 생략 시 nil, `UInt32` | CG 창 ID |
| `title` | 문자열 또는 null | 생략 시 nil | 원본 창 제목 |
| `appName` | 문자열 또는 null | 생략 시 nil | 앱 이름 |
| `bounds` | 문자열 또는 null | 생략 시 nil | `x:y:width:height` |
| `isMinimized` | 불리언 | 필수 | 최소화 여부 |
| `isFocusedWindow` | 불리언 또는 null | `false` | 포커스 여부 |
| `atSeconds` | 숫자 또는 null | `0` | Unix epoch 기준 관측 시각, 초 |
| `track` | 불리언 또는 null | 단계의 관측이 1개면 true | `replay`의 최종 식별 비교 대상 |
| `expectedDecision` | 문자열 또는 null | 검사 생략 | `replay`의 판정 종류 기대값 |
| `expectedReason` | 문자열 또는 null | 검사 생략 | `replay`의 사유 기대값 |
| `expectedConfidence` | 문자열 또는 null | 검사 생략 | `replay`의 신뢰도 기대값 |

`bounds`를 생략하면 nil이며, 지정하면 빈 필드 없이 정확히 네 숫자가 필요.[^entry]
좌표와 크기는 유한값이어야 하며, 반올림한 좌표·크기를 Int로 출력할 수 있어야 함.[^entry]
CGRect가 크기를 절댓값으로 반환하므로 너비·높이는 절댓값 기준으로 검사.[^entry]
잘못된 프레임은 `invalid bounds` 메시지를 stderr에 출력하고 종료 코드 1 반환.[^entry]
`isInventoryDegraded`는 JSON 입력 필드가 아니며 항상 기본값 `false`.[^entry][^models]

| 열거값 | 허용 문자열 |
|---|---|
| `kind` | `appeared`, `disappeared`, `titleChanged`, `unchanged`, `minimized`, `restored`, `hidden`, `unhidden` |
| `source` | `coreGraphics`, `accessibility`, `appWindowInventory` |
| 판정 종류 | `knownWindow`, `newWindow`, `ambiguous` |
| 신뢰도 | `high`, `medium`, `low` |
| 창 상태 | `active`, `inactive`, `minimized`, `hidden`, `closedPending`, `disappeared` |

열거형 계약의 근거는 공통 모델.[^models]

### 식별 재생 형식과 합격 조건

최상위 필수 필드는 `name: String`, `expectedStableIdentity: Bool`, `steps: Array`.[^entry]
각 단계의 필수 필드는 `label: String`, `observations: Array<관측 객체>`.[^entry]

1. 각 관측에 스냅샷 없이 `WindowIdentityEngine.identify` 호출.[^entry]
2. `expectedDecision`·`expectedReason`·`expectedConfidence`가 있으면 각각 원본 문자열과 완전 일치 검사.[^entry]
3. 첫 단계에서 처음 추적한 관측의 ID를 `beforeIdentity`로 저장.[^entry]
4. 마지막 단계에서 마지막으로 추적한 관측의 ID를 `finalIdentity`로 저장.[^entry]
5. 두 ID가 같고 `beforeIdentity`가 비어 있지 않으면 `stable = true`.[^entry]
6. `stable`과 `expectedStableIdentity`가 다르면 종료 코드 1.[^entry]

추적 대상은 제목별로 분리하지 않으며, `tracked key`는 마지막 추적 관측의 `title ?? appName ?? "untitled"`.[^entry]
중간 단계의 ID 변화는 최종 안정성 비교에 직접 포함하지 않음.[^entry]
첫 단계와 마지막 단계의 추적 누락 또는 빈 단계 배열이면 안정성은 false.[^entry]
`ambiguous` 결과도 안정성 비교에서 제외하지 않음.[^entry]
이 모드에는 수명 전이·배치·관측 허용 게이트·닫기 추적 호출 없음.[^entry]

### 배치 재생 형식과 합격 조건

최상위 필수 필드는 `name: String`, `initialOrderedWindowIDs: Array<String>`, `steps: Array`.[^entry]
각 단계의 필수 필드는 `label: String`, `windowID: String`, `newStatus: String`, `atSeconds: Double`, `expectedOrder: Array<String>`.[^entry]
초기 ID마다 `appID = placement-lab`, `pid = 0`, `title = ID`, `status = inactive`인 레코드 생성.[^entry]
초기 ID가 중복되면 사전 생성 전에 `duplicate window ID in initial placement order` 메시지와 종료 코드 1 반환.[^entry]
각 단계에서 `requests = []`인 수명 판정을 만들어 `PlacementEngine.place` 호출.[^entry]
반환된 ID 배열을 `expectedOrder`와 순서까지 비교하며, 첫 불일치에서 종료 코드 1.[^entry]
이후 `disappeared`·`closedPending` 레코드는 사전에서 제거하고, 나머지는 기존 메타데이터를 보존하여 상태 갱신.[^entry]
`orderedWindowIDs`는 배치 결과를 그대로 유지하므로, `disappeared` ID가 레코드 없이 순서에 남는 상태 허용.[^entry][^placement]

### 상태 전이 재생 형식과 합격 조건

최상위 필수 필드는 `name: String`, `steps: Array`.[^entry]
각 단계의 필수 필드는 `label: String`, `observation: 관측 객체`, `expectedStatus: String`.[^entry]
선택 필드 `trackCloseAtSeconds: Double`은 해당 ID의 닫기 요청 시각.[^entry]
MainActor에서 비어 있는 `DockState`와 새 식별·수명·배치·닫기 추적 객체 구성.[^entry]

1. 스냅샷 없이 식별 엔진에 관측을 전달하여 비교용 ID 확보.[^entry]
2. `trackCloseAtSeconds`가 있으면 비교용 ID에 닫기 요청 등록.[^entry]
3. 파이프라인에 동일 관측 전달.[^entry]
4. 비교용 ID의 레코드 상태를 읽고, 레코드가 없으면 문자열 `closedPending` 사용.[^entry]
5. `expectedStatus`와 다르면 종료 코드 1.[^entry]

파이프라인도 같은 식별 엔진을 호출하므로 허용된 관측 1개당 식별 기억을 두 번 갱신.[^entry][^pipeline]
따라서 이 모드의 서명 연속 관측 횟수는 `replay`와 다를 수 있음.[^entry][^identity]
첫 관측이 `disappeared`이면 닫기 요청이 없어도 레코드가 생성되지 않아 `closedPending`으로 출력.[^entry][^pipeline]
해당 출력만으로 닫기 요청의 소비 여부를 판정할 수 없음.[^entry]
공통 관측의 `track`·`expectedDecision`·`expectedReason`·`expectedConfidence`는 이 모드에서 검사하지 않음.[^entry]

## 창 식별 규칙

판정 결과는 `{ kind, windowID, confidence, reason }`.[^models]
먼저 앱별 규칙 적용, 다음으로 대체 ID 또는 관측 기반 ID 결정.[^identity][^rules]
결정한 ID가 `seenWindowIDs` 또는 전달된 `snapshot.windows`에 있으면 `knownWindow`, 없으면 `newWindow`.[^identity]
허용된 관측은 반환 전에 ID와 서명을 기억에 기록.[^identity]

### 앱별 제목과 대체 ID

규칙 순서는 Finder → Chromium → WeChat → Feishu.[^rules]
거부되거나 정규화 제목을 반환한 첫 규칙에서 중단.[^rules]
일반 제목 정규화는 앞뒤 공백·줄바꿈 제거 후 소문자화이며, 빈 제목은 nil.[^rules]

| 앱 | 조건과 결과 |
|---|---|
| Finder | `com.apple.finder`; 제목이 없으면 `finder-window` |
| Chrome | `com.google.Chrome`, `.canary`, `.beta`, `.dev`; 그룹·브라우저 접미어 제거 후 비면 `chromium-window` |
| WeChat | `com.tencent.xinWeChat`; 콘텐츠 제목 필터, 나머지 빈 제목은 `wechat-window` |
| Feishu | `com.electron.lark`, `com.feishu.app`, `com.bytedance.lark`; 조건에 따라 앱 단위 ID |

Chrome은 제목에서 중국어로 표시된 탭 그룹 소속 문구를 제거한다.
문구의 큰따옴표 안에는 그룹 이름이 한 글자 이상 있어야 한다.[^rules]
그다음 ` - google chrome canary`, ` - google chrome beta`, ` - google chrome dev`, ` - google chrome` 순으로 첫 일치 접미어 제거.[^rules]
WeChat은 앞뒤 공백 제거와 소문자화 후 제목이 `favorites`, `moments`, `images and videos` 또는 각 중국어 판정값과 일치하면 거부.
중국어 원문은 [제목 목록](/Core/Identity/Rules/IdentityRuleEngine.swift) 참조.[^rules]
거부 결과는 `ambiguous`, `filtered-<pid>`, `low`, `filtered-by-rule`이며 기억에 기록하지 않음.[^identity][^rules]
Feishu는 제목이 비어 있거나 중국어 앱 이름과 같으면 앱 단위 ID 사용.
접근성 관측에서 창 프레임이 없으면 제목과 관계없이 앱 단위 ID 사용.[^rules]
대체 결과는 `app-<bundleIdentifier>`, `medium`, `feishu-app-fallback`이며 정규화 제목은 기존 제목 또는 `feishu-app`.[^rules]

### CG ID가 있는 관측

아래 순서에서 첫 일치 사용.[^identity]

1. 기존 CG ID 연결: `high`, `cg-window-id-bound`.[^identity]
2. 5초 이내 최소화·숨김·사라짐 연결: `medium`, `restored-via-bridge`.[^identity]
3. 2초 이내 앱 창 목록 연결: `high`, `cg-bound-to-inventory`.[^identity]
4. 스냅샷의 보존 상태 항목 연결.[^identity]
5. 스냅샷의 활성·비활성 항목 연결.[^identity]
6. 새 `cg-<cgWindowID>` 생성: `high`, `cg-window-id`.[^identity]

CG ID 연결은 PID를 포함하지 않는 사전이며 조회 시 TTL 없음.[^identity]
복원 연결은 bounds가 있으면 정확 서명 → 제목 서명 순서, 없으면 제목 서명만 검사.[^identity]
각 서명에서 최소화·숨김 기록을 사라짐 기록보다 먼저 검사.[^identity]
앱 창 목록 연결은 같은 제목 서명의 2초 이내 후보 사용.[^identity]
bounds의 네 성분 차이가 각각 12 이하인 후보가 1개면 선택, 2개 이상이면 연결 거부.[^identity]
근접 프레임 후보가 없거나 bounds가 없어도 전체 최신 후보가 1개면 선택.[^identity]

### CG ID가 없는 관측

기억 조회의 유효 기간은 6초이며, 아래 순서 적용.[^identity]

1. 정확 서명 후보가 1개면 연결, 2개 이상이면 충돌.[^identity]
2. 같은 제목 서명에서 네 프레임 성분 차이가 각각 24 이하인 후보가 1개면 프레임 연결, 2개 이상이면 충돌.[^identity]
3. 현재 bounds가 있고 같은 제목 서명에 다른 최신 정확 서명이 있으면 충돌.[^identity]
4. 제목 서명 후보가 1개면 연결, 2개 이상이면 충돌.[^identity]
5. 제목을 제외한 정확 프레임 서명 후보가 1개면 프레임 연결, 2개 이상이면 충돌.[^identity]
6. 기억 후보가 없으면 보존 상태 스냅샷, 활성·비활성 스냅샷 순으로 조회.[^identity]

충돌하면 스냅샷으로 재추측하지 않고 `ax-<pid>-transient-<전역 증가 번호>` 생성.[^identity]
번호는 엔진마다 1부터 시작하며 충돌의 사유는 `conflicting-coarse-signature`, 신뢰도는 low.[^identity]
후보가 전혀 없어 생성한 같은 형식의 ID는 `title ?? appName ?? "unlabeled-window"`를 사유로 사용.[^identity]

| 기억 연결 조건 | 신뢰도 | 사유 |
|---|---|---|
| `isMinimized = true` | medium | `minimized-side-evidence` |
| 프레임 연결이며 accessibility | medium | `frame-replay-accessibility` |
| accessibility이며 bounds 있음, 이전 연속 횟수 2 미만 | medium | `signature-replay-accessibility` |
| accessibility이며 bounds 있음, 이전 연속 횟수 2 이상 | high | `signature-streak-accessibility` |
| 그 외, 이전 연속 횟수 2 미만 | high | `signature-replay` |
| 그 외, 이전 연속 횟수 2 이상 | high | `signature-streak` |

표는 위에서 아래로 첫 일치 적용.[^identity]
횟수는 현재 관측 기록 전의 값이며, 마지막 증거와 3초 이내면 누적.[^identity]
bounds가 있으면 정확 서명의 유효 횟수를 먼저 사용하고, 없거나 0이면 제목 서명 사용.[^identity]

### 스냅샷 연결

보존 상태는 `minimized`·`hidden`·`disappeared`, 활성 상태는 `active`·`inactive`.[^identity]
`app-` 접두어 ID와 `closedPending`은 후보에서 제외.[^identity]
PID 일치와 아래 앱 일치 조건 필요.[^identity]

- 관측에 비어 있지 않은 번들 ID가 있으면 레코드의 번들 ID와 비교.[^identity]
- 레코드의 번들 ID가 없으면 `record.appID`와 관측 번들 ID 비교.[^identity]
- 관측 번들 ID는 없고 레코드 번들 ID만 있으면 거부.[^identity]
- 양쪽 번들 ID가 없으면 `record.appID`가 관측 앱 이름 또는 `pid-<pid>`와 같아야 함.[^identity]
- 관측 앱 이름도 없으면 `pid-<pid>`만 허용.[^identity]

제목과 24 이내 근접 프레임이 모두 일치하는 후보 1개를 high로 선택.[^identity]
이 조합의 후보가 2개 이상이면 해당 상태군의 연결 중단.[^identity]
그 외에는 근접 프레임 후보 1개를 medium으로 선택.[^identity]
프레임 후보가 정확히 1개가 아니면 상태군 전체에서 제목 일치 후보 1개를 medium으로 선택.[^identity]
사유 접두어는 보존 상태 `retained-seat`, 활성 상태 `snapshot-seat`.[^identity]
사유 접미어는 각각 `-title-frame`, `-frame`, `-title`.[^identity]
스냅샷의 유지 항목에는 기억 조회의 6초 TTL 미적용.[^identity]

### 기억과 제거

정확 서명은 `pid|정규화제목|프레임`, 제목 서명은 `pid|정규화제목`.[^identity]
제목 없는 프레임 서명은 `pid|frame-only|프레임`.[^identity]
프레임은 x·y·width·height를 각각 정수 반올림한 `x:y:width:height`, bounds가 없으면 `no-frame`.[^identity]
정규화 제목이 nil이면 공백 제거·소문자화한 원본 제목, 원본도 nil이면 `untitled` 사용.[^identity]
각 서명의 ID별 마지막 관측 시각, 제목별 정확 서명, 제목별 마지막 프레임, 출처가 appWindowInventory인 후보를 별도 저장.[^identity]
`disappeared`는 정확·제목 서명에 사라짐 기록 추가.[^identity]
`minimized`·`hidden`은 최소화 대기 기록과 사라짐 기록을 함께 추가.[^identity]
나머지 사건은 `isMinimized = false`이면 해당 정확·제목 서명의 대기·사라짐 기록 제거.[^identity]
기간 비교는 모두 `현재 관측 시각 - 기록 시각 <= TTL`이며 음수 차이를 거부하는 조건 없음.[^identity]
만료 기록은 조회에서 제외하며, 주기적인 전체 메모리 정리 경로 없음.[^identity]
`retire(id)`는 seen 집합, 정확·제목·프레임·목록 후보, CG 연결, 대기·사라짐 연결에서 해당 ID 제거.[^identity]
관련 서명의 관측 횟수도 제거하며 전역 AX 증가 번호는 초기화하지 않음.[^identity]

## 상태 전이·닫기·배치 파이프라인

처리 순서는 현재 스냅샷 읽기 → 식별 → 수명 전이 → 닫기 요청 연결 → 배치 → 레코드 생성 → 상태 반영.[^pipeline]
식별이 `ambiguous`이면 즉시 nil을 반환하고 이후 단계 생략.[^pipeline]

| 관측 조건 | 새 상태 |
|---|---|
| `appeared`, `restored`, `unhidden` | 포커스되면 active, 나머지는 inactive |
| `titleChanged`, `unchanged` + AX/앱 창 목록 출처 + 최소화 아님 | 포커스되면 active, 나머지는 inactive |
| 나머지 `titleChanged`, `unchanged` | 기존 상태 또는 inactive |
| `minimized` | minimized |
| `hidden` | hidden |
| `disappeared` | disappeared |

수명 판정의 `requests`는 항상 빈 배열, `observedAt`은 입력 관측 시각.[^lifecycle]
이 표에서 `appeared`의 `isMinimized`는 상태를 덮어쓰지 않음.[^lifecycle]

닫기 추적은 ID별 요청 시각 1개를 저장하며 같은 ID 재등록 시 덮어쓰기.[^lifecycle]
`disappeared`의 관측 시각이 요청 시각부터 2초 뒤까지의 범위에 있으면 요청을 한 번 소비하고 새 상태를 `closedPending`으로 덮어쓰기.[^lifecycle]
정확히 0초와 2초는 허용.[^lifecycle]
요청 전 관측이나 2초를 넘긴 관측은 요청을 소비하지 않고 원래 `disappeared` 유지.[^lifecycle]
별도 `expire(at:)`는 오래된 요청을 제거하지만 현재 CLI와 파이프라인에서 호출하지 않음.[^entry][^pipeline][^lifecycle]

배치는 `closedPending` ID만 순서에서 제거.[^placement]
그 외 상태는 ID가 이미 있으면 기존 순서 유지, 없으면 끝에 추가.[^placement]
사라짐·최소화·숨김에 따른 시간 제한이나 앱별 재정렬 없음.[^placement]
파이프라인은 새 ID·상태 변화·등장·복원·숨김 해제·최소화·숨김·사라짐에서 배치 재계산.[^pipeline]
이미 추적 중이고 상태가 같은 `titleChanged`·`unchanged`는 기존 순서 재사용.[^pipeline]

`closedPending`은 레코드를 만들지 않으며, 기존 레코드 없는 `disappeared`도 레코드 생성 생략.[^pipeline]
나머지 레코드의 제목은 `관측 제목 ?? 기존 제목 ?? 앱 이름 ?? 식별 사유`.[^pipeline]
앱 ID는 `관측 번들 ID ?? 기존 앱 ID ?? pid-<pid>`.[^pipeline]
번들 ID와 bounds는 관측값이 없으면 기존값 유지, PID와 상태는 관측·판정값 사용.[^pipeline]
다른 WindowRecord 필드는 기본값인 CG ID nil·데스크톱 false·자신의 ID를 groupID·displayUUID nil 사용.[^pipeline][^models]
DockState는 레코드를 추가·교체하거나 제거하고 순서 배열 교체.[^pipeline]
전체 스냅샷이 기존 값과 같으면 대입 생략.[^pipeline]
`closedPending` 반영 후 식별 엔진의 `retire` 호출.[^pipeline]

## 별도 허용·보존 정책

다음 타입은 저장소에 존재하지만 현재 CLI 처리 순서에 연결되지 않음.[^entry][^pipeline][^admission]
규칙의 단위 테스트와 CLI 재생을 구분하여 해석 필요.[^tests]

### ObservationAdmissionGate

기본 모드는 strict이며 `Mode.current(environment:)`는 환경 값과 무관하게 strict 반환.[^admission]
명시적으로 생성한 legacy 모드는 모든 관측을 `accepted / legacy-mode`로 반환.[^admission]
strict의 첫 일치 판정 순서는 다음과 같음.[^admission]

1. appWindowInventory → `accepted / app-window-inventory`.[^admission]
2. Finder → `accepted / finder-source`.[^admission]
3. Feishu → `accepted / feishu-fallback`.[^admission]
4. 기존 창과 유일하게 일치 → `accepted / matches-existing-window`.[^admission]
5. CG 출처 또는 CG ID 있음 + 목록 주 경로 불가 → `accepted / cg-permission-fallback`.[^admission]
6. 같은 CG 조건 + 관측의 목록 수집 저하 → `accepted / cg-inventory-degraded`.[^admission]
7. 나머지 CG 조건 → `rejected / cg-orphan-inventory-required`.[^admission]
8. 남은 disappeared → `rejected / orphan-disappeared`.[^admission]
9. 남은 accessibility → `rejected / accessibility-orphan-inventory-required`.[^admission]

기존 창 일치는 closedPending 제외, PID·정규화 제목 일치, 양쪽 번들 ID가 있으면 번들 ID 일치 필요.[^admission]
양쪽 bounds가 있으면 각 성분 차이 24 이내, 한쪽이라도 없으면 프레임 조건 통과.[^admission]
이 후보가 1개면 허용하며, CG 조건은 프레임을 제외한 제목 후보 1개도 허용.[^admission]
하단의 클러스터 안정성 분기는 현재 세 source 열거값에서 앞선 판정으로 반환하므로 도달하지 않음.[^admission][^models]
해당 분기의 계약은 PID·앱·정규화 제목·24 단위 반올림 프레임을 키로 3초 이내 연속 2라운드 관측 시 허용.[^admission]
동일 라운드 재관측은 deferred, 8초 초과 항목 제거, 최대 128개를 넘으면 오래된 항목부터 제거.[^admission]

### ObservationRoundAnomalyFuse와 앱 대체 항목 보존

급증 기준의 기존 창 수는 disappeared·closedPending을 제외한 레코드 수.[^admission]
새 후보는 disappeared 제외 후 PID·앱·정규화 제목·24 단위 프레임 키로 중복 제거.[^admission]
기존 창이 1개 이상이고 후보가 48개 이상이면서 기존 창 수의 3배 이상이면 `rejected / count-spike`.[^admission]
나머지는 `accepted / plausible-round`.[^admission]
출처별 개수는 중복 제거 전 후보 수이며 판정 결과에 함께 포함.[^admission]
`AppFallbackRetentionPolicy`는 프로세스 생존과 `app-` ID가 모두 필요.[^admission]
번들 ID 또는 전체 앱 대체 ID가 위의 Feishu 세 번들 중 하나이면 누락 항목 보존.[^admission]

## 실제 OS 관측과 대상 조작

`observe`는 3라운드 수행하며 라운드 사이 0.5초 대기.[^entry]
각 라운드 CG 관측 중 첫 10개만 식별·출력하고 첫 라운드의 unchanged는 제외.[^entry]
첫 라운드에만 일반 AX 관측 첫 10개를 추가하며 FinderSource 호출 없음.[^entry]
따라서 출력 제한 밖의 관측은 이 모드의 식별 기억에도 반영되지 않음.[^entry]

실제 조작 모드의 수집 순서는 CG → 일반 AX → Finder AX이며 모든 결과를 식별.[^entry]
일반 단계 출력은 앞 12개로 제한하지만 선택 후보와 목표 진단은 전체 결과 사용.[^entry]
CG는 화면에 있는 비데스크톱·레이어 0 창을 읽고 공통 창 적격 정책 통과 항목만 사용.[^platform]
이전 CG ID와 비교하여 appeared·titleChanged·unchanged·disappeared 생성.[^platform]
일반 AX와 Finder는 손쉬운 사용 권한이 없으면 빈 배열 반환.[^platform]
일반 AX는 Finder와 활성화 정책이 `prohibited`인 앱을 제외하고, 제목이 nil인 창도 제외.[^platform]
FinderSource는 Finder만 수집하며 별도 창 적격 규칙 적용.[^platform]
AX 사건 우선순위는 최소화 → 앱 숨김 → 이전 숨김에서 해제 → unchanged.[^platform]
이전 PID·소문자 제목·반올림 프레임 서명이 이번 목록에 없고 PID는 계속 수집 대상이면 disappeared 추가.[^platform]

### 대상 선택

선택 후보는 CG 출처, disappeared 아님, ambiguous 아님인 관측.[^entry]
표시 이름 `title ?? appName ?? ID`를 `localizedStandardCompare`로 정렬.[^entry]
`closeTarget`은 추가로 CLI 자신의 PID 제외.[^entry]
선택자는 공백 제거 후 `index:<1부터 시작하는 번호>` → `cg:<UInt32>` → 대소문자 무시 표시 이름 부분 일치 순으로 검사.[^entry]
부분 일치는 정확히 1개일 때만 선택하며 0개·복수 후보는 실패.[^entry]
`index:`·`cg:` 접두사를 명시하면 해당 선택자만 검사하며, 잘못된 값을 제목 부분 일치로 재해석하지 않음.[^entry]
번호는 1 이상의 유효한 후보 범위여야 하며, 표준 입력 번호에도 같은 조건 적용.[^entry]
인자가 없거나 공백뿐이면 표준 입력에서 후보 번호 1개 읽기.[^entry]
후보 없음·선택 실패·AX 핸들 확보 실패는 종료 코드 1.[^entry]
최소화·닫기 모두 선택한 PID의 AX 창 목록에서 CG 창 번호가 일치하는 후보만 비교.[^entry][^platform]
알려진 제목과 프레임을 대조해 최저 점수 후보가 하나일 때만 핸들 획득.[^platform]
선택한 CG 창 번호를 확인하지 못하면 제목과 위치가 같은 다른 창도 조작하지 않음.[^entry][^platform]
기본 획득 시도는 1회, 재시도 간격 0, AX 메시지 제한 0.5초.[^platform]

### 최소화·복원 합격 조건

1. 기준 관측과 선택 대상의 ID·CG ID·PID·표시 이름·제목·bounds 저장.[^entry]
2. AX 최소화 수행 후 성공 여부 확인.[^entry]
3. 0.8초 후 다시 관측하여 기준 CG ID가 현재 비사라짐 CG 목록에 없는지 검사.[^entry]
4. 같은 핸들로 복원 수행 후 성공 여부 확인.[^entry]
5. 0.8초 후 다시 관측하여 복원 ID와 기준 ID 비교.[^entry]
6. 기준 CG ID 소실과 ID 일치가 모두 true일 때만 합격.[^entry]

추적 관측 선택은 같은 ID의 비사라짐 → 같은 ID의 아무 사건 → 같은 PID·표시 이름 순서.[^entry]
복원 판정도 이 선택 함수를 사용하므로 최종 선택이 disappeared인지 별도 제한하지 않음.[^entry]
최소화는 AXMinimized=true 설정·읽기 확인 후 필요하면 최소화 버튼 누르기 시도.[^platform]
복원은 AXMinimized=false 설정과 raise 후 읽기 확인이며, 설정 실패 시 기준 CG 창 번호와 일치하는 핸들을 다시 찾아 한 번 재시도.[^entry][^platform]
성공은 각각 AXMinimized의 true·false 확인에 의존하며 raise 성공 여부는 별도로 요구하지 않음.[^platform]
조작 실패나 합격 조건 실패 시 종료 코드 1이며, 중단 시 원상 복구를 보장하는 정리 구문 없음.[^entry]

### 닫기 합격 조건

닫기 버튼 읽기와 AXPress 수행 성공 후 1.2초 대기.[^entry][^platform]
닫기 실행기의 `cannotComplete`만 50ms 간격으로 0.6초 기한까지 재시도.[^platform]
그 외 읽기·누르기 오류는 즉시 실패.[^platform]
후속 관측에 같은 ID 또는 같은 PID·표시 이름의 비사라짐 관측이 있으면 실패.[^entry]
실제 OS 창을 닫으며 재개방·사용자 문서 복구 경로 없음.[^entry]
이 모드는 PendingCloseTracker를 사용하지 않음.[^entry]

## 출력 계약

관측 출력은 다음 다섯 줄의 텍스트 형식.[^entry]

```text
[<현재 ISO8601 시각>] [<LABEL>:<KIND 대문자>] identity=<ID> confidence=<신뢰도 대문자>
  signals: pid=<PID> cg_id=<CG ID 또는 0> title="<원본 제목 또는 빈 문자열>" frame=<반올림 프레임 또는 <unknown>>
  source: <출처> minimized=<true|false> focused=<true|false>
  decision: <판정 종류 대문자> (<사유>)
  prev_state: <unknown> -> new_state: ACTIVE
```

표시 시각은 입력의 `atSeconds`가 아닌 출력 순간의 실제 시각.[^entry]
마지막 `ACTIVE` 줄은 고정 문자열이며 실제 LifecycleTransitionEngine 판정값이 아님.[^entry]
제목·사유는 JSON 인코딩이나 개행 이스케이프 없이 문자열에 삽입.[^entry]
관측 label은 observe의 CG·AX, replay의 REPLAY, 조작 모드의 CG/AX-BASE·MIN·RESTORE·CLOSE.[^entry]
목표 진단은 동일 ID 또는 동일 PID의 CG ID·제목·4 이내 근접 프레임 관측 포함.[^entry]
배치 출력은 단계·window·status·at·쉼표 연결 order, 전이 출력은 단계·identity·status.[^entry]
식별 재생은 마지막에 tracked key·before identity·final identity·stable identity 출력.[^entry]
명시적 판정 실패는 stderr와 종료 코드 1, 성공은 정상 종료.[^entry]

## 포함된 시나리오와 검증 범위

| 모드 | 이름 | 확인하는 조건 |
|---|---|---|
| replay | `minimize-restore-replay`, `minimize-restore` | 최소화 AX를 거쳐 다른 CG ID로 복원해도 ID 유지 |
| replay | `minimize-restore-expired-replay` | 최소화 1초·복원 10초 입력에서 연결 만료 |
| replay | `hide-unhide-replay` | 숨김 AX 이후 다른 CG ID의 숨김 해제 연결 |
| replay | `title-change-replay` | 동일 CG ID의 제목 변경 |
| replay | `finder-title-tab-replay` | Finder의 동일 CG ID 제목 변경 |
| replay | `chromium-group-title-replay` | 그룹·브라우저 접미어 정규화 |
| replay | `wechat-content-filter-replay` | 콘텐츠 창 ambiguous 필터 |
| replay | `feishu-app-fallback-replay` | 제목 없는 창과 중국어 앱 이름을 제목으로 쓰는 창의 앱 대체 ID 일치 |
| replay | `accessibility-streak-replay` | 0·1·2초 AX 입력에서 low → medium → high |
| replay | `stale-ax-signature-replay` | 0·10초 AX 입력의 별도 ID |
| replay | `coarse-conflict-replay` | 같은 제목·다른 프레임 분리 후 원래 프레임 재연결 |
| placementReplay | `placement-permanent-hold-replay` | 최소화·숨김·사라짐 뒤 20초 복원에도 순서 유지 |
| placementReplay | `placement-close-release-replay` | B 닫기 시 A,C, B 재등장 시 A,C,B |
| transitionReplay | `focused-active-replay` | 비활성 CG 관측 후 포커스 AX 관측으로 active |
| transitionReplay | `close-timeout-replay` | 요청 0초·사라짐 3.5초 입력에서 disappeared 유지 |

시나리오 파일은 총 16개이며 표의 두 최소화 기본 사례는 이름을 제외한 동일 입력·기대값.[^scenarios]
WeChat 단일 단계는 filtered ID가 처음과 마지막에 같아 stable=true이며, 실제 창 수용을 뜻하지 않음.[^scenarios][^entry]
Finder 시나리오는 실제 네이티브 탭 생성·합치기를 실행하지 않음.[^scenarios]
`WindowIdentityTests`는 목록→CG 연결, 모호한 동명 창 분리, 오래된 보존·활성 스냅샷 재연결, 다른 PID·닫힌 항목 제외 검사.[^tests]
같은 파일에서 관측 허용 정책과 프로세스 생존에 따른 Feishu 보존도 검사.[^tests]
급증 검사의 입력은 기존 창 2개에 후보 5개를 허용하는 경우와 후보 60개를 거부하는 경우.[^tests]
재생 성공은 입력 모델의 판정 확인이며, 실제 OS 권한·AX 응답·창 조작의 성공은 실제 관측·조작 모드에서 별도 확인 필요.[^entry][^platform]

[^entry]: [CLI 진입점](/Tools/WindowLab/Entry/main.swift).
[^runner]: [빌드·실행 스크립트](/Scripts/build_and_run.sh).
[^models]: [관측 모델](/Core/Model/SystemBoundaryModels.swift), [판정 모델](/Core/Model/Decisions.swift), [창 모델](/Core/Model/WindowModels.swift), [스냅샷](/Core/Model/DockSnapshot.swift).
[^identity]: [식별 엔진과 기억](/Core/Identity/WindowIdentityEngine.swift), [프레임 일치 정책](/Core/Model/WindowFrameMatchPolicy.swift).
[^rules]: [앱별 식별 규칙](/Core/Identity/Rules/IdentityRuleEngine.swift).
[^pipeline]: [관측 파이프라인](/Tools/WindowLab/Pipeline/ObservationPipeline.swift), [상태 저장](/Tools/WindowLab/Pipeline/DockState.swift).
[^lifecycle]: [수명 전이](/Core/Lifecycle/Transitions/LifecycleTransitionEngine.swift), [닫기 추적](/Tools/WindowLab/Pipeline/PendingCloseTracker.swift).
[^placement]: [배치 엔진](/Core/Placement/PlacementEngine.swift).
[^admission]: [관측 허용·급증 판정](/Tools/WindowLab/Pipeline/ObservationAdmissionGate.swift), [앱 대체 항목 보존](/Core/Lifecycle/Transitions/AppFallbackRetentionPolicy.swift).
[^platform]: [CG 관측](/Platform/CoreGraphics/CoreGraphicsSource.swift), [AX 관측](/Platform/Accessibility/AccessibilitySource.swift), [AX 창 조작](/Platform/Accessibility/AccessibilityWindowActionExecutor.swift), [AX 창 조회](/Platform/Accessibility/AXWindowReader.swift), [창 일치 판정](/Platform/Accessibility/AXWindowMatchPolicy.swift), [Finder 관측](/Platform/Finder/FinderSource.swift).
[^scenarios]: [시나리오 디렉토리](/Tools/WindowLab/Scenarios).
[^tests]: [식별·허용·보존 테스트](/Tests/Unit/WindowIdentityTests.swift).
