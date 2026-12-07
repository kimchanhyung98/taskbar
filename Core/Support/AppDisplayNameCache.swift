import CoreServices
import Foundation

final class AppDisplayNameCache {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    /// 이름 조회는 잠금 밖에서 실행하고 성공한 표시명만 캐시.
    func value(for bundleID: String, loader: () -> String?) -> String {
        lock.lock()
        let cached = values[bundleID]
        lock.unlock()
        if let cached { return cached }

        guard let resolved = loader(), !resolved.isEmpty, resolved != bundleID else {
            return bundleID
        }
        lock.lock()
        values[bundleID] = resolved
        lock.unlock()
        return resolved
    }

    /// 앱 메타데이터 변경 후 해당 번들의 표시명을 다시 읽도록 캐시 해제.
    func invalidate(bundleID: String) {
        lock.lock()
        values.removeValue(forKey: bundleID)
        lock.unlock()
    }

    /// 현지화된 앱 이름을 조회하되 갱신 전 번들 메타데이터가 캐시돼 있으면 현재 디스크값 사용.
    static func installedDisplayName(at url: URL) -> String? {
        let info = CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as? [String: Any]
        return installedDisplayName(at: url, info: info, spotlightItem: MDItemCreateWithURL(nil, url as CFURL))
    }

    static func installedDisplayName(at url: URL, info: [String: Any]?, spotlightItem: MDItem?) -> String? {
        let localized = localizedInfoDictionary(at: url, info: info)
        let bundle = Bundle(url: url)
        let cached = bundle?.infoDictionary
        let metadataChanged = ["CFBundleDisplayName", "CFBundleName", "CFBundleIdentifier", "CFBundleExecutable"]
            .contains { (cached?[$0] as? String) != (info?[$0] as? String) }
        let cachedLocalized = bundle?.localizedInfoDictionary
        let localizedChanged = ["CFBundleDisplayName", "CFBundleName"].contains {
            (cachedLocalized?[$0] as? String) != (localized?[$0] as? String)
        }
        // Spotlight 이름은 캐시와 디스크의 번들 메타데이터가 일치할 때만 사용.
        if !metadataChanged, !localizedChanged, let item = spotlightItem,
            let spotlight = sanitizedDisplayName(MDItemCopyAttribute(item, kMDItemDisplayName) as? String)
        {
            return spotlight
        }
        for values in [localized, info] {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = sanitizedDisplayName(values?[key] as? String) { return name }
            }
        }
        return url.deletingPathExtension().lastPathComponent
    }

    /// 사용자 언어와 번들 개발 언어에 맞는 InfoPlist.strings를 디스크에서 조회.
    private static func localizedInfoDictionary(at url: URL, info: [String: Any]?) -> [String: Any]? {
        let resources =
            Bundle(url: url)?.resourceURL ?? url.appendingPathComponent("Contents/Resources", isDirectory: true)
        let contents =
            (try? FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil))
            ?? []
        let localizations = contents.filter { $0.pathExtension == "lproj" }
            .map { $0.deletingPathExtension().lastPathComponent }.sorted()
        let development = (info?["CFBundleDevelopmentRegion"] as? String).map { [$0] } ?? []
        let preferred = Bundle.preferredLocalizations(
            from: localizations,
            forPreferences: Locale.preferredLanguages + development
        )
        let candidates =
            preferred.map { resources.appendingPathComponent($0 + ".lproj/InfoPlist.strings") }
            + [resources.appendingPathComponent("InfoPlist.strings")]
        for strings in candidates {
            guard let data = try? Data(contentsOf: strings),
                let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            else { continue }
            return values
        }
        // loctable 형식은 기존 Bundle 현지화 조회로 처리.
        if contents.contains(where: { $0.lastPathComponent == "InfoPlist.loctable" }) {
            return Bundle(url: url)?.localizedInfoDictionary
        }
        return nil
    }

    /// Finder에서 모든 확장자를 표시해도 앱 이름에는 .app 접미사를 숨김.
    static func sanitizedDisplayName(_ raw: String?) -> String? {
        guard var name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        if name.hasSuffix(".app"), name.count > 4 {
            name = String(name.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return name.isEmpty ? nil : name
    }

}
