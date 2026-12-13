import AppKit
import SwiftUI
import XCTest

final class WindowTitleTooltipTests: XCTestCase {
    func testContentAndSlotWidthsAcrossBarHeights() {
        for height in 24...48 {
            let scale = DockPanelHeight(clamping: CGFloat(height)).scale
            for width: CGFloat in [100, 171, 260] {
                let sizing = ChipLabelSizing(width: WindowLabelWidth(clamping: width))
                XCTAssertEqual(ChipPillMetrics.slotWidth(showsTitle: true, scale: scale, sizing: sizing), width)
                let label = ChipPillMetrics.labelWidth(scale: scale, sizing: sizing)
                XCTAssertGreaterThan(label, 0)
                XCTAssertEqual(label + 44 * scale, width, accuracy: 0.001)
                XCTAssertEqual(ChipPillMetrics.slotWidth(showsTitle: false, scale: scale, sizing: sizing), 36 * scale)
            }
        }
        XCTAssertEqual(ChipPillMetrics.chipHeight, DockPanelHeight.native.points)
        XCTAssertEqual(ChipPillMetrics.iconSlot, 20)
    }

    @MainActor
    func testRenderedBadgesStayWithinTheirSizeLimitWhenTextChanges() {
        let labels = ["1", "12", "99+", "•", "1234567890", "동기화가 필요합니다"]
        for height: CGFloat in [24, 30, 48] {
            let scale = DockPanelHeight(clamping: height).scale
            let host = NSHostingView(rootView: ChipBadgeView(text: labels[0], scale: scale))
            for text in labels {
                host.rootView = ChipBadgeView(text: text, scale: scale)
                let size = host.fittingSize
                let minimum = text == "•" ? CGFloat(7) : 12
                XCTAssertEqual(size.height, ceil(minimum * scale), accuracy: 0.01, text)
                XCTAssertGreaterThanOrEqual(size.width, ceil(minimum * scale) - 0.01, text)
                XCTAssertLessThanOrEqual(size.width, ceil(20 * scale) + 0.01, text)
            }
        }
    }

