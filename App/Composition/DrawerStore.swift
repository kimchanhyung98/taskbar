import Foundation
import os

/// 시작 메뉴 고정 앱을 사용자가 정한 표시 순서로 저장.
@MainActor
final class DrawerStore: ObservableObject {
    @Published private(set) var bundleIDs: [String] = []
    private let key = "drawerBundleIDs"
    private let orderKey = "drawerDisplayOrder"
    private static let legacyFavoriteKey = "launchFavoriteBundleIDs"
    private let defaults: UserDefaults
    private let readDockTiles: () -> [Any]?
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "drawer-store")

    /// 기존 고정 목록과 이전 즐겨찾기를 우선하고 최초 목록만 macOS Dock에서 가져옴.
    init(
        defaults: UserDefaults = .standard,
        readDockTiles: @escaping () -> [Any]? = {
            let domain = "com.apple.dock" as CFString
            guard CFPreferencesAppSynchronize(domain) else { return nil }
            return CFPreferencesCopyAppValue("persistent-apps" as CFString, domain) as? [Any]
        }
    ) {
        self.defaults = defaults
        self.readDockTiles = readDockTiles
        let stored = defaults.stringArray(forKey: key)
        let favorites = defaults.stringArray(forKey: Self.legacyFavoriteKey)

        // 저장한 빈 배열도 사용자의 선택. Dock 설정을 읽지 못하면 다음 실행에서 다시 시도.
        let members: [String]
        if stored != nil || favorites != nil {
            members = (stored ?? []) + (favorites ?? [])
        } else {
            guard let tiles = readDockTiles() else { return }
            members = tiles.compactMap(Self.dockAppID)
        }

        var seen = Set<String>()
        let uniqueMembers = members.filter { !$0.isEmpty && seen.insert($0).inserted }
        if stored == nil && favorites == nil && !TaskbarConfiguration.validPins(uniqueMembers) { return }
        let savedOrder = defaults.stringArray(forKey: orderKey) ?? []
        let ordered = (savedOrder + uniqueMembers).filter { seen.remove($0) != nil }
        bundleIDs = TaskbarConfiguration.restoredPins(ordered, defaults: defaults, key: key)
        if bundleIDs.count != ordered.count {
            persist()
        } else if stored != uniqueMembers {
            defaults.set(uniqueMembers, forKey: key)
        }
        if let favorites {
            defaults.removeObject(forKey: Self.legacyFavoriteKey)
            if !favorites.isEmpty {
                logger.info("merged \(favorites.count) entries from launchFavoriteBundleIDs into drawerBundleIDs")
            }
        }
    }

    /// 현재 Dock 순서로 고정을 교체. 조회 실패 시 기존 목록 보존.
    @discardableResult
    func restoreFromDock() -> Bool {
        guard let ids = dockAppIDs(), TaskbarConfiguration.validPins(ids) else { return false }
        bundleIDs = ids
        persist()
        return true
    }

    /// 시작 메뉴를 바꾸지 않고 현재 Dock의 앱을 순서대로 조회. 읽기 실패와 빈 목록을 구분.
    func dockAppIDs() -> [String]? {
        guard let tiles = readDockTiles() else { return nil }
        var seen = Set<String>()
        return tiles.compactMap(Self.dockAppID).filter { seen.insert($0).inserted }
    }

    /// 앱 타일의 번들 ID를 읽고 ID가 빠진 타일은 로컬 앱 번들에서 확인.
    private static func dockAppID(from tile: Any) -> String? {
        guard let tile = tile as? [String: Any], tile["tile-type"] as? String == "file-tile",
            let data = tile["tile-data"] as? [String: Any]
        else { return nil }
        if let id = data["bundle-identifier"] as? String {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        guard let file = data["file-data"] as? [String: Any], let path = file["_CFURLString"] as? String else {
            return nil
        }
        let fileURL = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(string: path)
        guard let url = fileURL, url.isFileURL, url.pathExtension.lowercased() == "app" else { return nil }
        return Bundle(url: url)?.bundleIdentifier
    }

    func contains(_ id: String) -> Bool { bundleIDs.contains(id) }

    func canAdd(_ id: String) -> Bool {
        TaskbarConfiguration.canAppendPin(id, to: bundleIDs)
    }

    /// 기존 고정 순서를 유지하면서 새 앱만 끝에 추가.
    func add(_ id: String) {
        guard canAdd(id) else { return }
        bundleIDs.append(id)
        persist()
    }

    /// 설치 여부와 무관하게 사용자가 선택한 앱을 고정 목록에서 제거.
    func remove(_ id: String) {
        guard let index = bundleIDs.firstIndex(of: id) else { return }
        bundleIDs.remove(at: index)
        persist()
    }

    /// 전체 고정 목록에서 대상 앱이 있던 위치로 이동해 화면에서 가려진 앱의 상대 순서를 유지.
    func move(_ id: String, to targetID: String) {
        guard id != targetID, let from = bundleIDs.firstIndex(of: id),
            let to = bundleIDs.firstIndex(of: targetID)
        else { return }
        var next = bundleIDs
        next.remove(at: from)
        next.insert(id, at: to)
        bundleIDs = next
        defaults.set(next, forKey: orderKey)
    }

    /// 검증된 구성 파일의 고정 순서로 교체.
    func replace(with ids: [String]) {
        bundleIDs = ids
        persist()
    }

    private func persist() {
        defaults.set(bundleIDs, forKey: key)
        defaults.set(bundleIDs, forKey: orderKey)
    }
}
