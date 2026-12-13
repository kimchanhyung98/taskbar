import AppKit
import XCTest

@MainActor
final class WindowPreviewPanelTests: XCTestCase {
    private func image(_ width: Int, _ height: Int) throws -> CGImage {
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testCardFollowsLiveAspectRatioWithoutMovingTheBottomEdge() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let panel = WindowPreviewPanel()
        panel.alphaValue = 0
        defer { panel.dismiss() }
        let anchor = CGRect(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY, width: 40, height: 30)
        let target = WindowPreviewTarget(slotID: "a", actionWindowID: "a", cgWindowID: 1, pid: 10)
        for (width, height, expected) in [
            (160, 90, CGSize(width: 264, height: 176)),
            (90, 160, CGSize(width: 160, height: 288)),
            (100, 100, CGSize(width: 264, height: 288)),
            (160, 40, CGSize(width: 264, height: 96)),
            (320, 1, CGSize(width: 264, height: 64)),
        ] {
            panel.present(
                target: target,
                image: try image(width, height),
                title: "A",
                anchorVisibleRect: anchor,
                on: screen,
                level: .floating,
                onOpen: {},
                onClose: {},
                onHover: { _ in }
            )
            let content = try XCTUnwrap(panel.contentView)
            content.layoutSubtreeIfNeeded()
            XCTAssertEqual(panel.frame.size, expected)
            XCTAssertEqual(panel.frame.minY, anchor.maxY + 4)
            XCTAssertEqual(content.bounds.size, expected)
            let buttons = content.subviews.compactMap { $0 as? NSButton }
            XCTAssertEqual(buttons.first?.frame, content.bounds)
            XCTAssertEqual(buttons.last?.frame, CGRect(x: expected.width - 29, y: 2, width: 24, height: 24))
        }
    }

    func testOpenPreviewChangesMaterialAndCornersWithoutReplacingControls() {
        let content = WindowPreviewContent(
            frame: CGRect(x: 0, y: 0, width: 180, height: 36),
            image: nil,
            title: "Music",
            onOpen: {},
            onClose: {},
            onHover: { _ in }
        )
        let buttons = content.subviews.compactMap { $0 as? NSButton }
        content.setSurface(theme: .windows10, glass: false)
        XCTAssertNil(content.maskImage)
        XCTAssertEqual(content.blendingMode, .withinWindow)
        for theme in [TaskbarTheme.windows11, .recommended] {
            content.setSurface(theme: theme, glass: true)
            XCTAssertNotNil(content.maskImage)
            XCTAssertEqual(content.blendingMode, .behindWindow)
        }
        XCTAssertEqual(content.subviews.compactMap { $0 as? NSButton }, buttons)
    }