    @MainActor
    func testIconBadgeOverlayLeavesTheIconCenterVisibleAcrossInsetsAndScales() throws {
        for height: CGFloat in [24, 30, 48] {
            let scale = height / 30
            for displayScale: CGFloat in [1, 2] {
                for kind in ["pinned", "task-title", "task-icon"] {
                    let width: CGFloat = kind == "pinned" ? height : (kind == "task-title" ? 171 : 36 * scale)
                    let iconX: CGFloat = kind == "pinned" ? 5 * scale : (kind == "task-title" ? 6 : 8) * scale
                    func render(_ badge: String?) throws -> NSBitmapImageRep {
                        let host = NSHostingView(
                            rootView:
                                Color.blue.frame(width: 20 * scale, height: 20 * scale)
                                .chipBadge(badge, scale: scale)
                                .padding(.leading, iconX)
                                .frame(width: width, height: height, alignment: .leading)
                                .environment(\.colorScheme, .dark).environment(\.displayScale, displayScale)
                        )
                        XCTAssertEqual(host.fittingSize.width, ceil(width), accuracy: 0.01)
                        XCTAssertEqual(host.fittingSize.height, height, accuracy: 0.01)
                        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
                        host.layoutSubtreeIfNeeded()
                        let bitmap = try XCTUnwrap(
                            NSBitmapImageRep(
                                bitmapDataPlanes: nil,
                                pixelsWide: Int(ceil(width * displayScale)),
                                pixelsHigh: Int(ceil(height * displayScale)),
                                bitsPerSample: 8,
                                samplesPerPixel: 4,
                                hasAlpha: true,
                                isPlanar: false,
                                colorSpaceName: .deviceRGB,
                                bytesPerRow: 0,
                                bitsPerPixel: 0
                            )
                        )
                        bitmap.size = host.bounds.size
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        return bitmap
                    }
                    let original = try render(nil)
                    for text in ["•", "1", "12", "99+", "ON", "1234567890"] {
                        let bitmap = try render(text)
                        let context = "\(kind) height=\(height) displayScale=\(displayScale) text=\(text)"
                        var badgeBounds = CGRect.null
                        for y in 0..<bitmap.pixelsHigh {
                            for x in 0..<bitmap.pixelsWide {
                                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                                    color.redComponent > 0.8, color.greenComponent < 0.4,
                                    color.blueComponent < 0.4
                                else { continue }
                                badgeBounds = badgeBounds.union(
                                    CGRect(
                                        x: CGFloat(x) / displayScale,
                                        y: CGFloat(y) / displayScale,
                                        width: 1 / displayScale,
                                        height: 1 / displayScale
                                    )
                                )
                            }
                        }
                        XCTAssertFalse(badgeBounds.isNull, context)
                        XCTAssertGreaterThanOrEqual(badgeBounds.minY, 0, context)
                        XCTAssertLessThanOrEqual(badgeBounds.maxY, height / 2 + 0.1, context)
                        XCTAssertLessThanOrEqual(badgeBounds.maxX, width + 0.1, context)
                        if text == "•" {
                            XCTAssertEqual(badgeBounds.maxX, iconX + 21 * scale, accuracy: 1.5 / displayScale, context)
                            XCTAssertGreaterThan(badgeBounds.minX, iconX + 10 * scale, context)
                            XCTAssertEqual(badgeBounds.minY, 4 * scale, accuracy: 1.0, context)
                            XCTAssertLessThanOrEqual(badgeBounds.width, 7 * scale + 1 / displayScale, context)
                        } else {
                            XCTAssertEqual(badgeBounds.maxX, iconX + 25 * scale, accuracy: 1.0, context)
                        }
                        let centerX = Int(((iconX + 10 * scale) * displayScale).rounded(.down))
                        let centerY = Int((height / 2 * displayScale).rounded(.down))
                        XCTAssertEqual(
                            bitmap.colorAt(x: centerX, y: centerY),
                            original.colorAt(x: centerX, y: centerY),
                            context
                        )
                    }
                }
            }
        }
    }

    @MainActor
    func testAttentionBackgroundPulsesTwiceBeforeItStaysHighlighted() {
        for time in [0.0, 0.8] {
            XCTAssertEqual(ChipAttentionBackground.pulseOpacity(elapsed: time), 0.18, accuracy: 0.001)
        }
        for time in [0.4, 1.2] {
            XCTAssertEqual(ChipAttentionBackground.pulseOpacity(elapsed: time), 0.72, accuracy: 0.001)
        }
        for time in [1.6, 4.0] {
            XCTAssertEqual(ChipAttentionBackground.pulseOpacity(elapsed: time), 0.31, accuracy: 0.001)
        }
    }

    func testBubbleMetricsMatchTheMeasuredNativeDockLabel() {
        let native = WindowTitleTooltipStyle.native
        XCTAssertEqual(native.height, 26)
        XCTAssertEqual(native.fontSize, 14)
        XCTAssertEqual(native.horizontalPadding, 13)
        XCTAssertEqual(native.tailWidth, 23)
        XCTAssertEqual(native.tailHeight, 6.5)
        XCTAssertEqual(native.tipGap, 6.5)
        XCTAssertEqual(native.maximumWidth, 360)
        let slope =
            (native.tailShoulderHalfWidth - native.tailTipHalfWidth)
            / (native.tailTipDepth - native.tailShoulderDepth)
        XCTAssertEqual(slope, 1.17, accuracy: 0.05)
        let extrapolated = native.tailTipDepth + native.tailTipHalfWidth / slope
        XCTAssertGreaterThan(
            extrapolated,
            native.tailHeight,
            "꼬리 양쪽 직선을 연장한 교점은 둥글게 처리한 실제 끝보다 아래에 있어야 합니다."
        )
        XCTAssertEqual(native.cornerRadius, native.height / 2)
    }

