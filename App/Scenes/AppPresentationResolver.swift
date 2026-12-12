import AppKit
import OSLog
import SwiftUI

@MainActor
enum AppIconResolver {
    /// 반복 조회를 피하도록 번들 ID 또는 설치 경로별 아이콘과 파일 상태를 메인 액터에서 캐시.
    private struct CachedIcon {
        let image: NSImage
        let path: String?
        let stamp: AppIconStamp?
    }

    private static var cache: [String: CachedIcon] = [:]
    private static var lastKnownPaths: [String: String] = [:]
    @MainActor private static let bitmaps = IconBitmapCache()
    private static let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "AppIconResolver")
    private static var activationObserver: NSObjectProtocol?
    private static let freshnessChecker = AppIconFreshnessChecker(
        snapshot: {
            cache.compactMap { bundleID, cached in
                guard let path = cached.path else { return nil }
                return AppIconFreshnessChecker.Entry(key: bundleID, path: path, stamp: cached.stamp)
            }
        },
        didCheck: { entries in
            var invalidated = false
            for entry in entries {
                // 파일 확인 중 다른 경로의 아이콘으로 교체된 항목은 무효화하지 않음.
                guard let current = cache[entry.key], current.path == entry.path,
                    current.stamp != entry.stamp
                else { continue }
                cache.removeValue(forKey: entry.key)
                bitmaps.removeAll(name: entry.key)
                logger.debug("앱 아이콘 변경: \(entry.key, privacy: .private(mask: .hash))")
                invalidated = true
            }
            if invalidated { AppIconRevision.shared.advance() }
        }
    )

    /// 첫 아이콘 조회 시 앱 활성화 관찰자를 한 번만 연결.
    private static func observeActivationIfNeeded() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated {
                if let bundleID = app?.bundleIdentifier { invalidatePlaceholder(for: bundleID) }
                freshnessChecker.requestCheck()
            }
        }
    }

    /// 설치 경로가 없어 파일 상태를 확인할 수 없던 앱은 활성화 시 기본 아이콘을 버리고 다시 조회.
    static func invalidatePlaceholder(for bundleID: String) {
        guard let cached = cache[bundleID], cached.path == nil else { return }
        cache.removeValue(forKey: bundleID)
        bitmaps.removeAll(name: bundleID)
        AppIconRevision.shared.advance()
    }

    /// 현재 외형과 points × displayScale 픽셀 크기에 맞춘 칩 아이콘 반환.
    /// 렌더링 중지 요청은 기존 크기의 캐시를 재사용하여 연속 크기 변경 비용 제한.
    @MainActor
    static func icon(
        for bundleIdentifier: String,
        at bundleURL: URL? = nil,
        points: CGFloat,
        displayScale: CGFloat,
        colorScheme: ColorScheme,
        allowsRendering: Bool
    ) -> NSImage {
        bitmaps.image(
            name: bundleURL?.path ?? bundleIdentifier,
            points: points,
            displayScale: displayScale,
            appearance: NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua),
            allowsRendering: allowsRendering
        ) { icon(for: bundleIdentifier, at: bundleURL) }
    }

    /// 작은 배경판 표현을 제거한 시스템 아이콘을 크기별 렌더링의 원본으로 제공.
    static func icon(for bundleIdentifier: String, at bundleURL: URL? = nil) -> NSImage {
        observeActivationIfNeeded()
        let cacheKey = bundleURL?.path ?? bundleIdentifier
        if let cached = cache[cacheKey] {
            return cached.image
        }

        let shared: NSImage
        let path: String?
        let stamp: AppIconStamp?
        if let appURL = bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            if lastKnownPaths[cacheKey] == nil, lastKnownPaths.count >= 512 {
                lastKnownPaths.removeAll()
            }
            lastKnownPaths[cacheKey] = appURL.path
            path = appURL.path
            stamp = AppIconStamp.stamp(atPath: appURL.path)
            logger.debug("앱 아이콘 조회: \(bundleIdentifier, privacy: .public)")
            shared = NSWorkspace.shared.icon(forFile: appURL.path)
        } else if let lastPath = lastKnownPaths[cacheKey],
            FileManager.default.fileExists(atPath: lastPath)
        {
            // 번들 변경 직후 LaunchServices 조회가 누락되어도 이전 경로를 유지하여 다음 파일 확인 허용.
            path = lastPath
            stamp = AppIconStamp.stamp(atPath: lastPath)
            logger.debug("이전 경로로 앱 아이콘 조회: \(bundleIdentifier, privacy: .public)")
            shared = NSWorkspace.shared.icon(forFile: lastPath)
        } else {
            path = nil
            stamp = nil
            shared = NSWorkspace.shared.icon(for: .applicationBundle)
        }

        // icon(forFile:)의 공유 캐시 이미지를 수정하지 않도록 먼저 복사.
        let icon = (shared.copy() as? NSImage) ?? shared
        removePlatedRepresentations(from: icon)
        icon.size = NSSize(width: 32, height: 32)
        if cache.count >= 512 {
            // 남아 있는 비트맵은 활성화 시 원본의 경로와 파일 상태로 갱신 여부를 판단.
            let rendered = bitmaps.cachedNames
            cache = cache.filter { rendered.contains($0.key) }
        }
        cache[cacheKey] = CachedIcon(image: icon, path: path, stamp: stamp)
        return icon
    }

    /// 비표준 모양 아이콘에 회색 배경판이 붙는 128pt 미만 1x 표현 제거.
    /// 같은 픽셀 크기의 2x 표현을 사용해 작은 아이콘 가장자리의 테두리 방지.
    private static func removePlatedRepresentations(from icon: NSImage) {
        let plated = icon.representations.filter {
            $0.size.width < 128 && CGFloat($0.pixelsWide) <= $0.size.width
        }
        // 남는 표현이 없으면 원본 이미지 보존.
        guard plated.count < icon.representations.count else { return }
        plated.forEach(icon.removeRepresentation)
    }
}

enum AppDisplayNameResolver {
    private static let displayNameCache = AppDisplayNameCache()
    private static let workspaceObservers: [NSObjectProtocol] = {
        let center = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
        ]
        return names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                    let bundleID = app.bundleIdentifier
                else { return }
                invalidateDisplayName(for: bundleID)
            }
        }
    }()

    /// 실행 중 앱의 지역화 이름을 우선하고 없으면 설치된 번들의 표시 이름 조회.
    static func displayName(for bundleID: String) -> String {
        _ = workspaceObservers
        return displayNameCache.value(for: bundleID) {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
                let name = app.localizedName, !name.isEmpty
            {
                return name
            }
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            return AppDisplayNameCache.installedDisplayName(at: url)
        }
    }

    /// 앱 실행·종료 후 오래된 표시 이름 캐시 제거.
    static func invalidateDisplayName(for bundleID: String) {
        displayNameCache.invalidate(bundleID: bundleID)
    }
}
