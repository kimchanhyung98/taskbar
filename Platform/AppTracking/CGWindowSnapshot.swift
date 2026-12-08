import CoreGraphics
import Foundation

struct AppTrackerCGWindowSnapshot: Equatable {
    let allWindowIDs: Set<CGWindowID>
    let onScreenWindowIDs: Set<CGWindowID>
    /// 소유 PID별 layer 0 창 ID. AX에 없는 CG 창의 배경 탭 후보 판별에 사용.
    let windowIDsByPID: [pid_t: Set<CGWindowID>]
    /// AX 조회에 없는 투명도를 같은 CG 창 ID로 보완. alpha=0 등록 제외에 사용.
    let alphaByWindowID: [CGWindowID: Double]
    /// layer 0 창의 Quartz 전역 좌표. AX 조회를 생략한 PID도 5초마다 화면 귀속 확인.
    /// 화면 귀속만 계산하며 AX 프레임은 대체하지 않음.
    let boundsByWindowID: [CGWindowID: CGRect]
    /// 데스크톱 위젯·배경처럼 kCGWindowLayer < 0인 창의 등록 제외 집합.
    /// layer 0 필드에는 포함하지 않으며 촬영 실패 시 빈 집합으로 유지.
    let belowNormalLayerWindowIDs: Set<CGWindowID>
    /// CG 조회 실패 여부. 실제로 layer 0 창이 없는 경우와 구분.
    /// 주기 조회·보충 검색은 실패를 변화 없음으로 해석하지 않고 전체 경로 실행.
    let captureFailed: Bool
    let layerByWindowID: [CGWindowID: Int]
    let diagnosticOnScreenWindowIDs: Set<CGWindowID>

    init(
        allWindowIDs: Set<CGWindowID>,
        onScreenWindowIDs: Set<CGWindowID>,
        windowIDsByPID: [pid_t: Set<CGWindowID>],
        alphaByWindowID: [CGWindowID: Double],
        boundsByWindowID: [CGWindowID: CGRect] = [:],
        belowNormalLayerWindowIDs: Set<CGWindowID> = [],
        captureFailed: Bool = false,
        layerByWindowID: [CGWindowID: Int] = [:],
        diagnosticOnScreenWindowIDs: Set<CGWindowID> = []
    ) {
        self.allWindowIDs = allWindowIDs
        self.onScreenWindowIDs = onScreenWindowIDs
        self.windowIDsByPID = windowIDsByPID
        self.alphaByWindowID = alphaByWindowID
        self.boundsByWindowID = boundsByWindowID
        self.belowNormalLayerWindowIDs = belowNormalLayerWindowIDs
        self.captureFailed = captureFailed
        self.layerByWindowID = layerByWindowID
        self.diagnosticOnScreenWindowIDs = diagnosticOnScreenWindowIDs
    }

    static var failed: AppTrackerCGWindowSnapshot {
        AppTrackerCGWindowSnapshot(
            allWindowIDs: [],
            onScreenWindowIDs: [],
            windowIDsByPID: [:],
            alphaByWindowID: [:],
            boundsByWindowID: [:],
            captureFailed: true
        )
    }

    /// CG 전체 창 목록을 촬영하고 실패와 실제 빈 목록을 구분.
    static func capture(includeDiagnosticDetails: Bool = false) -> AppTrackerCGWindowSnapshot {
        guard let windowInfo = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return .failed
        }
        return parse(windowInfo, includeDiagnosticDetails: includeDiagnosticDetails)
    }

    /// 현재 화면에 보이는 layer 0 창 ID만 가벼운 재사용 탐색으로 조회.
    static func captureOnScreenWindowIDs() -> Set<CGWindowID>? {
        guard
            let windowInfo = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        else {
            return nil
        }
        return layerZeroWindowIDs(in: windowInfo)
    }

    /// CG 원시 사전을 추적용 layer 0 속성과 등록 제외·진단 집합으로 분리.
    static func parse(
        _ windowInfo: [[String: Any]],
        includeDiagnosticDetails: Bool = false
    ) -> AppTrackerCGWindowSnapshot {
        var allWindowIDs: Set<CGWindowID> = []
        var onScreenWindowIDs: Set<CGWindowID> = []
        var windowIDsByPID: [pid_t: Set<CGWindowID>] = [:]
        var alphaByWindowID: [CGWindowID: Double] = [:]
        var boundsByWindowID: [CGWindowID: CGRect] = [:]
        var belowNormalLayerWindowIDs: Set<CGWindowID> = []
        var layerByWindowID: [CGWindowID: Int] = [:]
        var diagnosticOnScreenWindowIDs: Set<CGWindowID> = []

        for info in windowInfo {
            if includeDiagnosticDetails, let number = info[kCGWindowNumber as String] as? Int {
                let windowID = CGWindowID(number)
                layerByWindowID[windowID] = info[kCGWindowLayer as String] as? Int
                if info[kCGWindowIsOnscreen as String] as? Bool == true {
                    diagnosticOnScreenWindowIDs.insert(windowID)
                }
            }
            if let layer = info[kCGWindowLayer as String] as? Int, layer < 0 {
                if let number = info[kCGWindowNumber as String] as? Int {
                    belowNormalLayerWindowIDs.insert(CGWindowID(number))
                }
                continue
            }
            guard let windowID = layerZeroWindowID(in: info) else { continue }
            allWindowIDs.insert(windowID)
            if info[kCGWindowIsOnscreen as String] as? Bool == true {
                onScreenWindowIDs.insert(windowID)
            }
            if let ownerPID = info[kCGWindowOwnerPID as String] as? Int {
                windowIDsByPID[pid_t(ownerPID), default: []].insert(windowID)
            }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue {
                alphaByWindowID[windowID] = alpha
            }
            if let dict = info[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: dict)
            {
                boundsByWindowID[windowID] = rect
            }
        }

        return AppTrackerCGWindowSnapshot(
            allWindowIDs: allWindowIDs,
            onScreenWindowIDs: onScreenWindowIDs,
            windowIDsByPID: windowIDsByPID,
            alphaByWindowID: alphaByWindowID,
            boundsByWindowID: boundsByWindowID,
            belowNormalLayerWindowIDs: belowNormalLayerWindowIDs,
            layerByWindowID: layerByWindowID,
            diagnosticOnScreenWindowIDs: diagnosticOnScreenWindowIDs
        )
    }

    private static func layerZeroWindowIDs(in windowInfo: [[String: Any]]) -> Set<CGWindowID> {
        Set(windowInfo.compactMap(layerZeroWindowID(in:)))
    }

    /// 정상 layer와 창 번호가 있는 항목만 추적 창 ID로 변환.
    private static func layerZeroWindowID(in info: [String: Any]) -> CGWindowID? {
        guard let layer = info[kCGWindowLayer as String] as? Int,
            layer == 0,
            let number = info[kCGWindowNumber as String] as? Int
        else {
            return nil
        }
        return CGWindowID(number)
    }
}

