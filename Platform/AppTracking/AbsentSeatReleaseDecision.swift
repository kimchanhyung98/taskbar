import ApplicationServices
import CoreGraphics
import Foundation

/// 파괴 알림 없이 AX 목록에서 사라진 창의 슬롯 해제 보조 판정.
/// Bilibili 1.18은 플레이어를 숨길 때 CG ID를 남기고 파괴 알림을 보내지 않는 사례로 관측.
/// macOS 27 관측에서 최소화·다른 Space의 창은 AX 요소가 살아 있으므로 minimized=false만으로 해제하지 않음.
/// 요소가 무효이고 다른 Space에 속하지 않음을 같은 CG ID·구독 인스턴스에서 2~10초 간격으로 두 번 확인해야 해제.
/// 다른 결과·재등장·최소화·숨김·생성·파괴 이벤트가 끼면 확인을 다시 시작.
enum AbsentSeatReleaseDecision {
    static let confirmMinInterval: TimeInterval = 2
    static let confirmMaxInterval: TimeInterval = 10
    static let maxProbesPerRead = 4

    /// 조회 요청 횟수에 따른 다음 대기 시간. 2·5·15초 이후에는 60초 간격 유지.
    static func backoff(afterDispatch probeCount: Int) -> TimeInterval {
        switch probeCount {
        case ...1: return 2
        case 2: return 5
        case 3: return 15
        default: return 60
        }
    }

    enum ElementState: Equatable {
        /// kAXErrorInvalidUIElement가 반환된 경우만 요소 소멸로 판정.
        case dead
        case alive(minimized: Bool?)
        /// 다른 오류·시간 초과는 소멸 근거가 없는 미확정 상태.
        case unknown(errorCode: Int32)
    }

    enum SpaceClass: String, Equatable {
        case unknown
        /// 어느 Space에도 속하지 않는 창. 오래 숨긴 창에서 나타날 수 있음.
        case none
        case onlyCurrent
        case includesNonCurrent

        /// 읽기 실패와 비어 있는 Space 목록을 구분하고 현재 Space 밖의 소속 여부 확인.
        static func classify(windowSpaceIDs: [Int]?, currentSpaceIDs: Set<Int>?) -> SpaceClass {
            guard let windowSpaceIDs, let currentSpaceIDs else { return .unknown }
            if windowSpaceIDs.isEmpty { return .none }
            return Set(windowSpaceIDs).isSubset(of: currentSpaceIDs) ? .onlyCurrent : .includesNonCurrent
        }
    }

    struct Input {
        /// 조회 근거가 현재 슬롯 토큰·활성 CG ID·구독 인스턴스와 모두 일치하는지 여부.
        var evidenceMatchesSeat: Bool
        var element: ElementState
        var spaces: SpaceClass
        var firstHidden: AbsentSeatProbeState.FirstHiddenMark?
        var cgWindowID: CGWindowID
        var instanceID: UInt64
        var now: TimeInterval
    }

    enum NotHiddenReason: String, Equatable {
        case evidenceMismatch
        case elementAlive
        case elementUnknown
        case spaceUnknown
        case onNonCurrentSpace
    }

    enum Verdict: Equatable {
        case release
        /// 첫 숨김 확인 또는 확인 기한이 지난 뒤의 재시작.
        case markFirst
        /// 숨김을 다시 확인했으나 최소 간격 전이므로 첫 기록 유지.
        case holdMark
        case notHidden(NotHiddenReason)
    }

    /// 같은 슬롯의 무효 요소·현재 Space 조건을 확인한 뒤 2~10초의 두 차례 확인 적용.
    static func verdict(_ input: Input) -> Verdict {
        guard input.evidenceMatchesSeat else { return .notHidden(.evidenceMismatch) }
        switch input.element {
        case .dead: break
        case .alive: return .notHidden(.elementAlive)
        case .unknown: return .notHidden(.elementUnknown)
        }
        switch input.spaces {
        case .none, .onlyCurrent: break
        case .unknown: return .notHidden(.spaceUnknown)
        case .includesNonCurrent: return .notHidden(.onNonCurrentSpace)
        }
        guard let first = input.firstHidden,
            first.cgWindowID == input.cgWindowID,
            first.instanceID == input.instanceID
        else { return .markFirst }
        let age = input.now - first.uptime
        if age < confirmMinInterval { return .holdMark }
        if age > confirmMaxInterval { return .markFirst }
        return .release
    }
}

