---
type: Reference
title: 입력과 초기 안내
description: 전역 단축키, 프로세스 환경과 초기 안내 선택의 입력·실패 계약.
tags: [input, hotkey, onboarding]
sources:
  - id: hotkey-monitor
    resource: taskbar 저장소의 App/Composition/GlobalHotKeyMonitor.swift
    title: Carbon 전역 단축키 등록과 이벤트 세대
  - id: hotkey-input
    resource: taskbar 저장소의 App/Composition/HotKeyShortcutValidation.swift, HotKeyGlyphs.swift 및 App/Scenes/HotKeyRecorderView.swift
    title: 단축키 기록·조합 검사·표시 문자열
  - id: settings-apply
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift 및 AppSettingsStore.swift
    title: 검증·등록·저장 순서
  - id: process-environment
    resource: taskbar 저장소의 Core/Support/ProcessEnvironmentScrub.swift, DebugSwitch.swift 및 App/Entry/TaskbarApp.swift
    title: 프로세스 환경 정리와 기존 진단 스위치
  - id: welcome-input
    resource: taskbar 저장소의 Core/Support/WelcomeGuideDecision.swift, WelcomeGuideSelection.swift 및 App/Scenes/WelcomeGuideView.swift
    title: 초기 안내 조건과 사용자 선택
  - id: input-lifecycle
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift 및 SettingsWindowController.swift
    title: 입력 모니터와 안내의 앱 수명 연결
  - id: input-tests
    resource: taskbar 저장소의 Tests/Unit/GlobalHotKeyMonitorTests.swift, HotKeyShortcutValidationTests.swift, HotKeyGlyphsTests.swift, ProcessEnvironmentScrubTests.swift 및 WelcomeGuideDecisionTests.swift
    title: 입력·환경·초기 안내 계약 테스트
---

# 입력과 초기 안내

전역 단축키는 작업표시줄 숨김 모드 전환과 시작 메뉴 열기·닫기 담당.
앱 실행 환경과 초기 안내의 선택값은 별도 규칙으로 해석.[^hotkey-monitor][^process-environment][^welcome-input]
전체 화면 입력의 후보 판정·전환 보류는 [전체 화면](/docs/windows/fullscreen.md) 참조.
아래 내용은 현재 구현 계약이며 향후 입력·개인정보 운영 정책의 확정이 아님.

## 전역 단축키의 대상

기본 조합은 `⌥⇧⌘D`, 물리 keyCode는 `kVK_ANSI_D`.
Carbon modifiers는 optionKey·shiftKey·cmdKey의 비트 OR.
HotKeyID는 signature `0x54734272`, 숨김 전환 id `1`, 시작 메뉴 id `2`.
사용자 조합으로 바꿔도 signature와 id 유지.[^hotkey-monitor]

정상 설치 위치에서 Taskbar가 활성화돼 있으면 손쉬운 사용 권한 안내 전에 등록 시도.
일시 정지 상태로 시작하면 다시 켤 때까지 등록을 미루고, 임시 실행 위치에서는 모니터를 만들지 않음.
시작 시 등록에 실패하면 경고 로그를 남기고 저장한 조합은 유지.
설정 창에 표시되는 조합만으로는 실제 등록 성공 여부를 알 수 없음.[^input-lifecycle]

숨김 전환 단축키는 현재 delay가 -1이면 마지막 숨김 지연으로 복원하고 그 외에는 -1로 변경.
숨김 모드 전환이 즉시 패널 숨김을 뜻하지 않으며 기존 idle·마우스 조건 적용.
지연 저장과 remembered 규칙은 [로컬 저장](/docs/system/storage.md) 참조.[^settings-apply]

시작 메뉴 단축키는 기본으로 등록하지 않음.
저장된 조합이 있을 때만 시작 시 등록.
같은 조합을 다시 누르면 메뉴를 닫으며, 해제하면 모니터와 저장 키 제거.[^settings-apply][^input-lifecycle]

## 단축키 기록

1. 작업표시줄 또는 시작 메뉴 영역의 단축키 기록 영역을 클릭하거나, Tab으로 포커스를 옮긴 뒤 Space·Return·키패드 Enter로 기록 시작.
   접근성 누르기 동작으로도 시작 가능.
   기록 중에는 두 전역 단축키 임시 해제.
