import Foundation

/// 저장된 rawValue를 유지하고 알 수 없는 값은 디스크에 보존.
enum TaskbarScreenMode: String {
    case followMouse
    case mainDisplay
    case pinned
    /// 모든 화면에 같은 작업 목록 표시.
    case allScreens
    /// 화면마다 해당 화면의 창만 표시.
    case allScreensPerDisplay
}

/// 고정할 화면은 UUID로 식별하고, 이름은 연결을 끊었을 때 설정 화면에 표시하는 용도로만 보관.
struct PinnedScreenSelection: Equatable, Codable {
    let uuid: String
    let name: String
}

enum TaskbarDisplayButtonScope: String, CaseIterable, Codable {
    case allDisplays
    case mainAndOwningDisplay
    case owningDisplay

    var displayName: String {
        switch self {
        case .allDisplays: return String(localized: "All taskbars")
        case .mainAndOwningDisplay: return String(localized: "Main taskbar and taskbar where the window is open")
        case .owningDisplay: return String(localized: "Taskbar where the window is open")
        }
    }
}

/// 작업표시줄을 배치할 화면. 창 버튼 범위는 별도로 선택한다.
enum TaskbarScreenPlacement: Equatable, Codable {
    case followMouse
    case mainDisplay
    case pinned(PinnedScreenSelection)
    case allScreens

    /// 화면 하단에 포인터를 유지해 옮기는 동작은 포인터 추적 모드에만 적용.
    var allowsHoverScreenSwitching: Bool {
        self == .followMouse
    }

    /// 연결된 각 화면에 작업표시줄을 하나씩 배치.
    var showsOnEveryDisplay: Bool {
        self == .allScreens
    }

    var mode: TaskbarScreenMode {
        switch self {
        case .followMouse: return .followMouse
        case .mainDisplay: return .mainDisplay
        case .pinned: return .pinned
        case .allScreens: return .allScreens
        }
    }

    var pinnedSelection: PinnedScreenSelection? {
        switch self {
        case .pinned(let selection): return selection
        case .followMouse, .mainDisplay, .allScreens: return nil
        }
    }
}

/// 단일 작업표시줄은 설정을 따르고, 화면별 작업표시줄은 해당 화면 UUID에 고정.
enum TaskbarUnitPlacement: Equatable {
    case followSettings
    case fixed(displayUUID: String)

    /// 주 디스플레이 모드는 메뉴 막대가 있는 첫 화면을, 고정 모드는 저장한 UUID를 기준으로 선택.
    func resolvedScreen<Screen>(
        placement: TaskbarScreenPlacement,
        screens: [Screen],
        uuid: (Screen) -> String?
    ) -> Screen? {
        let pinnedUUID: String
        switch self {
        case .fixed(let uuid):
            pinnedUUID = uuid
        case .followSettings:
            if placement == .mainDisplay { return screens.first }
            guard let selection = placement.pinnedSelection else { return nil }
            pinnedUUID = selection.uuid
        }
        // 고정한 화면이 분리되면 UUID를 유지한 채 첫 화면을 임시로 사용.
        return screens.first { uuid($0) == pinnedUUID } ?? screens.first
    }
}

enum TaskbarScreenResolution {
    /// 같은 이름의 화면에는 입력 순서대로 두 번째부터 번호 추가.
    static func displayTitles(names: [String]) -> [String] {
        var counts: [String: Int] = [:]
        for name in names {
            counts[name, default: 0] += 1
        }
        var seen: [String: Int] = [:]
        return names.map { name in
            guard counts[name, default: 0] > 1 else { return name }
            let ordinal = seen[name, default: 0] + 1
            seen[name] = ordinal
            return ordinal == 1 ? name : "\(name) (\(ordinal))"
        }
    }
}

/// 단일 화면과 다중 화면 배치 메뉴의 선택 상태.
struct TaskbarScreenMenuPresentation {
    /// 메뉴 항목은 선택한 모드와 화면 UUID를 토큰으로 저장.
    enum Selection: Equatable {
        case followMouse
        case mainDisplay
        case screen(uuid: String)
        case allScreens
        case allScreensMainAndOwning
        case allScreensPerDisplay

        private static let screenPrefix = "screen:"

        var token: String {
            switch self {
            case .followMouse: return "followMouse"
            case .mainDisplay: return "mainDisplay"
            case .allScreens: return "allScreens"
            case .allScreensMainAndOwning: return "allScreensMainAndOwning"
            case .allScreensPerDisplay: return "allScreensPerDisplay"
            case .screen(let uuid): return Self.screenPrefix + uuid
            }
        }

