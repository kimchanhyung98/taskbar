import CoreGraphics
import Foundation

/// 최소화 후보가 기존 창의 숨은 탭인지 별도 창인지 판단하는 두 번째 배치 단계.
/// Ghostty처럼 최소화 때 모든 탭을 AX 창으로 노출하는 앱은 숨은 탭의 위치·크기가 오래될 수 있음.
/// 후보가 최소화된 경우 세션 내 과거 탭 소속, 숨은 탭 풀, 같은 프레임, 3pt 미만 크기 차이 순으로 확인.
/// 탭 소속은 Taskbar 재시작 시 초기화되며 숨은 탭 풀은 매 차례 CG에만 남은 ID로 다시 구성.
/// 다른 Space의 실제 창을 잘못 접지 않도록 이미 배치한 ID는 탭 풀에서 제외하고 슬롯이 없으면 접지 않음.
/// 어느 근거도 없으면 새 슬롯을 만들고 호출자가 분리 가능성을 진단 로그로 기록.
enum TabFoldDecision {

    /// 현재 차례에 배치한 슬롯의 요약. activeCgID는 소속 기록을 갱신할 인덱스이며 영구 식별자는 아님.
    struct PlacedSeat {
        let activeCgID: CGWindowID
        let bounds: CGRect?
        let isMinimized: Bool
        let formerCgIDs: Set<CGWindowID>
    }

    enum Reason: String {
        case membership  // 이전에 해당 슬롯의 활성 탭이었던 ID.
        case shadowPool  // 직전 CG 목록에는 있고 AX에는 없었던 숨은 탭 후보.
        case exactFrame  // 프레임 일치.
        case sameSize  // 화면 밖에서 크기로 확인하는 보조 조건.
    }

    enum Verdict: Equatable {
        /// 새 슬롯 없이 접기. 소속이 유일할 때만 소유 ID를 반환해 다음 판정에 쓸 탭 이력 갱신 허용.
        /// nil은 소속이 모호하므로 접기만 하고 이력에는 추가하지 않는 상태.
        case fold(ownerActiveCgID: CGWindowID?, reason: Reason)
        case newSeat
    }

    /// 최소화 후보에 강한 소속 근거부터 적용하고 소유 슬롯이 모호하면 이력 학습 생략.
    static func verdict(
        candidateCgID: CGWindowID,
        candidateBounds: CGRect?,
        candidateIsMinimized: Bool,
        candidateIsOnScreen: Bool?,
        candidateIsKnownShadow: Bool,
        placedSeats: [PlacedSeat],
        frameKey: (CGRect?) -> String?
    ) -> Verdict {
        // 겹친 독립 창이나 분리한 탭은 실제 새 창일 수 있으므로 최소화되지 않은 후보는 접지 않음.
        guard candidateIsMinimized else { return .newSeat }

        // 과거 탭 소속이 있으면 오래된 위치·크기에 의존하지 않고 판정.
        let owners = placedSeats.filter { $0.formerCgIDs.contains(candidateCgID) }
        if owners.count == 1 { return .fold(ownerActiveCgID: owners[0].activeCgID, reason: .membership) }
        if owners.count > 1 { return .fold(ownerActiveCgID: nil, reason: .membership) }

        // 기존 슬롯이 하나일 때만 숨은 탭의 소속 확정. 슬롯이 없으면 대표 카드를 만들 수 있도록 통과.
        if candidateIsKnownShadow, !placedSeats.isEmpty {
            if placedSeats.count == 1 { return .fold(ownerActiveCgID: placedSeats[0].activeCgID, reason: .shadowPool) }
            return .fold(ownerActiveCgID: nil, reason: .shadowPool)
        }

        // 위치·크기가 유지된 탭은 정규화한 프레임 일치로 확인.
        if let key = frameKey(candidateBounds) {
            let matches = placedSeats.filter { frameKey($0.bounds) == key }
            if matches.count == 1 { return .fold(ownerActiveCgID: matches[0].activeCgID, reason: .exactFrame) }
            if matches.count > 1 { return .fold(ownerActiveCgID: nil, reason: .exactFrame) }
        }

        // 화면 밖 후보는 최소화된 슬롯과 너비·높이 차이가 각각 3pt 미만일 때만 크기로 접기.
        if candidateIsOnScreen == false, let sb = candidateBounds {
            let matches = placedSeats.filter { seat in
                guard seat.isMinimized, let pb = seat.bounds else { return false }
                return abs(pb.size.width - sb.size.width) < 3 && abs(pb.size.height - sb.size.height) < 3
            }
            if matches.count == 1 { return .fold(ownerActiveCgID: matches[0].activeCgID, reason: .sameSize) }
            if matches.count > 1 { return .fold(ownerActiveCgID: nil, reason: .sameSize) }
        }

        return .newSeat
    }
}

