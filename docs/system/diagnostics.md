---
type: Reference
title: 진단과 로그
description: 로컬 진단 보고서·문제 로그와 동의한 진단 요약의 공유 범위.
tags: [diagnostics, logging, privacy]
sources:
  - id: diagnostic-ui
    resource: taskbar 저장소의 App/Scenes/InformationSettingsView.swift, SettingsTab.swift 및 App/Entry/SettingsWindowController.swift
    title: 진단 화면의 상태 수명
  - id: diagnostic-collector
    resource: taskbar 저장소의 App/Composition/DiagnosticSnapshotCollector.swift 및 PanelVisibilityState.swift
    title: 실행 상태와 창 목록 수집
  - id: diagnostic-report
    resource: taskbar 저장소의 App/Composition/DiagnosticReport.swift
    title: 보고서 형식과 개인정보 제한
  - id: issue-log
    resource: taskbar 저장소의 Platform/AppTracking/IssueLog.swift 및 Core/Support/DebugSwitch.swift
    title: 문제 분류·집계·저장
  - id: inventory-log
    resource: taskbar 저장소의 Platform/AppTracking/WindowInventoryAnomalyLog.swift
    title: 상세 창 추적 로그
  - id: diagnostic-sharing
    resource: taskbar 저장소의 Core/Support/TelemetryEvent.swift, App/Composition/TelemetryRecorder.swift, PostHogTelemetryTransport.swift, App/Entry/AppDelegate.swift 및 Scripts/package_release.sh
    title: 동의·사건 분류·일별 집계와 전송 범위
  - id: diagnostic-tests
    resource: taskbar 저장소의 Tests/Unit/DiagnosticsTests.swift, DiagnosticReportTests.swift, IssueLogTests.swift, TelemetryRecorderTests.swift 및 PostHogTelemetryTransportTests.swift
    title: 진단 수명·크기 제한·문제 로그·공유 테스트
---

# 진단과 로그

Diagnostics는 현재 앱·창·화면 상태를 읽어 보고서를 만들고 복사하는 기능.
최근 문제 목록은 실행 중 기록한 문제를 별도로 조회.[^diagnostic-ui][^diagnostic-collector][^issue-log]
보고서 생성·복사 자체는 서버 전송을 실행하지 않음.
진단 요약 공유는 별도 선택이며 기본값은 끄기.
보고서 원문은 전송하지 않음.[^diagnostic-sharing]

## 진단 요약 공유

설정 → 정보 → 개발자와 진단 정보 공유를 켜면 중요한 문제를 이 Mac에 기록하고 정해진 요약만 PostHog를 통해 개발자에게 보낸다.
최초 동의 전에는 자동 문제 로그 파일·원격 집계·진단 전송 세션을 만들지 않는다.
공유를 끄면 사건 구독을 해제하고 진행 중인 요청을 취소하며, 열린 집계와 전송 대기열을 비운다.
이미 저장한 로컬 문제 파일과 임의로 만든 설치 ID는 보존한다.
다시 켜면 같은 설치 ID로 새 동의 기간의 집계를 시작하며 과거 로컬 기록을 전송하지 않는다.[^diagnostic-sharing][^issue-log]

| PostHog 이벤트 | 발생 조건과 해석 |
|---|---|
| `taskbar_daily_active` | 동의한 설치에서 앱이 실행 중인 날에 현지 날짜 기준으로 하루 한 번 설정 7개를 요약한다. 하루 계속 켜 둔 앱도 포함하므로 실행 횟수·실제 사용 시간·사용자 수를 나타내지 않는다. |
| `taskbar_diagnostic` | 허용된 문제·복구 사건이 발생하면 종류별 하루 첫 건을 전송 대기열에 넣는다. 모든 종류를 합쳐 하루 최대 10건이다. |
| `taskbar_diagnostic_daily` | 날짜나 앱 버전·배포 채널·macOS 주 버전이 바뀌면 이전 구간의 종류별 발생 횟수를 보낸다. 즉시 보고한 건도 포함한다. 전체 발생 횟수는 이 이벤트의 `count`만 합산한다. |

