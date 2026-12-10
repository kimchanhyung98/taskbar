import Foundation

/// 앱과 로컬 진단 도구가 공유하는 환경 변수 목록.
enum DebugSwitch: String, CaseIterable, Sendable {
    enum Kind: Sendable { case killSwitch, trace, value }

    // MARK: - 기능별 동작 스위치

    /// 창 목록 진단 로그와 별도로 개인정보를 제외한 문제 이력을 로컬에 기록.
    case issueLog = "DOCK_ISSUE_LOG"
    /// AX 이벤트를 백그라운드에서 제한 시간 내 일괄 조회. 0이면 메인 스레드의 동기 조회 사용.
    case eventAxAsync = "DOCK_EVENT_AX_ASYNC"
    /// 주기적 확인에서 변경 없는 PID 건너뛰기.
    case reconcileSkip = "DOCK_RECONCILE_SKIP"
    /// 추적 대상에 없는 앱을 검사할 조건 적용.
    case scanGate = "DOCK_SCAN_GATE"
    /// 이벤트로 갱신한 전면 PID 캐시 사용.
    case frontmostCache = "DOCK_FRONTMOST_CACHE"
    /// 이벤트 처리 시 CG 창 목록 재사용.
    case cgSnapshotReuse = "DOCK_CG_SNAPSHOT_REUSE"
    /// AX 요소 캐시 사용.
    case axElementCache = "DOCK_AX_ELEMENT_CACHE"
    /// 창 제거 알림이 누락된 경우 목록에서 사라진 창의 자리를 해제.
    case absentSeatRelease = "DOCK_ABSENT_SEAT_RELEASE"
    /// SkyLight로 창 활성화.
    case skylightFocus = "DOCK_SKYLIGHT_FOCUS"
    /// 캐시된 AX 창 핸들 사용.
    case fastWindowHandle = "DOCK_FAST_WINDOW_HANDLE"
    /// 표시 중인 실행 앱의 Dock 배지만 선별 조회.
    case badgeTargeted = "DOCK_BADGE_TARGETED"
    /// 표시 대상이 없거나 바가 숨겨지면 배지 조회 중단.
    case badgePause = "DOCK_BADGE_PAUSE"
    /// 최소화 전환 중 후속 동작 대기.
    case minimizeSettleGate = "DOCK_MINIMIZE_SETTLE_GATE"
    /// 최소화 후 전면 창 인계에 유예 시간 적용.
    case handoffActiveGrace = "DOCK_HANDOFF_ACTIVE_GRACE"
    /// 최소화 후 포커스를 받을 창의 상태 예측.
    case handoffActivePrediction = "DOCK_HANDOFF_ACTIVE_PREDICTION"
    /// 창 동작 계획 시 오래된 활성 상태 확인.
    case staleActiveGuard = "DOCK_STALE_ACTIVE_GUARD"
    /// 세션 이벤트 탭으로 Space 전환 의도 감지.
    case spaceIntent = "DOCK_SPACE_INTENT"
    /// 전체 화면 전환 전에 작업표시줄 숨김.
    case fullscreenIntent = "DOCK_FULLSCREEN_INTENT"
    /// SkyLight의 Space 유형으로 전체 화면 확인.
    case fullscreenSlsVerdict = "DOCK_FULLSCREEN_SLS_VERDICT"
    /// 화면을 덮는 창이 사라지면 바의 표시 여부 재평가.
    case overlayWindowWatch = "DOCK_OVERLAY_WINDOW_WATCH"
    /// 모든 Space에서 보여야 하는 패널의 소속 복구.
    case spaceMembershipRepair = "DOCK_SPACE_MEMBERSHIP_REPAIR"
    /// Space 전환 중 패널 유지를 위해 별도 Space 사용.
    case overlaySpace = "DOCK_OVERLAY_SPACE"
    /// 최대화 창과 작업표시줄의 겹침 방지.
    case windowLift = "DOCK_WINDOW_LIFT"
    /// 창 크기 조정에 애니메이션 적용.
    case windowLiftAnim = "DOCK_WINDOW_LIFT_ANIM"
    /// 아래쪽에 배치한 절반·사분할 타일도 창 겹침 회피에 포함. 0이면 최대화 창에만 적용.
    case windowLiftTiles = "DOCK_WINDOW_LIFT_TILES"
    /// 메뉴를 열면 호버 감시 중단.
    case menuHoverSuspend = "DOCK_MENU_HOVER_SUSPEND"
    /// 호버 감시 비용 절감.
    case hoverMonitorLean = "DOCK_HOVER_MONITOR_LEAN"
    /// 포인터가 작업표시줄에 들어오면 이전 창의 커서를 화살표로 복원.
    case barArrowCursor = "DOCK_BAR_ARROW_CURSOR"
    /// 버튼을 누르는 순간 피드백 표시.
    case chipPressDown = "DOCK_CHIP_PRESS_DOWN"
    /// 빠르게 바뀌는 창 제목의 표시 지연.
    case titleSettle = "DOCK_TITLE_SETTLE"
    /// Finder에 창이 없으면 재열기 이벤트 전송. 0이면 기본 폴더 열기.
    case finderReopenEvent = "DOCK_FINDER_REOPEN_EVENT"