2. modifiers를 누르면 현재 modifier 문자열 표시.
3. 주 키를 누르면 표시 문자열 생성.
4. 기록 종료 후 기존 조합 복원을 시도하고 새 조합 검증.
5. Taskbar가 활성화돼 있으면 등록 성공 후, 일시 정지 중에는 등록 없이 검증 후 저장.[^hotkey-input][^settings-apply]

Tab으로 포커스만 옮기면 기록을 시작하지 않음.
기록 중 다시 클릭·접근성 누르기·Esc·포커스 상실·설정 창 비활성화·영역 전환·컨트롤 제거 시 저장 없이 취소.
권한 복구나 앱 종료로 단축키를 해제한 상태에서는 기록 종료가 재등록하지 않음.
기록 중 key equivalent도 처리하여 `⌘Q`·`⌘W`가 먼저 앱 명령으로 실행되지 않도록 소비.
기록 외의 일반 키 입력을 전역으로 수집하는 방식은 아님.[^hotkey-input][^input-lifecycle]

표시 modifier 순서는 `⌃⌥⇧⌘`.
특수 키는 방향키·Space·Return·Keypad Enter·Tab·Home·End·Page Up·Page Down·F1–F12 표 사용.
그 외는 `charactersIgnoringModifiers`의 첫 Unicode scalar가 제어 문자가 아니고 U+F700 미만일 때 전체 문자열을 대문자로 사용.
표현할 수 없는 키는 기록 종료 후 거부 안내.
표시 glyph는 기록 시 저장하며 이후 키보드 배열 변경 시 다시 계산하지 않음.[^hotkey-input]

### 조합 거부 순서

| 순서 | 조건 | 거부 이유 |
|---|---|---|
| 1 | Esc·Delete·Forward Delete | forbiddenKey |
| 2 | Command·Control·Option이 하나도 없음 | missingPrimaryModifier |
| 3 | Option만 또는 Option+Shift만 | unreliableModifiers |
| 4 | Control+Option 포함, Command 없음 | reservedBySystem |
| 5 | 정확히 Option+Command와 D | reservedBySystem |

모든 조건을 통과한 조합만 등록 시도.
시작 메뉴와 숨김 전환은 keyCode·modifiers가 같은 조합을 양방향으로 거절.
숨김 전환의 기본값 복원도 같은 검사 적용.
Control+Option+Command는 위 예약 조합 조건에 걸리지 않음.
기본 조합 복원은 `nil` 요청으로 처리하며, 활성화 상태에서는 기본 조합 등록에 성공해야 사용자 키 제거.
현재 저장 사전 형식 검사와 사용자 입력 조합 검사는 서로 다른 단계.[^hotkey-input][^settings-apply]

## 등록과 해제 상태

| 호출·결과 | 상태와 정리 |
|---|---|
| 최초 start | 이벤트 핸들러 설치 후 exclusive=true로 Carbon 등록 |
| 핸들러 설치 실패 | handlerInstallFailed(OSStatus), 등록 생략 |
| 단축키 등록 실패 | 설치한 핸들러 제거, registrationFailed(OSStatus) |
| 등록 성공 | isRegistered=true, generation 증가, 결과 캐시 |
| 다시 start | 캐시한 결과 반환, 성공·실패 모두 중복 시도 없음 |
| 성공 후 stop | inactive·누름 상태 초기화→unregister→removeHandler→캐시 제거 |
| 실패 후 stop | 비활성 유지, 실패 캐시 보존 |
| 명시적 update | 이전 조합 중단→캐시 제거→새 조합 등록 |
| update 실패 | 캐시 제거→이전 조합으로 복구 등록 시도, 새 조합 실패 결과 반환 |

exclusive 등록으로 다른 소유자의 동일 조합과 충돌하면 실패 경로 사용.
- 같은 앱의 기존 인스턴스를 교체하는 중 단축키 점유가 충돌하면, 기존 인스턴스가 모두 종료된 뒤 해당 조합을 한 번 재등록.
- 대기 중 조합을 변경하거나 삭제하면 재등록 생략.
- 앱 일시 정지·단축키 입력 중이면 등록이 다시 허용될 때까지 대기.
새 조합 실패 시 로컬 저장값 유지.
이전 조합 복구 등록의 실패 결과는 별도로 반환하지 않으므로 기존 조합의 작동까지 보장하지 않음.
설정 UI에는 등록 실패로 안내하며 저장값과 isRegistered를 별도로 해석해야 함.[^hotkey-monitor][^settings-apply]

### 누름·뗌과 세대