하루 단위 제한은 동의가 유지되는 기간에 적용한다.
공유를 껐다가 다시 켜면 같은 날이라도 새 집계를 시작한다.[^diagnostic-sharing]

원격 진단은 사건 종류, 결과(실패·중단·복구), 횟수를 담는다.
허용하는 사건은 13종이다.
중복 작업 자동 정리·앱 창 읽기 실패·전체 화면 표시 반복, 창 높이 조정의 적용 실패·되돌림, 손쉬운 사용 권한 상실·복구·재실행 실패, 시스템 Dock 설정 적용·세션 시작·복원 실패, 단축키 등록 실패, 로그인 항목 변경 실패를 구분한다.[^diagnostic-sharing]

설정 요약에는 작업표시줄 자동 숨김, 최대화 창 겹침 방지, 일반 창 겹침 방지, 같은 앱 창 나란히 정렬, 데스크톱 범위, 화면 배치 모드, 작업표시줄 테마가 들어간다.
테마에는 기존 전송 필드 `start_menu_style`을 사용한다.
공통 항목은 임의로 생성한 설치 ID, 이벤트 UUID·발생 시각과 날짜, 앱 버전·배포 채널·macOS 주 버전 및 스키마 버전이다.
창 제목·앱 이름이나 번들 ID·PID·경로·검색어·화면 UUID·단축키 조합·보고서 원문은 보내지 않는다.
연결 과정에서 서버는 접속 IP를 볼 수 있다.
요청에는 IP 위치 추정과 사용자 프로필 처리를 끄는 값을 넣는다.[^diagnostic-sharing]

배포 채널(`build_channel`)은 실행 중인 빌드를 기준으로 기록.

- Debug 빌드는 `development`, 베타 패키지는 `beta`, 정식 패키지는 `stable` 사용.
- 패키징할 때 배포 버전에서 채널을 정해 앱 번들의 `TaskbarReleaseChannel`에 기록.
- 채널 값이 없는 기존 Release 빌드는 번들 버전에 `beta`가 있으면 베타로 분류.[^diagnostic-sharing]

진단 요약의 `app_version`은 `CFBundleShortVersionString`에서 읽음.
같은 숫자 버전의 베타 패키지는 [설정에 표시되는 베타 회차](/docs/development/release.md)가 달라도 같은 버전·채널로 집계.[^diagnostic-sharing]

오프라인에서도 한 집계 구간의 종류별 횟수는 최대 100만 회, 전송 대기열은 최대 64건·7일이다.
이벤트마다 최초 전송을 포함해 최대 세 번 시도한다.
재시도는 최소 60초, 다음은 300초를 기다린다.
서버의 `Retry-After`가 더 길면 그 시간을 따른다.
재시도에는 같은 이벤트 UUID·요청 ID·발생 시각·배치 생성 시각을 사용한다.[^diagnostic-sharing]

## 로컬 보고서 확인

1. 설정 창에서 정보 영역 열기.
2. 필요한 경우 `진단 보고서에 창 제목 포함` 켜기.
3. 진단 보고서의 `보기`를 눌러 확인창을 열고 새 보고서 수집.
4. 상태가 바뀌었으면 `다시 수집` 선택.
5. 내용을 확인한 뒤 `보고서 복사` 선택.[^diagnostic-ui]

## 보고서 구성

| 영역 | 포함 항목 |
|---|---|
| Basic | 앱·macOS 버전, 하드웨어, 언어, 화면 모양과 표시 상태 진단 |
| Permissions | 손쉬운 사용 권한 조회 결과 |
| Settings | 화면 배치·숨김·크기·주요 토글과 고정 목록 개수 |
| Taskbar state | 디스플레이·패널 상태와 최근 표시 변화 |
| Strip entries | 화면에 투영한 작업·앱 항목과 식별 정보 |
| Window inventory | 추적 중인 창 상태와 새로 읽은 AX·CG 상태 |
| Differences | 수집 전후 식별 정보와 표시 결과 사이의 차이 |
| Recent issues | 최근 문제·관찰 기록 최대 50개 |