    // MARK: - 진단 추적 스위치

    /// 창의 화면 귀속 기록.
    case displayTrace = "DOCK_DISPLAY_TRACE"
    /// 앱 실행 시점과 결과 기록.
    case launchTrace = "DOCK_LAUNCH_TRACE"
    /// 작업 클릭 추적.
    case chipProbe = "DOCK_CHIP_PROBE"
    /// 클릭 처리 단계별 지연 기록.
    case clickTrace = "DOCK_CLICK_TRACE"
    /// 호버 및 프레임 변화 기록.
    case hoverTrace = "DOCK_HOVER_TRACE"
    /// 화면 가장자리 호버 및 화면 이동 기록.
    case edgehoverTrace = "DOCK_EDGEHOVER_TRACE"
    /// 가로 스크롤 추적.
    case stripWheelTrace = "DOCK_STRIP_WHEEL_TRACE"
    /// 작업 폭과 패널 레이아웃 변화 기록.
    case labelProbe = "DOCK_LABEL_PROBE"
    /// Space 전환 의도 추적.
    case spaceIntentTrace = "DOCK_SPACE_INTENT_TRACE"
    /// 창 겹침 회피 추적.
    case windowLiftTrace = "DOCK_WINDOW_LIFT_TRACE"
    /// 창 최소화 실패 시 앱 숨기기.
    case minimizeAppFallback = "DOCK_MINIMIZE_APP_FALLBACK"
    /// 창 제거 알림이 없는 앱의 추적 동작 재현.
    case simulateNoDestroy = "DOCK_SIMULATE_NO_DESTROY"

    // MARK: - 값을 지정하는 환경 변수

    /// 주기적 AX 조회 제한 시간(ms). 0이면 기존 동기 조회.
    case reconcileAxTimeoutMs = "DOCK_RECONCILE_AX_TIMEOUT_MS"
    /// 초기 AX 조회 제한 시간(ms).
    /// 0이면 앱에서 제한 시간을 지정하지 않고 시스템 기본값 사용.
    case seedAxTimeoutMs = "DOCK_SEED_AX_TIMEOUT_MS"
    /// 1 또는 0으로 창 목록 진단 로그 설정 재정의.
    case inventoryLog = "DOCK_INVENTORY_LOG"
    /// 작업표시줄 패널의 NSWindow.Level 원시값.
    case panelLevel = "DOCK_PANEL_LEVEL"

    var kind: Kind {
        switch self {
        case .issueLog, .eventAxAsync, .reconcileSkip, .scanGate, .frontmostCache, .cgSnapshotReuse, .axElementCache,
            .absentSeatRelease, .skylightFocus, .fastWindowHandle, .badgeTargeted, .badgePause, .minimizeSettleGate,
            .handoffActiveGrace, .handoffActivePrediction, .staleActiveGuard, .spaceIntent, .fullscreenIntent,
            .fullscreenSlsVerdict, .overlayWindowWatch, .spaceMembershipRepair, .overlaySpace, .windowLift,
            .windowLiftAnim, .windowLiftTiles, .menuHoverSuspend, .hoverMonitorLean, .barArrowCursor, .chipPressDown,
            .titleSettle, .finderReopenEvent:
            return .killSwitch
        case .displayTrace, .launchTrace, .chipProbe, .clickTrace, .hoverTrace, .edgehoverTrace, .stripWheelTrace,
            .labelProbe, .spaceIntentTrace, .windowLiftTrace, .minimizeAppFallback, .simulateNoDestroy:
            return .trace
        case .reconcileAxTimeoutMs, .seedAxTimeoutMs, .inventoryLog, .panelLevel:
            return .value
        }
    }

    /// 설정하지 않은 환경 변수는 nil 반환.
    func value(in environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        environment[rawValue]
    }

    /// 기본 활성 스위치는 0으로 끄고 추적 스위치는 1로 활성화.
    func isEnabled(in environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        switch kind {
        case .killSwitch: return environment[rawValue] != "0"
        case .trace: return environment[rawValue] == "1"
        case .value:
            assertionFailure("\(rawValue) is a value switch; read it with value(in:)")
            return environment[rawValue] != nil
        }
    }
}
