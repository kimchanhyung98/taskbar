import AppKit
import ApplicationServices

/// Dock 타일의 AXURL로 앱을 식별하고 해당 AX 요소를 다음 배지 조회에 재사용.
struct DockItemCache: @unchecked Sendable {
    let dockPID: pid_t
    let elementsByBundleID: [String: AXUIElement]
}

struct DockBadgeWalkOutcome {
    let badges: [String: String]
    /// Dock 부재나 AX 읽기 실패이면 캐시 없이 반환해 기존 배지를 유지하고 다음 조회에서 다시 탐색.
    let cache: DockItemCache?
    /// 앱 경로별 번들 ID를 보관해 다음 전체 탐색에서 중복된 번들 접근 방지.
    let pathToBundleID: [String: String]
}

enum DockBadgeTargetedOutcome: Equatable {
    case ok([String: String])
    /// Dock 교체·AX 오류·타일 재식별 실패 시 이전 배지를 유지하고 트리 재탐색 요청.
    case cacheInvalid
}

protocol DockBadgeReading: Sendable {
    func readBadges() -> [String: String]
    func fullWalk(previousPathMap: [String: String], statusBundleIDs: Set<String>) -> DockBadgeWalkOutcome
    func targetedRead(
        cache: DockItemCache,
        bundleIDs: [String],
        previousBadges: [String: String]
    ) -> DockBadgeTargetedOutcome
}

struct DockBadgeReader: DockBadgeReading, Sendable {
    private let dockPIDProvider: @Sendable () -> pid_t?
    private let attributeReader: @Sendable (AXUIElement, CFString) -> (AXError, CFTypeRef?)

