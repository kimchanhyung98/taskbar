import Foundation

struct AppFallbackRetentionPolicy {
    /// 프로세스가 살아 있는 Feishu·Lark의 앱 대체 항목만 일시적인 목록 누락에도 유지.
    static func shouldRetainMissingFallback(record: WindowRecord, isProcessAlive: Bool) -> Bool {
        guard isProcessAlive else { return false }
        return isFeishuAppFallback(record)
    }

    /// 번들 ID가 빠진 관측은 앱 항목 ID에서 같은 번들을 확인.
    private static func isFeishuAppFallback(_ record: WindowRecord) -> Bool {
        guard record.id.rawValue.hasPrefix("app-") else { return false }
        return record.bundleIdentifier == "com.electron.lark"
            || record.bundleIdentifier == "com.feishu.app"
            || record.bundleIdentifier == "com.bytedance.lark"
            || record.id.rawValue == "app-com.electron.lark"
            || record.id.rawValue == "app-com.feishu.app"
            || record.id.rawValue == "app-com.bytedance.lark"
    }
}
