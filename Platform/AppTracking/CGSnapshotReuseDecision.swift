import CoreGraphics
import Foundation

/// 이벤트 조회에서 화면 위 창 집합이 그대로일 때 CG 전체 목록 캐시 재사용.
/// 전면 앱의 0.5초 폴링 비용 절감. 이전 449항목 측정에서 전체 조회 약 1.5ms, 화면 위 탐색 약 0.2ms.
/// AX·workspace 이벤트나 화면 위 집합이 바뀌면 전체 조회. 이벤트 없는 화면 밖 변경도 2초 캐시 기한으로 재확인.
/// 5초 정기 조정은 항상 전체 조회하며 DOCK_CG_SNAPSHOT_REUSE=0이면 탐색도 생략하고 전체 조회.
/// 탐색을 전체 조회보다 먼저 수행해 오래된 전체 목록과 새로운 탐색 결과가 함께 캐시되는 일 방지.
enum CGSnapshotReuseDecision {
    /// 단조 시계 기준 캐시 나이 상한. 메인 스레드 판정 뒤 최대 약 0.5초 AX 조회 지연을 고려한 값.
    static let defaultMaxCacheAge: TimeInterval = 2.0

    enum FreshReason: Equatable {
        case disabled  // 진단 스위치로 탐색과 재사용 모두 생략.
        case noCache
        case cachedCaptureFailed
        case cacheExpired
        case eventSinceCache  // 캐시 이후 AX·workspace 이벤트 세대 변경.
        case absenceClockRunning
        case phantomCandidate
        case observerInactive  // AXObserver가 없으면 이벤트 세대를 신뢰할 수 없음.
        case probeUnavailable
        case probeChanged
    }

    /// 메인 스레드에서 확인할 정적 조건의 판정. 실제 탐색 집합 비교는 백그라운드에서 수행.
    enum PreVerdict: Equatable {
        case captureWithoutProbe  // 진단 스위치로 비활성화한 경로.
        case captureAndPrime(FreshReason)  // 같은 차례의 전체 목록·탐색 결과로 캐시 갱신.
        case probeThenCompare
    }

    struct Input: Equatable {
        let reuseEnabled: Bool
        let hasCache: Bool
        let cachedCaptureFailed: Bool
        let cacheAge: TimeInterval
        let generationMatches: Bool
        let hasAbsenceClock: Bool
        let hasPhantomCandidate: Bool
        let observerActive: Bool
    }

    /// 캐시 신뢰성·관측 진행 상태·이벤트 수신 가능성을 모두 만족할 때만 탐색 비교 허용.
    static func preVerdict(_ input: Input) -> PreVerdict {
        guard input.reuseEnabled else { return .captureWithoutProbe }
        guard input.hasCache else { return .captureAndPrime(.noCache) }
        if input.cachedCaptureFailed { return .captureAndPrime(.cachedCaptureFailed) }
        if input.cacheAge >= defaultMaxCacheAge || input.cacheAge < 0 {
            return .captureAndPrime(.cacheExpired)
        }
        if !input.generationMatches { return .captureAndPrime(.eventSinceCache) }
        if input.hasAbsenceClock { return .captureAndPrime(.absenceClockRunning) }
        if input.hasPhantomCandidate { return .captureAndPrime(.phantomCandidate) }
        if !input.observerActive { return .captureAndPrime(.observerInactive) }
        return .probeThenCompare
    }

    enum ProbeVerdict: Equatable {
        case reuse
        case captureAndPrime(FreshReason)
    }

    /// 동일한 onScreenOnly·excludeDesktopElements·layer-0 기준의 두 탐색 결과만 비교.
    /// 전체 목록의 on-screen 플래그는 수집 기준이 다르므로 이 비교에 혼용하지 않음.
    static func probeVerdict(probe: Set<CGWindowID>?, cachedProbe: Set<CGWindowID>?) -> ProbeVerdict {
        guard let probe, let cachedProbe else { return .captureAndPrime(.probeUnavailable) }
        return probe == cachedProbe ? .reuse : .captureAndPrime(.probeChanged)
    }

    /// 캐시에 정상 레이어 아래로 기록된 AX 창이 있으면 전체 조회를 강제해 잘못된 제외 방지.
    /// layer-0 탐색만으로는 해당 창이 낮은 레이어를 벗어났는지 확인할 수 없음.
    static func cachedLayerVetoApplies(
        axWindowIDs: Set<CGWindowID>,
        cachedBelowNormalLayerIDs: Set<CGWindowID>
    ) -> Bool {
        !axWindowIDs.isDisjoint(with: cachedBelowNormalLayerIDs)
    }
}
