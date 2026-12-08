import AppKit

/// 화면 순서 대신 UUID로 연결 화면 식별. 저장한 화면 선택을 재연결 후에도 같은 장치에 적용.
enum DisplayIdentity {
    /// 시스템 화면 번호를 지속적인 화면 선택에 사용할 UUID 문자열로 변환.
    @MainActor
    static func uuidString(for screen: NSScreen) -> String? {
        guard
            let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber
        else { return nil }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))
        else { return nil }
        return CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String?
    }

    /// 연결 화면의 Quartz 좌표와 주 화면 UUID 조회. 화면 구성 변경 시 한 번 계산해 캐시.
    /// 주 화면은 메뉴 막대 원점의 `screens.first`이며, 키 창을 따라가는 `NSScreen.main`과 구분.
    @MainActor
    static func attributionTable() -> WindowDisplayAttribution.Table {
        attributionTable(screens: NSScreen.screens)
    }

    /// 같은 화면 목록에서 좌표와 UUID 계산. 한 번의 구성 갱신 중 화면 목록 재조회 방지.
    @MainActor
    static func attributionTable(screens: [NSScreen]) -> WindowDisplayAttribution.Table {
        let primaryHeight = screens.first?.frame.maxY ?? 0
        var primaryUUID: String?
        let displays: [WindowDisplayAttribution.Display] = screens.enumerated().compactMap { index, screen in
            guard let uuid = uuidString(for: screen) else { return nil }
            if index == 0 { primaryUUID = uuid }
            return WindowDisplayAttribution.Display(
                uuid: uuid,
                cgFrame: WindowLiftAvoidance.quartzFrame(fromAppKit: screen.frame, primaryScreenHeight: primaryHeight),
                visibleCGFrame: WindowLiftAvoidance.quartzFrame(
                    fromAppKit: screen.visibleFrame,
                    primaryScreenHeight: primaryHeight
                )
            )
        }
        return WindowDisplayAttribution.Table(
            displays: displays,
            primaryUUID: primaryUUID
        )
    }

    /// 한 번 읽은 화면 목록에서 물리 화면 수, 식별 가능한 UUID와 좌표 표 생성.
    @MainActor
    static func topologySnapshot() -> ScreenTopologySnapshot {
        let screens = NSScreen.screens
        let table = attributionTable(screens: screens)
        return ScreenTopologySnapshot(
            physicalDisplayCount: screens.count,
            identifiedDisplayUUIDs: table.displays.map(\.uuid),
            attributionTable: table
        )
    }

    /// UUID가 확인된 화면만 선택지로 반환하고 중복 표시 이름 구분.
    /// `localizedName`의 시스템 조회 비용 때문에 메뉴를 열 때마다 호출하지 않고 화면 변경 시 캐시.
    @MainActor
    static func connectedScreenOptions() -> [(uuid: String, title: String)] {
        let identified: [(uuid: String, name: String)] = NSScreen.screens.compactMap { screen in
            guard let uuid = uuidString(for: screen) else { return nil }
            return (uuid, screen.localizedName)
        }
        let titles = TaskbarScreenResolution.displayTitles(names: identified.map(\.name))
        return zip(identified, titles).map { ($0.uuid, $1) }
    }
}
