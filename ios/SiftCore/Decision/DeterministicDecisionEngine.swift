import Foundation

/// Keyword overlap fallback used when Apple Intelligence is unavailable.
public struct DeterministicDecisionEngine: PostDecisionEngine, Sendable {
    public init() {}

    public func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        try Task.checkCancellation()
        let resolved = DecisionPromptBuilder.resolvedInstructions(instructions)
        let keywords = Self.keywords(from: resolved)
        return DecisionPromptBuilder.boundedCandidates(candidates).map { candidate in
            let haystack = [
                candidate.title,
                candidate.body ?? "",
                candidate.author ?? "",
                candidate.url.absoluteString,
            ]
            .joined(separator: " ")
            .lowercased()
            let keep: Bool
            if keywords.isEmpty {
                keep = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8
            } else {
                keep = keywords.contains { haystack.contains($0) }
            }
            let summary = DecisionPromptBuilder.trimmedSummary(
                candidate.body ?? candidate.title,
                fallback: candidate.title
            )
            return CandidateDecision(candidate: candidate, keep: keep, summary: summary)
        }
    }

    static func keywords(from instructions: String) -> [String] {
        let stop: Set<String> = [
            "keep", "posts", "that", "are", "and", "the", "for", "with", "from",
            "this", "your", "you", "skip", "ads", "low", "effort", "content",
            "about", "into", "than", "then", "them", "they", "have", "has",
        ]
        return instructions
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
    }
}

/// Tries the on-device Apple Intelligence engine, then the deterministic fallback.
public struct LeadRelevanceFilter: PostDecisionEngine, Sendable {
    private let primary: any PostDecisionEngine
    private let fallback: any PostDecisionEngine

    public init(
        primary: any PostDecisionEngine = AppleIntelligenceDecisionEngine(),
        fallback: any PostDecisionEngine = DeterministicDecisionEngine()
    ) {
        self.primary = primary
        self.fallback = fallback
    }

    public func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        do {
            return try await primary.decide(candidates: candidates, instructions: instructions)
        } catch let error as DecisionEngineError {
            if case .unavailable = error {
                return try await fallback.decide(candidates: candidates, instructions: instructions)
            }
            throw error
        }
    }
}
