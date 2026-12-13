import AppKit

@MainActor
final class WindowPreviewPanel: NonConstrainingPanel {
    private var presentedTargets: [WindowPreviewTarget] = []
    private var cardSizes: [CGSize] = []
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
        windowSize: CGSize? = nil,
        pointerInPanel: Bool = false,
        icon: NSImage? = nil,
        title: String,
        anchorVisibleRect: CGRect,
        on screen: NSScreen,
        level: NSWindow.Level,
        theme: TaskbarTheme = .default,
        usesGlass: Bool = true,
        groupMembers: [WindowPreviewMember] = [],
        layout: WindowPreviewLayout = .single,
        groupImages: [WindowPreviewTarget: CGImage] = [:],
        onOpenMember: @escaping (WindowPreviewTarget) -> Void = { _ in },
        onCloseMember: @escaping (WindowPreviewTarget) -> Void = { _ in },
        onSelectMember: @escaping (WindowPreviewTarget) -> Void = { _ in },
        onOpen: @escaping () -> Void,
        onClose: @escaping () -> Void,
        onHover: @escaping (Bool) -> Void
    ) {
        let geometry = PanelScreenGeometry(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top
        )
        let selectedIndex = groupMembers.count > 1 ? groupMembers.firstIndex { $0.target == target } : nil
        let visible = Self.visibleMembers(
            groupMembers,
            selected: target,
            layout: layout,
            width: screen.visibleFrame.width
        )
        let pageSize = min(max(1, groupMembers.count), Self.capacity(layout: layout, width: screen.visibleFrame.width))
        let hasPager = selectedIndex != nil && (layout == .single || visible.count < groupMembers.count)
        let horizontal = layout == .horizontal && selectedIndex != nil
        let targets = horizontal ? visible.map(\.target) : [target]
        let sameCards = presentedTargets == targets
        var images = groupImages
        if horizontal { images[target] = image }
        // 패널 위에서는 새 프레임이나 뒤늦게 도착한 보조 이미지가 클릭 위치를 바꾸지 않음.
        if !pointerInPanel || !sameCards {
            cardSizes =
                horizontal
                ? visible.map { WindowPreviewGeometry.cardSize(image: images[$0.target], windowSize: $0.windowSize) }
                : [WindowPreviewGeometry.cardSize(image: image, windowSize: windowSize)]
        }
        let targetFrame =
            target.cgWindowID != nil || selectedIndex != nil
            ? WindowPreviewGeometry.panelFrame(
                sizes: cardSizes,
                pageSize: pageSize,
                hasPager: hasPager,
                anchor: anchorVisibleRect,
                on: geometry
            )
            : Self.compactFrame(
                title: title,
                canClose: target.closeAction != nil,
                anchor: anchorVisibleRect,
                on: geometry
            )
        guard let frame = targetFrame else {
            dismiss()
            return
        }
        let frameChanged = self.frame != frame
        let targetLevel = max(.floating, level)
        if self.level != targetLevel { self.level = targetLevel }
        if frameChanged { setFrame(frame, display: false) }
        if self.title != title { self.title = title }
        if horizontal {
            let group: WindowPreviewGroupContent
            if let existing = contentView as? WindowPreviewGroupContent {
                group = existing
            } else {
                group = WindowPreviewGroupContent(frame: CGRect(origin: .zero, size: frame.size))
                contentView = group
            }
            group.configure(
                members: groupMembers,
                visible: visible,
                selected: target,
                pageSize: pageSize,
                cardSizes: cardSizes,
                images: images,
                icon: icon,
                theme: theme,
                glass: usesGlass,
                onSelect: onSelectMember,
                onOpen: onOpenMember,
                onClose: onCloseMember,
                onHover: onHover
            )
        } else {
            if sameCards, let view = contentView as? WindowPreviewContent {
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
        }
        updateSurface(theme: theme, usesGlass: usesGlass)
        presentedTargets = targets
        presentedImage = image
        if !isVisible { orderFrontRegardless() }
        if frameChanged { invalidateShadow() }
    }

    func updateSurface(theme: TaskbarTheme, usesGlass: Bool) {
        (contentView as? WindowPreviewGroupContent)?.setSurface(theme: theme, glass: usesGlass)
        (contentView as? WindowPreviewContent)?.setSurface(
            theme: theme,
            glass: usesGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
    }

    static func visibleMembers(
        _ members: [WindowPreviewMember],
        selected: WindowPreviewTarget,
        layout: WindowPreviewLayout,
        width: CGFloat
    ) -> [WindowPreviewMember] {
        guard let index = members.firstIndex(where: { $0.target == selected }) else { return [] }
        let capacity = capacity(layout: layout, width: width)
        let start = index / capacity * capacity
        return Array(members[start..<min(start + capacity, members.count)])
    }

    static func capacity(layout: WindowPreviewLayout, width: CGFloat) -> Int {
        guard layout == .horizontal else { return 1 }
        let gap = WindowPreviewGeometry.padding
        let available = width - 2 * PanelGeometry.windowTitleTooltipScreenMargin
        return min(3, max(1, Int((available + gap) / (WindowPreviewGeometry.maximumWidth + gap))))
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
        presentedTargets.removeAll()
        cardSizes.removeAll()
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
        pager?.setSurface(theme: theme, glass: glass)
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
        if artwork.icon !== icon { artwork.icon = icon }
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
        let footer = pager == nil ? 0 : WindowPreviewGeometry.pagerHeight
        let body = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - footer))
        artwork.frame = bounds
        artwork.footerHeight = footer
        openButton.frame = body
        closeButton.frame = WindowPreviewArtwork.closeFrame(in: body, compact: body.height <= 36)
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
        control.setSurface(theme: surfaceTheme, glass: glass)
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
        if window != nil { onHover(true) }
    }

    override func mouseExited(with event: NSEvent) {
        if window != nil { onHover(false) }
    }
}

