import CoreGraphics
import Foundation

/// 작업 항목의 표시 픽셀 수에 맞는 아이콘 원본과 크기 조절 중 사용할 기존 비트맵 선택.
enum IconRenditionChoice {
    struct Rendition: Equatable {
        /// 원본 아이콘을 디자인한 기준 크기(pt).
        let points: CGFloat
        /// 저장된 정사각형 비트맵의 한 변 길이(px).
        let pixels: Int

        /// 원본이 의도한 화면 배율.
        var scale: CGFloat { points > 0 ? CGFloat(pixels) / points : 0 }
    }

    /// 포인트 크기를 화면 배율에 따른 픽셀 수로 반올림하며 최소 1px 보장.
    static func pixels(points: CGFloat, displayScale: CGFloat) -> Int {
        max(1, Int((points * displayScale).rounded()))
    }

    /// 목표 포인트와 픽셀을 모두 채우는 가장 작은 원본을 선택. 빈 목록이면 nil.
    static func sourceIndex(in renditions: [Rendition], points: CGFloat, displayScale: CGFloat) -> Int? {
        guard !renditions.isEmpty else { return nil }
        let targetPixels = pixels(points: points, displayScale: displayScale)
        let covering = renditions.indices.filter {
            renditions[$0].points >= points && renditions[$0].pixels >= targetPixels
        }
        // 목표 크기를 채울 원본이 없으면 보유한 최대 픽셀 크기 사용.
        guard let smallestPoints = covering.map({ renditions[$0].points }).min() else {
            return renditions.indices.max { renditions[$0].pixels < renditions[$1].pixels }
        }
        // 같은 포인트 크기에서는 화면 배율 일치 여부를 우선하고 이후 픽셀 수 비교.
        let atThatSize = covering.filter { renditions[$0].points == smallestPoints }
        let sameScale = atThatSize.filter { abs(renditions[$0].scale - displayScale) < 0.01 }
        let pool = sameScale.isEmpty ? atThatSize : sameScale
        return pool.max { renditions[$0].pixels < renditions[$1].pixels }
    }

    /// 새 렌더링을 멈춘 동안 목표를 채우는 가장 작은 비트맵을 사용하고, 없으면 가장 큰 비트맵 사용.
    static func standInPixels(rendered: [Int], target: Int) -> Int? {
        if let covering = rendered.filter({ $0 >= target }).min() { return covering }
        return rendered.max()
    }
}