    init(
        dockPIDProvider: @escaping @Sendable () -> pid_t? = {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        },
        attributeReader: @escaping @Sendable (AXUIElement, CFString) -> (AXError, CFTypeRef?) = { element, attribute in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, attribute, &value)
            return (error, value)
        }
    ) {
        self.dockPIDProvider = dockPIDProvider
        self.attributeReader = attributeReader
    }

    /// Dock의 모든 앱 타일에서 표시 중인 배지 수집. AX 응답 대기를 위해 메인 스레드 밖에서 호출.
    func readBadges() -> [String: String] {
        guard let dockPID = dockPIDProvider() else { return [:] }

        let dockElement = AXUIElementCreateApplication(dockPID)
        _ = AXUIElementSetMessagingTimeout(dockElement, 0.25)

        var bundleIDByPath: [String: String] = [:]
        var result: [String: String] = [:]
        // Dock의 AX 목록별로 하위 앱 타일 탐색.
        for list in children(of: dockElement) ?? [] {
            for item in children(of: list) ?? [] {
                guard let badge = stringAttribute("AXStatusLabel", of: item),
                    !badge.isEmpty,
                    let url = urlAttribute(of: item),
                    let bundleID = bundleID(forAppURL: url, cache: &bundleIDByPath)
                else { continue }
                result[bundleID] = badge
            }
        }
        return result
    }

    /// 전체 타일의 위치를 다시 찾고 이번 표본에 포함된 앱에서만 배지 내용 조회.
    func fullWalk(previousPathMap: [String: String], statusBundleIDs: Set<String>) -> DockBadgeWalkOutcome {
        let unreadable = DockBadgeWalkOutcome(badges: [:], cache: nil, pathToBundleID: previousPathMap)
        guard let dockPID = dockPIDProvider() else { return unreadable }

        let dockElement = AXUIElementCreateApplication(dockPID)
        _ = AXUIElementSetMessagingTimeout(dockElement, 0.25)

        var pathMap = previousPathMap
        var badges: [String: String] = [:]
        var elements: [String: AXUIElement] = [:]
        guard let lists = children(of: dockElement) else { return unreadable }
        for list in lists {
            guard let items = children(of: list) else { return unreadable }
            for item in items {
                let url: URL
                switch urlRead(of: item) {
                case .value(let value): url = value
                case .absent: continue
                case .readError: return unreadable
                }
                guard let bid = bundleID(forAppURL: url, cache: &pathMap) else { continue }
                _ = AXUIElementSetMessagingTimeout(item, 0.25)
                elements[bid] = item
            }
        }
        for id in statusBundleIDs {
            guard let item = elements[id] else { continue }
            switch statusLabelRead(of: item) {
            case .value(let badge): badges[id] = badge
            case .absent: break
            case .readError: return unreadable
            }
        }
        return DockBadgeWalkOutcome(
            badges: badges,
            cache: DockItemCache(dockPID: dockPID, elementsByBundleID: elements),
            pathToBundleID: pathMap
        )
    }

    /// 값이 달라진 타일은 배지를 반영하기 전에 AXURL로 앱을 다시 식별.
    func targetedRead(
        cache: DockItemCache,
        bundleIDs: [String],
        previousBadges: [String: String]
    ) -> DockBadgeTargetedOutcome {
        guard dockPIDProvider() == cache.dockPID else { return .cacheInvalid }

        var badges: [String: String] = [:]
        for bid in bundleIDs {
            guard let item = cache.elementsByBundleID[bid] else { continue }
            switch statusLabelRead(of: item) {
            case .value(let badge): badges[bid] = badge
            case .absent: break
            case .readError: return .cacheInvalid
            }
        }
        for bid in bundleIDs where badges[bid] != previousBadges[bid] {
            guard let item = cache.elementsByBundleID[bid] else { continue }
            guard let url = urlAttribute(of: item),
                Bundle(url: url)?.bundleIdentifier == bid
            else { return .cacheInvalid }
        }
        return .ok(badges)
    }

    // MARK: - Dock 타일의 AX 속성 조회

    private enum AttributeRead<Value> {
        case value(Value)
        /// 빈 문자열·값 없음·속성 미지원은 배지 없음으로 처리.
        case absent
        /// 요소 무효·통신 실패는 별도로 반환해 일시 오류로 배지가 사라지는 현상 방지.
        case readError
    }

    /// AX 상태 라벨을 문자열·배지 없음·읽기 실패로 구분.
    private func statusLabelRead(of element: AXUIElement) -> AttributeRead<String> {
        let (err, value) = attributeReader(element, "AXStatusLabel" as CFString)
        switch err {
        case .success:
            guard let text = value as? String else { return .absent }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .absent : .value(trimmed)
        case .noValue, .attributeUnsupported:
            return .absent
        default:
            return .readError
        }
    }

    private func children(of element: AXUIElement) -> [AXUIElement]? {
        let (error, value) = attributeReader(element, kAXChildrenAttribute as CFString)
        switch error {
        case .success: return value as? [AXUIElement]
        case .noValue, .attributeUnsupported: return []
        default: return nil
        }
    }

    private func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        let (error, value) = attributeReader(element, attribute as CFString)
        guard error == .success,
            let text = value as? String
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func urlAttribute(of element: AXUIElement) -> URL? {
        guard case .value(let url) = urlRead(of: element) else { return nil }
        return url
    }

    /// URL이 없는 Dock 항목은 건너뛰지만 통신 실패는 앱 타일의 부재로 취급하지 않음.
    private func urlRead(of element: AXUIElement) -> AttributeRead<URL> {
        let (error, value) = attributeReader(element, kAXURLAttribute as CFString)
        switch error {
        case .success:
            guard let url = value as? NSURL else { return .readError }
            return .value(url as URL)
        case .noValue, .attributeUnsupported:
            return .absent
        default:
            return .readError
        }
    }

    /// 앱 경로에서 번들 ID를 확인한 경우에만 결과를 캐시.
    private func bundleID(forAppURL url: URL, cache: inout [String: String]) -> String? {
        let path = url.path
        if let cached = cache[path] { return cached }
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else { return nil }
        cache[path] = bundleID
        return bundleID
    }
}
