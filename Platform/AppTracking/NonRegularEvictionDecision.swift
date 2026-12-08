import Foundation

/// 일반 앱 정책을 벗어나고 남은 창 슬롯도 없는 프로세스의 앱 대체 카드 제거 판정.
/// 설정 창을 닫으면 .accessory로 돌아가는 메뉴 막대 앱 등에 적용. 생존 여부는 호출자가 별도 판정.
enum NonRegularEvictionDecision {
    enum Verdict: Equatable {
        case evict
        case keepUntracked
        case keepFinder
        case keepHasSeats
        case keepIdentityChanged
        /// 살아 있는 프로세스도 LaunchServices 조회가 잠시 실패할 수 있으므로 미확정 상태는 유지.
        case keepPolicyUnknown
        case keepRegular
    }

    /// 추적 중·Finder 아님·슬롯 없음·동일 세대·정책 확인 순으로 검사한 뒤 비일반 앱만 제거.
    /// 남아 있는 실제 창은 정책이 바뀌어도 계속 조작할 수 있으므로 유지.
    static func verdict(
        isTracked: Bool,
        isFinder: Bool,
        hasSeats: Bool,
        identityMatches: Bool,
        isRegular: Bool?
    ) -> Verdict {
        if !isTracked { return .keepUntracked }
        if isFinder { return .keepFinder }
        if hasSeats { return .keepHasSeats }
        if !identityMatches { return .keepIdentityChanged }
        guard let isRegular else { return .keepPolicyUnknown }
        return isRegular ? .keepRegular : .evict
    }
}
