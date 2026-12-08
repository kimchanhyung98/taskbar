import CoreGraphics
import Foundation

/// 등록되지 않은 앱의 반복 AX 탐색을 CG 창 존재 여부와 동일 세대의 이전 판정으로 제한.
/// layer-0 전체 집합에는 최소화·숨김·다른 Space도 포함. 창이 없으면 슬롯을 만들 수 없어 생략.
/// 합격 창이 없던 세대·CG 집합이 같으면 생략하되 unread는 저장하지 않아 5초 재시도 유지.
/// 매번 최대 100ms 대기를 피하면서도 CG 실패·60초 전체 탐색·workspace 변경 시에는 강제 확인.
/// 시작 후 0.5·1·2·4초의 초기 보충 탐색은 이 제한을 적용하지 않음.
enum ScanProbeGateDecision {
    static let defaultFullScanInterval: TimeInterval = 60

    struct Memo: Equatable {
        var identity: ScanAdmissionDecision.ProcessIdentity
        var lastCGIDs: Set<CGWindowID>
        var verdictWasNoEligible: Bool
    }

    struct Input {
        var captureFailed: Bool
        var cgWindowIDs: Set<CGWindowID>
        var memo: Memo?
        var currentIdentity: ScanAdmissionDecision.ProcessIdentity
        var workspaceDirty: Bool
        var slowFullScanDue: Bool
    }

    enum Reason: String, Equatable {
        case captureFailed
        case fullScanDue
        case workspaceDirty
        case noMemo
        case identityChanged
        case cgSetChanged
        case memoNotConclusive
    }

    enum Verdict: Equatable {
        case probe(Reason)
        case skipNoCGWindows
        case skipMemoized
    }

    /// 강제 확인 조건을 우선하고 같은 세대·CG 집합의 확정된 빈 결과만 재사용.
    static func verdict(_ input: Input) -> Verdict {
        if input.captureFailed { return .probe(.captureFailed) }
        if input.slowFullScanDue { return .probe(.fullScanDue) }
        if input.workspaceDirty { return .probe(.workspaceDirty) }
        if input.cgWindowIDs.isEmpty { return .skipNoCGWindows }
        guard let memo = input.memo else { return .probe(.noMemo) }
        guard
            ScanAdmissionDecision.ProcessIdentity.matches(
                probed: memo.identity,
                current: input.currentIdentity
            )
        else { return .probe(.identityChanged) }
        if memo.lastCGIDs != input.cgWindowIDs { return .probe(.cgSetChanged) }
        guard memo.verdictWasNoEligible else { return .probe(.memoNotConclusive) }
        return .skipMemoized
    }
}
