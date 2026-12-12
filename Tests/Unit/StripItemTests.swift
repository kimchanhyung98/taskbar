import CoreGraphics
import XCTest

final class StripItemTests: XCTestCase {
    func testStripItemKeepsSingleWindowTitle() {
        let record = WindowRecord(
            id: WindowID(rawValue: "cg-chrome-1"),
            appID: AppID(rawValue: "com.google.Chrome"),
            pid: 101,
            bundleIdentifier: "com.google.Chrome",
            title: "Chrome",
            bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            status: .inactive
        )

        let items = StripItem.items(from: retainedSnapshot(record))

        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "Chrome")
        XCTAssertEqual(items[0].sameAppCardCount, 1)
    }

    func testStripItemsShowTitlesForMultipleCardsFromSameApp() {
        let first = WindowRecord(
            id: WindowID(rawValue: "cg-chrome-1"),
            appID: AppID(rawValue: "com.google.Chrome"),
            pid: 101,
            bundleIdentifier: "com.google.Chrome",
            title: "First",
            bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            status: .inactive
        )
        let second = WindowRecord(
            id: WindowID(rawValue: "cg-chrome-2"),
            appID: AppID(rawValue: "com.google.Chrome"),
            pid: 101,
            bundleIdentifier: "com.google.Chrome",
            title: "Second",
            bounds: CGRect(x: 20, y: 20, width: 800, height: 600),
            status: .active
        )

        let items = StripItem.items(from: retainedSnapshot(first, second))

        XCTAssertEqual(items.map(\.title), ["First", "Second"])
        XCTAssertEqual(items.map(\.sameAppCardCount), [2, 2])
    }

    func testStripItemsGroupFallbacksByAppIDWhenBundleIsMissing() {
        let first = WindowRecord(
            id: WindowID(rawValue: "fallback-1"),
            appID: AppID(rawValue: "fallback-app"),
            pid: 201,
            bundleIdentifier: nil,
            title: "First",
            bounds: nil,
            status: .inactive
        )
        let second = WindowRecord(
            id: WindowID(rawValue: "fallback-2"),
            appID: AppID(rawValue: "fallback-app"),
            pid: 202,
            bundleIdentifier: nil,
            title: "Second",
            bounds: nil,
            status: .inactive
        )

        let items = StripItem.items(from: retainedSnapshot(first, second))

        XCTAssertEqual(items.map(\.title), ["First", "Second"])
        XCTAssertEqual(items.map(\.sameAppCardCount), [2, 2])
    }

    func testStripItemsKeepTitlesForDifferentSingleAppCards() {
        let chrome = WindowRecord(
            id: WindowID(rawValue: "cg-chrome-1"),
            appID: AppID(rawValue: "com.google.Chrome"),
            pid: 101,
            bundleIdentifier: "com.google.Chrome",
            title: "Chrome",
            bounds: CGRect(x: 0, y: 0, width: 800, height: 600),
            status: .inactive
        )
        let terminal = WindowRecord(
            id: WindowID(rawValue: "cg-terminal-1"),
            appID: AppID(rawValue: "com.apple.Terminal"),
            pid: 102,
            bundleIdentifier: "com.apple.Terminal",
            title: "Terminal",
            bounds: CGRect(x: 20, y: 20, width: 800, height: 600),
            status: .inactive
        )

        let items = StripItem.items(from: retainedSnapshot(chrome, terminal))

        XCTAssertEqual(items.map(\.title), ["Chrome", "Terminal"])
        XCTAssertEqual(items.map(\.sameAppCardCount), [1, 1])
    }

    // MARK: - macOS 창 탭 그룹

    func testStripItemsMergeNativeTabGroupWithIdenticalFrame() {
        // Ghostty에서 두 탭이 같은 프레임을 공유한 사례.
        let frame = CGRect(x: 172, y: 87, width: 1191, height: 831)
        let tabA = WindowRecord(
            id: WindowID(rawValue: "cgw-240522"),
            appID: AppID(rawValue: "com.mitchellh.ghostty"),
            pid: 30201,
            bundleIdentifier: "com.mitchellh.ghostty",
            title: "공동 작업",
            bounds: frame,
            status: .inactive,
            cgWindowID: 240522,
            groupID: "tabgrp-30201-s1"
        )
        let tabB = WindowRecord(
            id: WindowID(rawValue: "cgw-249469"),
            appID: AppID(rawValue: "com.mitchellh.ghostty"),
            pid: 30201,
            bundleIdentifier: "com.mitchellh.ghostty",
            title: "Dock 기획",
            bounds: frame,
            status: .active,
            cgWindowID: 249469,
            groupID: "tabgrp-30201-s1"
        )

        let items = StripItem.items(from: retainedSnapshot(tabA, tabB))

        XCTAssertEqual(items.count, 1)
        let chip = items[0]
        XCTAssertEqual(Set(chip.memberWindowIDs), ["cgw-240522", "cgw-249469"])
        // 같은 앱에 속한 카드는 탭 그룹을 합친 뒤에 집계.
        XCTAssertEqual(chip.sameAppCardCount, 1)
        // 활성 탭이 달라져도 SwiftUI에서는 같은 작업으로 식별.
        XCTAssertEqual(chip.id, "tabgrp-30201-s1")
        // 동작과 제목은 현재 선택된 탭을 따름.
        XCTAssertEqual(chip.actionWindowID, "cgw-249469")
        XCTAssertEqual(chip.title, "Dock 기획")
    }

    func testStripItemsBackgroundedTabGroupRepresentsVisibleTab() {
        // 백그라운드 앱의 탭 그룹은 활성 표시가 없을 수 있음. 최소화되지 않은 탭을 대표로 선택해야 제목이 맞음.
        let frame = CGRect(x: 82, y: 107, width: 1191, height: 809)
        let bgLow = WindowRecord(  // 최소 창 번호를 가진 탭은 현재 최소화 상태.
            id: WindowID(rawValue: "cgw-249469"),
            appID: AppID(rawValue: "com.mitchellh.ghostty"),
            pid: 30201,
            bundleIdentifier: "com.mitchellh.ghostty",
            title: "Dock 기획",
            bounds: frame,
            status: .minimized,
            cgWindowID: 249469,
            groupID: "tabgrp-30201-s1"
        )
        let visible = WindowRecord(  // 앱이 백그라운드여도 이 탭은 표시 상태.
            id: WindowID(rawValue: "cgw-254022"),
            appID: AppID(rawValue: "com.mitchellh.ghostty"),
            pid: 30201,
            bundleIdentifier: "com.mitchellh.ghostty",
            title: "작업 기록",
            bounds: frame,
            status: .inactive,
            cgWindowID: 254022,
            groupID: "tabgrp-30201-s1"
        )
        let bgHigh = WindowRecord(
            id: WindowID(rawValue: "cgw-253982"),
            appID: AppID(rawValue: "com.mitchellh.ghostty"),
            pid: 30201,
            bundleIdentifier: "com.mitchellh.ghostty",
            title: "회의 메모",
            bounds: frame,
            status: .minimized,
            cgWindowID: 253982,
            groupID: "tabgrp-30201-s1"
        )

        let items = StripItem.items(from: retainedSnapshot(bgLow, visible, bgHigh))

        XCTAssertEqual(items.count, 1)
        let chip = items[0]
        // 탭 그룹의 안정적인 ID를 유지.
        XCTAssertEqual(chip.id, "tabgrp-30201-s1")
        // 제목과 입력 대상은 보이는 탭을 따름.
        XCTAssertEqual(chip.title, "작업 기록")
        XCTAssertEqual(chip.actionWindowID, "cgw-254022")
    }

    func testStripItemsDoNotMergeWhenFrameDiffers() {
        // 같은 앱에서 프레임 높이가 다른 두 창은 별도 작업으로 표시.
        let a = WindowRecord(
            id: WindowID(rawValue: "cgw-1"),
            appID: AppID(rawValue: "com.google.Chrome"),
            pid: 64774,
            bundleIdentifier: "com.google.Chrome",
            title: "A",
            bounds: CGRect(x: 0, y: 33, width: 1512, height: 862),
            status: .inactive,
            cgWindowID: 1
        )
        let b = WindowRecord(
            id: WindowID(rawValue: "cgw-2"),
            appID: AppID(rawValue: "com.google.Chrome"),
            pid: 64774,
            bundleIdentifier: "com.google.Chrome",
            title: "B",
            bounds: CGRect(x: 0, y: 33, width: 1512, height: 887),
            status: .inactive,
            cgWindowID: 2
        )

        let items = StripItem.items(from: retainedSnapshot(a, b))

        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.map(\.memberWindowIDs.count), [1, 1])
    }

    func testStripItemsDoNotMergeAcrossDifferentApps() {
        // 서로 다른 앱의 창은 프레임이 같더라도 독립된 작업으로 표시.
        let frame = CGRect(x: 0, y: 32, width: 2560, height: 1410)
        let ai = WindowRecord(
            id: WindowID(rawValue: "cgw-10"),
            appID: AppID(rawValue: "com.adobe.illustrator"),
            pid: 65589,
            bundleIdentifier: "com.adobe.illustrator",
            title: "AI",
            bounds: frame,
            status: .inactive,
            cgWindowID: 10
        )
        let ps = WindowRecord(
            id: WindowID(rawValue: "cgw-11"),
            appID: AppID(rawValue: "com.adobe.Photoshop"),
            pid: 55311,
            bundleIdentifier: "com.adobe.Photoshop",
            title: "PS",
            bounds: frame,
            status: .inactive,
            cgWindowID: 11
        )

        let items = StripItem.items(from: retainedSnapshot(ai, ps))

        XCTAssertEqual(items.count, 2)
    }

    private func retainedSnapshot(_ records: WindowRecord...) -> DockSnapshot {
        DockSnapshot(
            windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
            orderedWindowIDs: records.map(\.id)
        )
    }
}
