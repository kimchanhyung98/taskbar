import CoreGraphics

enum StripBlockLanding {
    /// 포인터에 가장 가까운 항목의 중심을 기준으로 앞·뒤 삽입 위치 선택.
    static func target(
        pointerX: CGFloat,
        frames: [String: CGRect],
        draggedID: String? = nil,
        appKeyOf: [String: String] = [:],
        groupTasksByApp: Bool = false
    ) -> (id: String, after: Bool)? {
        var best: (id: String, distance: CGFloat, after: Bool)?
        for (id, frame) in frames {
            guard frame.width > 0, frame.height > 0 else { continue }
            let distance = abs(pointerX - frame.midX)
            let after = pointerX > frame.midX
            guard let current = best else {
                best = (id, distance, after)
                continue
            }
            // 거리가 같으면 ID로 선택해 딕셔너리 순회 순서에 따른 차이를 방지.
            if distance < current.distance || (distance == current.distance && id < current.id) {
                best = (id, distance, after)
            }
        }
        guard let best else { return nil }
        // 다른 앱 그룹으로 옮기면 그룹의 양 끝 중 한 곳에만 삽입.
        if groupTasksByApp, let draggedID, let targetApp = appKeyOf[best.id], appKeyOf[draggedID] != targetApp {
            let groupFrames = frames.filter {
                appKeyOf[$0.key] == targetApp && $0.value.width > 0 && $0.value.height > 0
            }
            let first = groupFrames.min { ($0.value.minX, $0.key) < ($1.value.minX, $1.key) }
            let last = groupFrames.max { ($0.value.maxX, $0.key) < ($1.value.maxX, $1.key) }
            if let first, let last {
                let after = pointerX > (first.value.minX + last.value.maxX) / 2
                return (after ? last.key : first.key, after)
            }
        }
        return (best.id, best.after)
    }
}
