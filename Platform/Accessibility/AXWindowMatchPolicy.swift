import CoreGraphics
import Foundation

struct AXWindowMatchPolicy {
    struct Candidate: Equatable {
        let title: String?
        let bounds: CGRect?
        let cgWindowID: CGWindowID?

        init(title: String?, bounds: CGRect?, cgWindowID: CGWindowID? = nil) {
            self.title = title
            self.bounds = bounds
            self.cgWindowID = cgWindowID
        }
    }

    /// 알려진 제목·프레임을 모두 만족하는 후보에 점수 부여. 부분 제목 일치는 정확한 일치보다 후순위.
    static func matchScore(
        targetTitle: String?,
        targetBounds: CGRect?,
        candidateTitle: String?,
        candidateBounds: CGRect?
    ) -> Int? {
        var score = 0

        if let targetTitle {
            guard let candidateTitle else {
                return nil
            }

            let targetNormalized = normalizedTitle(targetTitle)
            let candidateNormalized = normalizedTitle(candidateTitle)

            if targetNormalized == candidateNormalized {
                score += 0
            } else if candidateNormalized.contains(targetNormalized) || targetNormalized.contains(candidateNormalized) {
                score += 25
            } else {
                return nil
            }
        }

        if let targetBounds {
            guard let candidateBounds else { return nil }
            guard WindowFrameMatchPolicy.areClose(targetBounds, candidateBounds) else {
                return nil
            }
            return score + WindowFrameMatchPolicy.score(targetBounds, candidateBounds)
        }

        return score
    }

    /// 최저 점수가 동률이면 잘못된 창을 조작하지 않도록 선택 보류.
    static func uniqueBestMatchIndex(
        targetTitle: String?,
        targetBounds: CGRect?,
        requiredCGWindowID: CGWindowID? = nil,
        candidates: [Candidate]
    ) -> Int? {
        let scored = candidates.enumerated().compactMap { index, candidate -> (Int, Int)? in
            if let requiredCGWindowID, candidate.cgWindowID != requiredCGWindowID { return nil }
            return matchScore(
                targetTitle: targetTitle,
                targetBounds: targetBounds,
                candidateTitle: candidate.title,
                candidateBounds: candidate.bounds
            ).map { (index, $0) }
        }
        guard let bestScore = scored.map(\.1).min() else { return nil }
        let bestMatches = scored.filter { $0.1 == bestScore }
        return bestMatches.count == 1 ? bestMatches[0].0 : nil
    }

    private static func normalizedTitle(_ title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}