    func testBubbleRemeasuresInTheSameTurnWhenTheTitleChanges() {
        for scheme in [ColorScheme.light, .dark] {
            func bubble(_ title: String) -> AnyView {
                AnyView(
                    WindowTitleTooltipView(title: title, style: .native)
                        .environment(\.colorScheme, scheme)
                )
            }
            let host = NSHostingView(rootView: bubble("Notes"))
            let short = host.fittingSize
            host.rootView = bubble("Adobe Illustrator 2026")
            let long = host.fittingSize
            let fresh = NSHostingView(rootView: bubble("Adobe Illustrator 2026")).fittingSize
            XCTAssertEqual(long.width, fresh.width, accuracy: 0.5, "\(scheme): stale width after a title change")
            XCTAssertGreaterThan(long.width, short.width + 60, "\(scheme)")
            XCTAssertEqual(long.height, short.height, accuracy: 0.5, "\(scheme)")
            host.rootView = bubble(String(repeating: "Long window title ", count: 24))
            XCTAssertGreaterThan(host.fittingSize.height, long.height * 2)

        }
    }

    func testShapeExtendsADownwardTailAtTheHorizontalCentre() {
        let style = WindowTitleTooltipStyle.native
        let rect = CGRect(x: 0, y: 0, width: 85, height: style.height + style.tailHeight)
        let box = WindowTitleTooltipShape(style: style).path(in: rect).boundingRect
        XCTAssertEqual(box.maxY, rect.maxY, accuracy: 0.5, "꼬리 끝이 도형의 아래쪽 경계에 닿아야 합니다.")
        XCTAssertEqual(box.width, rect.width, accuracy: 0.5, "말풍선 본체가 전체 너비를 채워야 합니다.")

        let tip = WindowTitleTooltipShape(style: style).path(in: rect)
        let nearTip = tip.boundingRect
        XCTAssertEqual(nearTip.midX, rect.midX, accuracy: 0.5)
        XCTAssertFalse(
            tip.contains(CGPoint(x: rect.minX + 2, y: rect.maxY - 1)),
            "꼬리 끝의 양옆은 도형 바깥이어야 합니다."
        )
        XCTAssertTrue(
            tip.contains(CGPoint(x: rect.midX, y: rect.maxY - 1)),
            "꼬리 끝의 중앙은 도형 안에 있어야 합니다."
        )
    }

    func testHiddenAndTruncatedTitlesNeedAFullTitleTooltip() {
        let title = "Notes"
        for fontSize: CGFloat in [10, 12, 16] {
            let font = WindowTitleTextMetrics.font(size: fontSize)
            XCTAssertEqual(font, NSFont.systemFont(ofSize: fontSize, weight: .medium))
            let measured = (title as NSString).size(withAttributes: [.font: font]).width
            func needsTooltip(_ visibleTitle: String?, width: CGFloat) -> Bool {
                WindowTitleTextMetrics.needsTooltip(
                    visibleTitle: visibleTitle,
                    fontSize: fontSize,
                    availableWidth: width
                )
            }
            XCTAssertTrue(needsTooltip(nil, width: 80))
            XCTAssertTrue(needsTooltip(title, width: measured - 1))
            XCTAssertFalse(needsTooltip(title, width: measured))
            XCTAssertFalse(needsTooltip("", width: 80))
        }
    }

    func testPreviewTargetFollowsRepresentativeTabWithoutChangingSlot() throws {
        var first = previewRecord("first", cgWindowID: 11, status: .active)
        var second = previewRecord("second", cgWindowID: 22, status: .minimized)
        let before = StripItem(members: [first, second])
        let target = try XCTUnwrap(WindowPreviewTarget(item: before))
        XCTAssertEqual(target.slotID, "tabgrp-preview")
        XCTAssertEqual(target.actionWindowID, "first")
        XCTAssertEqual(target.cgWindowID, 11)
        XCTAssertEqual(target.pid, 42)
        XCTAssertTrue(target.isCurrent(in: previewSnapshot([first, second])))

        first.status = .minimized
        second.status = .active
        let after = StripItem(members: [first, second])
        let changed = try XCTUnwrap(WindowPreviewTarget(item: after))
        XCTAssertEqual(changed.slotID, target.slotID)
        XCTAssertEqual(changed.actionWindowID, "second")
        XCTAssertEqual(changed.cgWindowID, 22)
        XCTAssertFalse(target.isCurrent(in: previewSnapshot([first, second])))
        XCTAssertTrue(changed.isCurrent(in: previewSnapshot([first, second])))
        XCTAssertNotEqual(previewRequest(before), previewRequest(after))
    }

