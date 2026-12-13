import CoreGraphics
import Foundation
import ScreenCaptureKit
import VideoToolbox

/// 미리보기를 요청한 시점에 지정된 프로세스의 창 하나만 캡처.
enum WindowPreviewCapture {
    static var isPermitted: Bool {
        guard #available(macOS 14.0, *) else { return false }
        return CGPreflightScreenCaptureAccess()
    }

    nonisolated static func hasPermission() async -> Bool { isPermitted }

    /// 단발 호출자도 호버 세션과 같은 권한·식별자 검사를 사용.
    @MainActor
    static func image(ownerPID: pid_t, windowID: CGWindowID, scale: CGFloat) async -> CGImage? {
        let source = Source(ownerPID: ownerPID, windowID: windowID, scale: scale)
        defer { source.close() }
        return await source.image()
    }

    @MainActor
    protocol PreparedTarget: AnyObject {
        var canPresentLiveFrame: Bool { get }
        func image() async -> CGImage?
        func liveFrames() -> AsyncStream<CGImage>
        func stop()
    }

    /// 한 호버 대상의 필터만 보관. 생성 시점에는 권한·창 목록을 조회하지 않음.
    @MainActor
    final class Source {
        private let prepare: () async -> PreparedTarget?
        private let waitForStreamStop: () async -> Void
        private var target: PreparedTarget?
        private var closed = false
        private var reading = false

        convenience init(ownerPID: pid_t, windowID: CGWindowID, scale: CGFloat) {
            self.init(
                waitForStreamStop: {
                    if #available(macOS 14.0, *) { await NativeTarget.transition?.value }
                },
                prepare: {
                    guard #available(macOS 14.0, *), ownerPID > 0, windowID != kCGNullWindowID,
                        scale.isFinite, scale > 0, !Task.isCancelled
                    else { return nil }
                    return await NativeTarget.prepare(ownerPID: ownerPID, windowID: windowID, scale: scale)
                }
            )
        }

        init(waitForStreamStop: @escaping () async -> Void = {}, prepare: @escaping () async -> PreparedTarget?) {
            self.waitForStreamStop = waitForStreamStop
            self.prepare = prepare
        }

        deinit {
            if let target { Task { @MainActor in target.stop() } }
        }

        var canPresentLiveFrame: Bool { !closed && target?.canPresentLiveFrame == true }

        func image() async -> CGImage? {
            guard !closed, !reading, !Task.isCancelled else { return nil }
            reading = true
            defer { reading = false }
            if target == nil {
                await waitForStreamStop()
                guard !closed, !Task.isCancelled else { return nil }
                guard let prepared = await prepare(), !closed, !Task.isCancelled else { return nil }
                target = prepared
            }
            let result = await target?.image()
            return closed || Task.isCancelled ? nil : result
        }

        /// 첫 단발 캡처에서 식별한 창에서만 라이브를 시작.
        func liveFrames() -> AsyncStream<CGImage> {
            guard !closed, !reading, !Task.isCancelled, let target else { return AsyncStream { $0.finish() } }
            return target.liveFrames()
        }

        func close() {
            closed = true
            target?.stop()
            target = nil
        }
    }