/// 이벤트 조회용 CG 목록과 탐침을 같은 회차의 결과로 보관. 주기 조회는 이 캐시를 거치지 않음.
struct CGWindowSnapshotCache {
    struct Acquisition: Sendable {
        let snapshot: AppTrackerCGWindowSnapshot
        fileprivate let probeIDs: Set<CGWindowID>?
        fileprivate let uptime: TimeInterval
        fileprivate let generation: UInt64
        fileprivate let fresh: Bool
    }

    /// 요청 시점의 캐시·세대·판정을 고정하여 백그라운드 AX 조회가 끝난 뒤에도 같은 입력 사용.
    struct Ticket: Sendable {
        fileprivate let verdict: CGSnapshotReuseDecision.PreVerdict
        fileprivate let cached: Acquisition?
        fileprivate let uptime: TimeInterval
        fileprivate let generation: UInt64

        func acquire(
            axWindowIDs: @autoclosure () -> Set<CGWindowID>,
            probe: () -> Set<CGWindowID>?,
            capture: () -> AppTrackerCGWindowSnapshot
        ) -> Acquisition {
            // 전체 목록보다 탐침을 먼저 읽어 두 조회 사이에 생긴 변경을 다음 이벤트에서 감지.
            let probeIDs = verdict == .captureWithoutProbe ? nil : probe()
            let reusableSnapshot: AppTrackerCGWindowSnapshot?
            if verdict == .probeThenCompare, let cached,
                CGSnapshotReuseDecision.probeVerdict(probe: probeIDs, cachedProbe: cached.probeIDs) == .reuse,
                !CGSnapshotReuseDecision.cachedLayerVetoApplies(
                    axWindowIDs: axWindowIDs(),
                    cachedBelowNormalLayerIDs: cached.snapshot.belowNormalLayerWindowIDs
                )
            {
                reusableSnapshot = cached.snapshot
            } else {
                reusableSnapshot = nil
            }
            return Acquisition(
                snapshot: reusableSnapshot ?? capture(),
                probeIDs: probeIDs,
                uptime: uptime,
                generation: generation,
                fresh: reusableSnapshot == nil
            )
        }
    }

    private let reuseEnabled: Bool
    private var generation: UInt64 = 0
    private var cached: Acquisition?

    init(reuseEnabled: Bool) {
        self.reuseEnabled = reuseEnabled
    }

    mutating func invalidate() {
        generation &+= 1
    }

    mutating func clear() {
        cached = nil
    }

    func ticket(
        at uptime: TimeInterval,
        requiresAbsenceProbe: Bool,
        hasAbsenceClock: Bool,
        hasPhantomCandidate: Bool,
        observerActive: Bool
    ) -> Ticket {
        let input = CGSnapshotReuseDecision.Input(
            reuseEnabled: reuseEnabled,
            hasCache: cached?.probeIDs != nil,
            cachedCaptureFailed: cached?.snapshot.captureFailed ?? true,
            cacheAge: uptime - (cached?.uptime ?? -.infinity),
            generationMatches: cached?.generation == generation,
            hasAbsenceClock: hasAbsenceClock,
            hasPhantomCandidate: hasPhantomCandidate,
            observerActive: observerActive
        )
        return Ticket(
            verdict: requiresAbsenceProbe ? .captureWithoutProbe : CGSnapshotReuseDecision.preVerdict(input),
            cached: cached,
            uptime: uptime,
            generation: generation
        )
    }

    /// 새 촬영의 요청 시각만 캐시 나이에 반영. 조회 중 이벤트가 들어오면 다음 티켓에서 세대 불일치로 재촬영.
    mutating func store(_ result: Acquisition) {
        guard reuseEnabled, result.fresh, result.uptime >= (cached?.uptime ?? -.infinity) else { return }
        cached = result
    }

    #if DEBUG
    var lastProbeForTesting: (probeIDs: Set<CGWindowID>, atUptime: TimeInterval)? {
        guard let cached, let probeIDs = cached.probeIDs else { return nil }
        return (probeIDs, cached.uptime)
    }
    #endif
}