    func testGroupedCloseIncludesEveryCurrentTabAndRejectsAReplacedSlot() throws {
        let first = previewRecord("first", cgWindowID: 11, status: .active)
        let second = previewRecord("second", cgWindowID: 22)
        let target = try XCTUnwrap(WindowPreviewTarget(item: StripItem(members: [first, second])))
        let other = previewRecord("other", cgWindowID: 44, groupID: "tabgrp-other")
        XCTAssertEqual(Set(target.closeWindowIDs(in: previewSnapshot([first, second, other]))), ["first", "second"])
        let added = previewRecord("added", cgWindowID: 33)
        XCTAssertEqual(
            Set(target.closeWindowIDs(in: previewSnapshot([first, second, added]))),
            ["first", "second", "added"]
        )
        XCTAssertEqual(target.closeWindowIDs(in: previewSnapshot([first, other])), ["first"])
        XCTAssertTrue(target.closeWindowIDs(in: .empty).isEmpty)
        XCTAssertTrue(target.closeWindowIDs(in: previewSnapshot([previewRecord("first", cgWindowID: 99)])).isEmpty)
        XCTAssertTrue(
            target.closeWindowIDs(in: previewSnapshot([previewRecord("first", cgWindowID: 11, pid: 43)])).isEmpty
        )
        let fallback = previewRecord("app-test", cgWindowID: nil, groupID: "app-test")
        let appTarget = try XCTUnwrap(WindowPreviewTarget(item: StripItem(record: fallback)))
        XCTAssertTrue(appTarget.closeWindowIDs(in: previewSnapshot([fallback])).isEmpty)
    }

    func testPreviewTargetRejectsRemovedReplacedAndInvalidWindows() throws {
        let original = previewRecord("window", cgWindowID: 11)
        let target = try XCTUnwrap(WindowPreviewTarget(item: StripItem(record: original)))
        XCTAssertFalse(target.isCurrent(in: .empty))
        XCTAssertFalse(target.isCurrent(in: previewSnapshot([previewRecord("window", cgWindowID: 12)])))
        XCTAssertFalse(target.isCurrent(in: previewSnapshot([previewRecord("window", cgWindowID: 11, pid: 43)])))
        XCTAssertFalse(
            target.isCurrent(in: previewSnapshot([previewRecord("window", cgWindowID: 11, groupID: "new-slot")]))
        )
        for record in [
            previewRecord("app-test", cgWindowID: nil, groupID: "app-test"),
            previewRecord("app-test", cgWindowID: 11, groupID: "app-test"),
            previewRecord("synthetic", cgWindowID: nil),
            previewRecord("zero", cgWindowID: 0),
        ] {
            let target = WindowPreviewTarget(item: StripItem(record: record))
            XCTAssertNotNil(target, record.id.rawValue)
            XCTAssertNil(target?.cgWindowID, record.id.rawValue)
        }
        XCTAssertNil(WindowPreviewTarget(item: StripItem(record: previewRecord("no-process", pid: 0))))
        XCTAssertEqual(
            WindowPreviewTarget(item: StripItem(record: previewRecord("app-test", cgWindowID: nil)))?.closeAction,
            nil
        )
        for (id, expected): (String, WindowPreviewTarget.CloseAction?) in [
            ("app-com.apple.Music", .quitApp), ("app-com.apple.finder", nil),
            ("app-" + TaskbarIdentity.debugID, nil), ("app-" + TaskbarIdentity.releaseID, nil),
            ("synthetic-window", .closeWindow),
        ] {
            let target = try XCTUnwrap(
                WindowPreviewTarget(item: StripItem(record: previewRecord(id, cgWindowID: nil, groupID: id)))
            )
            XCTAssertEqual(target.closeAction, expected)
        }
    }

