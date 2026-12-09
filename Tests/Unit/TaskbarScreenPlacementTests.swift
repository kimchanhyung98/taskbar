import XCTest

final class TaskbarScreenPlacementTests: XCTestCase {
    // MARK: - resolve

    func testPinnedAndMainPlacementsResolveAgainstSystemPrimaryOnTopologyChanges() {
        let pinned = TaskbarScreenPlacement.pinned(.init(uuid: "B", name: "External"))
        func target(_ placement: TaskbarScreenPlacement, _ screens: [String]) -> String? {
            TaskbarUnitPlacement.followSettings.resolvedScreen(placement: placement, screens: screens, uuid: { $0 })
        }

        XCTAssertEqual(target(pinned, ["A", "B", "C"]), "B")
        XCTAssertEqual(target(pinned, ["C", "A"]), "C")
        XCTAssertEqual(target(pinned, ["A", "C"]), "A")
        XCTAssertEqual(target(pinned, ["A", "C", "B"]), "B")
        XCTAssertNil(target(pinned, []))
        XCTAssertEqual(target(.mainDisplay, ["B", "A"]), "B")
        XCTAssertNil(target(.mainDisplay, []))
        XCTAssertNil(target(.followMouse, ["B", "A"]))
    }

    // MARK: - displayTitles

    func testDisplayTitlesUniqueNamesUntouched() {
        XCTAssertEqual(
            TaskbarScreenResolution.displayTitles(names: ["내장 디스플레이", "LG HDR 4K"]),
            ["내장 디스플레이", "LG HDR 4K"]
        )
    }

    func testDisplayTitlesNumbersDuplicatesFromSecondOccurrence() {
        XCTAssertEqual(
            TaskbarScreenResolution.displayTitles(names: ["LG HDR 4K", "LG HDR 4K", "내장 디스플레이", "LG HDR 4K"]),
            ["LG HDR 4K", "LG HDR 4K (2)", "내장 디스플레이", "LG HDR 4K (3)"]
        )
    }

    // MARK: - 배치 모드별 화면 전환과 표시 범위

    func testOnlyFollowMouseAllowsHoverScreenSwitching() {
        XCTAssertTrue(TaskbarScreenPlacement.followMouse.allowsHoverScreenSwitching)
        XCTAssertFalse(TaskbarScreenPlacement.mainDisplay.allowsHoverScreenSwitching)
        let pinned = TaskbarScreenPlacement.pinned(PinnedScreenSelection(uuid: "A", name: "LG"))
        XCTAssertFalse(pinned.allowsHoverScreenSwitching)
        XCTAssertFalse(TaskbarScreenPlacement.allScreens.allowsHoverScreenSwitching)
    }

    func testShowsOnEveryDisplayOnlyForAllScreensModes() {
        XCTAssertFalse(TaskbarScreenPlacement.followMouse.showsOnEveryDisplay)
        XCTAssertFalse(TaskbarScreenPlacement.pinned(PinnedScreenSelection(uuid: "A", name: "LG")).showsOnEveryDisplay)
        XCTAssertTrue(TaskbarScreenPlacement.allScreens.showsOnEveryDisplay)
        XCTAssertEqual(TaskbarScreenPlacement.allScreens.mode, .allScreens)
        XCTAssertNil(TaskbarScreenPlacement.allScreens.pinnedSelection)
    }

    func testModeAndSelectionAccessors() {
        XCTAssertEqual(TaskbarScreenPlacement.followMouse.mode, .followMouse)
        XCTAssertNil(TaskbarScreenPlacement.followMouse.pinnedSelection)
        let selection = PinnedScreenSelection(uuid: "A", name: "LG")
        XCTAssertEqual(TaskbarScreenPlacement.pinned(selection).mode, .pinned)
        XCTAssertEqual(TaskbarScreenPlacement.pinned(selection).pinnedSelection, selection)
    }

    // MARK: - 메뉴 막대의 화면 선택 항목 표시

    private let screens = [(uuid: "A", title: "내장 디스플레이"), (uuid: "B", title: "LG HDR 4K")]

