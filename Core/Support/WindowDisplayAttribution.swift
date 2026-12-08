import CoreGraphics
import Foundation

/// 창을 가장 많이 덮는 화면을 찾아 화면별 작업표시줄에 사용할 UUID 결정.
/// 겹침이 없거나 프레임을 읽지 못하면 미확인 상태로 유지하고 대체 화면은 표시 단계에서 선택.
enum WindowDisplayAttribution {
    struct Display: Equatable {
        let uuid: String
        /// 메뉴 막대 화면 왼쪽 위가 원점인 Quartz 전역 좌표. AX 위치 및 CG 창 경계와 같은 좌표계.
        let cgFrame: CGRect
        /// 메뉴 막대·Dock을 제외한 창 이동 영역. 별도 값이 없으면 화면 전체 사용.
        let visibleCGFrame: CGRect

        init(uuid: String, cgFrame: CGRect, visibleCGFrame: CGRect? = nil) {
            self.uuid = uuid
            self.cgFrame = cgFrame
            self.visibleCGFrame = visibleCGFrame ?? cgFrame
        }
    }

    struct Table: Equatable {
        let displays: [Display]
        /// 메뉴 막대가 있는 주 화면이며 NSScreen.screens의 첫 항목과 대응.
        let primaryUUID: String?

        static let empty = Table(displays: [], primaryUUID: nil)

        var connectedUUIDs: Set<String> { Set(displays.map(\.uuid)) }
    }

    /// 이동 가능한 영역 대신 전체 화면 면적으로 창 소속을 판정.
    static func displayUUID(for quartzFrame: CGRect?, table: Table) -> String? {
        guard let frame = quartzFrame,
            let index = WindowLiftAvoidance.owningContextIndex(
                for: frame,
                screenCGFrames: table.displays.map(\.cgFrame)
            )
        else { return nil }
        return table.displays[index].uuid
    }
}
