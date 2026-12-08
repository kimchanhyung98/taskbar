import Combine

/// 화면 UUID·Quartz 프레임·주 화면을 창 추적과 화면별 작업 목록이 공유하는 저장소.
/// 화면 변경은 TaskbarScreenOrchestrator가 수집하며 이 저장소는 같은 스냅샷만 반영.
@MainActor
final class DisplayTopologyStore: ObservableObject {
    @Published private(set) var table: WindowDisplayAttribution.Table
    private(set) var latestSnapshot: ScreenTopologySnapshot

    init(initialSnapshot snapshot: ScreenTopologySnapshot) {
        latestSnapshot = snapshot
        table = snapshot.attributionTable
    }

    /// 마지막 스냅샷은 항상 보관하고, 창 귀속 표가 바뀐 경우에만 구독자에게 발행.
    func apply(_ snapshot: ScreenTopologySnapshot) {
        latestSnapshot = snapshot
        if snapshot.attributionTable != table {
            table = snapshot.attributionTable
        }
    }
}
