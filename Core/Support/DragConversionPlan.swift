import Foundation

/// 내부 드래그 출발 영역. 파일 폴더는 앱 서랍의 배치 변경에 참여하지 않음.
enum DragSource { case strip, drawer, folder }

enum DrawerDragOutMode: Equatable {
    case reject
    case unstash
    case keepPlacement
}

enum DragConversionPlan {
    static func drawerDragOutMode(
        bundleID: String,
        isInSnapshot: Bool,
        hasRealWindow: Bool,
        isKept: Bool
    ) -> DrawerDragOutMode {
        guard !bundleID.isEmpty else { return .reject }
        if hasRealWindow { return .unstash }
        return isInSnapshot || isKept ? .keepPlacement : .reject
    }

    enum EndAction: Equatable {
        case none
        case commitDrawerToStrip
        case fallbackUnstash
    }

    static func endAction(
        source: DragSource,
        isConvertedToStrip: Bool,
        isOverDropZone: Bool
    ) -> EndAction {
        switch source {
        case .strip, .folder:
            return .none
        case .drawer:
            if isConvertedToStrip { return .commitDrawerToStrip }
            return isOverDropZone ? .fallbackUnstash : .none
        }
    }

    /// 서랍으로 끌어 넣은 앱만 보존. 서랍에서 꺼낼 때는 기존 보존 설정 유지.
    static func enablesKeptOnDrop(originSource: DragSource, endedInDrawer: Bool) -> Bool {
        endedInDrawer && originSource == .strip
    }
}
