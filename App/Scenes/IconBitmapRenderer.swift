import AppKit

/// 칩의 실제 픽셀 크기로 아이콘을 렌더링하여 레이어와 1:1 대응.
/// 1x 화면의 53px 슬롯에 64px 표현을 자동 축소할 때 생기는 흐림과 계단 현상 방지.
/// IconServices 기준으로 표현을 선택하고 고품질 필터로 sRGB 8비트 비트맵 생성.
/// 원본 extended-sRGB는 8비트 컨텍스트를 지원하지 않으며 색 공간 생략 시 색상 변화 가능.
enum IconBitmapRenderer {
    /// 지정한 외형의 표현을 선택하며 nil이면 현재 외형으로 렌더링.
    static func render(_ source: NSImage, points: CGFloat, displayScale: CGFloat, appearance: NSAppearance?) -> NSImage?
    {
        let reps = source.representations
        let renditions = reps.map { IconRenditionChoice.Rendition(points: $0.size.width, pixels: $0.pixelsWide) }
        guard let index = IconRenditionChoice.sourceIndex(in: renditions, points: points, displayScale: displayScale)
        else {
            return nil
        }
        let rep = reps[index]
        let pixels = IconRenditionChoice.pixels(points: points, displayScale: displayScale)
        var proposed = CGRect(origin: .zero, size: rep.size)
        // ctm 힌트로 1x 재래스터화 없이 IconServices 표현의 원본 비트맵 요청.
        let hints: [NSImageRep.HintKey: Any] = [.ctm: AffineTransform(scale: renditions[index].scale)]
        var sourceImage: CGImage?
        let draw = { sourceImage = rep.cgImage(forProposedRect: &proposed, context: nil, hints: hints) }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(draw)
        } else {
            draw()
        }
        guard let sourceImage,
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: pixels,
                height: pixels,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(sourceImage, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let bitmap = context.makeImage() else { return nil }
        // 레이어와 같은 픽셀 격자에 맞추도록 반올림된 픽셀 수를 배율로 나눈 포인트 크기 사용.
        let pointSize = NSSize(width: CGFloat(pixels) / displayScale, height: CGFloat(pixels) / displayScale)
        let image = NSImage(size: pointSize)
        let bitmapRep = NSBitmapImageRep(cgImage: bitmap)
        bitmapRep.size = pointSize
        image.addRepresentation(bitmapRep)
        return image
    }
}

/// 아이콘·픽셀 크기별 렌더링 결과를 메인 액터에서 보관.
/// NSCache의 잦은 퇴출로 body 평가마다 1~5ms 렌더링이 반복되지 않도록 사전 사용.
@MainActor
final class IconBitmapCache {
    private struct Key: Hashable {
        let name: String
        let pixels: Int
        let appearance: String
    }

    private var bitmaps: [Key: NSImage] = [:]
    /// 렌더링 중지 시 대체 크기를 찾기 위한 아이콘별 완료 픽셀 크기.
    private var renderedSizes: [String: [Int]] = [:]

    var cachedNames: Set<String> { Set(bitmaps.keys.map(\.name)) }

    /// 아이콘 갱신 시 모든 크기·외형의 비트맵과 대체 크기 목록 제거.
    func removeAll(name: String) {
        let keys = bitmaps.keys.filter { $0.name == name }
        for key in keys {
            bitmaps.removeValue(forKey: key)
            renderedSizes.removeValue(forKey: key.name + "|" + key.appearance)
        }
    }

    /// 렌더링 중지 시 가장 가까운 캐시 크기를 반환하여 연속 크기 변경 비용 제한.
    /// 캐시가 없는 첫 요청은 렌더링하고, 렌더링 실패 시에만 원본 이미지 반환.
    func image(
        name: String,
        points: CGFloat,
        displayScale: CGFloat,
        appearance: NSAppearance?,
        allowsRendering: Bool,
        source: () -> NSImage
    ) -> NSImage {
        let appearanceName = appearance?.name.rawValue ?? ""
        let pixels = IconRenditionChoice.pixels(points: points, displayScale: displayScale)
        let key = Key(name: name, pixels: pixels, appearance: appearanceName)
        if let cached = bitmaps[key] { return cached }
        let sizesKey = name + "|" + appearanceName
        if !allowsRendering,
            let standIn = IconRenditionChoice.standInPixels(rendered: renderedSizes[sizesKey] ?? [], target: pixels),
            let cached = bitmaps[Key(name: name, pixels: standIn, appearance: appearanceName)]
        {
            return cached
        }
        let original = source()
        guard
            let rendered = IconBitmapRenderer.render(
                original,
                points: points,
                displayScale: displayScale,
                appearance: appearance
            )
        else {
            return original
        }
        if bitmaps.count >= 256 {  // 세션 중 크기 변형 누적으로 캐시가 계속 커지는 상황 제한.
            bitmaps.removeAll()
            renderedSizes.removeAll()
        }
        bitmaps[key] = rendered
        renderedSizes[sizesKey, default: []].append(pixels)
        return rendered
    }
}