        /// 화면 토큰은 비어 있지 않은 UUID를 요구하고 알 수 없는 모드 이름은 거부.
        init?(token: String) {
            switch token {
            case "followMouse": self = .followMouse
            case "mainDisplay": self = .mainDisplay
            case "allScreens": self = .allScreens
            case "allScreensMainAndOwning": self = .allScreensMainAndOwning
            case "allScreensPerDisplay": self = .allScreensPerDisplay
            default:
                guard token.hasPrefix(Self.screenPrefix) else { return nil }
                let uuid = String(token.dropFirst(Self.screenPrefix.count))
                guard !uuid.isEmpty else { return nil }
                self = .screen(uuid: uuid)
            }
        }

        /// 특정 화면을 선택한 항목에서만 UUID 반환.
        var screenUUID: String? {
            if case .screen(let uuid) = self { return uuid }
            return nil
        }
    }

    struct Item: Equatable {
        let selection: Selection
        let title: String
        /// 포인터 추적 모드에는 화면 전환 조건을 설명하는 보조 문구 표시.
        let hint: String?
        let isChecked: Bool
    }

    /// 선택 가능한 화면과 배치 모드를 그룹으로 구분.
    enum Row: Equatable {
        case header(String)
        case separator
        case option(Item)
    }

    /// 고정 화면 이름 앞에 붙는 현지화된 문구.
    static var pinnedTitlePrefix: String {
        String(format: String(localized: "Pinned to %@"), "")
    }

    /// 서브메뉴 전체의 표시 여부.
    let isHidden: Bool
    let rows: [Row]
    /// 화면에 표시하는 순서대로 선택 항목 제공.
    var items: [Item] {
        rows.compactMap { row in
            if case let .option(item) = row { return item }
            return nil
        }
    }

    /// connectedScreens에는 같은 이름을 구분한 화면 이름과 UUID 전달.
    init(
        placement: TaskbarScreenPlacement,
        buttonScope: TaskbarDisplayButtonScope? = .allDisplays,
        connectedScreens: [(uuid: String, title: String)]
    ) {
        let pinned = placement.pinnedSelection
        // 외부 화면을 분리한 뒤에도 선택한 모드에서 포인터 추적으로 복귀할 수 있어야 함.
        isHidden = connectedScreens.count < 2 && placement == .followMouse

        var rows: [Row] = [
            .header(String(localized: "Single-display mode")),
            .option(
                Item(
                    selection: .followMouse,
                    title: String(localized: "Follows the pointer"),
                    hint: String(localized: "Hover a screen's bottom edge to switch"),
                    isChecked: placement == .followMouse
                )
            ),
            .option(
                Item(
                    selection: .mainDisplay,
                    title: String(localized: "Main display"),
                    hint: nil,
                    isChecked: placement == .mainDisplay
                )
            ),
        ]
        rows += connectedScreens.map { screen in
            .option(
                Item(
                    selection: .screen(uuid: screen.uuid),
                    title: String(format: String(localized: "Pinned to %@"), screen.title),
                    hint: nil,
                    isChecked: pinned?.uuid == screen.uuid
                )
            )
        }
        // 분리한 고정 화면도 선택 상태를 보존하고 다시 연결하면 자동 적용.
        if let pinned, !connectedScreens.contains(where: { $0.uuid == pinned.uuid }) {
            rows.append(
                .option(
                    Item(
                        selection: .screen(uuid: pinned.uuid),
                        title: String(
                            format: String(localized: "Pinned to %@"),
                            String(format: String(localized: "%@ (disconnected)"), pinned.name)
                        ),
                        hint: nil,
                        isChecked: true
                    )
                )
            )
        }
        // 여러 화면에서 같은 목록을 표시할지, 각 화면의 창만 표시할지 선택.
        rows.append(.separator)
        rows.append(.header(String(localized: "Multi-display mode")))
        if let buttonScope {
            let options: [(Selection, String, TaskbarDisplayButtonScope)] = [
                (.allScreens, String(localized: "Mirrored bars"), .allDisplays),
                (
                    .allScreensMainAndOwning, TaskbarDisplayButtonScope.mainAndOwningDisplay.displayName,
                    .mainAndOwningDisplay
                ),
                (.allScreensPerDisplay, String(localized: "Separate bar per display"), .owningDisplay),
            ]
            rows += options.map { selection, title, scope in
                .option(
                    Item(
                        selection: selection,
                        title: title,
                        hint: nil,
                        isChecked: placement == .allScreens && buttonScope == scope
                    )
                )
            }
        } else {
            rows.append(
                .option(
                    Item(
                        selection: .allScreens,
                        title: String(localized: "All displays"),
                        hint: nil,
                        isChecked: placement == .allScreens
                    )
                )
            )
        }
        self.rows = rows
    }
}
