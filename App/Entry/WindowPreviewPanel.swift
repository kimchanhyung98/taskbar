import AppKit

@MainActor
final class WindowPreviewPanel: NonConstrainingPanel {
    fileprivate static let padding: CGFloat = 4
    fileprivate static let headerHeight: CGFloat = 28
    fileprivate static let pagerHeight: CGFloat = 28
    private var presentedTarget: WindowPreviewTarget?
    private var presentedImage: CGImage?

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        isMovable = false
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        hasShadow = true
        animationBehavior = .none
        collectionBehavior = PanelCollectionBehavior.standard
    }

    /// 같은 창의 프레임 갱신에서는 버튼을 유지하고 대상이 바뀔 때만 이전 클릭을 무효화.
    func present(
        target: WindowPreviewTarget,
        image: CGImage?,
        icon: NSImage? = nil,
        title: String,
        anchorVisibleRect: CGRect,
        on screen: NSScreen,
        level: NSWindow.Level,
        theme: TaskbarTheme = .default,
        usesGlass: Bool = true,
        groupMembers: [WindowPreviewMember] = [],
        onSelectMember: @escaping (WindowPreviewTarget) -> Void = { _ in },
        onOpen: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onHover: @escaping (Bool) -> Void
    ) {
        let imageSize = image.map { CGSize(width: $0.width, height: $0.height) }
        let geometry = PanelScreenGeometry(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top
        )
        let targetFrame =
            imageSize.map { Self.targetFrame(imageSize: $0, anchorVisibleRect: anchorVisibleRect, on: geometry) }
            ?? Self.compactFrame(
                title: title,
                canClose: target.closeAction != nil,
                anchor: anchorVisibleRect,
                on: geometry
            )
        guard var frame = targetFrame
        else {
            dismiss()
            return
        }
        let selectedIndex = groupMembers.count > 1 ? groupMembers.firstIndex { $0.target == target } : nil
        if selectedIndex != nil {
            let bounds = geometry.visibleFrame.insetBy(dx: PanelGeometry.windowTitleTooltipScreenMargin, dy: 0)
            frame.size.width = min(bounds.width, 264)
            frame.origin.x = min(max(anchorVisibleRect.midX - frame.width / 2, bounds.minX), bounds.maxX - frame.width)
            frame.size.height = min(frame.height + Self.pagerHeight, geometry.topUsableY - frame.minY)
            guard frame.height >= Self.pagerHeight + Self.headerHeight, frame.width >= 100 else {
                dismiss()
                return
            }
        }
        let frameChanged = self.frame != frame
        let targetLevel = max(.floating, level)
        if self.level != targetLevel { self.level = targetLevel }
        if frameChanged { setFrame(frame, display: false) }
        if self.title != title { self.title = title }
        if presentedTarget == target, let view = contentView as? WindowPreviewContent {
            view.update(
                image: presentedImage === image ? nil : image.map { NSImage(cgImage: $0, size: .zero) },
                replacesImage: presentedImage !== image,
                icon: icon,
                title: title,
                onOpen: onOpen,
                onClose: onClose,
                onHover: onHover
            )
        } else {
            contentView = WindowPreviewContent(
                frame: CGRect(origin: .zero, size: frame.size),
                image: image.map { NSImage(cgImage: $0, size: .zero) },
                icon: icon,
                title: title,
                closeAction: target.closeAction,
                onOpen: onOpen,
                onClose: onClose,
                onHover: onHover
            )
        }
        (contentView as? WindowPreviewContent)?.setGroupMembers(
            groupMembers,
            index: selectedIndex,
            select: onSelectMember
        )
        if presentedTarget != target {
            updateSurface(theme: theme, usesGlass: usesGlass)
        }
        presentedTarget = target
        presentedImage = image
        if !isVisible { orderFrontRegardless() }
        if frameChanged { invalidateShadow() }
    }

    func updateSurface(theme: TaskbarTheme, usesGlass: Bool) {
        (contentView as? WindowPreviewContent)?.setSurface(
            theme: theme,
            glass: usesGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
    }

    /// 카드의 보이는 부분을 기준으로 메뉴 막대와 Dock을 피하면서 한 장의 비율을 유지.
    static func targetFrame(imageSize: CGSize, anchorVisibleRect: CGRect, on screen: PanelScreenGeometry) -> CGRect? {
        let anchor = anchorVisibleRect.intersection(screen.frame)
        let margin = PanelGeometry.windowTitleTooltipScreenMargin
        let bounds = screen.visibleFrame.insetBy(dx: margin, dy: 0)
        let bottom = max(anchor.maxY + 4, bounds.minY)
        let widthLimit = min(256, bounds.width - 2 * padding)
        let heightLimit = min(160, screen.topUsableY - bottom - headerHeight - padding)
        guard !anchor.isEmpty, widthLimit > 0, heightLimit > 0, imageSize.width > 0, imageSize.height > 0 else {
            return nil
        }
        let scale = min(widthLimit / imageSize.width, heightLimit / imageSize.height)
        let width = min(bounds.width, max(120, ceil(imageSize.width * scale) + 2 * padding))
        let height = min(screen.topUsableY - bottom, ceil(imageSize.height * scale) + headerHeight + padding)
        let left = min(max(anchor.midX - width / 2, bounds.minX), bounds.maxX - width)
        return CGRect(x: left, y: bottom, width: width, height: height)
    }

    static func compactFrame(title: String, canClose: Bool, anchor: CGRect, on screen: PanelScreenGeometry) -> CGRect? {
        let bounds = screen.visibleFrame.insetBy(dx: PanelGeometry.windowTitleTooltipScreenMargin, dy: 0)
        let anchor = anchor.intersection(screen.frame)
        let bottom = max(anchor.maxY + 4, bounds.minY)
        let textWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]
        ).width
        let width = min(bounds.width, max(120, min(280, ceil(textWidth) + 44 + (canClose ? 28 : 0))))
        guard !anchor.isEmpty, width >= 72, bottom + 36 <= screen.topUsableY else { return nil }
        let left = min(max(anchor.midX - width / 2, bounds.minX), bounds.maxX - width)
        return CGRect(x: left, y: bottom, width: width, height: 36)
    }

    /// 숨긴 패널에 이미지나 대상 창의 콜백을 남기지 않음.
    func dismiss() {
        presentedTarget = nil
        presentedImage = nil
        contentView = nil
        title = ""
        orderOut(nil)
    }
}