등록 상태이고 signature·id가 모두 일치한 이벤트만 처리.
pressed는 누름 상태를 켜고 main queue에 동작 예약.
키를 떼기 전 반복 pressed는 소비하되 동작 추가 예약 없음.
released는 누름 상태만 해제하며 동작 실행 없음.[^hotkey-monitor]

예약된 동작은 실행 시 등록 상태와 캡처한 generation을 재확인.
stop 이전 또는 다른 등록 세대에서 예약한 동작은 무시.
뗌 자체는 예약된 한 번의 누름 동작을 취소하지 않음.
알 수 없는 종류·해석 실패·다른 HotKeyID는 `eventNotHandledErr`로 반환.[^hotkey-monitor]

## 프로세스 환경

`TaskbarEntry.main()`에서 CLI 명령과 앱 실행으로 분기하기 전에 `ProcessEnvironmentScrub.apply()` 실행.
앱 실행 경로에서는 `TaskbarApp.init()`에서도 같은 정리를 수행.
다른 앱을 시작하기 전에 현재 프로세스의 선택된 환경변수를 `unsetenv`로 제거.
변수 값이 아닌 키 이름으로 판정하며 일치한 키를 정렬 후 제거.[^process-environment]

| 일치 방식 | 제거할 키 |
|---|---|
| 완전 일치 | LANG, COLORTERM, SHELL, SHLVL, TERM, TERM_PROGRAM, TERM_PROGRAM_VERSION, TERM_SESSION_ID |
| 대소문자 구분 접두사 | LC_, CLAUDE_, GHOSTTY_ |

PATH·HOME·TMPDIR·`__CF_USER_TEXT_ENCODING`·`__CFBundleIdentifier`는 제거 대상 아님.
앱의 기존 `DOCK_*` 변수도 유지.
일치하지 않는 다른 환경변수를 일괄 정리하거나 자식 앱에 별도 기본 locale을 강제하지 않음.
목적은 터미널에서 시작된 앱이 자식 앱의 언어·터미널 상태를 그대로 물려주는 범위 축소.[^process-environment]

기존 DebugSwitch의 killSwitch 종류는 정확히 `"0"`일 때만 해제.
trace 종류는 정확히 `"1"`일 때만 활성화.
value 종류는 문자열 원문을 각 소비자가 해석.
새 스위치 추가 정책과 실행 제한은 [개발 검증](/docs/development/verification.md) 참조.[^process-environment]

## 초기 안내의 표시 조건

최초 자동 안내는 손쉬운 사용 권한을 받고 작업표시줄 실행과 Dock 세션 준비가 끝난 뒤 판정.
권한 대기 중 보류한 Dock 숨김 요청이 있으면 먼저 적용을 시도하고, 그 뒤의 시스템 상태로 안내 여부를 결정.
새 설치에서 기본 숨김 적용에 성공해 자동 숨김이 켜진 경우에는 첫 테마 선택만 표시.
이후 테마 변경은 일반 영역의 프리셋 적용, 시스템 Dock 변경은 Dock 영역에서 수행.
안내 창이 이미 있으면 새 창 생성 없이 기존 창 활성화.[^input-lifecycle]

첫 테마 선택이 대기 중이면 아래 Dock 결과와 무관하게 테마 선택 안내 표시.
표는 같은 안내에서 Dock 권장 옵션을 표시할지 판단하는 조건.[^input-lifecycle]

| Dock 안내 조건, 위에서부터 우선 | 결과 |
|---|---|
| hasSeenWelcome=true | 표시하지 않고 이미 확인한 상태 유지 |
| Dock 환경설정 쓰기 불가 | 표시하지 않고 hasSeenWelcome=true |
| Dock 현재 상태 읽기 불가 | 표시하지 않고 표식 변경 없음 |
| Dock 자동 숨김 켜짐 | 표시하지 않고 hasSeenWelcome=true |
| Dock 자동 숨김 꺼짐 | 안내 표시 |

비동기 Dock 조회가 끝난 뒤 hasSeenWelcome·안내 창·패널 존재·종료 작업을 다시 확인해 늦은 안내 표시 방지.
읽기 불가를 자동 숨김 꺼짐으로 취급하지 않음.[^welcome-input][^input-lifecycle]

### 선택과 적용

Dock 권장 옵션이 보일 때만 `hidesDock`·`usesScaleMinimizeEffect`·`minimizesIntoAppIcon`의 초기값이 모두 `true`.
각 항목은 독립적으로 해제 가능.
Dock 옵션만 있는 안내는 세 항목이 모두 false이면 적용 버튼 비활성화.
첫 테마 선택에서는 Dock 옵션을 모두 해제해도 테마 적용 가능.[^welcome-input]

