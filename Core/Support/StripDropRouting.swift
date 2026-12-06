import CoreGraphics
import Foundation

/// 외부 앱 드롭 허용 여부. 일반 파일과 휴지통 내부 항목은 받지 않음.
enum StripDropRouting {
    enum Target: Equatable {
        case keepApp
        case none
    }

    static func route(isApplicationDrag: Bool, isTrashItemDrag: Bool) -> Target {
        isApplicationDrag && !isTrashItemDrag ? .keepApp : .none
    }
}

/// 从访达拖应用进条时、悬停期让位让出来的那个空档。
///
/// **存的是插入序号，不是「哪张卡的左/右」**，这一点是载重的。空档一插进去，它右边所有
/// 卡片都往右挪了一张卡的宽度；下一次 `dropUpdated` 量到的就是挪过之后的帧。指针停在空档
/// 里时左右两张卡等距，`StripBlockLanding` 会在「左邻的右边」和「右邻的左边」之间摇摆——
/// 这两者**指的是同一个空位**，但作为 `(id, after)` 二元组并不相等。存二元组的话，门控就会
/// 让一串「位置没变却重算整条任务条」的写入漏过去（这仓库实测过「1.2 秒拖动 46 次整条重算」）。
/// 折成序号，两种说法归一，门控才真的挡得住。
struct StripDropGhost: Equatable {
    enum Zone: Equatable {
        /// An app dragged in: the gap opens among the live-zone cards.
        case live(bundleID: String)
    }
    let zone: Zone
    /// 空档插在所在区显示序的第几位（live 区的卡）。
    let insertIndex: Int
}

extension StripDropRouting {
    /// `StripBlockLanding` 的（锚点卡, 左/右）折成插入序号（纯函数，进单测）。
    /// 锚点不在当前显示序里（那张卡刚消失 / 被换屏过滤掉）→ 落末尾，绝不返回越界下标。
    static func ghostInsertionIndex(orderedIDs: [String], targetID: String?, after: Bool) -> Int {
        guard let targetID, let index = orderedIDs.firstIndex(of: targetID) else {
            return orderedIDs.count
        }
        return after ? index + 1 : index
    }

    /// 앱 고정에서는 원본을 복사하지 않으므로 지원되는 경우 배지 없는 generic 응답 사용.
    /// `.move`는 원본 앱 삭제로 해석될 수 있어 사용하지 않음.
    /// 원본이 generic을 지원하지 않으면 `.copy` 유지.
    static func usesGenericOperation(
        hoveredTarget: Target?,
        proposedIsCopy: Bool,
        sourceAllowsGeneric: Bool
    ) -> Bool {
        guard proposedIsCopy, sourceAllowsGeneric else { return false }
        switch hoveredTarget {
        case .keepApp: return true
        default: return false
        }
    }

    /// Whether the drop turns off the system's "drag image flies to its destination" animation.
    /// SwiftUI's destination switches `animatesToDestination` on in `prepareForDragOperation:`, and
    /// with the item frame left where the pointer is, the drag image just hangs there ~0.4s after
    /// release while the landed icon grows under it. An app landing has its own entrance, as on the
    /// native Dock, so it turns it off; every other target keeps SwiftUI's behaviour.
    static func suppressesSystemDropAnimation(hoveredTarget: Target?) -> Bool {
        hoveredTarget == .keepApp
    }

    /// Whether an app drag may widen the bar while it hovers (the native Dock grows and re-centres).
    /// Conservative: true only when the landing is sure to add a launcher placeholder, which every
    /// strip shows. Anything already on the bar would make the bar grow
    /// while hovering and shrink back on landing; a running app usually has a card already (maybe on
    /// another screen). A stopped app in the drawer does widen: the drop moves it out onto the bar.
    /// `false` does not mean nothing is added — only that the bar keeps its width until the landing.
    static func appDropMayWidenOnHover(
        isRunning: Bool,
        isFinder: Bool,
        hasEntryOnStrip: Bool
    ) -> Bool {
        !(isRunning || isFinder || hasEntryOnStrip)
    }

    /// The URLs a drop commits. The item providers are the authority; only when **none** of them
    /// yields a URL does the drop fall back to the drag pasteboard snapshot.
    /// Trash items are dropped from either source (second gate; the first is the hover route).
    static func committedURLs(loaded: [URL?], pasteboard: [URL], homeDirectory: URL) -> [URL] {
        let resolved = loaded.compactMap { $0 }
        return (resolved.isEmpty ? pasteboard : resolved)
            .filter { !TrashPath.isInsideTrash($0, homeDirectory: homeDirectory) }
    }
}
