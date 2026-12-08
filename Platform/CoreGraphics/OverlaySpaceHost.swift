import AppKit
import Foundation

/// 작업표시줄과 겹치는 패널을 하나의 비공개 Space에 배치하여 데스크톱 전환 스냅샷에서 제외.
/// 모든 화면의 패널이 한 Space를 공유하며, 각 패널의 프레임과 창 레벨은 그대로 적용.
/// Space 조회는 `0xF` 사용. 일반 Space용 `0x7`은 이 소속을 읽지 못하므로 배치 결과는 다시 읽어 확인.
/// 비공개 심볼이 없거나 `DOCK_OVERLAY_SPACE=0`이면 기존 `.canJoinAllSpaces` 동작 유지.
@MainActor
final class OverlaySpaceHost {
    static let isEnabled = DebugSwitch.overlaySpace.isEnabled(in: ProcessInfo.processInfo.environment)

    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias SpaceCreateFn = @convention(c) (Int32, Int32, CFDictionary?) -> UInt64
    private typealias SpaceDestroyFn = @convention(c) (Int32, UInt64) -> Int32
    private typealias SpaceSetAbsoluteLevelFn = @convention(c) (Int32, UInt64, Int32) -> Int32
    private typealias SpaceListFn = @convention(c) (Int32, CFArray) -> Int32
    private typealias SpaceAddWindowsFn = @convention(c) (Int32, UInt64, CFArray, Int32) -> Int32
    /// Copy 함수의 반환 소유권을 명시해 조회 배열의 해제를 ARC에 인계.
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private struct Symbols {
        let cid: Int32
        let create: SpaceCreateFn
        let destroy: SpaceDestroyFn
        let setAbsoluteLevel: SpaceSetAbsoluteLevelFn
        let show: SpaceListFn
        let hide: SpaceListFn
        let addWindows: SpaceAddWindowsFn
        let copySpaces: CopySpacesForWindowsFn
    }

    private static let symbols: Symbols? = {
        guard
            let handle = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
                RTLD_LAZY
            )
        else { return nil }
        func load<T>(_ name: String, as: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let cidFn = load("SLSMainConnectionID", as: MainConnectionIDFn.self),
            let create = load("SLSSpaceCreate", as: SpaceCreateFn.self),
            let destroy = load("SLSSpaceDestroy", as: SpaceDestroyFn.self),
            let setLevel = load("SLSSpaceSetAbsoluteLevel", as: SpaceSetAbsoluteLevelFn.self),
            let show = load("SLSShowSpaces", as: SpaceListFn.self),
            let hide = load("SLSHideSpaces", as: SpaceListFn.self),
            let addWindows = load("SLSSpaceAddWindowsAndRemoveFromSpaces", as: SpaceAddWindowsFn.self),
            let copySpaces = load("SLSCopySpacesForWindows", as: CopySpacesForWindowsFn.self)
        else { return nil }
        return Symbols(
            cid: cidFn(),
            create: create,
            destroy: destroy,
            setAbsoluteLevel: setLevel,
            show: show,
            hide: hide,
            addWindows: addWindows,
            copySpaces: copySpaces
        )
    }()

    /// 설정 해제나 심볼 부재 시 호스트를 만들지 않아 기본 Space 동작 유지.
    static func make() -> OverlaySpaceHost? {
        guard isEnabled, symbols != nil else { return nil }
        return OverlaySpaceHost()
    }

    private init() {}

    private var spaceID: UInt64?

    /// 아직 속하지 않은 창만 별도 Space에 배치한 뒤 전체 대상의 실제 소속 확인.
    /// 사용할 창이 있을 때 처음 Space를 생성하여 미사용 공간 생성 방지.
    @discardableResult
    func pin(windowNumbers: [Int]) -> Bool {
        guard let symbols = Self.symbols else { return false }
        let targets = windowNumbers.filter { $0 > 0 }
        guard !targets.isEmpty, let sid = ensureSpace(symbols) else { return false }
        let missing = targets.filter { !isPinned(windowNumber: $0) }
        guard !missing.isEmpty else { return true }
        // 기존 모든 Space에서 제거한 뒤 추가하여 데스크톱 전환 스냅샷에 중복 포함되는 상황 방지.
        _ = symbols.addWindows(symbols.cid, sid, missing.map { NSNumber(value: $0) } as CFArray, 0x7)
        return missing.allSatisfy { isPinned(windowNumber: $0) }
    }

    /// 창의 실제 소속에 호스트 Space가 있는지 조회. 미생성·조회 실패는 false 반환.
    func isPinned(windowNumber: Int) -> Bool {
        guard let sid = spaceID, windowNumber > 0, let symbols = Self.symbols,
            let raw = symbols.copySpaces(
                symbols.cid,
                0xF,
                [NSNumber(value: windowNumber)] as CFArray
            )?.takeRetainedValue() as? [NSNumber]
        else { return false }
        return raw.contains { $0.uint64Value == sid }
    }

    /// 정상 종료 전에 호스트 Space 해제. 비정상 종료 시에는 WindowServer가 회수.
    func tearDown() {
        guard let sid = spaceID, let symbols = Self.symbols else { return }
        _ = symbols.hide(symbols.cid, [NSNumber(value: sid)] as CFArray)
        _ = symbols.destroy(symbols.cid, sid)
        spaceID = nil
    }

    /// 첫 배치 시 Space를 생성·표시하고 이후 요청에는 같은 ID 재사용.
    private func ensureSpace(_ symbols: Symbols) -> UInt64? {
        if let spaceID { return spaceID }
        // 생성 유형 1은 조회 시 시스템 Space 유형 3으로 나타나며 데스크톱 전환에 참여하지 않음.
        let sid = symbols.create(symbols.cid, 1, nil)
        guard sid != 0 else { return nil }
        // Space는 데스크톱과 같은 절대 계층 0 사용. 일반 창 위 표시는 패널의 floating 레벨로 결정.
        _ = symbols.setAbsoluteLevel(symbols.cid, sid, 0)
        _ = symbols.show(symbols.cid, [NSNumber(value: sid)] as CFArray)
        spaceID = sid
        return sid
    }
}