원문 보고서의 항목 이름과 데이터 라벨은 영어 유지.[^diagnostic-report]
앱 목록은 현재 추적 목록에 더해 아직 추적되지 않은 일반 실행 앱도 포함.
권한 영역은 손쉬운 사용 신뢰 상태를 수집.[^diagnostic-collector]

### 필드 사전

| 영역·기록 | 필드·형식 |
|---|---|
| Basic | `app`, `macOS`, hardware model, `language`, `appearance` |
| 접근성 표시 진단 | `reduceTransparency`, `increaseContrast`의 0/1 |
| Permissions | `accessibility` Bool |
| 작업표시줄 설정 | `placement`, `autoHide`, `wakeDelay`, `desktopScope`, `groupTasksByApp`, `displayButtons`, `combine`, `alignment`, `height`, `taskWidth`, `titleSize`, `transparency`, `showsTaskTitles`, `overflow`, `windowPreviews`, `frontClickMinimizes`, `wheelSpeed`, `pinnedAppOrderLocked` |
| 표시·창 설정 | `customized`, `glass`, `badges`, `badgeAttention`, `windowLift`, `generalWindowLift`, `fullscreenIntent` |
| 시작 메뉴 설정 | `theme`, `scale`, `fontSize`, `columns`, `showRecent`, `recentLimit`, `showFrequent` |
| 언어·고정 앱 | `language`, `selection`, `kept` |
| display | 전체 UUID, 화면 폭×높이, `scale`, `builtIn`, `main`, `visibleInsetBottom` |
| unit | 작업표시줄 surface ID, 화면 UUID·크기, `visible`, 숨김 `reasons`, `fullscreen`, 판정 `source` |
| 표시 이력 | epoch 초 `at`, `unit`, `screen`, `visible`, `reasons`, `source` |
| 고정 앱 | `unit`, `position`, `kind=pinnedApp`, `bundle` |
| 창 작업 | `unit`, `position`, `kind=task`, `bundle`, `token`, `cgID`, `min` |
| 앱 header | 앱 이름·번들 ID·PID, 활성화 policy, hidden·finder·kept Bool |
| 앱 admission | verdict, source, epoch 초 at 또는 `not recorded` |
| F1 identity | `token`, active CG ID, former ID 개수, 최소화 여부 |
| F1 retention | `everSeenVisible`, `minAbsentAge`, `absentProbe`, 화면 UUID 앞 8자, `age`, `CGpresent`, `onScreen`, `shadowPool` |
| F1 placement | `E=` 뒤 surface와 위치 또는 제외 사유, 미확정 시 unknown |
| F2 reread | epoch 초 at, cgID, role, subrole, 크기, onScreen, layer, min |
| F2 판단 | `currentWindowEligibility`, 매칭한 seats token 목록 |
| 제목 판단 | `finderGeneric`, `filtered` |

실제 값은 문자열 보고서이며 JSON 스키마가 아님.
일반 Bool은 Swift 문자열 true/false, `DiagnosticText.flag`를 거친 값은 1/0/? 사용.
`?`는 확인되지 않은 상태이며 false와 구분.[^diagnostic-collector][^diagnostic-report]

Strip entry 종류는 `task`, `pinnedApp`.
실행 앱과 연결할 수 없는 고정 아이콘은 추가 항목으로 기록.
같은 surface 안에서 같은 PID·CG ID가 반복되면 중복 후보.
다른 화면에 같은 창이 표시된 것만으로 중복으로 분류하지 않음.[^diagnostic-collector]

표시 이력은 최대 40개 메모리 기록.
같은 unit의 visible이 달라질 때만 기록하며 reasons·source만 바뀐 경우는 추가하지 않음.
기록은 진단 수집 당시의 최근 이력이며 영구 사용자 동작 이력이 아님.[^diagnostic-collector]

## 수집과 상태 해석

