import Foundation

/// 시스템 Dock과 Taskbar의 자동 숨김 메뉴 표시·변경 여부 판정. 메뉴 표현 계약은 앱 계층에서 소유.
@MainActor
enum AutoHideToggleMenuModel {
    /// 시스템 Dock 그룹 제목. macOS가 소유한 Option+Command+D는 keyEquivalent 없이 안내만 표시.
    static let nativeDockSectionTitle = String(localized: "The Dock (⌥⌘D to show/hide)")

    /// Taskbar 그룹 제목. 실제 등록된 단축키만 현재 표시 문자열로 안내하며 keyEquivalent는 설정하지 않음.
    static func edgeSectionTitle(isHotKeyRegistered: Bool, glyphs: String) -> String {
        isHotKeyRegistered
            ? String(format: String(localized: "Taskbar (%@ to show/hide)"), glyphs)
            : String(localized: "Taskbar app name", defaultValue: "Taskbar")
    }

    /// 슬라이더와 적용 확인 행에서 같은 단계 이름 사용.
    static func delayDisplayName(sliderIndex index: Int) -> String {
        switch index {
        case 0:
            return String(localized: "Always Visible")
        case AppSettingsStore.sliderIndexMax:
            return String(localized: "Never Wake")
        default:
            return String(format: "%.1fs", AppSettingsStore.delayFromSliderIndex(index))
        }
    }

    /// Dock 재시작은 명시적 적용 뒤에만 수행. 부동소수점 오차를 피하도록 슬라이더 정수 단계로 변경 비교.
    static func shouldShowNativeApply(draft: Double, applied: Double) -> Bool {
        AppSettingsStore.sliderIndexFromDelay(draft) != AppSettingsStore.sliderIndexFromDelay(applied)
    }

    /// 아직 적용하지 않은 목표 단계를 적용 버튼 제목에 표시.
    static func nativeApplyTitle(draft: Double) -> String {
        let name = delayDisplayName(sliderIndex: AppSettingsStore.sliderIndexFromDelay(draft))
        // 리소스 검사에서 키를 확인할 수 있도록 보간 대신 명시적 %@ 자리표시자 사용.
        return String(format: String(localized: "Apply “%@” (the Dock will restart)"), name)
    }

    /// autohide-delay 키가 없을 때 사용하는 시스템 Dock 기본 지연값.
    static let systemDefaultAutohideDelay = 0.5

    /// 시스템의 자동 숨김 상태를 앱 슬라이더 단계로 변환.
    static func storeDelay(systemEnabled: Bool, systemDelay: Double?) -> Double {
        guard systemEnabled else { return AppSettingsStore.neverHideDelay }
        let rawDelay = systemDelay ?? systemDefaultAutohideDelay
        // 시스템 자동 숨김이 켜져 있으면 음수 지연도 상시 표시 센티널(-1)로 해석하지 않음.
        let enabledDelay =
            rawDelay.isFinite
            ? max(rawDelay, AppSettingsStore.finiteDelayMin)
            : AppSettingsStore.defaultNativeDockAutoHideDelay
        return AppSettingsStore.snapDelay(
            enabledDelay,
            fallbackForNonFinite: AppSettingsStore.defaultNativeDockAutoHideDelay
        )
    }

    /// 시스템 상태와 로컬 표시값이 다를 때만 변경값 반환. 일치하면 nil로 중복 발행 방지.
    static func reconciledStoreDelay(
        systemEnabled: Bool,
        systemDelay: Double?,
        currentStoreDelay: Double
    ) -> Double? {
        let target = storeDelay(systemEnabled: systemEnabled, systemDelay: systemDelay)
        return currentStoreDelay == target ? nil : target
    }

    /// 쓰기 후 시스템을 읽을 수 있으면 부분 실패를 포함한 실제값 우선.
    /// 읽을 수 없으면 쓰기 성공 시 목표값, 실패 시 이전값 유지.
    static func resolvedStoreDelay(
        writeSucceeded: Bool,
        systemState: NativeDockAutohideState?,
        target: Double,
        previous: Double
    ) -> Double {
        if let systemState {
            return storeDelay(systemEnabled: systemState.enabled, systemDelay: systemState.delay)
        }
        return writeSucceeded ? target : previous
    }

}