@MainActor
final class WindowPreviewContent: NSVisualEffectView {
    fileprivate static let cornerRadius: CGFloat = 9
    private static let roundedMask: NSImage = {
        let radius = cornerRadius
        let size = CGSize(width: 2 * radius + 1, height: 2 * radius + 1)
        let mask = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }()

    private let artwork: WindowPreviewArtwork
    private let openButton: WindowPreviewButton
    private let closeButton: WindowPreviewButton
    private let closeAction: WindowPreviewTarget.CloseAction?
    private var onHover: (Bool) -> Void
    private var hoverArea: NSTrackingArea?
    private var surfaceTheme = TaskbarTheme.default
    private var glass = true
    private var pager: WindowPreviewPager?

    override var isFlipped: Bool { true }

    init(
        frame: CGRect,
        image: NSImage?,
        icon: NSImage? = nil,
        title: String,
        closeAction: WindowPreviewTarget.CloseAction? = .closeWindow,
        onOpen: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onHover: @escaping (Bool) -> Void
    ) {
        self.closeAction = closeAction
        artwork = WindowPreviewArtwork(
            frame: frame,
            image: image,
            icon: icon,
            title: title,
            canClose: closeAction != nil
        )
        self.onHover = onHover
        openButton = WindowPreviewButton(label: String(localized: "Open") + " · " + title, onPress: onOpen)
        closeButton = WindowPreviewButton(label: "", onPress: onClose)
        super.init(frame: frame)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.roundedMask
        addSubview(artwork)
        addSubview(openButton)
        addSubview(closeButton)
        closeButton.isHidden = closeAction == nil
        closeButton.isEnabled = closeAction != nil
        updateCloseLabel(title)
    }

    required init?(coder: NSCoder) { nil }

    func setSurface(theme: TaskbarTheme, glass: Bool) {
        guard theme != surfaceTheme || glass != self.glass else { return }
        surfaceTheme = theme
        self.glass = glass
        maskImage = theme == .windows10 ? nil : Self.roundedMask
        blendingMode = glass ? .behindWindow : .withinWindow
        state = glass ? .active : .inactive
        artwork.cornerRadius = theme == .windows10 ? 0 : Self.cornerRadius
        artwork.drawsSolidBackground = !glass
        artwork.needsDisplay = true
        window?.invalidateShadow()
    }