main actor에서 최초 앱·admission·CG 진단 목록·투영·표시 이력·기본 설정 수집.
추적하지 않은 실행 앱은 regular policy이고 자신의 번들 ID가 아닌 경우에만 추가.
추가 앱의 동일 PID 중복은 제외.
`AppRuntime.actionQueue`에서 최근 문제·권한을 읽고 각 앱의 AX 목록을 순차 재조회.
앱별 AX messaging timeout은 0.1초.
main queue에서 두 번째 추적 상태를 읽고 대조 결과 구성.
다시 action queue에서 크기 제한을 적용해 문자열 생성 후 main queue로 완료 전달.[^diagnostic-collector]
AX 재조회 이후 추적 상태를 다시 비교하므로 모든 데이터가 정확히 같은 순간의 스냅샷은 아님.[^diagnostic-collector]
수집 도중 창 생성·닫힘·탭 변경이 일어나면 차이로 표시될 수 있음.
차이가 있다는 사실만으로 닫힌 창이나 중복 작업의 결함을 확정하지 않음.[^diagnostic-report]

AX를 읽지 못한 상태는 빈 창 목록과 구분.
CoreGraphics 조회 실패는 창 없음으로 바꾸지 않고 알 수 없음으로 표현.
추적 원리와 식별 계약은 [창 추적](/docs/windows/tracking.md) 참조.[^diagnostic-report][^diagnostic-collector]

F1은 기억한 창, F2는 이번에 다시 읽은 AX 창.
F2의 CG ID가 F1 active ID 또는 former ID 집합에 있으면 같은 seat 후보로 연결.
F1의 token·active ID·former ID 집합·minimized 중 하나라도 재조회 후 달라지면 unstable 표시.
제목·위치만 바뀐 경우에는 이 unstable 비교에 포함하지 않음.[^diagnostic-report]

- F2를 읽을 수 있는데 F1 ID가 없으면 `F1 absent from F2` 기록.
- F2 한 창에 F1 seat가 둘 이상 연결되면 `F2 multiple seats` 기록.
- 같은 화면의 투영 CG ID 반복은 `E duplicate` 기록.
- CG layer-0 목록 중 AX에 없는 ID를 별도로 나열.
- AX 실패 시 CG 차이는 `? (AX unread)`, CG 실패 시 `? (CG unread)` 표시.
- 상태가 바뀐 수집 결과의 차이 줄에도 unstable 표시.[^diagnostic-report]

## 세션과 오류

`DiagnosticsSession`은 수집마다 세대 번호와 창 제목 포함 조건을 기록.
현재 세대와 조건이 일치하는 완료 결과만 보고서로 채택.[^diagnostic-ui]

| 상황 | 처리 |
|---|---|
| 이미 수집 중 | 추가 시작 요청 무시 |
| 제목 포함 선택 변경 | 이전 보고서 무효화, 다음 수집에 새 조건 적용 |
| 이전 수집이 늦게 완료 | 결과 무시 |
| 빈 문자열 결과 | 수집 실패 표시 |
| 설정 창 닫기 | 보고서·수집 시각·제목 포함 선택 폐기 |
| 창 다시 열기 | 새 진단 세션 생성, 제목 포함 기본 해제 |

창을 다시 열어도 이전의 비공개 보고서를 재사용하지 않으며 새 보고서 필요.[^diagnostic-ui]
복사 성공 표시는 2초간 유지하며 다시 복사하면 표시 시간 갱신.
복사 표시는 별도 token을 비교하여 이전 타이머가 새 표시를 끄지 못하도록 처리.[^diagnostic-ui]

세션 기본값은 includesTitles=false, isCollecting=false, collectionFailed=false, report=nil, collectedAt=nil.
begin은 열린 세션이면서 미수집 상태일 때만 generation을 올리고 보고서·시간·복사·실패 상태 초기화.
complete는 열린 상태·수집 중·generation·제목 조건 모두 일치할 때만 수락.
빈 문자열은 실패, 비어 있지 않은 문자열은 report와 현재 완료 시각 저장.
공백만 있는 결과를 별도로 실패 판정하지는 않음.
invalidate는 generation·복사 token을 올려 대기 결과를 폐기하며 실제 수집 작업 자체를 취소하지 않음.[^diagnostic-ui]

