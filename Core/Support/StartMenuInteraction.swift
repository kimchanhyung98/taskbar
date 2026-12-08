import Combine
import CoreGraphics

@MainActor
final class StartMenuSearch: ObservableObject {
    @Published var query = ""

    /// 문자 조합 중에는 입력기에 취소를 맡기고, 검색어 지우기 후 빈 검색에서만 메뉴 닫기.
    @discardableResult
    func cancel(hasMarkedText: Bool, dismiss: () -> Void) -> Bool {
        guard !hasMarkedText else { return false }
        if query.isEmpty {
            dismiss()
        } else {
            query = ""
        }
        return true
    }
}

enum StartMenuSection: String {
    case pinned = "pin"
    case recent
    case frequent
    case all
    case catalogNavigation
}

struct StartMenuSelection: Equatable {
    let section: StartMenuSection
    let bundleID: String

    var scrollID: String { section.rawValue + "-" + bundleID }
}

struct StartMenuNavigationSection: Equatable {
    let section: StartMenuSection
    /// 미설치 고정 앱의 자리를 보존해 위·아래 이동을 화면에 보이는 열에 맞춘다.
    let ids: [String?]
    var columns = 1

    fileprivate var firstID: String? { ids.lazy.compactMap { $0 }.first }
    fileprivate var lastID: String? { ids.reversed().lazy.compactMap { $0 }.first }

    fileprivate func adjacentRowID(from index: Int, direction: Int) -> String? {
        let width = max(1, columns)
        let column = index % width
        var rowStart = (index / width + direction) * width
        while ids.indices.contains(rowStart) {
            let row = rowStart..<min(rowStart + width, ids.count)
            let target = rowStart + column
            if let nearest = row.filter({ ids[$0] != nil }).min(by: { abs($0 - target) < abs($1 - target) }) {
                return ids[nearest]
            }
            rowStart += direction * width
        }
        return nil
    }
}

enum StartMenuNavigationCommand: Equatable {
    case up, down, left, right, nextSection, previousSection
}

enum StartMenuInteraction {
    /// 메뉴는 작업표시줄 위에 배치하고 화면 가용 영역 안으로 위치와 크기를 제한.
    static func frame(
        bar: CGRect,
        visibleScreen: CGRect,
        theme: TaskbarTheme,
        alignment: TaskbarAlignment,
        scalePercent: Int
    ) -> CGRect {
        let scale = CGFloat(scalePercent) / 100
        let baseWidth: CGFloat = theme == .windows11 ? 600 : 640
        let width = min(baseWidth * scale, max(0, visibleScreen.width))
        let bottom = min(max(bar.maxY, visibleScreen.minY), visibleScreen.maxY)
        return CGRect(
            x: min(
                max(alignment == .center ? bar.midX - width / 2 : bar.minX, visibleScreen.minX),
                visibleScreen.maxX - width
            ),
            y: bottom,
            width: width,
            height: min(650 * scale, max(0, visibleScreen.maxY - bottom))
        )
    }

    /// 시작 버튼의 왼쪽 클릭은 버튼 자체가 메뉴를 닫음.
    static func closesOnClick(insideMenu: Bool, onStartButton: Bool, primaryClick: Bool) -> Bool {
        !insideMenu && !(onStartButton && primaryClick)
    }

    /// Tab은 검색 필드와 비어 있지 않은 영역 사이를, 방향키는 목록·격자 안의 항목을 이동.
    static func move(
        _ command: StartMenuNavigationCommand,
        current: StartMenuSelection?,
        sections: [StartMenuNavigationSection],
        searching: Bool = false
    ) -> StartMenuSelection? {
        let sections = sections.filter { $0.firstID != nil }
        func first(in index: Int) -> StartMenuSelection? {
            guard sections.indices.contains(index), let id = sections[index].firstID else { return nil }
            return StartMenuSelection(section: sections[index].section, bundleID: id)
        }
        guard let current,
            let sectionIndex = sections.firstIndex(where: { $0.section == current.section }),
            let itemIndex = sections[sectionIndex].ids.firstIndex(of: current.bundleID)
        else {
            switch command {
            case .previousSection, .up: return first(in: sections.count - 1)
            case .nextSection, .down: return first(in: 0)
            case .left, .right: return nil
            }
        }
        let section = sections[sectionIndex]
        let nextID: String?
        switch command {
        case .nextSection: return first(in: sectionIndex + 1)
        case .previousSection: return first(in: sectionIndex - 1)
        case .left:
            guard section.columns > 1 else { return current }
            nextID = section.ids[..<itemIndex].reversed().lazy.compactMap { $0 }.first
        case .right:
            guard section.columns > 1 else { return current }
            nextID = section.ids[(itemIndex + 1)...].lazy.compactMap { $0 }.first
        case .up:
            nextID = section.adjacentRowID(from: itemIndex, direction: -1)
            if nextID == nil {
                guard sectionIndex > 0, let id = sections[sectionIndex - 1].lastID else {
                    return searching ? current : nil
                }
                return StartMenuSelection(section: sections[sectionIndex - 1].section, bundleID: id)
            }
        case .down:
            nextID = section.adjacentRowID(from: itemIndex, direction: 1)
            if nextID == nil { return first(in: sectionIndex + 1) ?? current }
        }
        return StartMenuSelection(section: section.section, bundleID: nextID ?? current.bundleID)
    }

    /// 앱 제거·영역 숨김 이후 같은 영역의 첫 항목으로 이동하고, 영역이 사라지면 검색으로 복귀.
    static func reconciledSelection(
        _ current: StartMenuSelection?,
        sections: [StartMenuNavigationSection]
    ) -> StartMenuSelection? {
        guard let current, let section = sections.first(where: { $0.section == current.section }) else { return nil }
        if section.ids.contains(current.bundleID) { return current }
        return section.firstID.map { StartMenuSelection(section: section.section, bundleID: $0) }
    }
}
