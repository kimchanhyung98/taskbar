import XCTest

/// 固定文件夹 chip 拖动松手落点分类（FolderChipDropZone.classify）。
/// 布局假定："strip" 局部坐标,可见区域 0..400 x 0..92；固定区占右端 200..400，
/// 它左边是窗口区和消息区。
final class FolderChipDropZoneTests: XCTestCase {
    private let stripVisibleRect = CGRect(x: 0, y: 0, width: 400, height: 92)
    private let folderZoneMinX: CGFloat = 200
    private let screenRect = CGRect(x: 100, y: 500, width: 400, height: 92)

    private func classify(_ x: CGFloat, _ y: CGFloat = 40) -> FolderChipDropZone {
        FolderChipDropZone.classify(
            point: CGPoint(x: x, y: y),
            stripVisibleRect: stripVisibleRect,
            folderZoneMinX: folderZoneMinX
        )
    }

    func testEverythingFromTheZoneEdgeToTheBarEndIsFolderZone() {
        XCTAssertEqual(classify(200), .folderZone)
        XCTAssertEqual(classify(300), .folderZone)
        XCTAssertEqual(classify(399.9), .folderZone)
    }

    func testLeftOfTheZoneInsideTheStripIsLiveZone() {
        XCTAssertEqual(classify(199.9), .liveZone)
        XCTAssertEqual(classify(100), .liveZone)
        XCTAssertEqual(classify(0), .liveZone)
    }

    func testOutsideTheStripWinsWithNoBuffer() {
        // owner 反馈：命中范围按可见区域算，不留大缓冲区——紧贴边界外就该判定为移出。
        XCTAssertEqual(classify(-10), .outsideStrip)
        XCTAssertEqual(classify(400.5), .outsideStrip)
        XCTAssertEqual(classify(300, -5), .outsideStrip)
        XCTAssertEqual(classify(300, 100), .outsideStrip)
    }

    func testScreenPointsConvertToStripSpace() {
        let geometry = FolderChipDropGeometry(stripScreenRect: screenRect, folderZoneMinX: folderZoneMinX)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 350, y: 552)), .folderZone)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 250, y: 552)), .liveZone)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 501, y: 552)), .outsideStrip)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 350, y: 600)), .outsideStrip)
    }

    func testZoneEdgeSurvivesTheOnlyFolderCollapsingOffTheBar() {
        for collapsed in [true, false] {
            XCTAssertEqual(
                FolderChipDropZone.zoneMinX(folderMinX: 200, draggedSlotCollapsed: collapsed, stripWidth: 400),
                200
            )
        }
        XCTAssertNil(FolderChipDropZone.zoneMinX(folderMinX: nil, draggedSlotCollapsed: false, stripWidth: 400))
        XCTAssertEqual(FolderChipDropZone.zoneMinX(folderMinX: nil, draggedSlotCollapsed: true, stripWidth: 400), 400)
    }

    func testOnlyFolderDraggedOffTheBarStillUnpins() {
        let minX = FolderChipDropZone.zoneMinX(folderMinX: nil, draggedSlotCollapsed: true, stripWidth: 400)!
        let geometry = FolderChipDropGeometry(stripScreenRect: screenRect, folderZoneMinX: minX)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 300, y: 700)), .outsideStrip)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 250, y: 552)), .liveZone)
    }

    func testUnmeasuredStripIsOutside() {
        let geometry = FolderChipDropGeometry(stripScreenRect: .zero, folderZoneMinX: folderZoneMinX)
        XCTAssertEqual(geometry.classify(screenPoint: CGPoint(x: 350, y: 552)), .outsideStrip)
    }
}
