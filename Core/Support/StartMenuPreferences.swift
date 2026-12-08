import Foundation

/// 시작 메뉴 영역 설정은 하나의 값으로 저장하고 잘못된 비율은 읽을 때 보정.
struct StartMenuPreferences: Codable, Equatable {
    var locked = false
    var showsPins = true
    var showsAllApps = true
    var listFraction = 0.4
    var pinsFraction = 0.65
    var recentSource = StartMenuRecentSource.appsAndFiles
    var catalogView = StartMenuCatalogView.categories

    func sanitized() -> Self {
        var value = self
        value.listFraction = listFraction.isFinite ? min(0.7, max(0.25, listFraction)) : 0.4
        value.pinsFraction = pinsFraction.isFinite ? min(0.85, max(0.2, pinsFraction)) : 0.65
        return value
    }
}

enum StartMenuRecentSource: String, CaseIterable, Codable {
    case appsAndFiles, apps, files, downloads
    var displayName: String {
        switch self {
        case .appsAndFiles: return String(localized: "Apps and Files")
        case .apps: return String(localized: "Apps")
        case .files: return String(localized: "Recent Files")
        case .downloads: return String(localized: "Downloads")
        }
    }
}

enum StartMenuCatalogView: String, CaseIterable, Codable {
    case categories, grid, list
    var displayName: String {
        switch self {
        case .categories: return String(localized: "Categories")
        case .grid: return String(localized: "Grid")
        case .list: return String(localized: "List")
        }
    }
}

/// 파일 조회 개수는 결과와 무관하게 고정하고, 조회 완료 후 빈 자리를 최근 앱으로 채움.
struct StartMenuRecentLayout {
    let appCount: Int
    let fileLimit: Int

    init(source: StartMenuRecentSource, limit: Int, availableApps: Int, fileCount: Int, isLoading: Bool) {
        let limit = max(0, limit)
        let apps = min(limit, max(0, availableApps))
        let reservedApps = source == .appsAndFiles ? min(apps, 3, (limit + 1) / 2) : 0
        fileLimit = source == .apps ? 0 : limit - reservedApps
        switch source {
        case .apps: appCount = apps
        case .appsAndFiles:
            appCount = isLoading ? reservedApps : min(apps, max(0, limit - fileCount))
        case .files, .downloads:
            appCount = !isLoading && fileCount == 0 ? apps : 0
        }
    }
}
