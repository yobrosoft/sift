import Foundation

/// Filter gate that every expansion-lead candidate must pass before `pendingPosts`.
public enum LeadFilterGate: Sendable {
    public static func existingCanonicalKeys(
        visible: [Post],
        localPosts: [Post],
        pendingPosts: [Post]
    ) -> Set<String> {
        Set((visible + localPosts + pendingPosts).map { LocalPostID.canonicalKey(for: $0.url) })
    }

    public static func unseenCandidates(
        _ candidates: [CandidatePost],
        visible: [Post],
        localPosts: [Post],
        pendingPosts: [Post]
    ) -> [CandidatePost] {
        DecisionPromptBuilder.boundedCandidates(
            candidates,
            excludingCanonicalKeys: existingCanonicalKeys(
                visible: visible,
                localPosts: localPosts,
                pendingPosts: pendingPosts
            )
        )
    }

    /// Runs Sift Instructions + relevance filtering, then canonical-URL dedupe.
    /// Dismissed leads never produce candidates.
    public static func curatedPosts(
        from candidates: [CandidatePost],
        lead: ExpansionLead,
        instructions: String,
        visible: [Post],
        localPosts: [Post],
        pendingPosts: [Post],
        engine: any PostDecisionEngine,
        curatedAt: Date = Date()
    ) async throws -> [Post] {
        guard lead.isActive else { return [] }
        let unseen = unseenCandidates(
            candidates,
            visible: visible,
            localPosts: localPosts,
            pendingPosts: pendingPosts
        )
        guard !unseen.isEmpty else { return [] }

        let decisions = try await engine.decide(candidates: unseen, instructions: instructions)
        var mergedKeys = existingCanonicalKeys(
            visible: visible,
            localPosts: localPosts,
            pendingPosts: pendingPosts
        )
        var kept: [Post] = []
        for decision in decisions where decision.keep {
            var post = decision.candidate.curatedPost(summary: decision.summary, curatedAt: curatedAt)
            post.leadID = lead.id
            post.provenanceLabel = LeadProvenance.displayLabel(lead.provenanceLabel, kind: lead.kind)
            let key = LocalPostID.canonicalKey(for: post.url)
            if mergedKeys.contains(key) {
                continue
            }
            mergedKeys.insert(key)
            kept.append(post)
        }
        return kept
    }

    /// Applies the gate and enqueues survivors into the pending buffer.
    public static func enqueueFiltered(
        candidates: [CandidatePost],
        lead: ExpansionLead,
        instructions: String,
        visible: [Post],
        localPosts: [Post],
        pendingPosts: [Post],
        engine: any PostDecisionEngine,
        curatedAt: Date = Date()
    ) async throws -> [Post] {
        let kept = try await curatedPosts(
            from: candidates,
            lead: lead,
            instructions: instructions,
            visible: visible,
            localPosts: localPosts,
            pendingPosts: pendingPosts,
            engine: engine,
            curatedAt: curatedAt
        )
        return PendingFeedQueue.enqueue(
            incoming: kept,
            visible: visible,
            existingPending: pendingPosts
        )
    }
}
