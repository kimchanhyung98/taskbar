import CoreGraphics
import Foundation
import ScreenCaptureKit
import XCTest

final class WindowPreviewCaptureTests: XCTestCase {
    private func pixel(width: Int = 1, height: Int = 1) throws -> CGImage {
        try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        )
    }

    func testOffScreenWindowSizeRequiresBothWindowNumberAndOwner() {
        let rect = CGRect(x: -20, y: 80, width: 450, height: 800)
        let info: [String: Any] = [
            kCGWindowNumber as String: 55,
            kCGWindowOwnerPID as String: 42,
            kCGWindowBounds as String: rect.dictionaryRepresentation,
            kCGWindowIsOnscreen as String: false,
        ]
        let size = WindowPreviewCapture.windowSize(ownerPID: 42, windowID: 55) { ids in
            XCTAssertEqual(CFArrayGetCount(ids), 1)
            XCTAssertEqual(UInt(bitPattern: CFArrayGetValueAtIndex(ids, 0)), 55)
            return [info]
        }
        XCTAssertEqual(size, rect.size)
        XCTAssertNil(WindowPreviewCapture.windowSize(ownerPID: 43, windowID: 55) { _ in [info] })
        XCTAssertNil(WindowPreviewCapture.windowSize(ownerPID: 42, windowID: 56) { _ in [info] })
        XCTAssertNil(WindowPreviewCapture.windowSize(ownerPID: 42, windowID: 55) { _ in [] })
        XCTAssertNil(WindowPreviewCapture.windowSize(ownerPID: 42, windowID: 55) { _ in nil })
    }

    func testFitsWidthOrHeightAndAppliesThePanelScaleOnce() {
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 1600, height: 900), scale: 2),
            CGSize(width: 512, height: 288)
        )
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 600, height: 1000), scale: 1.5),
            CGSize(width: 230, height: 383)
        )
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 40, height: 30), scale: 2),
            CGSize(width: 80, height: 60)
        )
    }

    func testPixelDimensionsStayValidForExtremeAspectRatiosAndScales() {
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 1, height: 100_000), scale: 2),
            CGSize(width: 1, height: 512)
        )
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 2560, height: 1600), scale: .greatestFiniteMagnitude),
            CGSize(width: 1024, height: 640)
        )
        for scale in [CGFloat.nan, .infinity, -1, 0, 0.0001] {
            XCTAssertNil(WindowPreviewCapture.pixelSize(for: CGSize(width: 16, height: 9), scale: scale))
        }
        for size in [
            CGSize.zero, CGSize(width: -1, height: 1), CGSize(width: 1, height: CGFloat.nan),
            CGSize(width: CGFloat.infinity, height: 1),
        ] {
            XCTAssertNil(WindowPreviewCapture.pixelSize(for: size, scale: 2))
        }
    }

    func testLiveCanvasCanFitAResizedWindowAtThePanelResolution() {
        XCTAssertEqual(WindowPreviewCapture.maximumPixelSize(scale: 2), CGSize(width: 512, height: 512))
        XCTAssertEqual(WindowPreviewCapture.maximumPixelSize(scale: 8), CGSize(width: 1024, height: 1024))
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 900, height: 1600), scale: 2),
            CGSize(width: 288, height: 512)
        )
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 500, height: 16), scale: 2),
            CGSize(width: 500, height: 16)
        )
        XCTAssertEqual(
            WindowPreviewCapture.pixelSize(for: CGSize(width: 16, height: 500), scale: 2),
            CGSize(width: 16, height: 500)
        )
    }

    func testInvalidOrAlreadyCancelledRequestsHaveNoImage() async {
        let noOwner = await WindowPreviewCapture.image(ownerPID: 0, windowID: 1, scale: 2)
        let noWindow = await WindowPreviewCapture.image(ownerPID: getpid(), windowID: kCGNullWindowID, scale: 2)
        let invalidScale = await WindowPreviewCapture.image(ownerPID: getpid(), windowID: 1, scale: .nan)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await WindowPreviewCapture.image(ownerPID: getpid(), windowID: 1, scale: 2)
        }.value
        XCTAssertNil(noOwner)
        XCTAssertNil(noWindow)
        XCTAssertNil(invalidScale)
        XCTAssertNil(cancelled)
    }

    @MainActor
    func testStillRefreshAndLiveShareOnePreparedWindowUntilClosed() async throws {
        let image = try pixel()
        let target = FixtureTarget { image }
        var lookups = 0
        let source = WindowPreviewCapture.Source {
            lookups += 1
            return target
        }
        XCTAssertEqual(lookups, 0)
        XCTAssertFalse(source.canPresentLiveFrame)
        let first = await source.image()
        let second = await source.image()
        XCTAssertTrue(first === image && second === image)
        var frames = source.liveFrames().makeAsyncIterator()
        XCTAssertTrue(source.canPresentLiveFrame)
        target.frames?.yield(image)
        let live = await frames.next()
        XCTAssertTrue(live === image)
        XCTAssertEqual(lookups, 1)
        source.close()
        XCTAssertFalse(source.canPresentLiveFrame)
        let end = await frames.next()
        let afterClose = await source.image()
        XCTAssertNil(end)
        XCTAssertNil(afterClose)
        XCTAssertEqual(target.stops, 1)
        XCTAssertEqual(lookups, 1)
    }

    @MainActor
    func testSwitchWaitsForPreviousStreamStopAndSkipsSupersededLookup() async throws {
        let image = try pixel()
        for dismissWhileWaiting in [false, true] {
            let waiting = expectation(description: "previous stream is stopping")
            var stopped: CheckedContinuation<Void, Never>?
            var lookups = 0
            let target = FixtureTarget { image }
            let source = WindowPreviewCapture.Source(
                waitForStreamStop: {
                    await withCheckedContinuation {
                        stopped = $0
                        waiting.fulfill()
                    }
                },
                prepare: {
                    lookups += 1
                    return target
                }
            )
            let capture = Task { await source.image() }
            await fulfillment(of: [waiting], timeout: 2)
            XCTAssertEqual(lookups, 0)
            if dismissWhileWaiting { source.close() }
            try XCTUnwrap(stopped).resume()
            let result = await capture.value
            XCTAssertEqual(lookups, dismissWhileWaiting ? 0 : 1)
            XCTAssertTrue(dismissWhileWaiting ? result == nil : result === image)
            source.close()
        }
    }

    @MainActor
    func testCloseDiscardsAnImageReturnedByAnUncancelledSystemCall() async throws {
        let started = expectation(description: "capturing")
        var response: CheckedContinuation<CGImage?, Never>?
        let target = FixtureTarget {
            await withCheckedContinuation {
                response = $0
                started.fulfill()
            }
        }
        let source = WindowPreviewCapture.Source { target }
        let request = Task { await source.image() }
        await fulfillment(of: [started], timeout: 2)
        let callback = try XCTUnwrap(response)
        let image = try pixel()
        source.close()
        callback.resume(returning: image)
        let stale = await request.value
        XCTAssertNil(stale)
    }

    func testBufferedFrameBecomesIneligibleAsSoonAsNativeOutputFinishes() async throws {
        guard #available(macOS 14.0, *) else { return }
        let image = try pixel()
        let (frames, continuation) = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let output = WindowPreviewFrameOutput(continuation: continuation, width: 1, height: 1, permission: { true })
        continuation.yield(image)
        output.finish()
        XCTAssertFalse(output.canPresentLiveFrame)
        var iterator = frames.makeAsyncIterator()
        let buffered = await iterator.next()
        XCTAssertTrue(buffered === image)
    }

    func testResizedLiveWindowCropsToContentInOutputPixels() throws {
        guard #available(macOS 14.0, *) else { return }
        let image = try pixel(width: 512, height: 256)
        func crop(_ rect: CGRect) -> CGImage? {
            WindowPreviewFrameOutput.contentImage(
                image,
                info: [.contentRect: rect.dictionaryRepresentation, .scaleFactor: 2.0, .contentScale: 0.35556]
            )
        }
        XCTAssertTrue(crop(CGRect(x: 0, y: 0, width: 256.00001, height: 128.00001)) === image)
        let portrait = try XCTUnwrap(crop(CGRect(x: 0, y: 0, width: 64.00001, height: 128.00001)))
        XCTAssertEqual(portrait.width, 128)
        XCTAssertEqual(portrait.height, 256)
        XCTAssertNil(crop(.zero))
        XCTAssertNil(crop(CGRect(x: -5, y: 0, width: 80, height: 80)))
        XCTAssertNil(crop(CGRect(x: 0, y: 0, width: 300, height: 160)))
        XCTAssertNil(WindowPreviewFrameOutput.contentImage(image, info: [:]))
    }

    @available(macOS 14.0, *)
    private func frame(status: SCFrameStatus, validRect: Bool = true) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                8,
                8,
                kCVPixelFormatType_32BGRA,
                nil,
                &pixelBuffer
            ),
            kCVReturnSuccess
        )
        let buffer = try XCTUnwrap(pixelBuffer)
        var format: CMVideoFormatDescription?
        XCTAssertEqual(
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: buffer,
                formatDescriptionOut: &format
            ),
            noErr
        )
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: buffer,
                formatDescription: try XCTUnwrap(format),
                sampleTiming: &timing,
                sampleBufferOut: &sample
            ),
            noErr
        )
        let frame = try XCTUnwrap(sample)
        let attachments = try XCTUnwrap(
            CMSampleBufferGetSampleAttachmentsArray(frame, createIfNecessary: true) as? [NSMutableDictionary]
        )
        attachments[0][SCStreamFrameInfo.status.rawValue] = status.rawValue
        attachments[0][SCStreamFrameInfo.contentRect.rawValue] =
            (validRect ? CGRect(x: 0, y: 0, width: 8, height: 8) : .zero).dictionaryRepresentation
        attachments[0][SCStreamFrameInfo.scaleFactor.rawValue] = 1.0
        return frame
    }

    func testFullScreenTransitionFramesReleaseTheStreamAndRejectBadContent() throws {
        guard #available(macOS 14.0, *) else { return }
        for status in [SCFrameStatus.complete, .started, .idle, .blank, .suspended, .stopped] {
            for validRect in [true, false] {
                let frame = try frame(status: status, validRect: validRect)
                let (_, continuation) = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let output = WindowPreviewFrameOutput(
                    continuation: continuation,
                    width: 8,
                    height: 8,
                    permission: { true }
                )
                output.receive(frame)
                let valid = status == .idle || ((status == .complete || status == .started) && validRect)
                XCTAssertEqual(output.canPresentLiveFrame, valid, "\(status) rect=\(validRect)")
                output.finish()
            }
        }
    }

    func testLiveStreamWithNoFirstFrameEndsInsteadOfKeepingAnOldScreenshot() async {
        guard #available(macOS 14.0, *) else { return }
        let (frames, continuation) = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let output = WindowPreviewFrameOutput(continuation: continuation, width: 1, height: 1, permission: { true })
        let ended = expectation(description: "stream without frames ends")
        let consumer = Task {
            for await _ in frames { XCTFail("Unexpected frame") }
            ended.fulfill()
        }
        await fulfillment(of: [ended], timeout: 4)
        XCTAssertFalse(output.canPresentLiveFrame)
        output.finish()
        consumer.cancel()
    }

    func testLivePermissionLossFinishesEvenWithoutAnyNewFrames() async throws {
        guard #available(macOS 14.0, *) else { return }
        let permission = CapturePermission()
        let accepted = expectation(description: "first frame accepted while permission is granted")
        let ended = expectation(description: "permission revoked on a static window")
        let (frames, continuation) = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let output = WindowPreviewFrameOutput(
            continuation: continuation,
            width: 8,
            height: 8,
            permission: { permission.isGranted }
        )
        defer { output.finish() }
        let consumer = Task {
            for await image in frames {
                XCTAssertEqual(image.width, 8)
                XCTAssertEqual(image.height, 8)
                accepted.fulfill()
            }
            ended.fulfill()
        }
        let sample = try frame(status: .complete)
        output.queue.sync { output.receive(sample) }
        await fulfillment(of: [accepted], timeout: 1)
        XCTAssertTrue(output.canPresentLiveFrame)
        permission.revoke()
        await fulfillment(of: [ended], timeout: 3)
        XCTAssertFalse(output.canPresentLiveFrame)
        consumer.cancel()
    }
}

@MainActor
private final class FixtureTarget: WindowPreviewCapture.PreparedTarget {
    let shot: () async -> CGImage?
    var frames: AsyncStream<CGImage>.Continuation?
    var stops = 0
    var canPresentLiveFrame: Bool { frames != nil && stops == 0 }

    init(shot: @escaping () async -> CGImage?) { self.shot = shot }

    func image() async -> CGImage? { await shot() }
    func liveFrames() -> AsyncStream<CGImage> { AsyncStream { frames = $0 } }
    func stop() {
        stops += 1
        frames?.finish()
    }
}

private final class CapturePermission: @unchecked Sendable {
    private let lock = NSLock()
    private var granted = true

    var isGranted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return granted
    }

    func revoke() {
        lock.lock()
        granted = false
        lock.unlock()
    }
}
