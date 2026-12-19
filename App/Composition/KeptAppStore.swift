import Foundation
import os

/// 작업표시줄에 고정한 앱과 사용자가 지정한 표시 순서.
@MainActor
final class KeptAppStore: ObservableObject {
    /// 종료 후에도 표시할 앱을 저장하는 V3 키. 빈 배열도 이전 완료로 취급.
    /// 이전 버전으로 되돌려도 원래 목록을 읽을 수 있도록 구버전 키는 읽기 전용으로 유지.
    static let defaultsKey = "keptAppBundleIDsV3"
    static let previousDefaultsKey = "keptAppBundleIDsV2"
    private static let pinOrderMigrated = "taskbarPinOrderMigratedV1"
    static let finderSeedKey = "keptAppFinderSeededV1"
    private static let v1Key = "keptAppBundleIDs"
    private static let legacyKey = "pinnedAppBundleIDs"
    private static let drawerKey = "drawerBundleIDs"
    private static let messagingV2Key = "messagingBundleIDsV2"
    private static let messagingV1Key = "messagingBundleIDs"

    @Published private(set) var bundleIDs: [String]

    private let defaults: UserDefaults
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "kept-app-store")

    /// 기존 고정 목록을 우선 복원하고 필요한 경우에만 목록·순서의 일회성 이전 수행.
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        // 빈 V3 목록도 사용자의 선택이므로 이전 목록으로 다시 채우지 않음.
        if defaults.object(forKey: Self.defaultsKey) != nil {
            let stored = defaults.stringArray(forKey: Self.defaultsKey) ?? []
            let kept = Self.cleaned(stored)
            if defaults.bool(forKey: Self.pinOrderMigrated) {
                bundleIDs = kept
            } else {
                // 기존 V3 목록에 있는 앱만 대상으로 이전 메시지 영역·작업 순서를 고정 아이콘 순서로 이전.
                let members = Set(kept)
                let previousOrder =
                    Self.authoritativeMessagingNames(defaults)
                    + (defaults.stringArray(forKey: "stripKeptAppOrderV1") ?? [])
                bundleIDs = Self.cleaned(previousOrder.filter(members.contains) + kept)
            }
            bundleIDs = TaskbarConfiguration.restoredPins(bundleIDs, defaults: defaults, key: Self.defaultsKey)
            if bundleIDs != stored { persist() }
            defaults.set(true, forKey: Self.pinOrderMigrated)
            seedFinderOnce()
            return
        }

        // V3 최초 이전에는 종료한 메시지 앱도 남도록 합치고 V2·V1·고정 키 원본 보존.
        let messaging = Self.authoritativeMessagingNames(defaults)
        let seed: [String]
        if defaults.object(forKey: Self.previousDefaultsKey) != nil {
            // V2 순서를 먼저 유지하고 메시지 앱은 끝에 추가.
            let v2 = defaults.stringArray(forKey: Self.previousDefaultsKey) ?? []
            seed = v2 + messaging
        } else {
            // V2를 거치지 않았으면 V1·고정·서랍·메시지 앱 순서로 통합.
            let v1 = defaults.stringArray(forKey: Self.v1Key) ?? []
            let legacy = defaults.stringArray(forKey: Self.legacyKey) ?? []
            let drawer = defaults.stringArray(forKey: Self.drawerKey) ?? []
            seed = v1 + legacy + drawer + messaging
        }
        bundleIDs = TaskbarConfiguration.restoredPins(Self.cleaned(seed), defaults: defaults, key: Self.defaultsKey)
        defaults.set(true, forKey: Self.pinOrderMigrated)
        persist()  // 빈 목록도 저장해 V3 이전 완료 표시.
        seedFinderOnce()
        logger.info("initialized keptAppBundleIDsV3 with \(self.bundleIDs.count) entries")
    }

    /// 최초 한 번만 기본 고정. 사용자가 해제한 Finder는 다시 추가하지 않음.
    private func seedFinderOnce() {
        guard !defaults.bool(forKey: Self.finderSeedKey) else { return }
        defaults.set(true, forKey: Self.finderSeedKey)
        // 목록이 가득 찼다면 나중에 사용자가 비운 자리를 자동으로 채우지 않는다.
        guard add(FinderTaskbarPolicy.bundleID) else { return }
        logger.info("seeded Finder into keptAppBundleIDsV3 (one-shot)")
    }

    /// macOS 26 이상의 Apps 패널. 작업표시줄을 덮고 Dock을 다시 표시하는 이전 Launchpad는 기본 고정에서 제외.
    /// macOS 12~15의 com.apple.launchpad.launcher는 아이콘을 작업표시줄로 끌어올 수 없어 대체값으로 사용하지 않음.
    static let systemAppLauncherBundleID = "com.apple.apps.launcher"

    /// InstallLineage가 신규 설치로 판정한 경우에만 Finder 뒤에 시스템 Apps 추가.
    /// 업그레이드에는 적용하지 않으므로 별도 표시 키 없이 사용자의 고정 해제 선택 유지.
    func seedSystemAppLauncherForFreshInstall(lineage: InstallLineage, isInstalled: (String) -> Bool) {
        guard lineage == .pristine, isInstalled(Self.systemAppLauncherBundleID) else { return }
        guard add(Self.systemAppLauncherBundleID) else { return }
        logger.info(
            "seeded \(Self.systemAppLauncherBundleID, privacy: .public) into keptAppBundleIDsV3 (fresh install)"
        )
    }

    /// 메시지 V2 키가 있으면 빈 배열도 우선하며, 없을 때만 V1 목록 사용.
    /// 저장소 초기화 순서와 무관하게 사용자가 비운 목록을 복원하지 않도록 두 버전을 합치지 않음.
    private static func authoritativeMessagingNames(_ defaults: UserDefaults) -> [String] {
        if defaults.object(forKey: messagingV2Key) != nil {
            return defaults.stringArray(forKey: messagingV2Key) ?? []
        }
        return defaults.stringArray(forKey: messagingV1Key) ?? []
    }

    static func canKeep(_ bundleID: String) -> Bool {
        normalized(bundleID) != nil
    }

    func canKeep(_ bundleID: String) -> Bool {
        guard let id = Self.normalized(bundleID) else { return false }
        return bundleIDs.contains(id) || TaskbarConfiguration.canAppendPin(id, to: bundleIDs)
    }

    func contains(_ bundleID: String) -> Bool {
        guard let normalized = Self.normalized(bundleID) else { return false }
        return bundleIDs.contains(normalized)
    }

    /// 앞뒤 공백을 제거한 유효한 새 앱만 현재 순서의 끝에 추가.
    @discardableResult
    func add(_ bundleID: String) -> Bool {
        guard let normalized = Self.normalized(bundleID),
            TaskbarConfiguration.canAppendPin(normalized, to: bundleIDs)
        else { return false }
        bundleIDs.append(normalized)
        persist()
        return true
    }

    /// 정규화한 앱 ID를 제거하고 실제 목록 변경이 있을 때만 저장.
    func remove(_ bundleID: String) {
        guard let normalized = Self.normalized(bundleID) else { return }
        let previousCount = bundleIDs.count
        bundleIDs.removeAll { $0 == normalized }
        if bundleIDs.count != previousCount {
            persist()
        }
    }

    /// 현재 고정 여부에 따라 동일한 정규화 규칙으로 추가 또는 제거.
    func toggle(_ bundleID: String) {
        if contains(bundleID) { remove(bundleID) } else { add(bundleID) }
    }

    /// 현재 고정된 두 앱 사이에서만 순서를 변경하고 목록에 속한 앱은 유지.
    func reorder(draggedID: String, relativeTo targetID: String, after: Bool) {
        guard draggedID != targetID, contains(draggedID), contains(targetID) else { return }
        let next = StripOrdering.reordering(bundleIDs, move: draggedID, relativeTo: targetID, after: after)
        guard next != bundleIDs else { return }
        bundleIDs = next
        persist()
    }

    /// 원래 순서를 유지하면서 공백 ID와 정규화 후의 중복 제거.
    private static func cleaned(_ bundleIDs: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for bundleID in bundleIDs {
            guard canKeep(bundleID),
                let normalized = normalized(bundleID),
                seen.insert(normalized).inserted
            else { continue }
            result.append(normalized)
        }
        return result
    }

    private static func normalized(_ bundleID: String) -> String? {
        let normalized = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    /// 검증된 고정 목록을 주어진 순서대로 한 번에 저장.
    func replace(with ids: [String]) {
        bundleIDs = Self.cleaned(ids)
        persist()
    }

    private func persist() {
        defaults.set(bundleIDs, forKey: Self.defaultsKey)
    }
}