    func testPreviewTargetLookupMatchesFullProjectionAcrossTabStatesAndOrder() {
        let statuses: [WindowStatus] = [.active, .inactive, .minimized, .hidden, .closedPending, .disappeared]
        let orders = [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
        let unrelated = previewRecord("unrelated", cgWindowID: 99, groupID: "other-slot")
        for firstStatus in statuses {
            for secondStatus in statuses {
                for thirdStatus in statuses {
                    let records = [
                        previewRecord("first", cgWindowID: 33, status: firstStatus),
                        previewRecord("second", cgWindowID: 11, status: secondStatus),
                        previewRecord("third", cgWindowID: 22, status: thirdStatus),
                    ]
                    let candidates = records.compactMap { WindowPreviewTarget(item: StripItem(record: $0)) }
                    for order in orders {
                        let snapshot = previewSnapshot([
                            records[order[0]], unrelated, records[order[1]], records[order[2]],
                        ])
                        let previous = StripItem.items(from: snapshot).first { $0.id == "tabgrp-preview" }
                        let expected = previous.flatMap { WindowPreviewTarget(item: $0) }
                        XCTAssertEqual(
                            StripItem.members(ofSlotID: "tabgrp-preview", in: snapshot).map(\.id.rawValue),
                            previous?.memberWindowIDs
                        )
                        for candidate in candidates {
                            XCTAssertEqual(candidate.isCurrent(in: snapshot), candidate == expected)
                        }
                    }
                }
            }
        }
    }

    func testPreviewTargetLookupPreservesIndependentSlotsSparseOrderAndIDCollisions() {
        let first = previewRecord("first", cgWindowID: 22, status: .minimized)
        let second = previewRecord("second", cgWindowID: 11, status: .hidden)
        let independent = previewRecord("independent", cgWindowID: nil)
        let zero = previewRecord("zero", cgWindowID: 0)
        let otherProcess = previewRecord("other-process", cgWindowID: 44, pid: 43)
        let equalNumber = previewRecord("same-number", cgWindowID: 22, status: .minimized)
        let invalidAction = previewRecord("app-window", cgWindowID: 55)
        let invalidProcess = previewRecord("no-process", cgWindowID: 66, pid: 0)
        let appSlot = previewRecord("app-fallback", cgWindowID: nil, groupID: "app-fallback")
        let cases = [
            [independent, first, second], [first, independent, second], [first, second, independent],
            [zero, first, second], [first, zero, second], [first, otherProcess, second],
            [first, equalNumber], [equalNumber, first], [invalidAction, first], [invalidProcess, first],
            [appSlot, first, second], [first],
        ]
        var snapshots = cases.map { previewSnapshot($0) }
        // 사전에만 있는 창은 제외하고, 누락 ID는 건너뛰며 순서 배열의 중복은 원래대로 보존.
        var sparse = previewSnapshot([first, second])
        let unlisted = previewRecord("unlisted", cgWindowID: 77)
        sparse.windows[unlisted.id] = unlisted
        sparse.orderedWindowIDs = [WindowID(rawValue: "missing"), second.id, first.id, second.id]
        snapshots.append(sparse)
        snapshots.append(DockSnapshot(windows: sparse.windows, orderedWindowIDs: []))
        snapshots.append(.empty)

        for snapshot in snapshots {
            let previous = StripItem.items(from: snapshot)
            for slotID in ["tabgrp-preview", "app-fallback", "missing-slot"] {
                let slot = previous.first { $0.id == slotID }
                let expected = slot.flatMap { WindowPreviewTarget(item: $0) }
                XCTAssertEqual(
                    StripItem.members(ofSlotID: slotID, in: snapshot).map(\.id.rawValue),
                    slot?.memberWindowIDs ?? []
                )
                let candidates = [first, second, otherProcess, equalNumber, unlisted].map { record in
                    WindowPreviewTarget(
                        slotID: slotID,
                        actionWindowID: record.id.rawValue,
                        cgWindowID: record.id.rawValue.hasPrefix("app-") ? nil : record.cgWindowID,
                        pid: record.pid
                    )
                }
                for candidate in candidates {
                    XCTAssertEqual(candidate.isCurrent(in: snapshot), candidate == expected)
                }
            }
        }
    }

    func testPreviewHoverIncludesFullTitleCardsAndPreservesTextOnlyFallback() throws {
        let item = StripItem(record: previewRecord("window"))
        let preview = try XCTUnwrap(previewRequest(item))
        XCTAssertNotNil(preview.previewTarget)
        XCTAssertEqual(preview.title, "Full window title · 99+")
        XCTAssertEqual(preview.previewTitle, "Full window title")
        XCTAssertNil(previewRequest(item, previewsEnabled: false))

        let text = try XCTUnwrap(previewRequest(item, previewsEnabled: false, needsTextTooltip: true))
        XCTAssertNil(text.previewTarget)
        XCTAssertNil(text.previewTitle)
        XCTAssertEqual(text.title, preview.title)

        for record in [
            previewRecord("synthetic", cgWindowID: nil),
            previewRecord("app-test", cgWindowID: nil, groupID: "app-test"),
        ] {
            let fallback = StripItem(record: record)
            XCTAssertNotNil(previewRequest(fallback))
            let request = try XCTUnwrap(previewRequest(fallback, needsTextTooltip: true))
            XCTAssertNotNil(request.previewTarget)
            XCTAssertNil(request.previewTarget?.cgWindowID)
            XCTAssertEqual(request.previewTitle, "Full window title")
        }
    }

    func testPreviewUsesSelectedWindowsVisibilityWithoutChangingItsIdentity() throws {
        let first = StripItem(record: previewRecord("a", cgWindowID: 11, groupID: "a"))
        func request(_ status: WindowStatus) throws -> WindowTitleTooltipRequest {
            var record = previewRecord("b", cgWindowID: 12, groupID: "b", status: status)
            record.bounds = CGRect(x: 30, y: -10, width: 900, height: 1600)
            let other = StripItem(record: record)
            let request = try XCTUnwrap(
                WindowTitleTooltipRequest.candidate(
                    item: first,
                    title: "A",
                    previewTitle: "A",
                    anchorVisibleRect: CGRect(x: 0, y: 10, width: 100, height: 30),
                    isHovered: false,
                    previewsEnabled: true,
                    groupMembers: [first, other],
                    needsTextTooltip: { false }
                )
            )
            XCTAssertFalse(request.isMinimizedOrHidden)
            XCTAssertEqual(previewRequest(other)?.isMinimizedOrHidden, other.isMinimizedOrHidden)
            XCTAssertEqual(previewRequest(other)?.windowSize, other.bounds?.size)
            return request
        }
        for state in [WindowStatus.minimized, .hidden] {
            let group = try request(state)
            let selected = try XCTUnwrap(group.selecting(group.groupMembers[1].target))
            XCTAssertTrue(selected.isMinimizedOrHidden)
            XCTAssertEqual(selected.windowSize, CGSize(width: 900, height: 1600))
            let restored = try request(.inactive).retainingSelection(from: selected)
            XCTAssertFalse(restored.isMinimizedOrHidden)
            XCTAssertEqual(restored.previewTarget, selected.previewTarget)
            XCTAssertNotEqual(restored, selected)
        }
    }

    func testPreviewCandidateTracksAnchorChangesWhenPointerMovesIntoPanel() throws {
        let item = StripItem(record: previewRecord("window"))
        let before = try XCTUnwrap(previewRequest(item))
        let moved = try XCTUnwrap(previewRequest(item, anchor: CGRect(x: 80, y: 20, width: 100, height: 30)))
        XCTAssertEqual(before.previewTarget, moved.previewTarget)
        XCTAssertNotEqual(before, moved)
        XCTAssertNil(previewRequest(item, anchor: .zero))
        XCTAssertEqual(previewRequest(item, isHovered: false), before)
    }

    func testTitleWidthIsMeasuredOnlyForHoveredTextTooltipCandidates() {
        let item = StripItem(record: previewRecord("window"))
        var measureCount = 0
        func measure() -> Bool {
            measureCount += 1
            return true
        }
        XCTAssertNotNil(previewRequest(item, needsTextTooltip: measure()))
        XCTAssertNil(previewRequest(item, previewsEnabled: false, needsTextTooltip: measure(), isHovered: false))
        XCTAssertNil(previewRequest(item, previewsEnabled: false, needsTextTooltip: measure(), anchor: .zero))
        XCTAssertEqual(measureCount, 0)
        XCTAssertNotNil(previewRequest(item, previewsEnabled: false, needsTextTooltip: measure()))
        XCTAssertEqual(measureCount, 1)
    }

    private func previewRecord(
        _ id: String,
        cgWindowID: CGWindowID? = 11,
        pid: Int32 = 42,
        groupID: String = "tabgrp-preview",
        status: WindowStatus = .active
    ) -> WindowRecord {
        WindowRecord(
            id: WindowID(rawValue: id),
            appID: AppID(rawValue: "test.preview"),
            pid: pid,
            bundleIdentifier: "test.preview",
            title: id,
            bounds: nil,
            status: status,
            cgWindowID: cgWindowID,
            groupID: groupID
        )
    }

    private func previewSnapshot(_ records: [WindowRecord]) -> DockSnapshot {
        DockSnapshot(
            windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
            orderedWindowIDs: records.map(\.id)
        )
    }

    private func previewRequest(
        _ item: StripItem,
        previewsEnabled: Bool = true,
        needsTextTooltip: @autoclosure () -> Bool = false,
        anchor: CGRect = CGRect(x: 10, y: 20, width: 100, height: 30),
        isHovered: Bool = true
    ) -> WindowTitleTooltipRequest? {
        WindowTitleTooltipRequest.candidate(
            item: item,
            title: "Full window title · 99+",
            previewTitle: "Full window title",
            anchorVisibleRect: anchor,
            isHovered: isHovered,
            previewsEnabled: previewsEnabled,
            needsTextTooltip: needsTextTooltip
        )
    }

    @MainActor
    func testRenderedLabelKeepsItsAllocatedWidthAfterTitleChanges() {
        func label(_ title: String) -> WindowChipTitleLabel {
            WindowChipTitleLabel(title: title, fontSize: 12, width: 133, color: .primary)
        }
        let host = NSHostingView(rootView: label("A"))
        XCTAssertEqual(host.fittingSize.width, 133)
        host.rootView = label(String(repeating: "Long title ", count: 20))
        XCTAssertEqual(host.fittingSize.width, 133)
    }

    @MainActor
    func testHiddenAppTakesPrecedenceOverMinimizedWindow() throws {
        let tracker = AppTracker()
        let window = WindowEntry(
            cgWindowID: 1,
            token: "tabgrp-fixture",
            title: "Notes",
            bounds: nil,
            isMinimized: true,
            isFocused: false,
            everSeenVisible: true
        )
        var app = AppEntry(
            pid: 100,
            bundleIdentifier: "test.notes",
            appName: "Notes",
            activationPolicy: .regular,
            executablePath: nil,
            windowsByID: [1: window],
            windowOrder: [1],
            isHidden: true
        )
        for (hidden, text) in [(true, "(Notes)"), (false, "[Notes]")] {
            app.isHidden = hidden
            tracker.installFixtureForTesting(app)
            tracker.rebuildSnapshotForTesting()
            let item = try XCTUnwrap(StripItem.items(from: tracker.snapshot).first)
            let marked = TaskTitlePresentation(title: item.title, status: item.status, marksWindowState: true)
            XCTAssertEqual(marked.text, text)
            XCTAssertTrue(marked.isDimmed)
        }
    }

    func testVisibilityMarkersFollowTheEffectiveWindowStatus() {
        for (status, expected, dimmed) in [
            (WindowStatus.minimized, "[Notes]", true), (.hidden, "(Notes)", true),
            (.inactive, "Notes", false), (.active, "Notes", false),
        ] {
            let marked = TaskTitlePresentation(title: "Notes", status: status.rawValue, marksWindowState: true)
            XCTAssertEqual(marked.text, expected)
            XCTAssertEqual(marked.isDimmed, dimmed)
            let plain = TaskTitlePresentation(title: "Notes", status: status.rawValue, marksWindowState: false)
            XCTAssertEqual(plain.text, "Notes")
            XCTAssertFalse(plain.isDimmed)
        }
    }
}

final class ScreenRectReaderTests: XCTestCase {
    private final class Task: ScreenRectDeliveryTask {
        private let action: () -> Void
        private(set) var isCancelled = false

