import CoreGraphics
import Foundation

enum UserIntentAction: String, Hashable, Sendable {
    case toggle
    case activate
    case minimize
    case hide
    case close
    case quit
    case newWindow
}

/// 작업표시줄의 입력 의도와 대상 창을 함께 보관.
enum UserIntent: Hashable, Sendable {
    case toggle(WindowID)
    case activate(WindowID)
    case minimize(WindowID)
    case hide(WindowID)
    case close(WindowID)
    case quit(WindowID)
    case newWindow(WindowID)

    var windowID: WindowID {
        switch self {
        case let .toggle(id), let .activate(id), let .minimize(id), let .hide(id), let .close(id), let .quit(id),
            let .newWindow(id):
            return id
        }
    }

    var action: UserIntentAction {
        switch self {
        case .toggle:
            return .toggle
        case .activate:
            return .activate
        case .minimize:
            return .minimize
        case .hide:
            return .hide
        case .close:
            return .close
        case .quit:
            return .quit
        case .newWindow:
            return .newWindow
        }
    }
}

/// 창 상태와 현재 전면 앱을 기준으로 클릭을 플랫폼 요청으로 변환.
enum LifecycleActionPlanner {
    enum Plan {
        case ready(PlatformActionRequest)
        case verifyFrontmost(WindowRecord)

        func resolved(isFrontmost: Bool) -> PlatformActionRequest {
            switch self {
            case .ready(let request): return request
            case .verifyFrontmost(let record):
                return PlatformActionRequest(kind: isFrontmost ? .minimizeWindow : .activateWindow, windowID: record.id)
            }
        }
    }

    /// 비활성화하면 다른 창의 활성화 진행 여부를 검사하지 않음.
    private static let staleActiveGuardEnabled =
        DebugSwitch.staleActiveGuard.isEnabled(in: ProcessInfo.processInfo.environment)

    /// 명시적 동작은 그대로 전달하고 토글만 현재 상태로 해석.
    static func plan(
        intent: UserIntent,
        snapshot: DockSnapshot,
        optimisticStates: [String: OptimisticWindowState] = [:]
    ) -> Plan {
        switch intent {
        case let .toggle(id):
            // 스냅샷에 없는 창을 누르면 우선 활성화 시도.
            guard let record = snapshot.windows[id] else {
                return .ready(PlatformActionRequest(kind: .activateWindow, windowID: id))
            }
            // 스냅샷 갱신 전 연속 클릭도 번갈아 처리하도록 직전 동작의 예측 상태 우선.
            let optimistic = optimisticStates[id.rawValue]
            let status = optimistic?.status ?? record.status
            if record.id.rawValue.hasPrefix("app-") {
                return .ready(PlatformActionRequest(kind: .activateWindow, windowID: id))
            }
            // 앱·포커스 창·가림 여부를 클릭 시점에 확인하지 못하면 먼저 앞으로 올림.
            if status == .active {
                // 같은 앱의 다른 창으로 포커스를 옮기는 중이면 오래된 활성 상태로 최소화하지 않음.
                if Self.staleActiveGuardEnabled,
                    OptimisticWindowState.siblingActivationInFlight(
                        windowID: id.rawValue,
                        optimisticStates: optimisticStates,
                        snapshot: snapshot
                    )
                {
                    return .ready(PlatformActionRequest(kind: .activateWindow, windowID: id))
                }
                return .verifyFrontmost(record)
            }
            return .ready(PlatformActionRequest(kind: .activateWindow, windowID: id))
        case let .activate(id):
            return .ready(PlatformActionRequest(kind: .activateWindow, windowID: id))
        case let .minimize(id):
            return .ready(PlatformActionRequest(kind: .minimizeWindow, windowID: id))
        case let .hide(id):
            return .ready(PlatformActionRequest(kind: .hideApp, windowID: id))
        case let .close(id):
            return .ready(PlatformActionRequest(kind: .closeWindow, windowID: id))
        case let .quit(id):
            return .ready(PlatformActionRequest(kind: .quitApp, windowID: id))
        case let .newWindow(id):
            return .ready(PlatformActionRequest(kind: .newWindow, windowID: id))
        }
    }

    /// 현재 CG 프레임 앞에 겹치는 창이 있거나 포커스·화면 정보를 확인할 수 없으면 최소화하지 않음.
    static func isFocusedAndUncovered(
        _ record: WindowRecord,
        focusedWindowID: CGWindowID?,
        windows: [[String: Any]],
        excludingPID: pid_t
    ) -> Bool {
        guard let targetID = record.cgWindowID, targetID != 0, focusedWindowID == targetID,
            let targetIndex = windows.firstIndex(where: {
                ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == targetID
                    && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == record.pid
            }),
            let targetBounds = windows[targetIndex][kCGWindowBounds as String] as? [String: Any],
            let targetFrame = CGRect(dictionaryRepresentation: targetBounds as CFDictionary),
            !targetFrame.isEmpty, !targetFrame.isInfinite,
            let targetAlpha = windows[targetIndex][kCGWindowAlpha as String] as? NSNumber,
            targetAlpha.doubleValue > 0
        else { return false }

        // CG 목록은 맨 앞 창부터 정렬되므로 작업표시줄 자체를 제외하고 대상 앞의 창만 검사.
        for window in windows[..<targetIndex] {
            guard let ownerPID = window[kCGWindowOwnerPID as String] as? NSNumber else { return false }
            if ownerPID.int32Value == excludingPID { continue }
            guard let layer = window[kCGWindowLayer as String] as? NSNumber,
                let alpha = window[kCGWindowAlpha as String] as? NSNumber
            else { return false }
            if layer.intValue < 0 || alpha.doubleValue == 0 { continue }
            guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), !frame.isInfinite
            else { return false }
            let overlap = targetFrame.intersection(frame)
            if !overlap.isNull && !overlap.isEmpty { return false }
        }
        return true
    }
}