    func testMenuHiddenWithSingleScreenAndFollowMouse() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .followMouse,
            connectedScreens: [(uuid: "A", title: "내장 디스플레이")]
        )
        XCTAssertTrue(presentation.isHidden)
    }

    /// 고정한 외장 화면을 분리해도 배치 메뉴를 유지해 마우스 따라가기로 전환 가능.
    func testMenuVisibleWithSingleScreenWhilePinned() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .pinned(PinnedScreenSelection(uuid: "B", name: "LG HDR 4K")),
            connectedScreens: [(uuid: "A", title: "내장 디스플레이")]
        )
        XCTAssertFalse(presentation.isHidden)
    }

    func testMenuVisibleWithTwoScreens() {
        let presentation = TaskbarScreenMenuPresentation(placement: .followMouse, connectedScreens: screens)
        XCTAssertFalse(presentation.isHidden)
    }

    func testMainDisplayStaysSelectedAndSelectableAfterDisconnect() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .mainDisplay,
            connectedScreens: [(uuid: "A", title: "Built-in")]
        )
        XCTAssertFalse(presentation.isHidden)
        let checked = presentation.items.filter(\.isChecked)
        XCTAssertEqual(checked.map(\.selection), [.mainDisplay])
        XCTAssertEqual(checked.first?.title, String(localized: "Main display"))
    }

    func testFollowMouseIsFirstItemAndCheckedWhenNotPinned() {
        let presentation = TaskbarScreenMenuPresentation(placement: .followMouse, connectedScreens: screens)
        XCTAssertEqual(presentation.items.count, 7)
        XCTAssertEqual(presentation.items[0].selection, .followMouse)
        XCTAssertTrue(presentation.items[0].isChecked)
        XCTAssertEqual(
            presentation.items.map(\.selection),
            [
                .followMouse, .mainDisplay, .screen(uuid: "A"), .screen(uuid: "B"), .allScreens,
                .allScreensMainAndOwning, .allScreensPerDisplay,
            ]
        )
        XCTAssertEqual(presentation.items.filter(\.isChecked).count, 1)
    }

    func testPinnedScreenIsTheOnlyCheckedItem() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .pinned(PinnedScreenSelection(uuid: "B", name: "LG HDR 4K")),
            connectedScreens: screens
        )
        XCTAssertEqual(presentation.items.count, 7)
        XCTAssertFalse(presentation.items[0].isChecked)
        XCTAssertEqual(presentation.items.filter(\.isChecked).map(\.selection), [.screen(uuid: "B")])
    }

    /// 고정한 화면이 없어도 선택한 항목을 끝에 추가해 기존 설정 유지.
    func testAbsentPinnedScreenGetsTrailingCheckedItem() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .pinned(PinnedScreenSelection(uuid: "Z", name: "Dell U2720Q")),
            connectedScreens: screens
        )
        XCTAssertEqual(presentation.items.count, 8)
        // 연결 해제된 고정 화면도 단일 화면 그룹 안에서 연결된 화면 뒤에 배치.
        XCTAssertEqual(presentation.items[4].selection, .screen(uuid: "Z"))
        XCTAssertEqual(presentation.items.filter(\.isChecked).map(\.selection), [.screen(uuid: "Z")])
        // 번역 문구와 무관하게 해당 화면 이름이 제목에 포함되는지 검증.
        XCTAssertTrue(presentation.items[4].title.contains("Dell U2720Q") == true)
    }

    /// 연결 여부와 관계없이 화면 행에 "Pinned to <name>" 형식 적용.
    func testScreenRowsCarryThePinnedPrefix() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .pinned(PinnedScreenSelection(uuid: "Z", name: "Dell U2720Q")),
            connectedScreens: screens
        )
        let pinnedFormat = String(localized: "Pinned to %@")
        XCTAssertEqual(presentation.items[2].title, String(format: pinnedFormat, "내장 디스플레이"))
        XCTAssertEqual(presentation.items[3].title, String(format: pinnedFormat, "LG HDR 4K"))
        XCTAssertEqual(
            presentation.items[4].title,
            String(format: pinnedFormat, String(format: String(localized: "%@ (disconnected)"), "Dell U2720Q"))
        )
    }

    /// 마우스 따라가기 항목에만 화면 아래쪽 대기 동작을 설명하는 보조 문구 표시.
    func testOnlyFollowMouseHasHint() {
        let presentation = TaskbarScreenMenuPresentation(placement: .followMouse, connectedScreens: screens)
        XCTAssertEqual(presentation.items[0].hint, String(localized: "Hover a screen's bottom edge to switch"))
        XCTAssertEqual(presentation.items.dropFirst().compactMap(\.hint), [])
    }

    /// 보조 문구 정렬에 사용하는 접두사와 실제 화면 행의 시작 문구 일치.
    func testPinnedTitlePrefixIsTheStartOfEveryScreenRow() {
        let presentation = TaskbarScreenMenuPresentation(placement: .followMouse, connectedScreens: screens)
        let prefix = TaskbarScreenMenuPresentation.pinnedTitlePrefix
        XCTAssertFalse(prefix.isEmpty)
        XCTAssertEqual(presentation.items[2].title, prefix + "내장 디스플레이")
        XCTAssertEqual(presentation.items[3].title, prefix + "LG HDR 4K")
    }

    // MARK: - 여러 디스플레이

    func testAllScreensIsTheOnlyCheckedItemAndSitsAfterScreens() {
        let presentation = TaskbarScreenMenuPresentation(placement: .allScreens, connectedScreens: screens)
        XCTAssertEqual(presentation.items.filter(\.isChecked).map(\.selection), [.allScreens])
        // 모든 화면 모드 세 항목은 개별 화면 선택 뒤에 배치.
        XCTAssertEqual(
            presentation.items.map(\.selection).suffix(3),
            [.allScreens, .allScreensMainAndOwning, .allScreensPerDisplay]
        )
    }

    /// 모든 화면 모드에서 화면이 하나만 남아도 다른 배치로 전환할 수 있도록 메뉴 유지.
    func testMenuVisibleWithSingleScreenWhileAllScreens() {
        let presentation = TaskbarScreenMenuPresentation(
            placement: .allScreens,
            connectedScreens: [(uuid: "A", title: "내장 디스플레이")]
        )
        XCTAssertFalse(presentation.isHidden)
    }

    func testSettingsShowsOneSelectedAllDisplaysLocationAcrossWindowFilterModes() {
        let settings = TaskbarScreenMenuPresentation(
            placement: .allScreens,
            buttonScope: nil,
            connectedScreens: screens
        )
        XCTAssertEqual(settings.items.filter(\.isChecked).map(\.selection), [.allScreens])
        XCTAssertEqual(settings.items.last?.title, String(localized: "All displays"))
        XCTAssertFalse(
            settings.items.contains {
                $0.selection == .allScreensMainAndOwning || $0.selection == .allScreensPerDisplay
            }
        )

        let menu = TaskbarScreenMenuPresentation(
            placement: .allScreens,
            buttonScope: .mainAndOwningDisplay,
            connectedScreens: screens
        )
        XCTAssertEqual(menu.items.filter(\.isChecked).map(\.selection), [.allScreensMainAndOwning])
    }

    /// 화면별 창 표시 항목은 항상 제공하고 선택한 경우에만 체크.
    func testPerDisplayRowAlwaysPresentCheckedOnlyWhenSelected() {
        let plain = TaskbarScreenMenuPresentation(placement: .followMouse, connectedScreens: screens)
        XCTAssertEqual(plain.items.last?.selection, .allScreensPerDisplay)
        XCTAssertEqual(plain.items.filter(\.isChecked).map(\.selection), [.followMouse])
        let selected = TaskbarScreenMenuPresentation(
            placement: .allScreens,
            buttonScope: .owningDisplay,
            connectedScreens: screens
        )
        XCTAssertEqual(selected.items.filter(\.isChecked).map(\.selection), [.allScreensPerDisplay])
    }

    /// 단일 화면 그룹 뒤에 다중 화면 그룹 배치. 연결 해제된 고정 화면도 단일 화면 그룹에 포함.
    func testRowsSplitIntoTwoTitledGroups() {
        typealias Row = TaskbarScreenMenuPresentation.Row
        let presentation = TaskbarScreenMenuPresentation(
            placement: .pinned(PinnedScreenSelection(uuid: "Z", name: "Dell U2720Q")),
            connectedScreens: screens
        )
        let kinds: [String] = presentation.rows.map { row in
            switch row {
            case .header: return "header"
            case .separator: return "separator"
            case .option(let item): return item.selection.token
            }
        }
        XCTAssertEqual(
            kinds,
            [
                "header", "followMouse", "mainDisplay", "screen:A", "screen:B", "screen:Z",
                "separator",
                "header", "allScreens", "allScreensMainAndOwning", "allScreensPerDisplay",
            ]
        )
        let headers = presentation.rows.compactMap { row -> String? in
            if case let .header(title) = row { return title }
            return nil
        }
        XCTAssertEqual(headers.count, 2)
        XCTAssertNotEqual(headers[0], headers[1])
        XCTAssertFalse(headers.contains { $0.isEmpty })
    }

    func testSelectionTokenRoundTrips() {
        typealias Selection = TaskbarScreenMenuPresentation.Selection
        let all: [Selection] = [
            .followMouse, .mainDisplay, .allScreens, .allScreensMainAndOwning, .allScreensPerDisplay,
            .screen(uuid: "37D8832A-2D66-02CA-B9F7-8F30A301B230"),
        ]
        for selection in all {
            XCTAssertEqual(Selection(token: selection.token), selection)
        }
        XCTAssertNil(Selection(token: "screen:"))
        XCTAssertNil(Selection(token: "garbage"))
        XCTAssertEqual(Selection.screen(uuid: "A").screenUUID, "A")
        XCTAssertNil(Selection.allScreens.screenUUID)
    }
}