    func update(
        image: NSImage?,
        replacesImage: Bool = true,
        icon: NSImage? = nil,
        title: String,
        onOpen: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onHover: @escaping (Bool) -> Void
    ) {
        if replacesImage {
            if (artwork.image == nil) != (image == nil) { needsLayout = true }
            artwork.image = image
        }
        artwork.icon = icon
        if artwork.title != title {
            artwork.title = title
            openButton.setAccessibilityLabel(String(localized: "Open") + " · " + title)
            updateCloseLabel(title)
        }
        openButton.onPress = onOpen
        closeButton.onPress = onClose
        self.onHover = onHover
    }

    private func updateCloseLabel(_ title: String) {
        let label = closeAction.map { $0.label + " · " + title }
        closeButton.setAccessibilityLabel(label)
        closeButton.toolTip = label
    }

    override func layout() {
        super.layout()
        let footer = pager == nil ? 0 : WindowPreviewPanel.pagerHeight
        let body = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - footer))
        artwork.frame = bounds
        artwork.footerHeight = footer
        openButton.frame = body
        closeButton.frame = WindowPreviewArtwork.closeFrame(in: body, compact: artwork.image == nil)
        pager?.frame = CGRect(x: 2, y: body.maxY, width: max(0, bounds.width - 4), height: footer)
    }

    func setGroupMembers(_ members: [WindowPreviewMember], index: Int?, select: @escaping (WindowPreviewTarget) -> Void)
    {
        guard let index else {
            if let pager {
                pager.removeFromSuperview()
                self.pager = nil
                needsLayout = true
            }
            return
        }
        let control = pager ?? WindowPreviewPager()
        if pager == nil {
            pager = control
            addSubview(control)
            needsLayout = true
        }
        control.configure(members: members, index: index, select: select)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        if window?.contentView === self { onHover(true) }
    }

    override func mouseExited(with event: NSEvent) {
        if window?.contentView === self { onHover(false) }
    }
}

@MainActor
private final class WindowPreviewPager: NSSegmentedControl {
    private var members: [WindowPreviewMember] = []
    private var index = 0
    private var select: ((WindowPreviewTarget) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    func configure(members: [WindowPreviewMember], index: Int, select: @escaping (WindowPreviewTarget) -> Void) {
        self.select = select
        guard self.index != index || self.members != members else { return }
        self.members = members
        self.index = index
        if segmentCount != 3 {
            segmentCount = 3
            trackingMode = .momentary
            segmentStyle = .rounded
            controlSize = .small
            setEnabled(false, forSegment: 1)
            target = self
            action = #selector(navigate)
        }
        setLabel("\(index + 1) / \(members.count)", forSegment: 1)
        for (segment, step, symbol) in [(0, -1, "chevron.left"), (2, 1, "chevron.right")] {
            let next = wrappedIndex(step)
            let label = "\(next + 1) / \(members.count) · \(members[next].title)"
            setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: label), forSegment: segment)
            setToolTip(members[next].title, forSegment: segment)
        }
    }

    private func wrappedIndex(_ step: Int) -> Int { (index + step + members.count) % members.count }

    @objc private func navigate() {
        guard window?.isVisible == true, selectedSegment == 0 || selectedSegment == 2 else { return }
        select?(members[wrappedIndex(selectedSegment == 0 ? -1 : 1)].target)
    }
}

@MainActor
private final class WindowPreviewArtwork: NSView {
    var cornerRadius = WindowPreviewContent.cornerRadius
    var drawsSolidBackground = false
    var footerHeight: CGFloat = 0 {
        didSet { if oldValue != footerHeight { needsDisplay = true } }
    }
    var image: NSImage? { didSet { needsDisplay = true } }
    var icon: NSImage? { didSet { needsDisplay = true } }
    var title: String { didSet { needsDisplay = true } }
    let canClose: Bool
    override var isFlipped: Bool { true }