@MainActor
final class WindowPreviewGroupContent: NSView {
    private var cards: [WindowPreviewTarget: WindowPreviewContent] = [:]
    private var targets: [WindowPreviewTarget] = []
    private var cardSizes: [CGSize] = []
    private var images: [WindowPreviewTarget: CGImage] = [:]
    private var pager: WindowPreviewPager?
    private var onHover: (Bool) -> Void = { _ in }
    private var hoverArea: NSTrackingArea?
    override var isFlipped: Bool { true }

    func configure(
        members: [WindowPreviewMember],
        visible: [WindowPreviewMember],
        selected: WindowPreviewTarget,
        pageSize: Int,
        cardSizes: [CGSize],
        images: [WindowPreviewTarget: CGImage],
        icon: NSImage?,
        theme: TaskbarTheme,
        glass: Bool,
        onSelect: @escaping (WindowPreviewTarget) -> Void,
        onOpen: @escaping (WindowPreviewTarget) -> Void,
        onClose: @escaping (WindowPreviewTarget) -> Void,
        onHover: @escaping (Bool) -> Void
    ) {
        let targets = visible.map(\.target)
        let layoutChanged = self.targets != targets || self.cardSizes != cardSizes
        let hadPager = pager != nil
        self.onHover = onHover
        self.cardSizes = cardSizes
        self.targets = targets
        for target in Array(cards.keys) where !targets.contains(target) {
            cards.removeValue(forKey: target)?.removeFromSuperview()
        }
        for member in visible {
            let target = member.target
            let hover: (Bool) -> Void = { inside in
                if inside { onHover(true) }
                if inside, target != selected { onSelect(target) }
            }
            let frame = images[target]
            if let card = cards[target] {
                card.update(
                    image: self.images[target] === frame ? nil : frame.map { NSImage(cgImage: $0, size: .zero) },
                    replacesImage: self.images[target] !== frame,
                    icon: icon,
                    title: member.title,
                    onOpen: { onOpen(target) },
                    onClose: { onClose(target) },
                    onHover: hover
                )
            } else {
                let card = WindowPreviewContent(
                    frame: .zero,
                    image: frame.map { NSImage(cgImage: $0, size: .zero) },
                    icon: icon,
                    title: member.title,
                    closeAction: target.closeAction,
                    onOpen: { onOpen(target) },
                    onClose: { onClose(target) },
                    onHover: hover
                )
                cards[target] = card
                addSubview(card)
            }
        }
        self.images = images.filter { targets.contains($0.key) }
        if visible.count < members.count, let index = members.firstIndex(where: { $0.target == selected }) {
            let control = pager ?? WindowPreviewPager()
            if pager == nil {
                pager = control
                addSubview(control)
            }
            control.configure(members: members, index: index, pageSize: pageSize, select: onSelect)
        } else {
            pager?.removeFromSuperview()
            pager = nil
        }
        setSurface(theme: theme, glass: glass)
        if layoutChanged || hadPager != (pager != nil) { needsLayout = true }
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

    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }

    func setSurface(theme: TaskbarTheme, glass: Bool) {
        let glass = glass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        for card in cards.values {
            card.setSurface(theme: theme, glass: glass)
        }
        pager?.setSurface(theme: theme, glass: glass)
    }