/// WindowEntry에 보관하는 부재 확인 상태. 슬롯 서명에는 포함하지 않으며 새 AX 스냅샷으로 재구성 시 초기화.
struct AbsentSeatProbeState: Equatable {
    struct FirstHiddenMark: Equatable {
        let uptime: TimeInterval
        let cgWindowID: CGWindowID
        let instanceID: UInt64
    }

    var nextProbeUptime: TimeInterval
    /// 완료가 아닌 요청 횟수. 조회에 탐색을 포함하는 시점에 예산 차감.
    var probeCount: Int = 0
    var firstHidden: FirstHiddenMark?
}

/// 단일 PID 이벤트 조회에 실어 백그라운드로 전달하는 부재 확인 요청.
struct AbsentSeatProbeRequest {
    let cgWindowID: CGWindowID
    let seatToken: String
    let element: AXUIElement
    let instanceID: UInt64
    let probeCount: Int
}

/// 요소 생존과 창·화면의 Space 소속을 함께 담은 조회 근거.
struct AbsentSeatProbeEvidence {
    let request: AbsentSeatProbeRequest
    let element: AbsentSeatReleaseDecision.ElementState
    let windowSpaceIDs: [Int]?
    let currentSpaceIDs: Set<Int>?

    var spaces: AbsentSeatReleaseDecision.SpaceClass {
        .classify(windowSpaceIDs: windowSpaceIDs, currentSpaceIDs: currentSpaceIDs)
    }
}

protocol AbsentSeatProbing: Sendable {
    func probe(_ request: AbsentSeatProbeRequest, messagingTimeout: TimeInterval) -> AbsentSeatProbeEvidence
}

/// 제한 시간 안에서 AX 요소와 Space 소속을 확인하는 실제 조회 구현.
struct LiveAbsentSeatProber: AbsentSeatProbing {
    /// minimized 속성의 값보다 AX 오류 종류로 요소 생존을 먼저 판정.
    func probe(_ request: AbsentSeatProbeRequest, messagingTimeout: TimeInterval) -> AbsentSeatProbeEvidence {
        AXUIElementSetMessagingTimeout(request.element, Float(messagingTimeout))
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(request.element, kAXMinimizedAttribute as CFString, &value)
        let element: AbsentSeatReleaseDecision.ElementState
        switch error {
        case .success: element = .alive(minimized: value as? Bool)
        case .invalidUIElement: element = .dead
        default: element = .unknown(errorCode: error.rawValue)
        }
        return AbsentSeatProbeEvidence(
            request: request,
            element: element,
            windowSpaceIDs: Self.spaceIDs(of: request.cgWindowID),
            currentSpaceIDs: Self.currentSpaceIDs()
        )
    }

    // 테스트 타깃이 FullscreenIntentMonitor를 빌드하지 않으므로 필요한 SkyLight 심볼만 독립 로드.
    // Copy 함수의 반환 배열은 호출자 소유이므로 Unmanaged로 받아 조회마다 해제.
    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let symbols: (cid: Int32, forWindows: CopySpacesForWindowsFn, managed: CopyManagedDisplaySpacesFn)? =
        {
            guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
                let cidSym = dlsym(handle, "SLSMainConnectionID"),
                let forWindowsSym = dlsym(handle, "SLSCopySpacesForWindows"),
                let managedSym = dlsym(handle, "SLSCopyManagedDisplaySpaces")
            else { return nil }
            return (
                unsafeBitCast(cidSym, to: MainConnectionIDFn.self)(),
                unsafeBitCast(forWindowsSym, to: CopySpacesForWindowsFn.self),
                unsafeBitCast(managedSym, to: CopyManagedDisplaySpacesFn.self)
            )
        }()

    /// Dock과 같은 0x7 선택자로 모든 Space 조회. nil은 소속 없음이 아닌 조회 실패.
    private static func spaceIDs(of cgWindowID: CGWindowID) -> [Int]? {
        guard cgWindowID > 0, let symbols,
            let raw = symbols.forWindows(symbols.cid, 0x7, [NSNumber(value: cgWindowID)] as CFArray)?
                .takeRetainedValue() as? [NSNumber]
        else { return nil }
        return raw.map(\.intValue)
    }

    /// 연결된 화면의 현재 Space 집합 조회. 읽을 수 있는 ID가 없으면 미확정으로 반환.
    private static func currentSpaceIDs() -> Set<Int>? {
        guard let symbols, let displays = symbols.managed(symbols.cid)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        let ids = displays.compactMap { display -> Int? in
            guard let current = display["Current Space"] as? [String: Any] else { return nil }
            return (current["ManagedSpaceID"] as? Int) ?? (current["id64"] as? Int)
        }
        return ids.isEmpty ? nil : Set(ids)
    }
}
