---
type: Reference
title: 입력과 초기 안내
description: 전역 단축키, 마우스 휠 반전, 프로세스 환경과 초기 안내 선택의 입력·실패 계약.
tags: [input, hotkey, scrolling, onboarding]
sources:
  - id: hotkey-monitor
    resource: taskbar 저장소의 App/Composition/GlobalHotKeyMonitor.swift
    title: Carbon 전역 단축키 등록과 이벤트 세대
  - id: hotkey-input
    resource: taskbar 저장소의 App/Composition/HotKeyShortcutValidation.swift, HotKeyGlyphs.swift 및 App/Scenes/HotKeyRecorderView.swift
    title: 녹화 입력·조합 검사·표시 문자열
  - id: settings-apply
    resource: taskbar 저장소의 App/Composition/SettingsCoordinator.swift 및 AppSettingsStore.swift
    title: 검증·등록·저장 순서
  - id: scroll-input
    resource: taskbar 저장소의 Platform/CoreGraphics/ScrollReverserMonitor.swift, ScrollReverserDecision.swift 및 FullscreenIntentDecision.swift
    title: 스크롤 변경과 탭 복구 제한
  - id: process-environment
    resource: taskbar 저장소의 Core/Support/ProcessEnvironmentScrub.swift, DebugSwitch.swift 및 App/Entry/MacOSDockCCV2App.swift
    title: 프로세스 환경 정리와 기존 진단 스위치
  - id: welcome-input
    resource: taskbar 저장소의 Core/Support/WelcomeGuideDecision.swift, WelcomeGuideSelection.swift 및 App/Scenes/WelcomeGuideView.swift
    title: 초기 안내 조건과 사용자 선택
  - id: input-lifecycle
    resource: taskbar 저장소의 App/Entry/AppDelegate.swift 및 SettingsWindowController.swift
    title: 입력 모니터와 안내의 앱 수명 연결
  - id: input-tests
    resource: taskbar 저장소의 Tests/Unit/GlobalHotKeyMonitorTests.swift, HotKeyShortcutValidationTests.swift, HotKeyGlyphsTests.swift, ScrollReverserDecisionTests.swift, ProcessEnvironmentScrubTests.swift 및 WelcomeGuideDecisionTests.swift
    title: 입력·환경·초기 안내 계약 테스트
---

# 입력과 초기 안내

전역 단축키는 작업표시줄 숨김 모드 전환, 스크롤 탭은 불연속 휠 방향 변경 담당.
앱 실행 환경과 초기 안내의 선택값은 별도 규칙으로 해석.[^hotkey-monitor][^scroll-input][^process-environment][^welcome-input]
전체 화면 입력의 후보 판정·전환 보류는 [전체 화면](/docs/windows/fullscreen.md) 참조.
아래 내용은 현재 구현 계약이며 향후 입력·개인정보 운영 정책의 확정이 아님.

## 전역 단축키의 대상

기본 조합은 `⌥⇧⌘D`, 물리 keyCode는 `kVK_ANSI_D`.
Carbon modifiers는 optionKey·shiftKey·cmdKey의 비트 OR.
HotKeyID는 signature `0x54674567`, id `1`.
사용자 조합으로 바꿔도 signature와 id 유지.[^hotkey-monitor]

정상 설치 위치에서 권한 안내보다 먼저 등록.
Carbon 단축키 등록은 AX 권한 부여를 기다리지 않음.
임시 실행 위치에서는 모니터를 만들지 않음.
등록 실패 시 경고 로그를 남기고 메뉴 제목에서 단축키 안내 생략.[^input-lifecycle]

단축키는 현재 delay가 -1이면 마지막 숨김 지연으로 복원하고 그 외에는 -1로 변경.
숨김 모드 전환이 즉시 패널 숨김을 뜻하지 않으며 기존 idle·마우스 조건 적용.
지연 저장과 remembered 규칙은 [로컬 저장](/docs/system/storage.md) 참조.[^settings-apply]

## 단축키 녹화

1. General의 녹화 영역을 클릭해 first responder 획득.
2. modifiers를 누르면 현재 modifier 문자열 표시.
3. 주 키를 누르면 표시 문자열 생성.
4. 녹화 종료 후 조합 검증·등록 요청.
5. 등록 성공 시 사용자 조합 저장.[^hotkey-input][^settings-apply]

녹화 영역은 키보드 tab 이동의 기본 후보가 아님.
다시 클릭·Esc·first responder 상실·설정 창 비활성화 시 취소.
녹화 중 key equivalent도 처리하여 `⌘Q`·`⌘W`가 먼저 앱 명령으로 실행되지 않도록 소비.
녹화 외의 일반 키 입력을 전역으로 수집하는 방식은 아님.[^hotkey-input][^input-lifecycle]