    override func layout() {
        super.layout()
        guard !targets.isEmpty else { return }
        let footer = pager == nil ? 0 : WindowPreviewGeometry.pagerHeight
        let bottom = bounds.height - footer
        var left = max(0, (bounds.width - WindowPreviewGeometry.rowWidth(cardSizes)) / 2)
        for (target, size) in zip(targets, cardSizes) {
            let height = min(bottom, size.height)
            cards[target]?.frame = CGRect(
                x: left,
                y: bottom - height,
                width: min(size.width, bounds.width),
                height: height
            )
            left += size.width + WindowPreviewGeometry.padding
        }
        pager?.frame = CGRect(x: 0, y: bounds.height - footer, width: bounds.width, height: footer)
    }
}

@MainActor
final class WindowPreviewPager: NSVisualEffectView {
    private let previous = WindowPreviewButton(label: "", onPress: {})
    private let next = WindowPreviewButton(label: "", onPress: {})
    private let position = NSTextField(labelWithString: "")
    override var isFlipped: Bool { true }

    override init(frame: CGRect) {
        super.init(frame: frame)
        material = .popover
        state = .active
        wantsLayer = true
        layer?.masksToBounds = true
        position.alignment = .center
        position.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        position.textColor = .labelColor
        for (button, symbol) in [(previous, "chevron.left"), (next, "chevron.right")] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.contentTintColor = .labelColor
            button.wantsLayer = true
            button.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            addSubview(button)
        }
        addSubview(position)
    }
    required init?(coder: NSCoder) { nil }

    func configure(
        members: [WindowPreviewMember],
        index: Int,
        pageSize: Int = 1,
        select: @escaping (WindowPreviewTarget) -> Void
    ) {
        let start = index / pageSize * pageSize
        let end = min(start + pageSize, members.count)
        position.stringValue =
            pageSize == 1 ? "\(index + 1) / \(members.count)" : "\(start + 1)–\(end) / \(members.count)"
        let before = start == 0 ? (members.count - 1) / pageSize * pageSize : start - pageSize
        let after = end == members.count ? 0 : end
        for (button, destination) in [(previous, before), (next, after)] {
            let member = members[destination]
            button.setAccessibilityLabel("\(destination + 1) / \(members.count) · \(member.title)")
            button.toolTip = member.title
            button.onPress = { select(member.target) }
        }
    }

    func setSurface(theme: TaskbarTheme, glass: Bool) {
        blendingMode = glass ? .behindWindow : .withinWindow
        state = glass ? .active : .inactive
        layer?.cornerRadius = theme == .windows10 ? 0 : 4
        for button in [previous, next] { button.layer?.cornerRadius = theme == .windows10 ? 0 : 4 }
    }

    override func layout() {
        super.layout()
        previous.frame = CGRect(x: bounds.midX - 76, y: 2, width: 28, height: 24)
        next.frame = CGRect(x: bounds.midX + 48, y: 2, width: 28, height: 24)
        position.frame = CGRect(x: bounds.midX - 46, y: 6, width: 92, height: 16)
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
    var icon: NSImage? {
        didSet { if image == nil || bounds.height - footerHeight <= 36 { needsDisplay = true } }
    }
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
        let body = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - footerHeight)
        let compact = body.height <= 36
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

        let padding = WindowPreviewGeometry.padding
        let header = WindowPreviewGeometry.headerHeight
        let availableHeight = body.height - header - padding
        guard let image else {
            if !compact {
                let placeholder = icon ?? NSImage(named: NSImage.applicationIconName)
                let side = min(48, availableHeight)
                placeholder?.draw(
                    in: CGRect(
                        x: body.midX - side / 2,
                        y: header + (availableHeight - side) / 2,
                        width: side,
                        height: side
                    ),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 0.6,
                    respectFlipped: true,
                    hints: nil
                )
            }
            return
        }
        let scale = min((bounds.width - 2 * padding) / image.size.width, availableHeight / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = CGRect(
            x: bounds.midX - size.width / 2,
            y: header + (availableHeight - size.height) / 2,
            width: size.width,
            height: size.height
        )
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
        guard isEnabled, let window, isHit(by: event) else { return }
        var releasedInside = false
        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            timeout: NSEvent.foreverDuration,
            mode: .eventTracking
        ) { tracked, stop in
            guard let tracked else {
                stop.pointee = true
                return
            }
            if tracked.type == .leftMouseUp {
                releasedInside = self.isHit(by: tracked)
                stop.pointee = true
            }
        }
        if releasedInside { press() }
    }

    private func isHit(by event: NSEvent) -> Bool {
        guard let window, event.window === window, let content = window.contentView,
            let parent = content.superview
        else { return false }
        return content.hitTest(parent.convert(event.locationInWindow, from: nil)) === self
    }

    @objc private func press() {
        _ = accessibilityPerformPress()
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHiddenOrHasHiddenAncestor, let window, window.isVisible,
            let content = window.contentView, isDescendant(of: content)
        else { return false }
        onPress()
        return true
    }
}
