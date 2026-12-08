import Foundation

/// 사용자가 설정 창에서 복사할 수 있는 로컬 진단 정보. 로그 필드 이름은 모든 언어에서 동일함.
struct DiagnosticReport: Equatable {
    var appVersion: String?
    var systemVersion: String
    var hardwareModel: String?
    var language: String
    var appearance: String
    var reduceTransparency: Bool
    var increaseContrast: Bool
    var displays: [String]
    var text: String {
        let system = [systemVersion, hardwareModel].compactMap { $0 }.joined(separator: " · ")
        return [
            "Taskbar diagnostics",
            "app: \(appVersion ?? "unknown")",
            "macOS: \(system)",
            "language: \(language)",
            "appearance: \(appearance)",
            "accessibility: reduceTransparency=\(reduceTransparency ? 1 : 0) increaseContrast=\(increaseContrast ? 1 : 0)",
            "displays: \(displays.isEmpty ? "none" : displays.joined(separator: ", "))",
        ].joined(separator: "\n")
    }
}

enum DiagnosticText {
    static let byteLimit = 60 * 1024

    /// 홈 경로를 ~로 바꾸고 제어 문자·줄바꿈을 공백으로 정리해 단일 진단 행 유지.
    static func clean(_ value: String, home: String = NSHomeDirectory()) -> String {
        let redacted = home.isEmpty ? value : value.replacingOccurrences(of: home, with: "~")
        return String(
            String.UnicodeScalarView(
                redacted.unicodeScalars.map {
                    CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
                }
            )
        )
    }

    /// 제목 포함 선택이 없으면 길이만 표시. 포함해도 120자로 제한하고 원문 제어 문자 제거.
    static func title(_ value: String?, include: Bool) -> String {
        guard let value else { return "title: unread" }
        guard !value.isEmpty else { return "title: empty" }
        return include ? "title: \(clean(String(value.prefix(120))))" : "title: <\(value.count) chars>"
    }

    static func flag(_ value: Bool?) -> String { value.map { $0 ? "1" : "0" } ?? "?" }

    /// 문자 중간을 자르지 않으면서 UTF-8 바이트 제한 안의 접두사 반환.
    static func prefix(_ value: String, bytes: Int) -> String {
        var end = value.startIndex
        var count = 0
        while end < value.endIndex {
            let next = value.index(after: end)
            let size = value[end..<next].utf8.count
            if count + size > max(0, bytes) { break }
            count += size
            end = next
        }
        return String(value[..<end])
    }
}

struct DiagnosticApplicationBlock: Equatable {
    var header: String
    var hasSeatOrStrip: Bool
    var entries: [String] = []
    var inventory: [String] = []
    var differences: [String] = []
}

struct DiagnosticSnapshotReport {
    var basic: String
    var permissions: [String]
    var settings: [String]
    var panels: [String]
    var applications: [DiagnosticApplicationBlock]
    var stripExtras: [String] = []
    var recentIssues: [String] = []

    var text: String {
        struct Block {
            var value: DiagnosticApplicationBlock
            var removed = 0
            var removedEntries = 0
            var omitted = false

            var bytes: Int {
                value.header.utf8.count + value.entries.reduce(0) { $0 + $1.utf8.count + 1 }
                    + value.inventory.reduce(0) { $0 + $1.utf8.count + 1 }
                    + value.differences.reduce(0) { $0 + $1.utf8.count + 1 }
            }

            var hasLines: Bool { !value.entries.isEmpty || !value.inventory.isEmpty || !value.differences.isEmpty }

            /// 차이·재조회 목록·화면 항목 순서로 한 줄씩 제거하며 생략 수 기록.
            mutating func trim() {
                removed += 1
                if !value.differences.isEmpty {
                    value.differences.removeLast()
                } else if !value.inventory.isEmpty {
                    value.inventory.removeLast()
                } else {
                    value.entries.removeLast()
                    removedEntries += 1
                }
            }
        }
        let required = [
            "## A. Basic\n" + basic,
            "## B. Permissions\n" + permissions.joined(separator: "\n"),
            "## C. Settings\n" + settings.joined(separator: "\n"),
            "## D. Taskbar state\n" + panels.joined(separator: "\n"),
        ].joined(separator: "\n\n")
        let issues = "\n\n## G. Recent issues\n" + recentIssues.suffix(50).joined(separator: "\n")
        var blocks = applications.map { Block(value: $0) }
        var extras = stripExtras
        var removedExtras = 0
        /// 필수 정보와 최근 오류를 유지하고 앱·화면 항목의 생략 수를 별도로 표시.
        func render() -> String {
            let live = blocks.filter { !$0.omitted }
            let omitted = blocks.count - live.count
            let e =
                extras
                + live.flatMap { block in
                    block.value.entries
                        + (block.removedEntries > 0 ? ["... \(block.removedEntries) more strip entries"] : [])
                } + (removedExtras > 0 ? ["... \(removedExtras) more strip entries"] : [])
            let f =
                live.map { block in
                    ([block.value.header] + block.value.inventory
                        + (block.removed > 0 ? ["... \(block.removed) more"] : [])).joined(separator: "\n")
                } + (omitted > 0 ? ["... \(omitted) apps omitted"] : [])
            return required + "\n\n## E. Strip entries\n" + e.sorted().joined(separator: "\n")
                + "\n\n## F. Window inventory\n" + f.joined(separator: "\n\n")
                + "\n\n## Differences\n" + live.flatMap(\.value.differences).joined(separator: "\n")
                + issues
        }
        var rendered = render()
        while rendered.utf8.count > DiagnosticText.byteLimit {
            if let longest = blocks.indices.filter({ !blocks[$0].omitted && blocks[$0].hasLines })
                .max(by: { blocks[$0].bytes < blocks[$1].bytes })
            {
                blocks[longest].trim()
            } else if !extras.isEmpty {
                extras.removeLast()
                removedExtras += 1
            } else if let victim = blocks.indices.filter({ !blocks[$0].omitted }).min(by: {
                !blocks[$0].value.hasSeatOrStrip && blocks[$1].value.hasSeatOrStrip
            }) {
                blocks[victim].omitted = true
            } else {
                // 화면 구성이 매우 커 필수 정보만으로 제한을 넘으면 최근 오류를 남기고 기본 정보를 마지막에 절삭.
                let tail = DiagnosticText.prefix(issues, bytes: DiagnosticText.byteLimit - 24)
                return DiagnosticText.prefix(required, bytes: DiagnosticText.byteLimit - tail.utf8.count - 24)
                    + "\n... report truncated" + tail
            }
            rendered = render()
        }
        return rendered
    }
}