| 선택 | NativeDockRecommendations |
|---|---|
| hidesDock=true | autoHideDelay=999.0 |
| hidesDock=false | autoHideDelay=nil, autohide 관련 키에 쓰기 없음 |
| usesScaleMinimizeEffect | minimizeEffectScale에 그대로 전달 |
| minimizesIntoAppIcon | minimizeIntoAppIcon에 그대로 전달 |

Dock 옵션 안내의 적용 요청은 hasSeenWelcome=true를 저장하고 안내 닫기.
빈 선택은 시스템 쓰기·Dock 재시작 없이 종료.
나머지는 공통 SettingsCoordinator의 Dock 적용 경로 사용.
실패하면 오류 안내를 표시하되 hasSeenWelcome은 true 유지.
Dock 상태를 읽지 못한 경우를 제외하면 지금 안 함과 사용자의 창 닫기도 true 기록.
권한 복구 등 프로그램에 의한 창 닫기는 사용자의 확인으로 기록하지 않음.[^welcome-input][^input-lifecycle]

Windows 테마 적용은 확인창을 거치며 취소하면 선택한 테마·Dock 옵션을 유지한 채 안내로 복귀.
추천 테마 적용·지금 안 함·사용자 닫기는 첫 테마 선택을 완료.
Dock 상태를 읽지 못했으면 Dock 안내 확인 표시는 남기지 않아 다음 실행에 다시 판정.[^input-lifecycle]

시스템 키·명령 순서·부분 실패 후 재조회는 [설정과 메뉴 막대](/docs/system/settings.md) 참조.

## 테스트가 확인하는 계약

| 테스트 | 범위 |
|---|---|
| GlobalHotKeyMonitorTests | 설치·등록·해제 순서, exclusive, 실패 캐시, 반복 누름, 이전 세대 폐기, 정상 복구 등록 |
| HotKeyShortcutValidationTests | 기본·일반 조합 허용, 금지 키·modifier·예약 조합 거부 |
| HotKeyGlyphsTests | modifier 순서·특수 키·대문자·표현 불가 입력 |
| ProcessEnvironmentScrubTests | 키 선택·유지 대상·빈 환경·실제 unsetenv |
| WelcomeGuideDecisionTests | 표시 우선순위·읽기 실패·각 선택의 독립적인 명령 매핑 |

테스트는 주입 backend와 순수 판단의 계약 확인.[^input-tests]
실제 Carbon 충돌·장치별 이벤트·OS 탭 생성·Dock 변경 성공은 별도 실행 확인 대상.

[^hotkey-monitor]: [GlobalHotKeyMonitor](/App/Composition/GlobalHotKeyMonitor.swift).
[^hotkey-input]: [HotKeyShortcutValidation](/App/Composition/HotKeyShortcutValidation.swift), [HotKeyGlyphs](/App/Composition/HotKeyGlyphs.swift), [HotKeyRecorderView](/App/Scenes/HotKeyRecorderView.swift).
[^settings-apply]: [SettingsCoordinator](/App/Composition/SettingsCoordinator.swift), [AppSettingsStore](/App/Composition/AppSettingsStore.swift).
[^process-environment]: [ProcessEnvironmentScrub](/Core/Support/ProcessEnvironmentScrub.swift), [DebugSwitch](/Core/Support/DebugSwitch.swift), [TaskbarApp](/App/Entry/TaskbarApp.swift).
[^welcome-input]: [WelcomeGuideDecision](/Core/Support/WelcomeGuideDecision.swift), [WelcomeGuideSelection](/Core/Support/WelcomeGuideSelection.swift), [WelcomeGuideView](/App/Scenes/WelcomeGuideView.swift).
[^input-lifecycle]: [AppDelegate](/App/Entry/AppDelegate.swift), [SettingsWindowController](/App/Entry/SettingsWindowController.swift).
[^input-tests]: [GlobalHotKeyMonitorTests](/Tests/Unit/GlobalHotKeyMonitorTests.swift), [HotKeyShortcutValidationTests](/Tests/Unit/HotKeyShortcutValidationTests.swift), [HotKeyGlyphsTests](/Tests/Unit/HotKeyGlyphsTests.swift), [ProcessEnvironmentScrubTests](/Tests/Unit/ProcessEnvironmentScrubTests.swift), [WelcomeGuideDecisionTests](/Tests/Unit/WelcomeGuideDecisionTests.swift).