## 개인정보와 크기 제한

창 제목 포함은 기본 해제.
해제 상태에서는 제목 길이·비어 있음·읽지 못함만 구분.
포함 상태에서는 제목을 최대 120자로 제한.[^diagnostic-report]

홈 디렉토리 문자열은 `~`로 치환하고 제어 문자·줄바꿈을 정리.
파일명·다른 경로·창 내용의 민감성을 판단하는 전면 익명화는 아님.[^diagnostic-report]
보고서에 앱 이름·번들 ID·프로세스 ID·창 식별자·화면 UUID 등이 포함될 수 있음.[^diagnostic-collector]

개발 빌드의 [스냅샷 내보내기](/App/Composition/TaskbarDebugSnapshot.swift)는 보고서의 창 제목 선택 및 진단 공유와 별도인 명령.
창 제목이 포함된 JSON을 사용자 임시 디렉터리의 `taskbar-debug-snapshot-<UTC 시각>.json`과 `taskbar-debug-snapshot-latest.json`에 기록.

### 보고서 크기 제한

최종 보고서는 UTF-8 기준 60KiB 이하로 제한.
크기를 넘으면 큰 앱 블록의 상세 내용, 추가 항목, 앱 블록을 줄이고 생략 표시.
기본 상태와 최근 문제 영역은 가능한 범위에서 유지.[^diagnostic-report]

1. 현재 바이트 수가 가장 큰 앱 블록 선택.
2. 해당 블록의 Differences 뒤쪽, inventory 뒤쪽, entries 뒤쪽 순으로 한 줄 제거.
3. 남은 앱 상세 줄이 없으면 stripExtras 뒤쪽 제거.
4. 추가 항목도 없으면 seat·strip이 없는 앱을 우선해 앱 header까지 생략.
5. 그래도 초과하면 A–D와 G 영역을 문자열 단위로 잘라 마지막 생략 표식 포함.[^diagnostic-report]

각 단계마다 재렌더링 후 UTF-8 크기 다시 계산.
앱 블록 생략 개수와 제거된 strip 항목 수는 보고서에 표시.
최종 문자열 자르기는 grapheme 경계에서 수행하므로 다중 바이트 문자를 중간에서 자르지 않음.
최후 축약 시 G를 60KiB-24바이트 이내로 우선 확보한 후 남은 예산을 A–D에 배정.[^diagnostic-report]

## 최근 문제와 관찰 기록

| 분류 | 화면상 의미 |
|---|---|
| `phantomHealed` | 추가 작업이 나타났다가 자동 정리된 문제 |
| `appUnreadable` | 앱 창을 한동안 읽지 못한 문제 |
| `fullscreenFlapping` | 전체 화면 전후 작업표시줄 표시 반복 |
| `windowLiftStopped` | 작업표시줄과 겹치는 창의 높이 조정 중단 |
| `tabFoldSplit`·`seatReleasedEarly`·`seatCreatedBySweep` | 추적 판단을 위한 관찰 기록 |

처음 네 분류는 최근 문제 목록에 표시.
관찰 기록은 보고서에 포함될 수 있지만 사용자 문제 목록에는 표시하지 않음.[^issue-log]
문제 목록은 날짜·분류·앱별로 묶고 최근 발생 시각과 횟수 표시.
자동 정리된 문제와 단순 기록 상태를 구분.[^issue-log]
정보 탭을 열거나 진단 공유를 변경할 때 문제 목록을 갱신.
화면에는 일별 집계 결과 중 최근 20행까지, 보고서에는 관찰 기록을 포함한 최근 집계 항목 50개까지 표시.
공유를 끄면 목록을 비우고 이후 수집하는 보고서에서 문제 기록 제외.
다시 켜면 보관 기간 안에 저장한 기록만 복원.[^diagnostic-ui][^issue-log]

### 문제 발생 조건과 저장 스키마