표시 modifier 순서는 `⌃⌥⇧⌘`.
특수 키는 방향키·Space·Return·Keypad Enter·Tab·Home·End·Page Up·Page Down·F1–F12 표 사용.
그 외는 `charactersIgnoringModifiers`의 첫 Unicode scalar가 제어 문자가 아니고 U+F700 미만일 때 전체 문자열을 대문자로 사용.
표현할 수 없는 키는 녹화 종료 후 거부 안내.
표시 glyph는 녹화 시 저장하며 이후 키보드 배열 변경 시 다시 계산하지 않음.[^hotkey-input]

### 조합 거부 순서

| 순서 | 조건 | 거부 이유 |
|---|---|---|
| 1 | Esc·Delete·Forward Delete | forbiddenKey |
| 2 | Command·Control·Option이 하나도 없음 | missingPrimaryModifier |
| 3 | Option만 또는 Option+Shift만 | unreliableModifiers |
| 4 | Control+Option 포함, Command 없음 | reservedBySystem |
| 5 | 정확히 Option+Command와 D | reservedBySystem |

모든 조건을 통과한 조합만 등록 시도.
Control+Option+Command는 위 예약 조합 조건에 걸리지 않음.
기본 조합 복원은 저장 사전 nil 요청으로 처리하며 기본 조합 등록 성공 후 키 제거.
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

## 마우스 휠 반전

실제 활성 조건은 설정 true이고 `DOCK_SCROLL_REVERSER`가 문자열 `"0"`이 아닌 경우.
설정 해제 또는 권한 상실에 따른 런타임 중단 시 모니터 중지·제거.
다시 켜면 새 모니터와 복구 정책 생성.[^scroll-input][^input-lifecycle]

전용 userInteractive 스레드에서 scrollWheel만 대상으로 CGEventTap 생성.
위치는 cgSessionEventTap·headInsertEventTap, 옵션은 입력 변경 가능한 defaultTap.
해당 스레드의 commonModes run loop에 연결.
연속 여부는 `scrollWheelEventIsContinuous != 0`으로 해석.[^scroll-input]

| 입력 | 처리 |
|---|---|
| 연속 스크롤 | 원본 그대로 전달 |
| 불연속 스크롤 | 아래 여섯 필드의 부호 반전 |
| 정수 Int64.min | 오버플로 방지를 위해 Int64.max로 변경 |
| 다른 이벤트 종류 | 원본 그대로 전달 |

정수 필드는 DeltaAxis1·2와 PointDeltaAxis1·2.
Double 필드는 FixedPtDeltaAxis1·2.
세 번째 축이나 이벤트의 다른 속성은 변경하지 않음.
물리 장치 종류를 조회하지 않으므로 연속 이벤트를 보내는 일반 마우스도 반전 대상에서 제외.[^scroll-input]

탭 생성 실패는 `scroll-tap-create-failed` 오류 로그 후 스레드 종료.
시스템의 timeout·userInput 비활성화 이벤트는 복구 정책에 전달.
최근 60초 안에서 최대 3회 재활성화, 네 번째는 fused로 고정.
정확히 60초 전 기록은 아직 구간 안이며 60초를 초과한 기록만 제거.
fused 후에는 시간이 지나도 자동 복구하지 않으며 설정을 껐다 켜 재생성 필요.[^scroll-input]

탭 실패는 설정 Bool을 자동으로 끄지 않고 별도 사용자 경고 창을 보장하지 않음.
stop은 run loop에 탭 비활성화·무효화·중지를 예약하고 최대 1초 종료 대기.
`DOCK_SCROLL_REVERSER_TRACE=1`일 때 최초 10개 스크롤의 연속 여부와 첫 축 delta 출력.
일반 실행에서는 해당 trace 비활성화.[^scroll-input]

## 프로세스 환경

`MacOSDockCCV2App.init()`에서 `ProcessEnvironmentScrub.apply()` 실행.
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

최초 자동 안내는 AX 허용 후 작업표시줄 런타임 시작 끝에서 판정.
설정의 안내 다시 열기는 자동 판정을 거치지 않고 showWelcomeWindow를 직접 호출.
hasSeenWelcome을 지우지 않으며 시스템 Dock이 이미 숨김이어도 표시.
안내 창이 이미 있으면 새 창 생성 없이 기존 창 활성화.[^input-lifecycle]

| 조건, 위에서부터 우선 | 결과 |
|---|---|
| hasSeenWelcome=true | 표시하지 않고 이미 확인한 상태 유지 |
| Dock 환경설정 쓰기 불가 | 표시하지 않고 hasSeenWelcome=true |
| Dock 현재 상태 읽기 불가 | 표시하지 않고 표식 변경 없음 |
| Dock 자동 숨김 켜짐 | 표시하지 않고 hasSeenWelcome=true |
| Dock 자동 숨김 꺼짐 | 안내 표시 |

비동기 Dock 조회가 끝난 뒤 hasSeenWelcome을 다시 읽어 늦은 안내 표시 방지.
읽기 불가를 자동 숨김 꺼짐으로 취급하지 않음.[^welcome-input][^input-lifecycle]

