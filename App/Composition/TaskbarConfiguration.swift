import AppKit
import ImageIO

/// PNG 선택·구성 파일에 같은 크기 제한 적용. 원본 전체 비트맵을 만들지 않고 축소.
enum StartIconPNG {
    static let maximumBytes = 5 * 1024 * 1024

    static func normalized(_ data: Data) throws -> Data {
        guard data.count <= maximumBytes,
            let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary
            ),
            CGImageSourceGetType(source) as String? == "public.png",
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int,
            (1...8192).contains(width), (1...8192).contains(height),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 256,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary
            )
        else { throw ConfigurationError.invalid }
        // 이미 제한 크기인 PNG는 재인코딩하지 않아 반복 가져오기 결과 유지.
        if width <= 256, height <= 256 { return data }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ConfigurationError.invalid
        }
        return png
    }
}

enum ConfigurationError: LocalizedError {
    case invalid
    var errorDescription: String? {
        switch self {
        case .invalid: return String(localized: "The configuration file is invalid. No settings were changed.")
        }
    }
}