| 분류 | 기록 조건 |
|---|---|
| phantomHealed | 자동 복구 결과 didHeal=true |
| appUnreadable | timed periodicReconcile의 연속 unread 횟수가 정확히 3 |
| fullscreenFlapping | 10초 이동 구간에 전체 화면 숨김·그 뒤 표시가 4회 이상, 해당 burst에서 미보고 |
| windowLiftStopped | didNotApply 또는 reverted 이유로 창 조정 중단 |
| tabFoldSplit | 최소화 창, 이미 배치한 seat 존재, 새 seat 생성이 모두 참 |
| seatReleasedEarly | 생성 후 0초 이상 10초 미만에 해제, processGone 제외 |
| seatCreatedBySweep | 이미 추적하는 앱의 periodicReconcile에서 새 seat 생성 |

unread 횟수는 다른 종류의 실패 읽기에서 증가하지 않으며 성공 읽기에서 0으로 초기화.
전체 화면 burst는 10초보다 오래되거나 미래인 시각 제거.
기록 대상 전환 수가 4 미만으로 줄면 다음 burst 재보고 허용.[^issue-log]

문제 JSONL 한 줄의 필드는 `ts`, `kind`, `bundleID`, `count`, `detail`.
ts는 ISO 8601, bundleID가 없으면 `unknown`, 초기 count는 1.
detail의 선택 필드는 releaseReason, hasDestroyEvidence, ageSeconds, consecutiveReads, toggles.
창 조정에는 liftStopReason, screenWidth, screenHeight, screenScale, builtInScreen 추가.
hasDestroyEvidence는 leftCGList로 일찍 해제한 기록에서만 포함.[^issue-log]

## 로그 저장

문제 로그는 진단 공유에 동의한 동안 `~/Library/Logs/<현재 번들 ID>/issues.jsonl`에 저장.
공유를 끄면 미저장 집계는 폐기하고 기존 파일은 보존.
동의 전에는 파일을 만들지 않으며 재동의해도 과거 파일을 원격 전송하지 않음.[^diagnostic-sharing]
같은 kind·bundleID·scope를 첫 이벤트부터 10분 동안 집계.
창 조정 scope는 중단 이유와 화면 폭×높이·scale·builtIn 조합, 다른 분류는 빈 scope.
추가 이벤트마다 count 증가, ts는 두 시각 중 최신값, detail은 마지막 이벤트로 교체.
집계 구간은 마지막 이벤트 시각이 아닌 최초 openedAt 기준.
열린 구간도 메모리에서 보고서·문제 목록 조회에 포함.
10분 만료 타이머·다음 기록·명시적 flush에서 닫힌 구간을 파일에 기록.
보관 기간 14일, 파일 크기 상한 256KiB.
상한 초과 시 오래된 기록부터 줄여 상한의 80% 수준으로 정리.[^issue-log]

로그 디렉토리 권한은 `0700`, 문제 파일은 `0600` 사용.
문제 세부 정보는 열거형·숫자·불리언 필드로 제한하며 창 제목·파일 경로 원문을 저장하지 않음.[^issue-log]
쓰기 오류 발생 시 오류 로그를 남기고 해당 인스턴스의 문제 로그 기록·조회 중단.
읽을 수 없는 파일은 빈 목록, 해석할 수 없는 줄은 제외.
동의에 따라 기록기를 활성화할 때 만료·손상된 줄 정리와 크기 제한 적용.
쓰기용 파일을 열 때 `O_NOFOLLOW`를 사용하고, 일부만 기록했거나 `EINTR`로 중단되면 남은 바이트 쓰기를 재시도.
`DOCK_ISSUE_LOG=0`이면 문제 기록과 이 기록기에서 전달하는 진단 사건을 비활성화.
권한·Dock·단축키·로그인 항목에서 직접 전달하는 사건과 일별 설정 요약은 이 스위치와 독립.
`XCTestCase`가 로드된 경우에도 공유 기록기 `IssueLog.shared`는 비활성화.[^issue-log][^diagnostic-sharing]

