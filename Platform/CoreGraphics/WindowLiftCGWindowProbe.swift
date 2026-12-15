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
    /// 생존을 확인한 후보 중 아직 있는 창. 확인 후보가 없거나 조회에 실패하면 nil.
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

    /// 화면에 보이는 창은 한 번 조회하고, 세션 정리에 필요한 경우에만 `liveWindowCandidates`의 생존 여부도 확인.
    static func capture(
        on contexts: [WindowLiftAvoidanceContext],
        excludingPID selfPID: pid_t,
        liveWindowCandidates: Set<WindowLiftAvoidance.WindowKey>,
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

        // 관리 중이거나 조정을 보류한 창이 없으면 정리할 대상이 없으므로 생존 조회 생략.
        let liveWindowKeys = liveWindowCandidates.isEmpty ? nil : liveWindowKeys(among: liveWindowCandidates)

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

    /// 지정한 창 ID만 조회해 생존 키 확인. 다른 Space·최소화·숨김 창도 포함하고 PID가 다른 같은 ID는 제외.
    /// 조회 실패는 nil, 대상 창이 모두 닫힌 경우는 빈 집합으로 구분.
    static func liveWindowKeys(
        among keys: Set<WindowLiftAvoidance.WindowKey>,
        readDescriptions: (CFArray) -> [[String: Any]]? = {
            CGWindowListCreateDescriptionFromArray($0) as? [[String: Any]]
        }
    ) -> Set<WindowLiftAvoidance.WindowKey>? {
        let ids = Set(keys.map(\.cgWindowID)).filter { $0 != kCGNullWindowID }
        // 창 번호가 없는 키는 CG 목록에 나타날 수 없으므로 조회 없이 닫힌 창으로 판정.
        guard !ids.isEmpty else { return [] }
        guard let list = descriptions(of: ids, readDescriptions: readDescriptions) else { return nil }
        return Set(list.compactMap(windowKey(in:))).intersection(keys)
    }

    /// 추적 중인 창 ID만 한 번에 조회. 창 순서와 관계없이 PID까지 일치하는 프레임만 반영.
    static func frames(
        for keys: Set<WindowLiftAvoidance.WindowKey>,
        readDescriptions: (CFArray) -> [[String: Any]]? = {
            CGWindowListCreateDescriptionFromArray($0) as? [[String: Any]]
        }
    ) -> [WindowLiftAvoidance.WindowKey: CGRect] {
        let ids = Set(keys.map(\.cgWindowID)).filter { $0 != kCGNullWindowID }
        guard !ids.isEmpty,
            let list = descriptions(of: ids, readDescriptions: readDescriptions)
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

    /// CGWindowID 배열은 NSNumber가 아닌 포인터 크기의 정수 값 사용. 객체 retain/release 콜백 제외.
    private static func descriptions(
        of ids: Set<CGWindowID>,
        readDescriptions: (CFArray) -> [[String: Any]]?
    ) -> [[String: Any]]? {
        var values = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let windowIDs = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
        return readDescriptions(windowIDs)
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