    init(frame: CGRect, image: NSImage?, icon: NSImage?, title: String, canClose: Bool) {
        self.image = image
        self.icon = icon
        self.title = title
        self.canClose = canClose
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    static func closeFrame(in bounds: CGRect, compact: Bool = false) -> CGRect {
        CGRect(x: bounds.maxX - 29, y: compact ? bounds.midY - 12 : 2, width: 24, height: 24)
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = cornerRadius
        if drawsSolidBackground {
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }
        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.separatorColor.setStroke()
        outline.stroke()

        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let compact = image == nil
        let body = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - footerHeight)
        let closeFrame = Self.closeFrame(in: body, compact: compact)
        let titleX: CGFloat = compact ? 34 : 9
        let titleRight = canClose ? closeFrame.minX - 3 : bounds.maxX - 9
        let titleRect = CGRect(x: titleX, y: compact ? 10 : 6, width: max(0, titleRight - titleX), height: 18)
        if compact {
            let icon = icon ?? NSImage(named: NSImage.applicationIconName)
            icon?.draw(
                in: CGRect(x: 9, y: 8, width: 20, height: 20),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        }
        (title as NSString).draw(
            in: titleRect,
            withAttributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.labelColor, .paragraphStyle: style,
            ]
        )
        if canClose {
            let dot = closeFrame.insetBy(dx: 6, dy: 6)
            NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }

        guard let image else { return }
        let padding = WindowPreviewPanel.padding
        let header = WindowPreviewPanel.headerHeight
        let scale = min(
            (bounds.width - 2 * padding) / image.size.width,
            (body.height - header - padding) / image.size.height
        )
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = CGRect(x: bounds.midX - size.width / 2, y: header, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        let imageRadius = min(5, radius)
        NSBezierPath(roundedRect: rect, xRadius: imageRadius, yRadius: imageRadius).addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
    }
}

/// 본문과 닫기 영역은 표준 AX 버튼으로 노출하고 비활성 패널의 첫 클릭을 그대로 전달.
@MainActor
private final class WindowPreviewButton: NSButton {
    var onPress: () -> Void

    init(label: String, onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
        title = ""
        isBordered = false
        focusRingType = .none
        setAccessibilityLabel(label)
        target = self
        action = #selector(press)
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }

    /// 같은 버튼 위에서 누르고 놓았는지 실제 뷰 영역으로 판정.
    override func mouseDown(with event: NSEvent) {
        print(
            "[DEBUG-preview40] down type=\(event.type.rawValue) window=\(event.windowNumber) point=\(event.locationInWindow) time=\(event.timestamp) frame=\(frame) bounds=\(bounds) visible=\(window?.isVisible == true) hit=\(isHit(by: event))"
        )
        guard isEnabled, let window, isHit(by: event) else { return }
        var releasedInside = false
        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { tracked, stop in
            guard let tracked else {
                print("[DEBUG-preview40] tracked nil")
                stop.pointee = true
                return
            }
            print(
                "[DEBUG-preview40] tracked type=\(tracked.type.rawValue) window=\(tracked.windowNumber) point=\(tracked.locationInWindow) time=\(tracked.timestamp) frame=\(self.frame) bounds=\(self.bounds) hit=\(self.isHit(by: tracked))"
            )
            if tracked.type == .leftMouseUp {
                releasedInside = self.isHit(by: tracked)
                stop.pointee = true
            }
        }
        print(
            "[DEBUG-preview40] release inside=\(releasedInside) visible=\(self.window?.isVisible == true) connected=\(self.superview === self.window?.contentView)"
        )
        if releasedInside { press() }
    }

    private func isHit(by event: NSEvent) -> Bool {
        guard let window, event.window === window, let content = window.contentView,
            let parent = content.superview
        else {
            print(
                "[DEBUG-preview40] missing hierarchy window=\(String(describing: window?.windowNumber)) eventWindow=\(String(describing: event.window?.windowNumber))"
            )
            return false
        }
        let point = parent.convert(event.locationInWindow, from: nil)
        let hit = content.hitTest(point)
        if hit !== self {
            print(
                "[DEBUG-preview40] wrong hit=\(String(describing: hit)) converted=\(point) parentFrame=\(parent.frame) contentFrame=\(content.frame)"
            )
        }
        return hit === self
    }

    @objc private func press() {
        _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHidden, let window, window.isVisible, superview === window.contentView else { return false }
        onPress()
        return true
    }
}
