import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public struct AppleIntelligenceDecisionEngine: PostDecisionEngine, Sendable {
    public typealias AvailabilityProvider = @Sendable () -> DecisionModelAvailability
    public typealias CandidateEvaluator = @Sendable (CandidatePost, String) async throws -> CandidateDecision

    private let availabilityProvider: AvailabilityProvider
    private let candidateEvaluator: CandidateEvaluator?

    public init(
        availabilityProvider: @escaping AvailabilityProvider = { DecisionModelAvailability.current() },
        candidateEvaluator: CandidateEvaluator? = nil
    ) {
        self.availabilityProvider = availabilityProvider
        self.candidateEvaluator = candidateEvaluator
    }

    public func decide(candidates: [CandidatePost], instructions: String) async throws -> [CandidateDecision] {
        try Task.checkCancellation()
        switch availabilityProvider() {
        case .available:
            break
        case .unavailable(let reason):
            throw DecisionEngineError.unavailable(reason: reason)
        }

        let bounded = DecisionPromptBuilder.boundedCandidates(candidates)
        let resolved = DecisionPromptBuilder.resolvedInstructions(instructions)
        if bounded.isEmpty {
            return []
        }

        var decisions: [CandidateDecision] = []
        decisions.reserveCapacity(bounded.count)
        var failureCount = 0
        var firstFailureDetail: String?

        for candidate in bounded {
            try Task.checkCancellation()
            do {
                let decision = try await evaluate(candidate: candidate, instructions: resolved)
                decisions.append(decision)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as DecisionEngineError {
                if case .unavailable = error {
                    throw error
                }
                if firstFailureDetail == nil {
                    firstFailureDetail = Self.evaluationFailureDetail(for: error)
                }
                failureCount += 1
            } catch {
                if Task.isCancelled {
                    throw CancellationError()
                }
                if firstFailureDetail == nil {
                    firstFailureDetail = Self.evaluationFailureDetail(for: error)
                }
                failureCount += 1
            }
        }

        if decisions.isEmpty, failureCount > 0 {
            let detail = firstFailureDetail ?? "unknown error"
            throw DecisionEngineError.evaluationFailed(
                "Apple Intelligence could not evaluate any candidate posts. (\(detail))"
            )
        }
        return decisions
    }

    private func evaluate(candidate: CandidatePost, instructions: String) async throws -> CandidateDecision {
        if let candidateEvaluator {
            return try await candidateEvaluator(candidate, instructions)
        }

        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            return try await evaluateOnDevice(candidate: candidate, instructions: instructions)
        }
        #endif

        throw DecisionEngineError.unavailable(
            reason: "Apple Intelligence requires iOS 26 or later."
        )
    }

    #if canImport(FoundationModels)
    @available(iOS 26, macOS 26, *)
    private func evaluateOnDevice(
        candidate: CandidatePost,
        instructions: String
    ) async throws -> CandidateDecision {
        try Task.checkCancellation()
        let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
        switch model.availability {
        case .available:
            break
        case .unavailable(let reason):
            throw DecisionEngineError.unavailable(reason: Self.unavailableMessage(for: reason))
        @unknown default:
            throw DecisionEngineError.unavailable(
                reason: "Apple Intelligence is unavailable on this device."
            )
        }

        let session = LanguageModelSession(
            model: model,
            instructions: DecisionPromptBuilder.sessionInstructions
        )
        let prompt = DecisionPromptBuilder.prompt(for: candidate, instructions: instructions)
        let response = try await session.respond(
            to: prompt,
            generating: GeneratedCandidateDecision.self
        )
        let output = response.content
        return CandidateDecision(
            candidate: candidate,
            keep: output.keep,
            summary: DecisionPromptBuilder.trimmedSummary(
                output.summary,
                fallback: candidate.title
            )
        )
    }

    @available(iOS 26, macOS 26, *)
    private static func unavailableMessage(
        for reason: SystemLanguageModel.Availability.UnavailableReason
    ) -> String {
        switch reason {
        case .deviceNotEligible:
            return "This device does not support Apple Intelligence."
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is turned off on this device."
        case .modelNotReady:
            return "Apple Intelligence is still getting ready on this device."
        @unknown default:
            return "Apple Intelligence is unavailable on this device."
        }
    }

    @available(iOS 26, macOS 26, *)
    private static func generationErrorLabel(
        _ error: LanguageModelSession.GenerationError
    ) -> String {
        switch error {
        case .guardrailViolation:
            return "guardrailViolation"
        case .exceededContextWindowSize:
            return "exceededContextWindowSize"
        case .unsupportedLanguageOrLocale:
            return "unsupportedLanguageOrLocale"
        case .assetsUnavailable:
            return "assetsUnavailable"
        case .decodingFailure:
            return "decodingFailure"
        case .concurrentRequests:
            return "concurrentRequests"
        case .rateLimited:
            return "rateLimited"
        case .unsupportedGuide:
            return "unsupportedGuide"
        case .refusal:
            return "refusal"
        @unknown default:
            return boundedErrorDescription(error.localizedDescription)
        }
    }
    #endif

    private static func evaluationFailureDetail(for error: Error) -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            if let generationError = error as? LanguageModelSession.GenerationError {
                return generationErrorLabel(generationError)
            }
        }
        #endif
        return boundedErrorDescription(error.localizedDescription)
    }

    private static func boundedErrorDescription(_ raw: String, limit: Int = 120) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if collapsed.isEmpty {
            return "unknown error"
        }
        if collapsed.count <= limit {
            return collapsed
        }
        return String(collapsed.prefix(limit))
    }
}

#if canImport(FoundationModels)
@available(iOS 26, macOS 26, *)
@Generable
private struct GeneratedCandidateDecision {
    @Guide(description: "True when the candidate matches the user's preferences.")
    var keep: Bool

    @Guide(description: "A 1-2 sentence summary of the candidate post.")
    var summary: String
}
#endif
