import Foundation

/// AppTracker가 발행하고 AppRuntime이 소비하는 창 목록과 표시 순서.
struct DockSnapshot: Equatable, Sendable {
    var windows: [WindowID: WindowRecord]
    var orderedWindowIDs: [WindowID]

    static let empty = DockSnapshot(windows: [:], orderedWindowIDs: [])
}