        init(action: @escaping () -> Void) { self.action = action }
        func cancel() { isCancelled = true }
        func run() { if !isCancelled { action() } }
        func forceRun() { action() }
    }

    /// 좌표 전달 예약을 수동 실행해 콜백 교체와 분리 후 취소를 검증.
    private final class Scheduler: ScreenRectDeliveryScheduling {
        struct Scheduled {
            let delay: TimeInterval
            let task: Task
        }

        private(set) var scheduled: [Scheduled] = []

        func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScreenRectDeliveryTask {
            let task = Task(action: action)
            scheduled.append(Scheduled(delay: delay, task: task))
            return task
        }

        func runAll() {
            let tasks = scheduled
            scheduled.removeAll()
            for scheduled in tasks { scheduled.task.run() }
        }
    }

    func testReportsEveryDistinctRectInOrder() {
        let scheduler = Scheduler()
        var reported: [CGRect] = []
        let view = ScreenRectReader.TrackingView(
            scheduler: scheduler,
            onChange: { reported.append($0) }
        )
        let a = CGRect(x: 1, y: 2, width: 3, height: 4)
        let b = CGRect(x: 2, y: 3, width: 4, height: 5)

        view.enqueue(a)
        view.enqueue(a)
        view.enqueue(b)
        view.enqueue(a)
        scheduler.runAll()

        XCTAssertEqual(reported, [a, b, a])
        XCTAssertEqual(scheduler.scheduled.count, 0)
    }

