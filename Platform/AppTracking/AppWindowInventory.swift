import AppKit
import CoreGraphics
import Foundation

struct AppEntry {
    let pid: pid_t
    let bundleIdentifier: String?
    let appName: String
    let activationPolicy: NSApplication.ActivationPolicy
    let executablePath: String?
    var windowsByID: [CGWindowID: WindowEntry]
    var windowOrder: [CGWindowID]
    var isHidden: Bool
    /// 이전 대조에서 CG 목록에만 남은 배경 탭 ID 집합.
    /// 다른 Space의 실제 창은 좌석이 유지되므로 제외. 매 회차 재구성하며 영속화하지 않음.
    /// 최소화 순간 모든 탭이 AX에 나타날 수 있어 Pass B는 이전 회차의 집합을 사용.
    var shadowTabCgIDs: Set<CGWindowID> = []
    /// 앱 창이 마지막으로 속한 화면 UUID. 창이 없는 실행 앱 카드의 화면 배치에 사용.
    /// 카드를 다른 화면으로 옮겨도 갱신하며 세션 동안만 유지. nil이면 주 화면에 배치.
    var lastWindowDisplayUUID: String? = nil
}

/// 물리 창 하나를 나타내는 좌석. 배경 탭은 별도 좌석을 만들지 않음.
/// cgWindowID는 현재 활성 탭과 동작 대상을 가리키며 탭 전환에 따라 변경.
/// token은 생성 후 고정하여 탭 전환·최소화 중 카드의 정체성 유지.
struct WindowEntry {
    var cgWindowID: CGWindowID  // 현재 활성 탭의 동작 대상. 탭 전환 시 교체.
    let token: String  // 물리 좌석의 고정 정체성. cgID 재사용과 무관.
    var title: String
    var bounds: CGRect?
    var isMinimized: Bool
    var isFocused: Bool
    /// 최소화·숨김 좌석이 AX에서 연속 누락되기 시작한 시각.
    /// PhantomSeatDecision의 유예 조건에만 사용하며 AX에 다시 나타나면 초기화.
    var minAbsentSince: Date? = nil
    /// 연속 AX 누락 구간의 진단 ID. minAbsentSince와 함께 설정·해제.
    /// 좌석 서명·탭 병합·유령 좌석 판단에는 사용하지 않음.
    var absenceEpisodeID: UUID? = nil
    /// 좌석이 AX에서 min=false로 관측된 이력. 좌석이 이어질 때 계승.
    /// 최소화 시 AX에서 사라지는 Safari 계열 실제 창을 유령 좌석으로 잘못 제거하지 않도록 보호.
    var everSeenVisible: Bool = false
    /// 이 좌석의 활성 탭이었던 ID와 소유자가 하나인 병합 탭의 이력.
    /// Pass B에서 좌표나 최소화 값보다 먼저 사용하여 이동 후 낡은 AX 좌표와 최소화 지연에 대응.
    /// ID 재사용 오인 방지를 위해 파괴 시 전역 제거하고 매 회차 CG 목록과 교집합만 유지. 분리된 탭은 제외.
    var formerCgIDs: Set<CGWindowID> = []
    /// 좌석이 속한 화면 UUID. 보이는 좌석의 AX·CG 좌표와 화면 구성 변경으로만 갱신.
    /// 최소화·⌘H 중에는 마지막 화면 유지. 좌석 서명에는 UUID만 포함하고 좌표는 제외.
    var displayUUID: String? = nil
    /// 화면 간 이동 후 낡은 AX·CG 조회가 대상 화면을 되돌리지 못하도록 적용하는 유지 기한.
    /// .distantFuture는 AX에서 실제 보이는 창으로 다시 관측될 때까지 화면 배치를 고정.
    var displayUUIDHoldUntil: Date? = nil
    /// 파괴 알림 없이 숨겨진 창의 누락 확인 상태.
    var absentProbe: AbsentSeatProbeState? = nil
    var createdAt = Date()
}

/// 추적 중인 앱과 물리 창 자리를 작업표시줄에 게시할 창 목록으로 변환.
enum AppWindowInventory {
    static func snapshot(apps: [pid_t: AppEntry], appOrder: [pid_t], frontmostPID: pid_t?) -> DockSnapshot {
        var windows: [WindowID: WindowRecord] = [:]
        var orderedWindowIDs: [WindowID] = []
        let processes = appOrder.compactMap { pid -> AppFallbackChipDecision.Process? in
            guard let app = apps[pid] else { return nil }
            return .init(
                pid: pid,
                bundleID: app.bundleIdentifier,
                appName: app.appName,
                hasSeats: !app.windowOrder.isEmpty,
                isFrontmost: pid == frontmostPID
            )
        }
        let fallbacks = AppFallbackChipDecision.fallbacks(for: processes)
        let fallbackIDByPID = Dictionary(
            uniqueKeysWithValues: fallbacks.lazy.map { ($0.pid, WindowID(rawValue: $0.windowID)) }
        )

        for pid in appOrder {
            guard let app = apps[pid] else { continue }
            let appID = AppID(rawValue: app.bundleIdentifier ?? app.appName)
            let appIsFrontmost = pid == frontmostPID

            if app.windowOrder.isEmpty {
                guard let id = fallbackIDByPID[pid] else { continue }
                windows[id] = WindowRecord(
                    id: id,
                    appID: appID,
                    pid: pid,
                    bundleIdentifier: app.bundleIdentifier,
                    title: app.appName,
                    bounds: nil,
                    status: app.isHidden ? .hidden : .inactive,
                    isOnDesktop: appIsFrontmost,
                    groupID: id.rawValue,  // 창 없는 실행 카드는 독립 그룹 유지.
                    displayUUID: app.lastWindowDisplayUUID
                )
                orderedWindowIDs.append(id)
            } else {
                // 물리 좌석 하나당 카드 하나 생성. token은 카드 정체성, 현재 cgID는 동작 대상.
                // 가시 상태는 좌석의 최소화·숨김 정보를 사용하여 이전 활성 탭의 낡은 상태 배제.
                for cgID in app.windowOrder {
                    guard let seat = app.windowsByID[cgID] else { continue }
                    let id = WindowID(rawValue: "cgw-\(cgID)")
                    windows[id] = WindowRecord(
                        id: id,
                        appID: appID,
                        pid: pid,
                        bundleIdentifier: app.bundleIdentifier,
                        title: seat.title,
                        bounds: seat.bounds,
                        status: windowStatus(for: seat, appIsHidden: app.isHidden, appIsFrontmost: appIsFrontmost),
                        cgWindowID: cgID,
                        isOnDesktop: !seat.isMinimized && !app.isHidden,
                        groupID: seat.token,
                        displayUUID: seat.displayUUID
                    )
                    orderedWindowIDs.append(id)
                }
            }
        }

        return DockSnapshot(windows: windows, orderedWindowIDs: orderedWindowIDs)
    }

    /// 숨김·최소화·전면 초점 순으로 창 표시 상태 결정.
    private static func windowStatus(for seat: WindowEntry, appIsHidden: Bool, appIsFrontmost: Bool) -> WindowStatus {
        if appIsHidden { return .hidden }
        if seat.isMinimized { return .minimized }
        if seat.isFocused && appIsFrontmost { return .active }
        return .inactive
    }
}