### 선택과 적용

추천 기본 선택은 hidesDock·usesScaleMinimizeEffect·minimizesIntoAppIcon 모두 true.
각 항목은 독립적으로 해제 가능.
세 항목이 모두 false이면 적용 버튼 비활성화.[^welcome-input]

| 선택 | NativeDockRecommendations |
|---|---|
| hidesDock=true | autoHideDelay=999.0 |
| hidesDock=false | autoHideDelay=nil, autohide 관련 키에 쓰기 없음 |
| usesScaleMinimizeEffect | minimizeEffectScale에 그대로 전달 |
| minimizesIntoAppIcon | minimizeIntoAppIcon에 그대로 전달 |

적용 요청 시 hasSeenWelcome=true를 먼저 저장하고 안내 닫기.
빈 선택은 시스템 쓰기·Dock 재시작 없이 종료.
나머지는 공통 SettingsCoordinator의 Dock 적용 경로 사용.
실패하면 오류 안내를 표시하되 hasSeenWelcome은 true 유지.
나중에 하기와 사용자의 창 닫기도 true 기록.
권한 복구 등 프로그램에 의한 창 닫기는 사용자의 확인으로 기록하지 않음.[^welcome-input][^input-lifecycle]

시스템 키·명령 순서·부분 실패 후 재조회는 [설정과 메뉴 막대](/docs/system/settings.md) 참조.

## 테스트가 확인하는 계약

| 테스트 | 범위 |
|---|---|
| GlobalHotKeyMonitorTests | 설치·등록·해제 순서, exclusive, 실패 캐시, 반복 누름, 이전 세대 폐기, 정상 복구 등록 |
| HotKeyShortcutValidationTests | 기본·일반 조합 허용, 금지 키·modifier·예약 조합 거부 |
| HotKeyGlyphsTests | modifier 순서·특수 키·대문자·표현 불가 입력 |
| ScrollReverserDecisionTests | 설정과 kill switch, 연속 여부, 여섯 delta, Int64.min |
| ProcessEnvironmentScrubTests | 키 선택·유지 대상·빈 환경·실제 unsetenv |
| WelcomeGuideDecisionTests | 표시 우선순위·읽기 실패·각 선택의 독립적인 명령 매핑 |

테스트는 주입 backend와 순수 판단의 계약 확인.[^input-tests]
실제 Carbon 충돌·장치별 이벤트·OS 탭 생성·Dock 변경 성공은 별도 실행 확인 대상.

[^hotkey-monitor]: [GlobalHotKeyMonitor](/App/Composition/GlobalHotKeyMonitor.swift).
[^hotkey-input]: [HotKeyShortcutValidation](/App/Composition/HotKeyShortcutValidation.swift), [HotKeyGlyphs](/App/Composition/HotKeyGlyphs.swift), [HotKeyRecorderView](/App/Scenes/HotKeyRecorderView.swift).
[^settings-apply]: [SettingsCoordinator](/App/Composition/SettingsCoordinator.swift), [AppSettingsStore](/App/Composition/AppSettingsStore.swift).
[^scroll-input]: [ScrollReverserMonitor](/Platform/CoreGraphics/ScrollReverserMonitor.swift), [ScrollReverserDecision](/Platform/CoreGraphics/ScrollReverserDecision.swift), [FullscreenIntentDecision](/Platform/CoreGraphics/FullscreenIntentDecision.swift).
[^process-environment]: [ProcessEnvironmentScrub](/Core/Support/ProcessEnvironmentScrub.swift), [DebugSwitch](/Core/Support/DebugSwitch.swift), [MacOSDockCCV2App](/App/Entry/MacOSDockCCV2App.swift).
[^welcome-input]: [WelcomeGuideDecision](/Core/Support/WelcomeGuideDecision.swift), [WelcomeGuideSelection](/Core/Support/WelcomeGuideSelection.swift), [WelcomeGuideView](/App/Scenes/WelcomeGuideView.swift).
[^input-lifecycle]: [AppDelegate](/App/Entry/AppDelegate.swift), [SettingsWindowController](/App/Entry/SettingsWindowController.swift).
[^input-tests]: [GlobalHotKeyMonitorTests](/Tests/Unit/GlobalHotKeyMonitorTests.swift), [HotKeyShortcutValidationTests](/Tests/Unit/HotKeyShortcutValidationTests.swift), [HotKeyGlyphsTests](/Tests/Unit/HotKeyGlyphsTests.swift), [ScrollReverserDecisionTests](/Tests/Unit/ScrollReverserDecisionTests.swift), [ProcessEnvironmentScrubTests](/Tests/Unit/ProcessEnvironmentScrubTests.swift), [WelcomeGuideDecisionTests](/Tests/Unit/WelcomeGuideDecisionTests.swift).