/// 최소화·앱 숨김이 아닌 기존 슬롯이 다른 창의 탭으로 합쳐졌는지 판단하는 첫 배치 단계.
/// 호출자는 AX에서 빠졌으나 CG에는 남고 파괴 근거가 없는 후보만 전달.
/// 화면 밖 후보의 프레임이 AX에서 확인한 비최소화 형제 슬롯과 같을 때만 해제해 탭 병합 후 카드 중복 방지.
/// 최신 CG 프레임을 우선하며 없으면 기존 슬롯 프레임 사용. 소유 슬롯이 유일할 때만 탭 이력 갱신 허용.
enum TabMergeDecision {

    /// 이번 AX 합격 목록에 남아 있는 형제 슬롯. 프레임도 이번 AX 스냅샷 값 사용.
    struct AXPresentSeat {
        let activeCgID: CGWindowID
        let bounds: CGRect?
        let isMinimized: Bool
    }

    enum Verdict: Equatable {
        /// 다른 창의 탭으로 합쳐져 슬롯 해제. 소유 ID가 있으면 호출자가 탭 이력 갱신 가능.
        case release(ownerActiveCgID: CGWindowID?)
        case retain
    }

    /// 실제로 화면 위에 있는 후보는 유지하고 비최소화 형제의 프레임과 일치한 후보만 해제.
    static func verdict(
        candidateIsOnScreen: Bool,
        candidateCGBounds: CGRect?,
        candidateSeatBounds: CGRect?,
        axPresentSeats: [AXPresentSeat],
        frameKey: (CGRect?) -> String?
    ) -> Verdict {
        guard !candidateIsOnScreen else { return .retain }
        guard let key = frameKey(candidateCGBounds ?? candidateSeatBounds) else { return .retain }
        let owners = axPresentSeats.filter { !$0.isMinimized && frameKey($0.bounds) == key }
        if owners.count == 1 { return .release(ownerActiveCgID: owners[0].activeCgID) }
        if owners.count > 1 { return .release(ownerActiveCgID: nil) }
        return .retain
    }
}

/// 초기 최소화 탭을 별도 창으로 오인해 만든 불필요한 슬롯의 보수적 정리 판정.
/// 다섯 조건을 모두 만족해야 해제: 세션 내 표시 이력 없음, AX 연속 부재가 기한 이상, CG에는 여전히 존재,
/// 이번 AX 조회에서 앱 창 확인, 같은 PID의 형제 슬롯이 최소 하나 AX에 존재.
/// 표시 이력과 형제 조건으로 Safari처럼 최소화 시 AX에서 빠지는 실제 창과 앱의 유일한 카드 보호.
enum PhantomSeatDecision {
    enum HoldReason: String, Codable, Hashable {
        case everSeenVisible
        case absenceGraceNotElapsed
        case cgMissing
        case noEligibleWindows
        case noAXPresentSibling
    }

    struct Evaluation: Equatable {
        let shouldRelease: Bool
        let holdReasons: Set<HoldReason>
    }

    /// 해제를 막는 모든 근거를 함께 반환해 실제 정리 여부와 진단 설명을 일치시킴.
    static func evaluate(
        everSeenVisible: Bool,
        axAbsentFor: TimeInterval,
        threshold: TimeInterval,
        cgStillPresent: Bool,
        axReadSawWindows: Bool,
        axPresentSiblingCount: Int
    ) -> Evaluation {
        var reasons: Set<HoldReason> = []
        if everSeenVisible { reasons.insert(.everSeenVisible) }
        if axAbsentFor < threshold { reasons.insert(.absenceGraceNotElapsed) }
        if !cgStillPresent { reasons.insert(.cgMissing) }
        if !axReadSawWindows { reasons.insert(.noEligibleWindows) }
        if axPresentSiblingCount < 1 { reasons.insert(.noAXPresentSibling) }
        return Evaluation(shouldRelease: reasons.isEmpty, holdReasons: reasons)
    }

    static func shouldRelease(
        everSeenVisible: Bool,
        axAbsentFor: TimeInterval,
        threshold: TimeInterval,
        cgStillPresent: Bool,
        axReadSawWindows: Bool,
        axPresentSiblingCount: Int
    ) -> Bool {
        evaluate(
            everSeenVisible: everSeenVisible,
            axAbsentFor: axAbsentFor,
            threshold: threshold,
            cgStillPresent: cgStillPresent,
            axReadSawWindows: axReadSawWindows,
            axPresentSiblingCount: axPresentSiblingCount
        ).shouldRelease
    }
}
