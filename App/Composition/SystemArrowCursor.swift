import AppKit

/// 비활성 작업표시줄에 포인터가 진입할 때 앞 앱의 커서 모양을 초기화.
@MainActor
enum SystemArrowCursor {
    /// 지원 심볼과 연결 속성을 확보한 경우에만 시스템 화살표 커서 복원.
    static func restore() {
        guard let native = Native.shared else { return }
        _ = native.coreCursorSet(native.connection, native.arrowType)
    }

    private struct Native {
        typealias ConnectionFn = @convention(c) () -> Int32
        typealias SetPropertyFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        typealias CoreCursorSetFn = @convention(c) (Int32, Int32) -> Int32

        let connection: Int32
        let coreCursorSet: CoreCursorSetFn
        let arrowType: Int32

        /// 백그라운드 커서 변경에 필요한 심볼을 한 번 해석. 지원하지 않으면 기능 비활성화.
        static let shared: Native? = {
            guard let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
                let connectionSymbol = dlsym(skyLight, "SLSMainConnectionID"),
                let propertySymbol = dlsym(skyLight, "SLSSetConnectionProperty"),
                let setSymbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreCursorSet")
            else { return nil }
            let connection = unsafeBitCast(connectionSymbol, to: ConnectionFn.self)()
            let setProperty = unsafeBitCast(propertySymbol, to: SetPropertyFn.self)
            guard setProperty(connection, connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue) == 0 else {
                return nil
            }
            return Native(
                connection: connection,
                coreCursorSet: unsafeBitCast(setSymbol, to: CoreCursorSetFn.self),
                arrowType: coreCursorType(of: .arrow) ?? 0
            )
        }()

        /// NSCursor가 내부 조회를 지원할 때만 커서 타입을 읽고 음수 타입은 제외.
        private static func coreCursorType(of cursor: NSCursor) -> Int32? {
            let selector = NSSelectorFromString("_coreCursorType")
            guard cursor.responds(to: selector) else { return nil }
            typealias TypeFn = @convention(c) (AnyObject, Selector) -> Int64
            let type = unsafeBitCast(cursor.method(for: selector), to: TypeFn.self)(cursor, selector)
            let truncated = Int32(truncatingIfNeeded: type)
            return truncated >= 0 ? truncated : nil
        }
    }

}
