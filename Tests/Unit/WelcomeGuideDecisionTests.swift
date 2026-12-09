import XCTest

@testable import Taskbar

/// 첫 실행 안내에서 Dock 설정 읽기 실패와 자동 숨김 해제 상태를 구분.
/// 읽기 실패는 다음 실행에서 재시도하고 안내 표시·완료 처리 모두 보류.
final class WelcomeGuideDecisionTests: XCTestCase {
    @MainActor
    func testFinishingThemeOnlyGuideRetriesUnreadableDockOnNextLaunch() {
        for selection in [TaskbarTheme.recommended, .windows10, .windows11, nil] {
            let suite = "test.welcome.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppSettingsStore(defaults: defaults)
            store.prepareThemeForFreshInstall(lineage: .pristine)
            let unreadable = WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: true,
                dockAutohideEnabled: nil
            )

            store.finishWelcomeGuide(theme: selection, dockGuide: unreadable)

            let restarted = AppSettingsStore(defaults: defaults)
            XCTAssertFalse(restarted.isFirstRunThemePending)
            XCTAssertEqual(restarted.theme, selection ?? .recommended)
            XCTAssertEqual(restarted.windowPreviewsEnabled, restarted.theme != .recommended)
            XCTAssertFalse(restarted.hasSeenWelcome)
            let readable = WelcomeGuideDecision.evaluate(
                hasSeenWelcome: restarted.hasSeenWelcome,
                canWriteDockPreferences: true,
                dockAutohideEnabled: false
            )
            XCTAssertEqual(readable, .present)
            restarted.finishWelcomeGuide(theme: nil, dockGuide: readable)
            XCTAssertTrue(AppSettingsStore(defaults: defaults).hasSeenWelcome)
        }
    }

    @MainActor
    func testFinishingThemeGuideCompletesDockAlreadyHiddenOrUnavailable() {
        for canWrite in [true, false] {
            let suite = "test.welcome.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppSettingsStore(defaults: defaults)
            store.prepareThemeForFreshInstall(lineage: .pristine)
            store.prepareNativeDockForFreshInstall(lineage: .pristine)
            let decision = WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: canWrite,
                dockAutohideEnabled: canWrite ? true : nil
            )
            store.finishWelcomeDockGuide(decision)
            XCTAssertNil(store.nativeDockRequestedDelay)
            XCTAssertTrue(store.isFirstRunThemePending)
            store.finishWelcomeGuide(theme: nil, dockGuide: decision)

            let restarted = AppSettingsStore(defaults: defaults)
            XCTAssertFalse(restarted.isFirstRunThemePending)
            XCTAssertTrue(restarted.hasSeenWelcome)
        }
    }

    // MARK: - 첫 실행에서 선택한 설정 적용

    func testWelcomeOffersThreePresetsAndRequiresConfirmationForWindowsChoices() {
        XCTAssertEqual(TaskbarTheme.allCases, [.recommended, .windows10, .windows11])
        for selection in [TaskbarTheme.recommended, .windows10, .windows11, nil] {
            let requiresConfirmation = selection == .windows10 || selection == .windows11
            for showsDockSettings in [false, true] {
                let guide = WelcomeGuideSelection(initialTheme: selection, showsDockRecommendations: showsDockSettings)
                XCTAssertEqual(guide.requiresThemeResetConfirmation, requiresConfirmation)
            }
        }
    }

    @MainActor
    func testDecliningOnlyConsumesTheUnappliedFirstRunDockRequest() {
        let suite = "test.welcome.dockRequest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        store.prepareNativeDockForFreshInstall(lineage: .priorUse)
        XCTAssertNil(store.nativeDockRequestedDelay)
        store.prepareNativeDockForFreshInstall(lineage: .pristine)
        store.finishWelcomeGuide(theme: nil, dockGuide: .skipWithoutMarking)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        store.finishWelcomeGuide(theme: nil, dockGuide: .present, hidesDock: true)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)

        for explicit in [0.8, AppSettingsStore.neverWakeDelay] {
            store.setNativeDockRequestedDelay(explicit)
            let restarted = AppSettingsStore(defaults: defaults)
            restarted.finishWelcomeGuide(theme: nil, dockGuide: .present, hidesDock: false)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).nativeDockRequestedDelay, explicit)
        }
    }

    func testThemeCanBeAppliedWithoutDockRecommendations() {
        for theme in TaskbarTheme.allCases {
            let selection = WelcomeGuideSelection(initialTheme: theme, showsDockRecommendations: false)
            XCTAssertEqual(selection.theme, theme)
            XCTAssertFalse(selection.isEmpty)
            XCTAssertTrue(selection.recommendations(hideDelay: 999).isEmpty)
        }
    }

    func testDockSelectionIsIndependentOfTheTheme() {
        var selection = WelcomeGuideSelection(initialTheme: .windows11, showsDockRecommendations: true)
        selection.hidesDock = false
        selection.theme = .windows10
        XCTAssertEqual(selection.theme, .windows10)
        XCTAssertEqual(
            selection.recommendations(hideDelay: 999),
            NativeDockRecommendations(autoHideDelay: nil, minimizeEffectScale: true, minimizeIntoAppIcon: true)
        )
        XCTAssertNil(WelcomeGuideSelection.recommended.theme)
    }

    func testPresentsWhenDockIsVisibleAndNothingHasBeenSeen() {
        XCTAssertEqual(
            WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: true,
                dockAutohideEnabled: false
            ),
            .present
        )
    }

    func testAlreadySeenNeverPresentsAgain() {
        // 안내를 본 뒤에는 Dock 상태를 바꿔도 다시 표시하지 않음.
        for dockAutohide in [true, false, nil] as [Bool?] {
            XCTAssertEqual(
                WelcomeGuideDecision.evaluate(
                    hasSeenWelcome: true,
                    canWriteDockPreferences: true,
                    dockAutohideEnabled: dockAutohide
                ),
                .skipAndMarkSeen,
                "dockAutohideEnabled = \(String(describing: dockAutohide))"
            )
        }
    }

    func testDockAlreadyHiddenSkipsAndMarksSeen() {
        // 이미 숨긴 Dock은 안내 완료로 처리해 이후 사용자가 표시 설정을 바꿔도 다시 안내하지 않음.
        XCTAssertEqual(
            WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: true,
                dockAutohideEnabled: true
            ),
            .skipAndMarkSeen
        )
    }

    func testSandboxedSkipsAndMarksSeen() {
        // Dock 설정을 쓸 수 없는 환경에서는 안내를 건너뛰고 완료로 처리.
        XCTAssertEqual(
            WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: false,
                dockAutohideEnabled: false
            ),
            .skipAndMarkSeen
        )
    }

    /// nil은 읽기 실패이므로 안내를 표시하거나 완료로 처리하지 않고 다음 기회에 재시도.
    func testUnreadableDockStateSkipsWithoutMarking() {
        XCTAssertEqual(
            WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: true,
                dockAutohideEnabled: nil
            ),
            .skipWithoutMarking
        )
    }

    /// 읽기 실패와 쓰기 불가가 겹치면 쓰기 불가 조건을 우선해 안내 완료로 처리.
    func testSandboxWinsOverUnreadableState() {
        XCTAssertEqual(
            WelcomeGuideDecision.evaluate(
                hasSeenWelcome: false,
                canWriteDockPreferences: false,
                dockAutohideEnabled: nil
            ),
            .skipAndMarkSeen
        )
    }

    // MARK: - 선택한 옵션의 저장 항목

    /// 최소화 옵션 두 개가 뒤바뀌지 않도록 네 가지 선택 조합의 필드를 각각 검증.
    func testFullSelectionMapsToAllThreeWrites() {
        let recommendations = WelcomeGuideSelection.recommended.recommendations(hideDelay: 999)
        XCTAssertEqual(recommendations.autoHideDelay, 999)
        XCTAssertTrue(recommendations.minimizeEffectScale)
        XCTAssertTrue(recommendations.minimizeIntoAppIcon)
        XCTAssertFalse(recommendations.isEmpty)
    }

    func testHideOnlySelectionLeavesMinimizeKeysUntouched() {
        let recommendations = WelcomeGuideSelection(
            hidesDock: true,
            usesScaleMinimizeEffect: false,
            minimizesIntoAppIcon: false
        ).recommendations(hideDelay: 999)
        XCTAssertEqual(recommendations.autoHideDelay, 999)
        XCTAssertFalse(recommendations.minimizeEffectScale)
        XCTAssertFalse(recommendations.minimizeIntoAppIcon)
    }

    /// 자동 숨김을 선택하지 않으면 nil로 전달해 기존 설정 보존.
    func testMinimizeOnlySelectionCarriesNoAutoHideDelay() {
        let recommendations = WelcomeGuideSelection(
            hidesDock: false,
            usesScaleMinimizeEffect: true,
            minimizesIntoAppIcon: true
        ).recommendations(hideDelay: 999)
        XCTAssertNil(recommendations.autoHideDelay)
        XCTAssertTrue(recommendations.minimizeEffectScale)
        XCTAssertTrue(recommendations.minimizeIntoAppIcon)
    }

    /// 최소화 효과와 앱 아이콘으로 최소화 옵션은 서로 독립적으로 전달.
    func testEachMinimizeOptionMapsToItsOwnField() {
        let scaleOnly = WelcomeGuideSelection(
            hidesDock: false,
            usesScaleMinimizeEffect: true,
            minimizesIntoAppIcon: false
        ).recommendations(hideDelay: 999)
        XCTAssertTrue(scaleOnly.minimizeEffectScale)
        XCTAssertFalse(scaleOnly.minimizeIntoAppIcon)

        let iconOnly = WelcomeGuideSelection(
            hidesDock: false,
            usesScaleMinimizeEffect: false,
            minimizesIntoAppIcon: true
        ).recommendations(hideDelay: 999)
        XCTAssertFalse(iconOnly.minimizeEffectScale)
        XCTAssertTrue(iconOnly.minimizeIntoAppIcon)
    }

    func testEmptySelectionMapsToEmptyRecommendations() {
        let selection = WelcomeGuideSelection(
            hidesDock: false,
            usesScaleMinimizeEffect: false,
            minimizesIntoAppIcon: false
        )
        XCTAssertTrue(selection.isEmpty)
        XCTAssertTrue(selection.recommendations(hideDelay: 999).isEmpty)
    }
}