    func testPendingDeliveryUsesTheLatestCallback() {
        let scheduler = Scheduler()
        var old: [CGRect] = []
        var latest: [CGRect] = []
        let view = ScreenRectReader.TrackingView(
            scheduler: scheduler,
            onChange: { old.append($0) }
        )
        let rect = CGRect(x: 1, y: 2, width: 3, height: 4)

        view.enqueue(rect)
        view.update(onChange: { latest.append($0) })
        scheduler.runAll()

        XCTAssertTrue(old.isEmpty)
        XCTAssertEqual(latest, [rect])
    }

    func testDetachCancellationBlocksPendingCallbacks() {
        let scheduler = Scheduler()
        var reported: [CGRect] = []
        let view = ScreenRectReader.TrackingView(
            scheduler: scheduler,
            onChange: { reported.append($0) }
        )
        view.enqueue(CGRect(x: 1, y: 2, width: 3, height: 4))
        view.cancelPendingDelivery()
        scheduler.runAll()
        XCTAssertTrue(reported.isEmpty, "뷰를 분리하면 대기 중인 좌표 전달을 취소해야 합니다.")
    }

    func testWindowMovementTriggersAFreshReport() {
        let scheduler = Scheduler()
        var reported: [CGRect] = []
        let view = ScreenRectReader.TrackingView(
            scheduler: scheduler,
            onChange: { reported.append($0) }
        )
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(view)
        view.frame = CGRect(x: 10, y: 10, width: 50, height: 20)
        scheduler.runAll()
        reported.removeAll()

        window.setFrameOrigin(CGPoint(x: 400, y: 300))
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
        scheduler.runAll()
        XCTAssertFalse(reported.isEmpty, "창을 옮기면 변경된 화면 좌표를 전달해야 합니다.")

        view.removeFromSuperview()
        reported.removeAll()
        NotificationCenter.default.post(name: NSWindow.didMoveNotification, object: window)
        scheduler.runAll()
        XCTAssertTrue(reported.isEmpty, "분리한 뷰는 창을 옮겨도 좌표를 전달하지 않아야 합니다.")
    }

}