    func testMouseReleaseMustHitTheSamePreviewButton() throws {
        let app = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 264, height: 192)
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.alphaValue = 0
        defer {
            panel.orderOut(nil)
            panel.close()
        }
        var opened = 0
        var closed = 0
        let content = WindowPreviewContent(
            frame: frame,
            image: NSImage(size: NSSize(width: 16, height: 10)),
            title: "A",
            onOpen: { opened += 1 },
            onClose: { closed += 1 },
            onHover: { _ in }
        )
        panel.contentView = content
        panel.orderFront(nil)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.isVisible)
        let buttons = content.subviews.compactMap { $0 as? NSButton }
        let body = try XCTUnwrap(buttons.first)
        let close = try XCTUnwrap(buttons.last)
        XCTAssertFalse(body === close)
        XCTAssertEqual(close.frame.size, CGSize(width: 24, height: 24))

        let bodyPoint = body.convert(CGPoint(x: body.bounds.midX, y: body.bounds.midY), to: nil)
        let closePoint = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: type == .leftMouseUp ? 0 : 1
                )
            )
        }
        func click(_ button: NSButton, from start: CGPoint, to end: CGPoint) throws {
            let down = try event(.leftMouseDown, start)
            let up = try event(.leftMouseUp, end)
            let drag = start == end ? nil : try event(.leftMouseDragged, end)
            XCTAssertTrue(down.window === panel)
            let parent = try XCTUnwrap(content.superview)
            XCTAssertTrue(content.hitTest(parent.convert(start, from: nil)) === button)
            var released = false
            let release: @MainActor @Sendable () -> Void = {
                released = true
                app.postEvent(up, atStart: true)
                if let drag { app.postEvent(drag, atStart: true) }
            }
            let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
                MainActor.assumeIsolated { release() }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            button.mouseDown(with: down)
            timer.invalidate()
            XCTAssertTrue(released, "Mouse tracking must receive the scheduled release")
        }

        try click(body, from: bodyPoint, to: bodyPoint)
        try click(close, from: closePoint, to: closePoint)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(closed, 1)
        try click(body, from: bodyPoint, to: closePoint)
        try click(close, from: closePoint, to: bodyPoint)
        try click(body, from: bodyPoint, to: CGPoint(x: -4, y: -4))
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(closed, 1)
        XCTAssertTrue(body.accessibilityPerformPress())
        XCTAssertTrue(close.accessibilityPerformPress())
        XCTAssertEqual(opened, 2)
        XCTAssertEqual(closed, 2)
        panel.contentView = nil
        XCTAssertFalse(close.accessibilityPerformPress())
    }

    func testImagePresenceKeepsTheCloseHitAreaInTheHeader() throws {
        let content = WindowPreviewContent(
            frame: CGRect(x: 0, y: 0, width: 264, height: 36),
            image: nil,
            title: "A",
            onOpen: {},
            onClose: {},
            onHover: { _ in }
        )
        content.layoutSubtreeIfNeeded()
        let close = try XCTUnwrap(content.subviews.compactMap { $0 as? NSButton }.last)
        let compactFrame = close.frame
        content.update(
            image: NSImage(size: NSSize(width: 256, height: 4)),
            title: "A",
            onOpen: {},
            onClose: {},
            onHover: { _ in }
        )
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(close.frame, compactFrame)
        content.update(image: nil, title: "A", onOpen: {}, onClose: {}, onHover: { _ in })
        content.layoutSubtreeIfNeeded()
        XCTAssertEqual(close.frame, compactFrame)
    }

    func testCompactCardsKeepTheirActionsAndClearThePreviousImage() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let panel = WindowPreviewPanel()
        panel.alphaValue = 0
        defer { panel.dismiss() }
        let image = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 160,
                height: 100,
                bitsPerComponent: 8,
                bytesPerRow: 640,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        )
        let window = WindowPreviewTarget(slotID: "window", actionWindowID: "window", cgWindowID: 11, pid: 10)
        let app = WindowPreviewTarget(slotID: "app-music", actionWindowID: "app-music", cgWindowID: nil, pid: 10)
        var opens = 0
        var closes = 0
        func show(_ target: WindowPreviewTarget, _ image: CGImage?) {
            panel.present(
                target: target,
                image: image,
                title: "음악",
                anchorVisibleRect: CGRect(x: screen.frame.midX, y: screen.visibleFrame.minY, width: 40, height: 30),
                on: screen,
                level: .floating,
                onOpen: { opens += 1 },
                onClose: { closes += 1 },
                onHover: { _ in }
            )
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        show(window, image)
        let content = try XCTUnwrap(panel.contentView)
        let oldButtons = content.subviews.compactMap { $0 as? NSButton }
        show(window, nil)
        XCTAssertTrue(content === panel.contentView)
        XCTAssertEqual(panel.frame.height, 192)
        XCTAssertTrue(try XCTUnwrap(oldButtons.first).accessibilityPerformPress())
        XCTAssertTrue(try XCTUnwrap(oldButtons.last).accessibilityPerformPress())
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(closes, 1)
        show(app, nil)
        let appContent = try XCTUnwrap(panel.contentView as? NSVisualEffectView)
        XCTAssertEqual(appContent.material, .popover)
        XCTAssertEqual(panel.frame.height, 36)
        let buttons = appContent.subviews.compactMap { $0 as? NSButton }
        XCTAssertEqual(buttons.filter { !$0.isHidden }.count, 2)
        XCTAssertTrue(try XCTUnwrap(buttons.first).accessibilityPerformPress())
        let quitButton = try XCTUnwrap(buttons.last)
        XCTAssertEqual(quitButton.accessibilityLabel(), String(localized: "Quit App") + " · 음악")
        XCTAssertEqual(quitButton.toolTip, quitButton.accessibilityLabel())
        XCTAssertTrue(quitButton.accessibilityPerformPress())
        XCTAssertFalse(try XCTUnwrap(oldButtons.last).accessibilityPerformPress())
        XCTAssertEqual(opens, 2)
        XCTAssertEqual(closes, 2)
        show(window, image)
        XCTAssertGreaterThan(panel.frame.height, 36)
    }

    func testFrameUpdatesKeepButtonsAndTargetChangesCancelTheClick() throws {
        let app = NSApplication.shared
        // 창 생성 전에 기본 이벤트 루프를 준비하고 대기 중인 이벤트는 보존.
        _ = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: false)
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let context = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 160,
                height: 100,
                bitsPerComponent: 8,
                bytesPerRow: 640,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        let imageRect = CGRect(x: 0, y: 0, width: 160, height: 100)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(imageRect)
        let image = try XCTUnwrap(context.makeImage())
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(imageRect)
        let replacementImage = try XCTUnwrap(context.makeImage())
        let panel = WindowPreviewPanel()
        panel.alphaValue = 0
        defer { panel.dismiss() }
        var anchor = CGRect(x: screen.frame.midX, y: screen.visibleFrame.minY, width: 40, height: 30)
        let first = WindowPreviewTarget(slotID: "A", actionWindowID: "A", cgWindowID: 1, pid: 10)
        let second = WindowPreviewTarget(slotID: "B", actionWindowID: "B", cgWindowID: 2, pid: 10)
        var opened: [WindowPreviewTarget] = []
        var closed: [WindowPreviewTarget] = []
        func present(_ target: WindowPreviewTarget, title: String, image: CGImage, pointerInPanel: Bool = false) {
            panel.present(
                target: target,
                image: image,
                pointerInPanel: pointerInPanel,
                title: title,
                anchorVisibleRect: anchor,
                on: screen,
                level: .floating,
                onOpen: { opened.append(target) },
                onClose: { closed.append(target) },
                onHover: { _ in }
            )
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        present(first, title: "A", image: image)
        let content = try XCTUnwrap(panel.contentView as? NSVisualEffectView)
        XCTAssertEqual(content.material, .popover)
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        XCTAssertEqual(content.blendingMode, reduced ? .withinWindow : .behindWindow)
        XCTAssertEqual(content.state, reduced ? .inactive : .active)
        XCTAssertNotNil(content.maskImage)
        let buttons = content.subviews.compactMap { $0 as? NSButton }
        let body = try XCTUnwrap(buttons.first)
        let close = try XCTUnwrap(buttons.last)
        present(first, title: "A", image: image)
        XCTAssertTrue(panel.contentView === content)
        XCTAssertTrue(content.subviews.contains { $0 === body })
        XCTAssertTrue(content.subviews.contains { $0 === close })

        func clickDuringUpdate(_ button: NSButton, update: @escaping @MainActor @Sendable () -> Void) throws {
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type,
                        location: point,
                        modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: panel.windowNumber,
                        context: nil,
                        eventNumber: 1,
                        clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1
                    )
                )
            }
            let down = try event(.leftMouseDown)
            XCTAssertTrue(down.window === panel)
            let parent = try XCTUnwrap(content.superview)
            XCTAssertTrue(content.hitTest(parent.convert(point, from: nil)) === button)
            var released = false
            let release: @MainActor @Sendable () -> Void = {
                update()
                // 갱신 후 현재 시각으로 해제 이벤트 생성.
                let up = try! event(.leftMouseUp)
                XCTAssertGreaterThanOrEqual(up.timestamp, down.timestamp, "Release must not predate the press")
                released = true
                app.postEvent(up, atStart: true)
            }
            let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
                MainActor.assumeIsolated { release() }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            button.mouseDown(with: down)
            timer.invalidate()
            XCTAssertTrue(released, "Mouse tracking must receive the scheduled release")
        }

        // 첫 합성 클릭 전에 필요한 표시 처리 완료.
        panel.displayIfNeeded()
        try clickDuringUpdate(body) { present(first, title: "A updated", image: replacementImage) }
        XCTAssertEqual(opened, [first])
        XCTAssertTrue(panel.contentView === content)
        XCTAssertTrue(body.accessibilityLabel()?.contains("A updated") == true)
        XCTAssertTrue(close.accessibilityLabel()?.contains("A updated") == true)
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let color = try XCTUnwrap(
            bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh * 2 / 3)?.usingColorSpace(.sRGB)
        )
        XCTAssertGreaterThan(color.blueComponent, color.redComponent + 0.5)
        try clickDuringUpdate(close) { present(first, title: "A again", image: image) }
        XCTAssertEqual(closed, [first])
        try clickDuringUpdate(body) { present(second, title: "B", image: replacementImage) }
        XCTAssertEqual(opened, [first])
        XCTAssertFalse(panel.contentView === content)
        XCTAssertFalse(body.accessibilityPerformPress())
        XCTAssertFalse(close.accessibilityPerformPress())
        let currentContent = try XCTUnwrap(panel.contentView)
        let currentButtons = currentContent.subviews.compactMap { $0 as? NSButton }
        let currentBody = try XCTUnwrap(currentButtons.first)
        XCTAssertTrue(currentBody.accessibilityPerformPress())
        XCTAssertEqual(opened, [first, second])
        let currentClose = try XCTUnwrap(currentButtons.last)
        let previousSize = panel.frame.size
        let narrowImage = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 0, width: 50, height: 100)))
        present(second, title: "B", image: narrowImage, pointerInPanel: true)
        XCTAssertEqual(panel.frame.size, previousSize)
        XCTAssertTrue(panel.contentView === currentContent)
        XCTAssertEqual(currentBody.frame, currentContent.bounds)
        XCTAssertTrue(currentContent.bounds.contains(currentClose.frame))
        let closePoint = currentClose.convert(
            CGPoint(x: currentClose.bounds.midX, y: currentClose.bounds.midY),
            to: currentContent.superview
        )
        XCTAssertTrue(currentContent.hitTest(closePoint) === currentClose)
        anchor.origin.y = screen.frame.maxY - 1
        present(second, title: "B", image: narrowImage)
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.contentView)
        XCTAssertTrue(panel.title.isEmpty)
        XCTAssertFalse(currentBody.accessibilityPerformPress())
    }

    func testHorizontalCardsUseEachWindowsShapeAndKeepButtonsInPlaceWhileHovering() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        try XCTSkipIf(WindowPreviewPanel.capacity(layout: .horizontal, width: screen.visibleFrame.width) < 2)
        let panel = WindowPreviewPanel()
        panel.alphaValue = 0
        defer { panel.dismiss() }
        let a = WindowPreviewTarget(slotID: "a", actionWindowID: "a", cgWindowID: 11, pid: 10)
        let b = WindowPreviewTarget(slotID: "b", actionWindowID: "b", cgWindowID: 12, pid: 10)
        let members = [
            WindowPreviewMember(target: a, title: "A"),
            WindowPreviewMember(target: b, title: "B", windowSize: CGSize(width: 900, height: 1600)),
        ]
        let landscape = try image(160, 90)
        let portrait = try image(90, 160)
        var closed: [WindowPreviewTarget] = []
        func show(_ target: WindowPreviewTarget, images: [WindowPreviewTarget: CGImage], hovering: Bool) {
            panel.present(
                target: target,
                image: images[target],
                pointerInPanel: hovering,
                title: target.slotID,
                anchorVisibleRect: CGRect(
                    x: screen.visibleFrame.midX,
                    y: screen.visibleFrame.minY,
                    width: 40,
                    height: 30
                ),
                on: screen,
                level: .floating,
                groupMembers: members,
                layout: .horizontal,
                groupImages: images,
                onCloseMember: { closed.append($0) },
                onOpen: {},
                onClose: {},
                onHover: { _ in }
            )
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        show(a, images: [a: landscape], hovering: false)
        let content = try XCTUnwrap(panel.contentView as? WindowPreviewGroupContent)
        let cards = content.subviews.compactMap { $0 as? WindowPreviewContent }.sorted { $0.frame.minX < $1.frame.minX }
        let frames = [CGRect(x: 0, y: 112, width: 264, height: 176), CGRect(x: 268, y: 0, width: 160, height: 288)]
        XCTAssertEqual(panel.frame.size, CGSize(width: 428, height: 288))
        XCTAssertEqual(cards.map(\.frame), frames)
        let firstFrame = panel.frame
        show(b, images: [a: portrait, b: landscape], hovering: true)
        XCTAssertEqual(panel.frame, firstFrame)
        XCTAssertEqual(cards.map(\.frame), frames)
        for card in cards {
            let close = try XCTUnwrap(card.subviews.compactMap { $0 as? NSButton }.last)
            let point = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: content.superview)
            XCTAssertTrue(content.hitTest(point) === close)
            XCTAssertTrue(close.accessibilityPerformPress())
        }
        XCTAssertEqual(closed, [a, b])
        show(b, images: [a: portrait, b: landscape], hovering: false)
        XCTAssertEqual(
            cards.map(\.frame),
            [
                CGRect(x: 0, y: 0, width: 160, height: 288), CGRect(x: 164, y: 112, width: 264, height: 176),
            ]
        )
    }

    func testHorizontalCardsKeepSizeAcrossLoadingAndPagesAndRouteEveryWindowAction() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let capacity = WindowPreviewPanel.capacity(layout: .horizontal, width: screen.visibleFrame.width)
        let panel = WindowPreviewPanel()
        panel.alphaValue = 0
        defer { panel.dismiss() }
        let members = (1...(capacity + max(1, capacity - 1))).map { i in
            WindowPreviewMember(
                target: WindowPreviewTarget(slotID: "w\(i)", actionWindowID: "w\(i)", cgWindowID: UInt32(i), pid: 10),
                title: "Window \(i)"
            )
        }
        var opened: [WindowPreviewTarget] = []
        var closed: [WindowPreviewTarget] = []
        var selected: [WindowPreviewTarget] = []
        func show(_ target: WindowPreviewTarget) {
            panel.present(
                target: target,
                image: nil,
                title: target.slotID,
                anchorVisibleRect: CGRect(x: screen.frame.midX, y: screen.visibleFrame.minY, width: 40, height: 30),
                on: screen,
                level: .floating,
                theme: .windows10,
                usesGlass: false,
                groupMembers: members,
                layout: .horizontal,
                onOpenMember: { opened.append($0) },
                onCloseMember: { closed.append($0) },
                onSelectMember: { selected.append($0) },
                onOpen: {},
                onClose: {},
                onHover: { _ in }
            )
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        show(members[0].target)
        let frame = panel.frame
        let content = try XCTUnwrap(panel.contentView as? WindowPreviewGroupContent)
        let cards = content.subviews.compactMap { $0 as? WindowPreviewContent }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(cards.count, capacity)
        XCTAssertTrue(cards.allSatisfy { $0.maskImage == nil && $0.frame.height == 192 })
        for (index, card) in cards.enumerated() {
            let buttons = card.subviews.compactMap { $0 as? NSButton }
            XCTAssertTrue(try XCTUnwrap(buttons.first).accessibilityPerformPress())
            XCTAssertTrue(try XCTUnwrap(buttons.last).accessibilityPerformPress())
            XCTAssertEqual(opened.last, members[index].target)
            XCTAssertEqual(closed.last, members[index].target)
        }
        let pager = try XCTUnwrap(content.subviews.compactMap { $0 as? WindowPreviewPager }.first)
        let next = try XCTUnwrap(pager.subviews.compactMap { $0 as? NSButton }.last)
        XCTAssertEqual(next.layer?.cornerRadius, 0)
        XCTAssertTrue(next.accessibilityPerformPress())
        XCTAssertEqual(selected, [members[capacity].target])
        show(members[capacity].target)
        XCTAssertEqual(panel.frame, frame)
        XCTAssertFalse(
            try XCTUnwrap(cards[0].subviews.compactMap { $0 as? NSButton }.first).accessibilityPerformPress()
        )
        XCTAssertEqual(content.subviews.compactMap { $0 as? WindowPreviewContent }.count, members.count - capacity)
        panel.updateSurface(theme: .windows11, usesGlass: false)
        XCTAssertTrue(content.subviews.compactMap { $0 as? WindowPreviewContent }.allSatisfy { $0.maskImage != nil })
        XCTAssertEqual(next.layer?.cornerRadius, 4)
        XCTAssertTrue(next.accessibilityPerformPress())
        XCTAssertEqual(selected.last, members[0].target)
    }

    func testHorizontalCardsLimitThePageToAvailableWidth() {
        let members = (1...7).map { i in
            WindowPreviewMember(
                target: WindowPreviewTarget(slotID: "w\(i)", actionWindowID: "w\(i)", cgWindowID: UInt32(i), pid: 10),
                title: "Window \(i)"
            )
        }
        for (width, expected) in [(CGFloat(400), 1), (600, 2), (1200, 3)] {
            let visible = WindowPreviewPanel.visibleMembers(
                members,
                selected: members[4].target,
                layout: .horizontal,
                width: width
            )
            XCTAssertLessThanOrEqual(visible.count, expected)
            XCTAssertTrue(visible.contains(members[4]))
        }
        XCTAssertEqual(
            WindowPreviewPanel.visibleMembers(members, selected: members[4].target, layout: .single, width: 1200),
            [members[4]]
        )
    }

    func testGroupNavigatorSelectsVisibleMembersAndKeepsTheFooterAtTheAnchor() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let panel = WindowPreviewPanel()
        panel.alphaValue = 0
        defer { panel.dismiss() }
        let a = WindowPreviewTarget(slotID: "a", actionWindowID: "a", cgWindowID: 11, pid: 10)
        let b = WindowPreviewTarget(slotID: "b", actionWindowID: "b", cgWindowID: 12, pid: 10)
        let members = [WindowPreviewMember(target: a, title: "A"), WindowPreviewMember(target: b, title: "B")]
        var selected: [WindowPreviewTarget] = []
        let image = try XCTUnwrap(
            CGContext(
                data: nil,
                width: 6,
                height: 4,
                bitsPerComponent: 8,
                bytesPerRow: 24,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.makeImage()
        )
        func present(_ target: WindowPreviewTarget, image: CGImage?) throws -> WindowPreviewPager {
            panel.present(
                target: target,
                image: image,
                title: target.slotID,
                anchorVisibleRect: CGRect(x: screen.frame.midX, y: screen.visibleFrame.minY, width: 40, height: 30),
                on: screen,
                level: .floating,
                groupMembers: members,
                onSelectMember: { selected.append($0) },
                onOpen: {},
                onClose: {},
                onHover: { _ in }
            )
            panel.contentView?.layoutSubtreeIfNeeded()
            return try XCTUnwrap(panel.contentView?.subviews.compactMap { $0 as? WindowPreviewPager }.first)
        }
        func screenPoint(_ pager: WindowPreviewPager) -> CGPoint {
            panel.convertPoint(toScreen: pager.convert(CGPoint(x: pager.bounds.midX, y: pager.bounds.midY), to: nil))
        }
        func pressSegment(_ label: String, on pager: WindowPreviewPager) throws {
            let button = try XCTUnwrap(
                pager.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }
            )
            XCTAssertTrue(button.accessibilityPerformPress())
        }
        let first = try present(a, image: image)
        let position = screenPoint(first)
        try pressSegment("2 / 2 · B", on: first)
        XCTAssertEqual(selected, [b])
        let second = try present(b, image: nil)
        XCTAssertEqual(second.subviews.compactMap { $0 as? NSTextField }.first?.stringValue, "2 / 2")
        XCTAssertEqual(screenPoint(second), position)
        try pressSegment("1 / 2 · A", on: second)
        XCTAssertEqual(selected, [b, a])
    }
}