    /// 최소화·숨김 창도 조회하되 번호가 재사용되면 다른 프로세스의 창은 거부.
    static func windowSize(
        ownerPID: pid_t,
        windowID: CGWindowID,
        readDescriptions: (CFArray) -> [[String: Any]]? = {
            CGWindowListCreateDescriptionFromArray($0) as? [[String: Any]]
        }
    ) -> CGSize? {
        // Core Graphics는 콜백이 없는 CFArray에 포인터 크기의 창 번호를 요구.
        var value = UnsafeRawPointer(bitPattern: UInt(windowID))
        guard let ids = CFArrayCreate(nil, &value, 1, nil), let info = readDescriptions(ids)?.first,
            (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID,
            (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownerPID,
            let bounds = info[kCGWindowBounds as String] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { return nil }
        return rect.size
    }

    /// 미리보기의 최대 출력은 256×160pt. 비정상 배율로 큰 비트맵을 만들지 않도록 4배로 제한.
    static func maximumPixelSize(scale: CGFloat) -> CGSize? {
        guard scale.isFinite, scale > 0 else { return nil }
        let scale = min(scale, 4)
        let size = CGSize(width: (256 * scale).rounded(.down), height: (160 * scale).rounded(.down))
        return size.width >= 1 && size.height >= 1 ? size : nil
    }

    static func pixelSize(for points: CGSize, scale: CGFloat) -> CGSize? {
        guard points.width.isFinite, points.height.isFinite, points.width > 0, points.height > 0,
            let limit = maximumPixelSize(scale: scale)
        else { return nil }
        let ratio = min(scale, 4, limit.width / points.width, limit.height / points.height)
        // 짧은 축을 정수로 내림하며 생길 여백을 줄이도록 긴 축도 같은 비율로 맞춤.
        let fittedRatio = min(
            ratio,
            max(1, (points.width * ratio).rounded()) / points.width,
            max(1, (points.height * ratio).rounded()) / points.height
        )
        return CGSize(
            width: max(1, min(limit.width, (points.width * fittedRatio).rounded())),
            height: max(1, min(limit.height, (points.height * fittedRatio).rounded()))
        )
    }
}

/// 단발 갱신과 라이브 스트림이 단일 창 필터를 공유.
@available(macOS 14.0, *)
@MainActor
private final class NativeTarget: WindowPreviewCapture.PreparedTarget {
    private let filter: SCContentFilter
    private let configuration: SCStreamConfiguration
    private let liveSize: CGSize
    private let refreshSize: @Sendable () -> CGSize?
    private var stream: SCStream?
    private var output: WindowPreviewFrameOutput?
    var canPresentLiveFrame: Bool { output?.canPresentLiveFrame == true }
    private static weak var active: NativeTarget?
    private(set) static var transition: Task<Void, Never>?

    /// OS의 시작·정지 완료를 직렬화해 이전 창이 정지하기 전에 다음 스트림을 시작하지 않음.
    private static func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await operation()
        }
    }

    private init(
        filter: SCContentFilter,
        configuration: SCStreamConfiguration,
        liveSize: CGSize,
        refreshSize: @escaping @Sendable () -> CGSize?
    ) {
        self.filter = filter
        self.configuration = configuration
        self.liveSize = liveSize
        self.refreshSize = refreshSize
    }

    nonisolated static func prepare(ownerPID: pid_t, windowID: CGWindowID, scale: CGFloat) async -> NativeTarget? {
        guard !Task.isCancelled, WindowPreviewCapture.isPermitted,
            let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false),
            !Task.isCancelled,
            let window = content.windows.first(where: {
                $0.windowID == windowID && $0.owningApplication?.processID == ownerPID
            })
        else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let pixels = WindowPreviewCapture.pixelSize(for: filter.contentRect.size, scale: scale),
            let liveSize = WindowPreviewCapture.maximumPixelSize(scale: scale)
        else { return nil }
        let config = SCStreamConfiguration()
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.preservesAspectRatio = true
        config.scalesToFit = true
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.minimumFrameInterval = CMTime(value: 1, timescale: 5)
        config.queueDepth = 3
        return await NativeTarget(filter: filter, configuration: config, liveSize: liveSize) {
            // SCContentFilter.contentRect는 창을 리사이즈해도 처음 크기를 유지.
            guard let size = WindowPreviewCapture.windowSize(ownerPID: ownerPID, windowID: windowID) else { return nil }
            return WindowPreviewCapture.pixelSize(for: size, scale: scale)
        }
    }

    func image() async -> CGImage? {
        guard stream == nil else { return nil }
        return await Self.screenshot(filter, configuration, refreshSize: refreshSize)
    }

    /// 캡처 전후에 권한과 창 크기를 다시 확인해 중간에 달라진 이미지는 폐기.
    private nonisolated static func screenshot(
        _ filter: SCContentFilter,
        _ config: SCStreamConfiguration,
        refreshSize: @Sendable () -> CGSize?
    ) async -> CGImage? {
        guard !Task.isCancelled, WindowPreviewCapture.isPermitted, let size = refreshSize() else { return nil }
        config.width = Int(size.width)
        config.height = Int(size.height)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config),
            !Task.isCancelled, image.width == config.width, image.height == config.height,
            WindowPreviewCapture.isPermitted, refreshSize() == size
        else { return nil }
        return image
    }

    func liveFrames() -> AsyncStream<CGImage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            guard stream == nil else {
                continuation.finish()
                return
            }
            // 처음 창이 얇거나 작더라도 리사이즈된 창을 패널 해상도로 담을 공간을 확보.
            configuration.width = Int(liveSize.width)
            configuration.height = Int(liveSize.height)
            configuration.scalesToFit = false
            let output = WindowPreviewFrameOutput(
                continuation: continuation,
                width: configuration.width,
                height: configuration.height
            )
            let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
            let identity = ObjectIdentifier(stream)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in
                    // 이전 스트림의 늦은 종료 알림이 새 스트림을 멈추지 않도록 식별자 확인.
                    if let self, self.stream.map(ObjectIdentifier.init) == identity { self.stop() }
                }
            }
            do {
                try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
            } catch {
                output.finish()
                return
            }
            Self.active?.stop()
            Self.active = self
            self.output = output
            self.stream = stream
            Self.enqueue { [weak self] in
                guard self?.stream === stream, output.canPresentLiveFrame,
                    await WindowPreviewCapture.hasPermission(), self?.stream === stream, output.canPresentLiveFrame
                else {
                    output.finish()
                    return
                }
                do { try await stream.startCapture() } catch { output.finish() }
            }
        }
    }

    func stop() {
        guard let stream, let output else { return }
        self.stream = nil
        self.output = nil
        if Self.active === self { Self.active = nil }
        output.finish()
        try? stream.removeStreamOutput(output, type: .screen)
        Self.enqueue { try? await stream.stopCapture() }
    }
}