상세 창 추적 로그는 기본 비활성화이며 별도 설정을 켠 경우 기록.
같은 디렉토리의 `window-inventory.jsonl`과 보관 파일 사용.
회전 기준은 1MiB이며 현재 파일 1개와 보관 파일 최대 4개 유지.
단일 이벤트가 1MiB를 넘으면 별도 절단 없이 기록하므로 파일 크기의 엄격한 상한은 아님.
문제 로그 활성화와 독립.[^inventory-log][^issue-log]

상세 로그 활성화는 `DOCK_INVENTORY_LOG=1`·`0`을 우선하고 그 외는 UserDefaults `InventoryLog` Bool 사용.
JSONL envelope는 schemaVersion=1, sessionID UUID, 세션별 seq, 소수 초 ISO 8601 timestamp, event, payload.
순차 큐·프로세스 NSLock·`window-inventory.lock`의 파일 잠금으로 쓰기 직렬화.
마지막 줄이 개행으로 끝나지 않으면 마지막 완성 줄까지만 남긴 뒤 기록.
새 줄을 더하면 기준을 넘는 비어 있지 않은 파일은 기록 전에 회전.
디렉토리 0700, 로그·잠금 파일 0600, 오류 후 한 번 보고하고 해당 인스턴스 기록 중단.[^inventory-log]

## 구성 요소와 테스트 계약

| 구성 요소·테스트 | 확인 항목 |
|---|---|
| `DiagnosticsSession`·`DiagnosticSessionTests` | 세대 변경·중복·닫힌 세션의 늦은 결과 폐기 |
| `DiagnosticSnapshotReport`·`DiagnosticSnapshotAssemblyTests` | 읽기 실패와 없음 구분, 다국어 텍스트의 60KiB 제한 |
| `DiagnosticReportTests` | 필드별 표시, 누락값과 비교 불가 상태 표현 |
| `IssueLogTests` | 집계·보관 기간·크기 정리·파일 권한·제목 원문 제외·동의 철회 |
| `TelemetryRecorderTests` | 기본 꺼짐·일별 집계·64건/7일/3회 제한·이전 동의 콜백 폐기 |
| `PostHogTelemetryTransportTests` | 요청 필드·응답별 재시도·전용 세션·철회·리다이렉트 거부 |

단위 테스트는 보고서·세션·파일 저장 계약을 확인.[^diagnostic-tests]
실제 다른 앱이 AX 정보를 제공하는지와 수집 시점의 표시 상태는 [개발 검증](/docs/development/verification.md)의 실행 확인 범위.

[^diagnostic-ui]: [InformationSettingsView](/App/Scenes/InformationSettingsView.swift), [SettingsTab](/App/Scenes/SettingsTab.swift), [SettingsWindowController](/App/Entry/SettingsWindowController.swift).
[^diagnostic-collector]: [DiagnosticSnapshotCollector](/App/Composition/DiagnosticSnapshotCollector.swift), [PanelVisibilityState](/App/Composition/PanelVisibilityState.swift).
[^diagnostic-report]: [DiagnosticReport](/App/Composition/DiagnosticReport.swift).
[^issue-log]: [IssueLog](/Platform/AppTracking/IssueLog.swift), [DebugSwitch](/Core/Support/DebugSwitch.swift).
[^inventory-log]: [WindowInventoryAnomalyLog](/Platform/AppTracking/WindowInventoryAnomalyLog.swift).
[^diagnostic-sharing]: [이벤트와 허용 필드](/Core/Support/TelemetryEvent.swift), [동의와 집계](/App/Composition/TelemetryRecorder.swift), [전송](/App/Composition/PostHogTelemetryTransport.swift), [앱 수명과 설정 연결](/App/Entry/AppDelegate.swift), [배포 채널 기록](/Scripts/package_release.sh).
[^diagnostic-tests]: [DiagnosticsTests](/Tests/Unit/DiagnosticsTests.swift), [DiagnosticReportTests](/Tests/Unit/DiagnosticReportTests.swift), [IssueLogTests](/Tests/Unit/IssueLogTests.swift), [TelemetryRecorderTests](/Tests/Unit/TelemetryRecorderTests.swift), [PostHogTelemetryTransportTests](/Tests/Unit/PostHogTelemetryTransportTests.swift).
