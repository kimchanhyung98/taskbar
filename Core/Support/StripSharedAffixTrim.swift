import Foundation

/// 현재 작업표시줄에 표시한 같은 앱의 창 제목에서 공통 접두사와 접미사를 제거.
/// 창이 추가되거나 화면별로 항목 구성이 달라지면 제목을 구분하는 데 필요한 부분도 다시 계산.
enum StripSharedAffixTrim {
    /// 입력 순서를 유지하고, 각 단계에서 구분자가 없거나 한 제목이라도 비면 해당 단계의 제목 유지.
    static func trimmingSharedAffixes(_ titles: [String]) -> [String] {
        guard titles.count >= 2 else { return titles }

        let afterPrefix = trimmingSharedPrefix(titles)
        return trimmingSharedSuffix(afterPrefix)
    }

    // MARK: - 공통 접두사 제거

    private static func trimmingSharedPrefix(_ titles: [String]) -> [String] {
        guard let raw = sharedPrefix(titles), !raw.isEmpty else { return titles }
        // 공통 문자열이 단어 중간에서 끝나면 마지막 구분자까지만 제거.
        guard let cut = raw.range(ofLastSeparatorBoundary: separators)?.upperBound else { return titles }
        let affix = String(raw[raw.startIndex..<cut])
        guard !affix.isEmpty else { return titles }

        let trimmed = titles.map { String($0.dropFirst(affix.count)) }
        return isAcceptable(trimmed) ? trimmed.map(cleaned) : titles
    }

    /// 모든 제목에 공통인 가장 긴 접두사 탐색.
    private static func sharedPrefix(_ titles: [String]) -> String? {
        titles.dropFirst().reduce(titles[0]) { $0.commonPrefix(with: $1) }
    }

    // MARK: - 공통 접미사 제거

    /// 제목을 역순으로 비교해 공통 접미사를 찾은 뒤 원래 순서의 구분자에 맞춰 제거.
    private static func trimmingSharedSuffix(_ titles: [String]) -> [String] {
        let reversed = titles.map { String($0.reversed()) }
        guard let rawReversed = sharedPrefix(reversed), !rawReversed.isEmpty else { return titles }
        let raw = String(rawReversed.reversed())
        // 원래 문자열의 첫 구분자부터 끝까지 공통 접미사로 처리.
        guard let cut = raw.range(ofFirstSeparatorBoundary: separators)?.lowerBound else { return titles }
        let affix = String(raw[cut..<raw.endIndex])
        guard !affix.isEmpty else { return titles }

        let trimmed = titles.map { String($0.dropLast(affix.count)) }
        return isAcceptable(trimmed) ? trimmed.map(cleaned) : titles
    }

    // MARK: - 제거 후 제목 검증

    /// 한 항목이라도 표시할 문자가 없어지면 해당 단계의 축약을 취소.
    private static func isAcceptable(_ trimmed: [String]) -> Bool {
        trimmed.allSatisfy { !cleaned($0).isEmpty }
    }

    private static func cleaned(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 프로필명 뒤 콜론도 경계로 인정하며 긴 구분자를 먼저 확인.
    static let separators = [
        " — ", " – ", " - ", " | ", " · ", " » ", " > ",
        "：", ": ", "—", "–", "|", "·", "»", ">", ":", "-",
    ]
}

extension String {
    /// 공통 접두사에서 끝 위치가 가장 뒤인 구분자 범위 선택.
    fileprivate func range(ofLastSeparatorBoundary separators: [String]) -> Range<String.Index>? {
        separators.compactMap { range(of: $0, options: .backwards) }
            .max { $0.upperBound < $1.upperBound }
    }

    /// 공통 접미사에서 시작 위치가 가장 앞인 구분자 범위 선택.
    fileprivate func range(ofFirstSeparatorBoundary separators: [String]) -> Range<String.Index>? {
        separators.compactMap { range(of: $0) }
            .min { $0.lowerBound < $1.lowerBound }
    }
}