/// 완전한 새 프레임만 비트맵으로 전달. 창 화면·오디오·샘플 버퍼를 별도로 보관하지 않음.
@available(macOS 14.0, *)
final class WindowPreviewFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate {
    let queue = DispatchQueue(label: "window-preview.frames", qos: .userInitiated)
    private let continuation: AsyncStream<CGImage>.Continuation
    private let permissionMonitor: DispatchSourceTimer
    private let width: Int
    private let height: Int
    private var receivedFrame = false
    private let firstFrameDeadline = ProcessInfo.processInfo.systemUptime + 2
    /// GCD의 취소 플래그는 finish가 스트림을 닫기 전에 설정되므로 남은 버퍼에도 즉시 적용.
    var canPresentLiveFrame: Bool { !permissionMonitor.isCancelled }

    init(
        continuation: AsyncStream<CGImage>.Continuation,
        width: Int,
        height: Int,
        permission: @escaping @Sendable () -> Bool = { WindowPreviewCapture.isPermitted }
    ) {
        self.continuation = continuation
        self.width = width
        self.height = height
        permissionMonitor = DispatchSource.makeTimerSource(queue: queue)
        super.init()
        // 정지 영상에서도 철회를 감지하며, 스트림이 열려 있을 때만 초당 한 번 확인.
        permissionMonitor.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(50))
        permissionMonitor.setEventHandler { [weak self] in
            guard let self, self.canPresentLiveFrame else { return }
            if !permission()
                || (!self.receivedFrame && ProcessInfo.processInfo.systemUptime >= self.firstFrameDeadline)
            {
                self.finish()
            }
        }
        permissionMonitor.resume()
    }

    deinit { permissionMonitor.cancel() }

    func finish() {
        permissionMonitor.cancel()
        continuation.finish()
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { finish() }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        receive(sample)
    }

    /// 전체 화면 전환 중 불완전한 프레임을 받으면 이전 화면도 폐기하고 이미지 없는 카드로 전환.
    func receive(_ sample: CMSampleBuffer) {
        guard canPresentLiveFrame else { return }
        guard sample.isValid,
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
            let info = attachments.first,
            let value = info[.status] as? Int, let status = SCFrameStatus(rawValue: value)
        else {
            finish()
            return
        }
        switch status {
        case .blank, .suspended, .stopped: finish()
        case .complete, .started:
            guard let buffer = sample.imageBuffer, CVPixelBufferGetWidth(buffer) == width,
                CVPixelBufferGetHeight(buffer) == height
            else {
                finish()
                return
            }
            var image: CGImage?
            if VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr, let image,
                let content = Self.contentImage(image, info: info), canPresentLiveFrame
            {
                receivedFrame = true
                continuation.yield(content)
            } else {
                finish()
            }
        default: break
        }
    }

    /// 창의 비율이 달라지면 고정 크기 버퍼 안에서 창이 차지하는 실제 픽셀만 표시.
    static func contentImage(_ image: CGImage, info: [SCStreamFrameInfo: Any]) -> CGImage? {
        guard let dictionary = info[.contentRect] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary),
            let scale = (info[.scaleFactor] as? NSNumber)?.doubleValue, scale.isFinite, scale > 0
        else { return nil }
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width.isFinite, rect.height.isFinite,
            rect.width > 0, rect.height > 0
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let minX = (rect.minX * scale).rounded()
        let minY = (rect.minY * scale).rounded()
        let maxX = (rect.maxX * scale).rounded()
        let maxY = (rect.maxY * scale).rounded()
        let pixels = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard !pixels.isEmpty, bounds.contains(pixels) else { return nil }
        return pixels == bounds ? image : image.cropping(to: pixels)
    }
}
