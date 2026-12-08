import AppKit
import CoreServices

/// macOS 12의 기존 로그인 항목 목록 접근 계약. SMAppService는 macOS 13 이상에서 사용.
/// LSSharedFileList의 사용 중단 경고는 macOS 12 호환 경로에 한정. 최소 버전이 13이면 제거 가능.
/// 시스템 목록 접근을 분리해 테스트에서 메모리 목록으로 대체.
protocol LoginItemListing: Sendable {
    /// 목록 접근 실패는 nil, 정상적으로 빈 목록은 빈 배열 반환.
    func itemURLs() -> [URL]?
    func insert(_ url: URL) throws
    /// 같은 URL로 해석되는 모든 항목 삭제.
    func remove(_ url: URL) throws
}

struct LegacyLoginItemBackend: LaunchAtLoginBackend {
    let list: any LoginItemListing
    let bundleURL: URL

    /// 현재 번들 경로의 존재 여부를 조회하고 목록 접근 실패를 별도 상태로 반환.
    func readState() -> LaunchAtLoginState {
        guard let urls = list.itemURLs() else { return .unsupported }
        return urls.contains { LoginItemURLMatcher.matches($0, bundleURL) } ? .on : .off
    }

    /// 중복 등록을 방지하고 해제 시 현재 번들의 모든 일치 항목 제거.
    func setEnabled(_ enabled: Bool) throws {
        guard let urls = list.itemURLs() else { throw LaunchAtLoginError.unsupported }
        let matches = urls.filter { LoginItemURLMatcher.matches($0, bundleURL) }
        if enabled {
            // 기존 API는 중복을 제거하지 않으므로 이미 등록한 번들은 추가하지 않음.
            guard matches.isEmpty else { return }
            try list.insert(bundleURL)
        } else {
            for url in matches {
                try list.remove(url)
            }
        }
    }

    /// macOS 12에는 승인 대기가 없으며 로그인 항목은 사용자 및 그룹 설정에 위치.
    func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preferences.users") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// 후행 슬래시와 /private 심볼릭 링크 차이를 정규화한 뒤 번들 경로 비교.
enum LoginItemURLMatcher {
    static func matches(_ lhs: URL, _ rhs: URL) -> Bool {
        normalizedPath(lhs) == normalizedPath(rhs)
    }

    static func normalizedPath(_ url: URL) -> String {
        var path = url.standardizedFileURL.resolvingSymlinksInPath().path
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }
}

/// LSSharedFileList 호출과 Core Foundation 소유권 처리를 담당.
struct SharedFileListLoginItems: LoginItemListing {
    func itemURLs() -> [URL]? {
        guard let list = openList() else { return nil }
        return entries(in: list).map(\.url)
    }

    func insert(_ url: URL) throws {
        guard let list = openList() else { throw LaunchAtLoginError.unsupported }
        // CF_RETURNS_RETAINED는 Swift 객체로 반환되므로 takeRetainedValue를 다시 호출하지 않음.
        let inserted = LSSharedFileListInsertItemURL(
            list,
            kLSSharedFileListItemLast.takeUnretainedValue(),
            nil,
            nil,
            url as CFURL,
            nil,
            nil
        )
        guard inserted != nil else { throw LaunchAtLoginError.writeFailed }
    }

    func remove(_ url: URL) throws {
        guard let list = openList() else { throw LaunchAtLoginError.unsupported }
        for entry in entries(in: list) where LoginItemURLMatcher.matches(entry.url, url) {
            guard LSSharedFileListItemRemove(list, entry.item) == noErr else {
                throw LaunchAtLoginError.writeFailed
            }
        }
    }

    private func openList() -> LSSharedFileList? {
        LSSharedFileListCreate(nil, kLSSharedFileListSessionLoginItems.takeUnretainedValue(), nil)?
            .takeRetainedValue()
    }

    /// 해석할 수 없는 개별 항목은 제외하고 사용자 상호작용 없이 URL 수집.
    private func entries(in list: LSSharedFileList) -> [(item: LSSharedFileListItem, url: URL)] {
        var seed: UInt32 = 0
        let items = LSSharedFileListCopySnapshot(list, &seed)?.takeRetainedValue() as? [LSSharedFileListItem] ?? []
        // 다른 로그인 항목의 외장 볼륨을 마운트하거나 사용자 대화상자를 열지 않음.
        let flags = UInt32(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        return items.compactMap { item in
            guard let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() as URL? else {
                return nil
            }
            return (item, url)
        }
    }
}
