import Foundation

/// 초기·보충 탐색에서 적격 창이 있거나 창이 없음을 확인한 일반 앱을 등록.
/// 원시 AX 목록에는 투명 패널·확장·시스템 창도 있으므로 직접 필터링한 배열을 호출자에게 전달.
/// 합격 창 배열을 슬롯 조정에 재사용해 잘못된 개수 전달과 두 번째 무제한 AX 조회 방지.
/// 창 타입은 제네릭으로 받아 실제 AX 요소 없이도 필터 연결 검증 가능.
enum ScanAdmissionDecision {

    /// PID·POSIX 시작 시각·번들 ID로 구성한 탐색 대상의 프로세스 세대.
    /// 비동기 결과를 반영할 때도 같은 세대인지 확인해 이전 프로세스의 AX 요소 사용 방지.
    struct ProcessIdentity: Equatable {
        let pid: pid_t
        let startTimeSec: Int64?
        let startTimeUsec: Int32?
        let bundleID: String?

        init(pid: pid_t, startTimeSec: Int64?, startTimeUsec: Int32?, bundleID: String?) {
            self.pid = pid
            self.startTimeSec = startTimeSec
            self.startTimeUsec = startTimeUsec
            self.bundleID = bundleID
        }

        /// PID·번들·시작 시각이 모두 같아야 일치. 시작 시각을 읽지 못하면 다음 탐색까지 등록 보류.
        static func matches(probed: Self, current: Self) -> Bool {
            guard probed.pid == current.pid, probed.bundleID == current.bundleID else { return false }
            guard let probedSec = probed.startTimeSec, let currentSec = current.startTimeSec,
                let probedUsec = probed.startTimeUsec, let currentUsec = current.startTimeUsec
            else { return false }
            return probedSec == currentSec && probedUsec == currentUsec
        }
    }

    /// 한 번의 탐색에서 필터링한 결과. eligible은 등록 뒤 슬롯 조정에 그대로 사용.
    struct Prepared<Window> {
        let eligible: [Window]
        let rawCount: Int
        let readFailed: Bool
    }

    enum Verdict: Equatable {
        case admit
        case skipNotRegular
        case skipTerminated
        case skipAlreadyTracked
        case skipIdentityMismatch
        case skipUnread
        case skipNoEligible
    }

    /// nil은 AX 조회 실패로, 빈 배열은 조회에는 성공했으나 창이 없는 상태로 구분.
    static func prepare<Window>(
        rawWindows: [Window]?,
        isEligible: (Window) -> Bool
    ) -> Prepared<Window> {
        guard let rawWindows else {
            return Prepared(eligible: [], rawCount: 0, readFailed: true)
        }
        return Prepared(
            eligible: rawWindows.filter(isEligible),
            rawCount: rawWindows.count,
            readFailed: false
        )
    }

    /// 프로세스 상태·세대 일치·조회 성공·창 목록 적격성 순으로 등록 여부 판정.
    /// 호출자가 일치 여부를 잘못 전달하지 않도록 세대 비교도 내부에서 수행.
    static func verdict<Window>(
        _ prepared: Prepared<Window>,
        probedIdentity: ProcessIdentity,
        currentIdentity: ProcessIdentity,
        isRegularNonSelf: Bool,
        isTerminated: Bool,
        alreadyTracked: Bool
    ) -> Verdict {
        if !isRegularNonSelf { return .skipNotRegular }
        if isTerminated { return .skipTerminated }
        if alreadyTracked { return .skipAlreadyTracked }
        if !ProcessIdentity.matches(probed: probedIdentity, current: currentIdentity) {
            return .skipIdentityMismatch
        }
        if prepared.readFailed { return .skipUnread }
        // 이미 실행 중인 창 없는 일반 앱도 launch 이벤트로 등록한 앱과 같은 진입점 제공.
        if prepared.rawCount > 0, prepared.eligible.isEmpty { return .skipNoEligible }
        return .admit
    }
}
