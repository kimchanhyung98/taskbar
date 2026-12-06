import CoreGraphics
import XCTest

final class WindowLiftCGWindowProbeTests: XCTestCase {
    private typealias Key = WindowLiftAvoidance.WindowKey
    private let rect = CGRect(x: -400, y: 50, width: 700, height: 500)

    private func info(_ key: Key, onScreen: Bool = true) -> [String: Any] {
        [
            kCGWindowNumber as String: key.cgWindowID,
            kCGWindowOwnerPID as String: key.pid,
            kCGWindowBounds as String: rect.dictionaryRepresentation,
            kCGWindowIsOnscreen as String: onScreen,
        ]
    }

    func testEmptyOrNullWindowIDsDoNotQueryWindowServer() {
        for keys: Set<Key> in [[], [Key(pid: 10, cgWindowID: 0)]] {
            let result = WindowLiftCGWindowProbe.frames(for: keys) { _ in
                XCTFail("대상이 없으면 창 서버 조회 생략")
                return nil
            }
            XCTAssertTrue(result.isEmpty)
        }
    }

    func testMultipleWindowsUseOneQueryWithUniqueRawWindowIDs() {
        let first = Key(pid: 10, cgWindowID: 101)
        let second = Key(pid: 20, cgWindowID: 102)
        let staleOwner = Key(pid: 30, cgWindowID: 101)
        var calls = 0
        let result = WindowLiftCGWindowProbe.frames(for: [first, second, staleOwner]) { ids in
            calls += 1
            let actual = (0..<CFArrayGetCount(ids)).map {
                CGWindowID(UInt(bitPattern: CFArrayGetValueAtIndex(ids, $0)))
            }
            XCTAssertEqual(actual.count, 2)
            XCTAssertEqual(Set(actual), [101, 102])
            return [self.info(second), self.info(first)]
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(result, [first: rect, second: rect])
    }

    func testClosedReusedOrMalformedWindowsDoNotReplaceTrackedFrames() {
        let valid = Key(pid: 10, cgWindowID: 101)
        let closed = Key(pid: 10, cgWindowID: 102)
        let reused = Key(pid: 10, cgWindowID: 103)
        let malformed = Key(pid: 10, cgWindowID: 104)
        var noBounds = info(malformed)
        noBounds.removeValue(forKey: kCGWindowBounds as String)
        let result = WindowLiftCGWindowProbe.frames(for: [valid, closed, reused, malformed]) { _ in
            [
                self.info(valid), self.info(Key(pid: 99, cgWindowID: 103)), noBounds,
                self.info(Key(pid: 10, cgWindowID: 999)),
            ]
        }
        XCTAssertEqual(result, [valid: rect])
    }

    func testOffScreenOrUnknownVisibilityAndQueryFailureHaveNoFrames() {
        let key = Key(pid: 10, cgWindowID: 101)
        var noVisibility = info(key)
        noVisibility.removeValue(forKey: kCGWindowIsOnscreen as String)
        for description in [info(key, onScreen: false), noVisibility] {
            XCTAssertTrue(WindowLiftCGWindowProbe.frames(for: [key], readDescriptions: { _ in [description] }).isEmpty)
        }
        XCTAssertTrue(WindowLiftCGWindowProbe.frames(for: [key], readDescriptions: { _ in nil }).isEmpty)
        XCTAssertTrue(WindowLiftCGWindowProbe.frames(for: [key], readDescriptions: { _ in [] }).isEmpty)
    }
}
