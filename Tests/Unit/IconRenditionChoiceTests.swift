import XCTest

/// 아이콘의 목표 픽셀 크기에 맞는 원본과 드래그 중 대체 비트맵 선택 검증.
final class IconRenditionChoiceTests: XCTestCase {
    private typealias Rendition = IconRenditionChoice.Rendition

    /// AppIconResolver가 장식 배경이 포함된 작은 @1x 원본을 제외한 시스템 아이콘 목록.
    private let appIcon: [Rendition] = [
        .init(points: 16, pixels: 32), .init(points: 18, pixels: 36), .init(points: 24, pixels: 48),
        .init(points: 32, pixels: 64),
        .init(points: 128, pixels: 128), .init(points: 128, pixels: 256),
        .init(points: 256, pixels: 256), .init(points: 256, pixels: 512),
        .init(points: 512, pixels: 512), .init(points: 512, pixels: 1024),
        .init(points: 1024, pixels: 1024), .init(points: 1024, pixels: 2048),
    ]

    private func chosen(points: CGFloat, scale: CGFloat, in set: [Rendition]? = nil) -> Rendition? {
        let set = set ?? appIcon
        return IconRenditionChoice.sourceIndex(in: set, points: points, displayScale: scale).map { set[$0] }
    }

    func testPixelsRoundsTheTargetEdge() {
        XCTAssertEqual(IconRenditionChoice.pixels(points: 40 * 120 / 54, displayScale: 2), 178)
        XCTAssertEqual(IconRenditionChoice.pixels(points: 40 * 71 / 54, displayScale: 1), 53)
        XCTAssertEqual(IconRenditionChoice.pixels(points: 0, displayScale: 2), 1)
    }

    func testRetinaNativeSlotUsesThe128ptArtworkAt2x() {
        XCTAssertEqual(chosen(points: 40, scale: 2), Rendition(points: 128, pixels: 256))
    }

    func testRetinaTallestBarStillCoversInPixels() {
        // 88.89pt는 178px 필요. 확대가 필요한 128px 대신 128pt@2x의 256px 원본 선택.
        XCTAssertEqual(chosen(points: 40 * 120 / 54, scale: 2), Rendition(points: 128, pixels: 256))
    }

    func testOneXDisplayUsesThe128ptArtworkAt1xNotTheSmallArtworkAt2x() {
        // 53px 아이콘에 작은 32pt@2x 원본을 사용해 흐려지는 회귀 방지.
        XCTAssertEqual(chosen(points: 40 * 71 / 54, scale: 1), Rendition(points: 128, pixels: 128))
        XCTAssertEqual(chosen(points: 40 * 110 / 54, scale: 1), Rendition(points: 128, pixels: 128))
    }

    func testSmallTargetTakesTheSmallestCoveringArtworkEvenAtAnotherScale() {
        // 작은 @1x 원본이 제외됐으므로 1x 화면의 18pt 아이콘에도 @2x 원본 사용.
        XCTAssertEqual(chosen(points: 18, scale: 1), Rendition(points: 18, pixels: 36))
        XCTAssertEqual(chosen(points: 18, scale: 2), Rendition(points: 18, pixels: 36))
        // 1x 화면의 24pt 아이콘은 32pt보다 작은 24pt@2x 원본 선택.
        XCTAssertEqual(chosen(points: 24, scale: 1), Rendition(points: 24, pixels: 48))
    }

    func testNothingCoversFallsBackToTheLargestRendition() {
        XCTAssertEqual(chosen(points: 2000, scale: 2), Rendition(points: 1024, pixels: 2048))
        XCTAssertEqual(
            chosen(points: 40, scale: 2, in: [.init(points: 32, pixels: 32)]),
            Rendition(points: 32, pixels: 32)
        )
    }

    func testEmptyListHasNoSource() {
        XCTAssertNil(IconRenditionChoice.sourceIndex(in: [], points: 40, displayScale: 2))
    }

    func testStandInPrefersTheSmallestRenderedSizeThatCovers() {
        XCTAssertEqual(IconRenditionChoice.standInPixels(rendered: [80, 105, 178], target: 150), 178)
        XCTAssertEqual(IconRenditionChoice.standInPixels(rendered: [80, 105, 178], target: 90), 105)
        XCTAssertEqual(IconRenditionChoice.standInPixels(rendered: [80, 105, 178], target: 200), 178)
        XCTAssertNil(IconRenditionChoice.standInPixels(rendered: [], target: 90))
    }
}