struct DiagnosticSeatIdentity: Equatable {
    let token: String
    let cgID: UInt32
    let formerCgIDs: Set<UInt32>
    let minimized: Bool

    /// 수집 전후의 물리 창 식별 상태를 순서와 무관하게 비교해 관측 중 변경 감지.
    static func unstable(_ before: [Self], _ after: [Self]) -> Bool {
        before.sorted { $0.token < $1.token } != after.sorted { $0.token < $1.token }
    }
}

struct DiagnosticInventorySeat {
    var identity: DiagnosticSeatIdentity
    var title: String
    var retention: String
    var placement: String
    var titleRules: String
}

struct DiagnosticReadWindow {
    var cgID: UInt32?
    var title: String?
    var role: String?
    var subrole: String?
    var size: String?
    var onScreen: Bool?
    var layer: Int?
    var minimized: Bool?
    var verdict: String
    var titleRules: String
}

struct DiagnosticInventoryApplication {
    var header: String
    var seats: [DiagnosticInventorySeat]
    var after: [DiagnosticSeatIdentity]
    var readAt: Date
    var readError: Int32?
    var windows: [DiagnosticReadWindow]
    var cgOnlyIDs: [UInt32]
    var stripEntries: [String]
    var duplicateStripIDs: [UInt32]
    var cgReadFailed = false

    /// 기억한 창·AX 재조회·실제 표시 항목을 대조하며 읽기 실패와 관측 중 변경을 별도 표기.
    func block(includeTitles: Bool) -> DiagnosticApplicationBlock {
        let unstable = DiagnosticSeatIdentity.unstable(seats.map(\.identity), after)
        let suffix = unstable ? " unstable" : ""
        var lines = ["F1 remembered seats:"]
        var differences: [String] = []
        for seat in seats {
            let id = seat.identity
            let evidence =
                "token=\(DiagnosticText.clean(id.token)) active=\(id.cgID) formerCount=\(id.formerCgIDs.count) min=\(DiagnosticText.flag(id.minimized)) \(seat.retention)"
            lines.append(
                "  \(evidence) E=\(seat.placement) \(DiagnosticText.title(seat.title, include: includeTitles)) \(seat.titleRules)"
            )
            // AX 읽기 실패는 창 부재의 근거가 아니므로 정상 재조회에서만 불일치 기록.
            if readError == nil
                && !windows.contains(where: { $0.cgID == id.cgID || $0.cgID.map(id.formerCgIDs.contains) == true })
            {
                differences.append("F1 absent from F2: \(evidence)\(suffix)")
            }
        }
        lines.append("F2 reread at=\(readAt.timeIntervalSince1970):")
        if let readError { lines.append("  unread(\(readError))") }
        for window in windows {
            let matched = seats.filter { seat in
                window.cgID == seat.identity.cgID || window.cgID.map(seat.identity.formerCgIDs.contains) == true
            }
            let tokens = matched.map { DiagnosticText.clean($0.identity.token) }.joined(separator: ",")
            lines.append(
                "  cgID=\(window.cgID.map(String.init) ?? "?") role=\(DiagnosticText.clean(window.role ?? "?")) subrole=\(DiagnosticText.clean(window.subrole ?? "?")) size=\(window.size ?? "?") onScreen=\(DiagnosticText.flag(window.onScreen)) layer=\(window.layer.map(String.init) ?? "?") min=\(DiagnosticText.flag(window.minimized)) currentWindowEligibility=\(window.verdict) seats=[\(tokens)] \(DiagnosticText.title(window.title, include: includeTitles)) \(window.titleRules)"
            )
            if matched.count > 1 {
                differences.append(
                    "F2 multiple seats cgID=\(window.cgID.map(String.init) ?? "?")\(suffix): "
                        + matched.map { "\($0.identity.token) \($0.retention)" }.joined(separator: " | ")
                )
            }
        }
        let cgOnly =
            readError != nil
            ? "? (AX unread)"
            : (cgReadFailed ? "? (CG unread)" : cgOnlyIDs.map(String.init).joined(separator: ","))
        lines.append("CG layer-0 absent from AX: " + cgOnly)
        for id in duplicateStripIDs {
            differences.append(
                "E duplicate cgID=\(id)\(suffix): "
                    + seats.filter { $0.identity.cgID == id }.map { "\($0.identity.token) \($0.retention)" }.joined(
                        separator: " | "
                    )
            )
        }
        return DiagnosticApplicationBlock(
            header: header + suffix,
            hasSeatOrStrip: !seats.isEmpty || !stripEntries.isEmpty,
            entries: stripEntries,
            inventory: lines,
            differences: differences
        )
    }
}
