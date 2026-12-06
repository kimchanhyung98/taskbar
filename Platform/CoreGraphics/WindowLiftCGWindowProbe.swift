import CoreGraphics
import Foundation

struct WindowLiftCGCandidate: Equatable {
    let key: WindowLiftAvoidance.WindowKey
    let quartzFrame: CGRect
}

struct WindowLiftCGScanResult {
    /// 화면 순서대로 묶은 후보 목록. 각 화면 안에서는 앞쪽 창부터 정렬.
    let candidatesByScreenIndex: [[WindowLiftCGCandidate]]
    let onScreenFrames: [WindowLiftAvoidance.WindowKey: CGRect]
    let liveWindowKeys: Set<WindowLiftAvoidance.WindowKey>?
}

enum WindowLiftCGWindowProbe {
    static func frontmostLargeWindow(
        on screenCGFrame: CGRect,
        excludingPID selfPID: pid_t
    ) -> WindowLiftCGCandidate? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        else {
            return nil
        }
        return frontmostLargeWindow(in: list, on: screenCGFrame, excludingPID: selfPID)
    }

    /// 화면에 보이는 창은 한 번 조회하고, 세션 정리에 필요한 경우에만 전체 창 목록도 수집.
    static func capture(
        on contexts: [WindowLiftAvoidanceContext],
        excludingPID selfPID: pid_t,
        includeLiveWindowKeys: Bool,
        modes: WindowLiftAvoidance.Modes,
        trackedKeys: Set<WindowLiftAvoidance.WindowKey>
    ) -> WindowLiftCGScanResult {
        let onScreenList =
            CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]] ?? []

        var onScreenFrames: [WindowLiftAvoidance.WindowKey: CGRect] = [:]
        for info in onScreenList {
            guard let key = windowKey(in: info),
                let bounds = windowBounds(in: info)
            else { continue }
            onScreenFrames[key] = bounds
        }

        let liveWindowKeys: Set<WindowLiftAvoidance.WindowKey>?
        if includeLiveWindowKeys,
            let fullList = CGWindowListCopyWindowInfo(
                [.optionAll, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        {
            liveWindowKeys = Set(fullList.compactMap(windowKey(in:)))
        } else {
            liveWindowKeys = nil
        }

        // 같은 CG 목록에서 화면별 조정 후보를 추출. 전체 화면 감지용 함수는 화면 너비 70% 기준을 별도로 사용.
        let candidates = contexts.map { context in
            liftCandidates(
                in: onScreenList,
                context: context,
                excludingPID: selfPID,
                modes: modes,
                trackedKeys: trackedKeys
            )
        }
        return WindowLiftCGScanResult(
            candidatesByScreenIndex: candidates,
            onScreenFrames: onScreenFrames,
            liveWindowKeys: liveWindowKeys
        )
    }

    /// 다른 Space·최소화 창도 포함해 생존 키 확인. 조회 실패와 빈 목록을 구분.
    static func liveWindowKeys() -> Set<WindowLiftAvoidance.WindowKey>? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionAll, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        else {
            return nil
        }
        return Set(list.compactMap(windowKey(in:)))
    }

    /// 추적 중인 창 ID만 한 번에 조회. 창 순서와 관계없이 PID까지 일치하는 프레임만 반영.
    static func frames(
        for keys: Set<WindowLiftAvoidance.WindowKey>,
        readDescriptions: (CFArray) -> [[String: Any]]? = {
            CGWindowListCreateDescriptionFromArray($0) as? [[String: Any]]
        }
    ) -> [WindowLiftAvoidance.WindowKey: CGRect] {
        let ids = Set(keys.map(\.cgWindowID)).filter { $0 != kCGNullWindowID }
        guard !ids.isEmpty else { return [:] }

        // CGWindowID 배열은 NSNumber가 아닌 포인터 크기의 정수 값 사용. 객체 retain/release 콜백 제외.
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let windowIDs = CFArrayCreate(nil, &values, values.count, nil),
            let list = readDescriptions(windowIDs)
        else { return [:] }

        var frames: [WindowLiftAvoidance.WindowKey: CGRect] = [:]
        for info in list {
            // 일괄 조회에는 숨김·최소화 창도 포함되므로 기존 화면 표시 범위 유지.
            guard info[kCGWindowIsOnscreen as String] as? Bool == true,
                let key = windowKey(in: info), keys.contains(key),
                let bounds = windowBounds(in: info)
            else { continue }
            frames[key] = bounds
        }
        return frames
    }

    static func frame(for key: WindowLiftAvoidance.WindowKey) -> CGRect? {
        frames(for: [key])[key]
    }

    private static func frontmostLargeWindow(
        in list: [[String: Any]],
        on screenCGFrame: CGRect,
        excludingPID selfPID: pid_t
    ) -> WindowLiftCGCandidate? {
        for info in list {
            guard number(in: info, key: kCGWindowLayer)?.intValue == 0,
                let key = windowKey(in: info),
                key.pid != selfPID,
                let bounds = windowBounds(in: info),
                bounds.intersects(screenCGFrame),
                bounds.width > screenCGFrame.width * 0.7,
                bounds.width >= 80,
                bounds.height >= 40,
                (number(in: info, key: kCGWindowAlpha)?.doubleValue ?? 1) > 0
            else {
                continue
            }
            return WindowLiftCGCandidate(key: key, quartzFrame: bounds)
        }
        return nil
    }

    /// 일반 창까지 허용할 때는 같은 화면의 뒤쪽 후보를 남겨 활성 앱·창 역할을 이후 단계에서 검증.
    private static func liftCandidates(
        in list: [[String: Any]],
        context: WindowLiftAvoidanceContext,
        excludingPID selfPID: pid_t,
        modes: WindowLiftAvoidance.Modes,
        trackedKeys: Set<WindowLiftAvoidance.WindowKey>
    ) -> [WindowLiftCGCandidate] {
        var candidates: [WindowLiftCGCandidate] = []
        for info in list {
            guard number(in: info, key: kCGWindowLayer)?.intValue == 0,
                let key = windowKey(in: info),
                key.pid != selfPID,
                let bounds = windowBounds(in: info),
                bounds.intersects(context.screenCGFrame),
                modes.general || (bounds.width >= 80 && bounds.height >= 40),
                (number(in: info, key: kCGWindowAlpha)?.doubleValue ?? 1) > 0,
                WindowLiftAvoidance.isLiftCandidate(
                    quartzFrame: bounds,
                    isTracked: trackedKeys.contains(key),
                    context: context,
                    modes: modes
                )
            else {
                continue
            }
            candidates.append(WindowLiftCGCandidate(key: key, quartzFrame: bounds))
            if !modes.general { break }
        }
        return candidates
    }

    private static func windowKey(in info: [String: Any]) -> WindowLiftAvoidance.WindowKey? {
        guard let pid = number(in: info, key: kCGWindowOwnerPID)?.int32Value,
            let windowID = number(in: info, key: kCGWindowNumber)?.uint32Value,
            windowID != 0
        else {
            return nil
        }
        return WindowLiftAvoidance.WindowKey(pid: pid, cgWindowID: windowID)
    }

    private static func windowBounds(in info: [String: Any]) -> CGRect? {
        guard let dictionary = info[kCGWindowBounds as String] as? [String: Any] else {
            return nil
        }
        return CGRect(dictionaryRepresentation: dictionary as CFDictionary)
    }

    private static func number(in info: [String: Any], key: CFString) -> NSNumber? {
        info[key as String] as? NSNumber
    }
}
