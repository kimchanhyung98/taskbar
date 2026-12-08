import AppKit
import ImageIO
import XCTest

@MainActor
final class TaskbarConfigurationTests: XCTestCase {
    func testSmallPNGPreservesEncodedBytesAcrossRepeatedNormalization() throws {
        let data = try imageData(width: 64, height: 32)
        XCTAssertEqual(try StartIconPNG.normalized(data), data)
        XCTAssertEqual(try StartIconPNG.normalized(StartIconPNG.normalized(data)), data)
    }

    func testLargePNGIsReducedWithItsAspectRatio() throws {
        let data = try imageData(width: 1024, height: 512)
        let normalized = try StartIconPNG.normalized(data)
        try assertIconSize(normalized, width: 256, height: 128)
        XCTAssertEqual(try StartIconPNG.normalized(normalized), normalized)
    }

    func testInvalidAndOversizedPNGDataIsRejected() throws {
        for data in [
            Data(),
            Data("not an image".utf8),
            try imageData(width: 32, height: 32, type: .jpeg),
            Data(repeating: 0, count: StartIconPNG.maximumBytes + 1),
        ] {
            XCTAssertThrowsError(try StartIconPNG.normalized(data)) { error in
                guard case ConfigurationError.invalid = error else {
                    return XCTFail("예상하지 않은 오류: \(error)")
                }
            }
        }
    }

    func testPNGDimensionsAreBoundedBeforeScaling() throws {
        try assertIconSize(StartIconPNG.normalized(imageData(width: 8192, height: 32)), width: 256, height: 1)
        XCTAssertThrowsError(try StartIconPNG.normalized(imageData(width: 8193, height: 1)))
        XCTAssertThrowsError(try StartIconPNG.normalized(imageData(width: 1, height: 8193)))
    }

    func testChangingStartIconKeepsImportedPNGAvailableAfterReload() throws {
        let suite = "TaskbarConfigurationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.startIcon, "default")
        XCTAssertNil(store.startIconPNG)
        let data = try StartIconPNG.normalized(imageData(width: 512, height: 256))
        store.setStartIcon("png", png: data)
        for key in ["png", "default", "win10", "win11", "launchpad", "apps", "grid", "apple", "menu", "unknown"] {
            store.setStartIcon(key)
            let reloaded = AppSettingsStore(defaults: defaults)
            XCTAssertEqual(reloaded.startIcon, key)
            XCTAssertEqual(reloaded.startIconPNG, data)
        }
        store.setStartIcon("png")
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.startIcon, "png")
        try assertIconSize(XCTUnwrap(reloaded.startIconPNG), width: 256, height: 128)
    }

    private func imageData(width: Int, height: Int, type: NSBitmapImageRep.FileType = .png) throws -> Data {
        let image = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        return try XCTUnwrap(image.representation(using: type, properties: [:]))
    }

    private func assertIconSize(_ data: Data, width: Int, height: Int) throws {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, height)
    }
}
