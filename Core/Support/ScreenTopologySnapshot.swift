import Foundation

/// 한 번 읽은 화면 순서와 UUID를 공유해 일시적인 식별 실패가 같은 구성 변경에서 서로 다른 결정으로 이어지는 것을 방지.
struct ScreenTopologySnapshot: Equatable {
    let physicalDisplayCount: Int
    let identifiedDisplayUUIDs: [String]
    let attributionTable: WindowDisplayAttribution.Table
}
