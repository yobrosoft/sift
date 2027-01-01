import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    /// Maximum kept posts merged from any single expansion-lead fetch pass.
    static let maxKeptPostsPerLeadFetch = 3

    func openPost(_ post: Post) {
        guard let url = WebURL.safariURL(from: post.url) else {
            bannerError = "This post does not have a valid web link."
            safariURL = nil
            return
        }
        bannerError = nil
        safariURL = url
        recordEngagement(post, kind: .openedLink)
    }

    func cardDidAppear(_ post: Post) {
        cardAppearElapsed[post.id] = refreshClock.monotonicElapsed
    }

    func cardDidDisappear(_ post: Post) {
        guard let started = cardAppearElapsed.removeValue(forKey: post.id) else { return }
        let duration = refreshClock.monotonicElapsed - started
        guard let kind = EngagementCapture.dwellKind(visibleDuration: duration) else { return }
        guard dwellRecordedPostIDs.insert(post.id).inserted else { return }
        recordEngagement(post, kind: kind)
    }

    func lightboxDidOpen(_ post: Post) {
        guard lightboxRecordedPostIDs.insert(post.id).inserted else { return }
        recordEngagement(post, kind: .lightboxZoom)
    }

    func videoPlaybackStarted(_ post: Post) {
        videoPlayStartedElapsed[post.id] = refreshClock.monotonicElapsed
    }

    func videoPlaybackStopped(_ post: Post) {
        guard let started = videoPlayStartedElapsed.removeValue(forKey: post.id) else { return }
        let duration = refreshClock.monotonicElapsed - started
        recordWatchedVideoIfNeeded(post, duration: duration)
    }

    func videoPlaybackReachedThreshold(_ post: Post) {
        guard let started = videoPlayStartedElapsed[post.id] else { return }
        let duration = refreshClock.monotonicElapsed - started
        recordWatchedVideoIfNeeded(post, duration: duration)
    }

    private func recordWatchedVideoIfNeeded(_ post: Post, duration: TimeInterval) {
        guard EngagementCapture.videoKind(playDuration: duration) != nil else { return }
        guard videoRecordedPostIDs.insert(post.id).inserted else { return }
        recordEngagement(post, kind: .watchedVideo)
    }

    func boostPost(_ post: Post) {
        recordEngagement(post, kind: .boost)
    }

    func moreLikeThis(_ post: Post) {
        recordEngagement(post, kind: .boost)
        if let leadID = post.leadID {
            leadLedger.reengage(id: leadID, boost: 1.0)
            persistEngagement()
        }
    }

    func dismissPost(_ post: Post) {
        recordEngagement(post, kind: .dismiss)
        rememberDismissed(post)
        removeDismissedPostsFromFeed()
        persistEngagement()
    }

    /// Shared dismissal check: canonical URL when `CanonicalURL.key` succeeds, plus `post.id` fallback.
    func isPostDismissed(_ post: Post) -> Bool {
        if dismissedPostIDs.contains(post.id) {
            return true
        }
        guard let key = dismissalCanonicalKey(for: post) else { return false }
        return dismissedCanonicalURLs.contains(key)
    }

    func dismissalCanonicalKey(for post: Post) -> String? {
        if let cached = dismissalCanonicalKeyCache[post.id], cached.url == post.url {
            return cached.key
        }
        return Self.dismissalCanonicalKey(for: post.url)
    }

    /// Rebuilds the per-post canonical-key cache from the posts currently held in memory.
    func refreshDismissalCanonicalKeyCache() {
        var next: [String: CachedDismissalCanonicalKey] = [:]
        next.reserveCapacity(posts.count + pendingPosts.count + localPosts.count)
        for post in posts {
            next[post.id] = CachedDismissalCanonicalKey(
                url: post.url,
                key: Self.dismissalCanonicalKey(for: post.url)
            )
        }
        for post in pendingPosts where next[post.id] == nil {
            next[post.id] = CachedDismissalCanonicalKey(
                url: post.url,
                key: Self.dismissalCanonicalKey(for: post.url)
            )
        }
        for post in localPosts where next[post.id] == nil {
            next[post.id] = CachedDismissalCanonicalKey(
                url: post.url,
                key: Self.dismissalCanonicalKey(for: post.url)
            )
        }
        dismissalCanonicalKeyCache = next
    }

    var cachedDismissalCanonicalKeyCountForTesting: Int {
        dismissalCanonicalKeyCache.count
    }

    func excludingDismissedPosts(_ posts: [Post]) -> [Post] {
        posts.filter { !isPostDismissed($0) }
    }

    static func dismissalCanonicalKey(for url: URL) -> String? {
        guard let key = CanonicalURL.key(for: url) else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func dismissLead(for post: Post) {
        if let leadID = post.leadID {
            leadLedger.dismiss(id: leadID)
            purgePosts(sharingLeadID: leadID)
        }
        dismissPost(post)
    }

    private func purgePosts(sharingLeadID leadID: String) {
        let siblings = (posts + pendingPosts + localPosts).filter { $0.leadID == leadID }
        for sibling in siblings {
            rememberDismissed(sibling)
        }
        posts.removeAll { $0.leadID == leadID || isPostDismissed($0) }
        pendingPosts.removeAll { $0.leadID == leadID || isPostDismissed($0) }
        let localBefore = localPosts.count
        localPosts.removeAll { $0.leadID == leadID || isPostDismissed($0) }
        if localPosts.count != localBefore {
            persistLocalPosts()
        }
    }

    func setSchedulerPreset(_ preset: SchedulerPreset) {
        schedulerPreset = preset
        engagementSnapshot.schedulerPreset = preset
        persistEngagement()
    }

    /// Test hook for dwell / playback evaluation without driving SwiftUI timers.
    func recordEngagementForTesting(_ post: Post, kind: EngagementKind) {
        recordEngagement(post, kind: kind)
    }

    var engagementEventsForTesting: [EngagementEvent] { engagementSnapshot.events }

    var expansionLeadsForTesting: [ExpansionLead] { leadLedger.leads }

    var pageLeadCacheCountForTesting: Int { pageLeadFetchCoordinator.cacheCount }

    private func recordEngagement(_ post: Post, kind: EngagementKind) {
        guard isSignedIn, let userID = feedSourcesUserID else { return }
        let event = EngagementCapture.event(for: post, kind: kind)
        engagementSnapshot.events.append(event)
        engagementSnapshot.events = Array(engagementSnapshot.events.suffix(EngagementLimits.maxEvents))

        if kind == .dismiss {
            muteLeads(from: post)
        try? settingsStore.applySourceEngagement(
            matching: post,
            positive: false,
            at: Date(),
            forUserID: userID,
            youtubeAliases: youtubeAliasMap()
        )
            feedSources = settingsStore.feedSources(forUserID: userID)
            let session = settingsGeneration
            let auth = authGeneration
            leadTaskBox.add { [weak self] in
                await self?.muteDiscoveredLeads(
                    from: post,
                    session: session,
                    auth: auth,
                    userID: userID
                )
            }
            return
        }

        persistEngagement()
        try? settingsStore.applySourceEngagement(
            matching: post,
            positive: kind.isPositive,
            at: Date(),
            forUserID: userID,
            youtubeAliases: youtubeAliasMap()
        )
        feedSources = settingsStore.feedSources(forUserID: userID)
        guard kind.isPositive else { return }

        let session = settingsGeneration
        let auth = authGeneration
        let weight = kind.weight ?? 0
        leadTaskBox.add { [weak self] in
            await self?.extractAndBufferLeads(
                from: post,
                weight: weight,
                session: session,
                auth: auth,
                userID: userID
            )
        }
    }

    private func muteLeads(from post: Post) {
        leadLedger.dismissLeads(provenancePostID: post.id)
        let extracted = LeadExtractor.leads(from: post, weight: 0)
        if extracted.isEmpty {
            // Still mute a synthetic lead keyed by the post URL so rediscovery of
            // the same target cannot revive it after a dismiss.
            if let repo = LeadExtractor.githubRepo(from: post.url) {
                leadLedger.dismiss(id: LeadExtractor.githubLeadID(ownerRepo: repo))
            } else if let channel = LeadExtractor.youtubeChannel(from: post.url) {
                if let id = LeadExtractor.youtubeLeadID(channel: channel) {
                    leadLedger.dismiss(id: id)
                }
            }
        }
        for lead in extracted {
            leadLedger.dismiss(id: lead.id, seed: lead)
        }
        syncLeadsIntoSnapshot()
    }

    private func muteDiscoveredLeads(
        from post: Post,
        session: Int,
        auth: Int,
        userID: String
    ) async {
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        let pageLeads = await loadPageLeads(for: post)
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        if Task.isCancelled { return }
        linkYouTubeAliases(pageLeads)
        let extracted = extractedLeads(from: post, pageLeads: pageLeads, weight: 0)
        for lead in extracted {
            leadLedger.dismiss(id: lead.id, seed: lead)
        }
        persistEngagement()
    }

    private func extractAndBufferLeads(
        from post: Post,
        weight: Double,
        session: Int,
        auth: Int,
        userID: String
    ) async {
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        guard !dismissedPostIDs.contains(post.id), !isPostDismissed(post) else { return }

        var pageLeads = await loadPageLeads(for: post)
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        guard !dismissedPostIDs.contains(post.id), !isPostDismissed(post) else { return }

        if pageLeads == nil, let videoID = MediaClassifier.youtubeVideoID(from: post),
           let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)") {
            pageLeads = await loadPageLeads(from: watchURL)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        guard !dismissedPostIDs.contains(post.id), !isPostDismissed(post) else { return }
        if Task.isCancelled { return }
        linkYouTubeAliases(pageLeads)

        let extracted = extractedLeads(from: post, pageLeads: pageLeads, weight: weight)
        let knownIDs = Set(leadLedger.leads.map(\.id))
        var upserted: [ExpansionLead] = []
        for lead in extracted {
            // Automated rediscovery must never revive a hard-muted lead.
            if leadLedger.isDismissed(lead.id) || leadLedger.isDismissed(leadLedger.canonicalLeadID(for: lead)) {
                continue
            }
            if let stored = leadLedger.upsert(lead), stored.isActive {
                upserted.append(stored)
            }
        }
        leadLedger.markDormantLeads()
        promoteEligibleLeads(userID: userID, preferring: upserted)
        syncLeadsIntoSnapshot()
        persistEngagement()

        await fetchAndEnqueue(
            leads: trickleLeads(upserted: upserted, knownIDs: knownIDs),
            session: session,
            auth: auth,
            userID: userID
        )
    }

    private func loadPageLeads(for post: Post) async -> CachedPageLeads? {
        guard shouldFetchPageHTML(for: post.url) || shouldResolveYouTubeHandlePage(for: post.url) else {
            return nil
        }
        return await loadPageLeads(from: post.url)
    }

    private func shouldResolveYouTubeHandlePage(for url: URL) -> Bool {
        guard let channel = LeadExtractor.youtubeChannel(from: url) else { return false }
        return channel.hasPrefix("@")
    }

    private func loadPageLeads(from url: URL) async -> CachedPageLeads? {
        if let cached = cachedYouTubeHandlePageLeads(for: url) {
            return cached
        }
        let fetcher = leadFetcher
        let pageLeads = try? await pageLeadFetchCoordinator.pageLeads(for: url) { pageURL in
            try await fetcher.fetchHTML(from: pageURL)
        }
        persistResolvedYouTubeHandle(from: pageLeads, pageURL: url)
        return pageLeads
    }

    private func cachedYouTubeHandlePageLeads(for url: URL) -> CachedPageLeads? {
        let identity = leadFetcher.cachedYouTubeIdentity(for: url)
            ?? cachedYouTubeIdentityFromStore(for: url)
        guard let identity, let channelID = identity.channelID else { return nil }
        guard let handle = identity.handle ?? LeadExtractor.youtubeChannel(from: url),
              handle.hasPrefix("@")
        else {
            return nil
        }
        return CachedPageLeads(
            youtubeChannel: channelID,
            youtubeHandle: handle,
            youtubeChannelID: channelID
        )
    }

    private func cachedYouTubeIdentityFromStore(for url: URL) -> YouTubeChannelIdentity? {
        guard let handle = LeadExtractor.youtubeChannel(from: url), handle.hasPrefix("@"),
              let channelID = youtubeHandleChannelIDStore.channelID(forHandle: handle)
        else {
            return nil
        }
        return YouTubeChannelIdentity(handle: handle, channelID: channelID)
    }

    private func persistResolvedYouTubeHandle(from pageLeads: CachedPageLeads?, pageURL: URL) {
        guard let pageLeads, let channelID = pageLeads.youtubeChannelID else { return }
        let handle = pageLeads.youtubeHandle
            ?? LeadExtractor.youtubeChannel(from: pageURL).flatMap { $0.hasPrefix("@") ? $0 : nil }
        guard let handle else { return }
        youtubeHandleChannelIDStore.store(channelID: channelID, forHandle: handle)
    }

    private func extractedLeads(
        from post: Post,
        pageLeads: CachedPageLeads?,
        weight: Double
    ) -> [ExpansionLead] {
        guard let pageLeads else {
            return LeadExtractor.leads(from: post, weight: weight)
        }
        return LeadExtractor.leads(
            from: post,
            discoveredFeedURL: pageLeads.discoveredFeedURL,
            youtubeChannelFromPage: pageLeads.youtubeChannel,
            weight: weight
        )
    }

    private func linkYouTubeAliases(_ pageLeads: CachedPageLeads?) {
        guard let pageLeads else { return }
        linkYouTubeAliases(pageLeads.youtubeIdentity)
    }

    private func linkYouTubeAliases(_ identity: YouTubeChannelIdentity) {
        if let handle = identity.handle, let channelID = identity.channelID {
            leadLedger.linkYouTube(handle: handle, channelID: channelID)
        }
    }

    private func shouldFetchPageHTML(for url: URL) -> Bool {
        guard WebURL.httpURL(from: url) != nil else { return false }
        if LeadExtractor.githubRepo(from: url) != nil { return false }
        if MediaClassifier.youtubeVideoID(from: url) != nil { return true }
        if LeadExtractor.youtubeChannel(from: url) != nil { return false }
        return true
    }

    func bufferExpansionLeadPostsInBackground(session: Int, auth: Int, userID: String?) async {
        guard let userID, isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        leadLedger.markDormantLeads()
        await fetchAndEnqueue(
            leads: scheduledLeads(),
            session: session,
            auth: auth,
            userID: userID
        )
    }

    private func scheduledLeads(now: Date = Date()) -> [ExpansionLead] {
        LeadFetchScheduler.dueLeads(
            from: leadLedger,
            now: now,
            preset: schedulerPreset,
            coreIDs: feedSources.filter(\.isSchedulable).map(\.id.uuidString)
        )
    }

    /// Newly created due leads jump the queue so they are not stuck behind older leads.
    private func trickleLeads(
        upserted: [ExpansionLead],
        knownIDs: Set<String>,
        now: Date = Date()
    ) -> [ExpansionLead] {
        let cap = EngagementLimits.maxLeadsPerFetchCycle
        guard cap > 0 else { return [] }

        var selected: [ExpansionLead] = []
        var seen = Set<String>()
        for lead in upserted {
            guard selected.count < cap else { break }
            let canonicalID = leadLedger.canonicalLeadID(for: lead)
            guard !knownIDs.contains(lead.id), !knownIDs.contains(canonicalID) else { continue }
            guard lead.kind.isFetchable else { continue }
            guard leadLedger.shouldFetch(lead, now: now), lead.isSchedulable(now: now) else { continue }
            guard seen.insert(canonicalID).inserted else { continue }
            selected.append(lead)
        }

        if selected.count < cap {
            for due in scheduledLeads(now: now) {
                guard selected.count < cap else { break }
                guard upserted.contains(where: { $0.id == due.id || leadLedger.canonicalLeadID(for: $0) == due.id }) else {
                    continue
                }
                let canonicalID = leadLedger.canonicalLeadID(for: due)
                guard seen.insert(canonicalID).inserted else { continue }
                selected.append(due)
            }
        }
        return selected
    }

    private func promoteEligibleLeads(userID: String, preferring upserted: [ExpansionLead]) {
        let activeSources = feedSources.filter { !$0.isArchived }
        let generatedCount = activeSources.filter(\.isGenerated).count
        guard LeadSourcePromotion.canPromote(
            currentSourceCount: activeSources.count,
            generatedSourceCount: generatedCount
        ) else { return }
        let generatedXCount = LeadSourcePromotion.generatedXSourceCount(in: feedSources)
        let maxGeneratedXSources = settingsStore.maxGeneratedXSources(forUserID: userID)

        let aliases = youtubeAliasMap()
        let preferredIDs = Set(
            upserted.flatMap { [$0.id, leadLedger.canonicalLeadID(for: $0)] }
        )
        let candidates = Array(leadLedger.activeLeads.prefix(EngagementLimits.maxLeads))
            .sorted { lhs, rhs in
                let leftPreferred = preferredIDs.contains(lhs.id) || preferredIDs.contains(leadLedger.canonicalLeadID(for: lhs))
                let rightPreferred = preferredIDs.contains(rhs.id) || preferredIDs.contains(leadLedger.canonicalLeadID(for: rhs))
                if leftPreferred != rightPreferred { return leftPreferred }
                return lhs.id < rhs.id
            }

        var promoted = 0
        for lead in candidates {
            guard promoted < LeadSourcePromotion.maxPromotionsPerPass else { break }
            guard LeadSourcePromotion.shouldPromote(lead) else { continue }
            guard !leadLedger.isDismissed(lead.id),
                  !leadLedger.isDismissed(leadLedger.canonicalLeadID(for: lead))
            else { continue }
            guard !LeadSourcePromotion.isAlreadySaved(lead, in: feedSources, youtubeAliases: aliases) else { continue }
            guard let draft = LeadSourcePromotion.feedSourceDraft(from: lead, youtubeAliases: aliases) else { continue }
            if draft.kind == .x, generatedXCount >= maxGeneratedXSources {
                continue
            }
            do {
                _ = try settingsStore.addSource(
                    kind: draft.kind,
                    identifier: draft.identifier,
                    forUserID: userID,
                    origin: .generated
                )
                feedSources = settingsStore.feedSources(forUserID: userID)
                if draft.kind == .x {
                    refreshXSourceNoticeForCurrentConfiguration()
                }
                promoted += 1
            } catch {
                continue
            }
        }
    }

    /// Manual removal of any saved source hard-mutes the matching lead so it is not auto-added again.
    func recordSourceRemoval(_ source: FeedSource) {
        let aliases = youtubeAliasMap()
        if let leadID = LeadSourcePromotion.leadID(for: source) {
            leadLedger.dismiss(id: leadID)
        }
        if source.kind == .youtube,
           let handle = LeadExtractor.normalizedYouTubeChannel(source.identifier),
           handle.hasPrefix("@"),
           let channelID = aliases[handle] ?? youtubeHandleChannelIDStore.channelID(forHandle: handle),
           let channelLeadID = LeadExtractor.youtubeLeadID(channel: channelID) {
            leadLedger.dismiss(id: channelLeadID)
        }
        let matching = leadLedger.leads.filter {
            LeadSourcePromotion.matches(source, lead: $0, youtubeAliases: aliases)
        }
        for lead in matching.prefix(EngagementLimits.maxLeads) {
            leadLedger.dismiss(id: lead.id, seed: lead)
        }
        persistEngagement()
    }

    /// Explicit Settings re-add clears a previous source-removal mute.
    func reviveLeadForManualSource(_ source: FeedSource) {
        let aliases = youtubeAliasMap()
        guard let leadID = LeadSourcePromotion.leadID(for: source) else { return }
        let matchingDismissed = leadLedger.leads.contains {
            LeadSourcePromotion.matches(source, lead: $0, youtubeAliases: aliases) && leadLedger.isDismissed($0.id)
        }
        guard leadLedger.isDismissed(leadID) || matchingDismissed else { return }
        let seed = ExpansionLead(
            id: leadID,
            kind: source.kind == .x ? .xAuthor : .youtubeChannel,
            value: source.kind == .x
                ? (LeadExtractor.normalizedXHandle(source.identifier) ?? source.identifier)
                : (LeadExtractor.normalizedYouTubeChannel(source.identifier) ?? source.identifier),
            provenancePostID: "",
            provenanceLabel: "Manually re-added",
            weight: 0.70,
            lastEngagedAt: Date()
        )
        leadLedger.revive(seed)
        if source.kind == .youtube {
            for lead in leadLedger.leads where LeadSourcePromotion.matches(source, lead: lead, youtubeAliases: aliases) {
                leadLedger.revive(lead)
            }
        }
        persistEngagement()
    }

    func youtubeAliasMap() -> [String: String] {
        var aliases = leadLedger.youtubeChannelAliases
        for source in feedSources where source.kind == .youtube {
            guard let handle = LeadExtractor.normalizedYouTubeChannel(source.identifier),
                  handle.hasPrefix("@"),
                  let channelID = youtubeHandleChannelIDStore.channelID(forHandle: handle)
            else { continue }
            aliases[handle] = channelID
        }
        for (handle, channelID) in leadLedger.youtubeChannelAliases {
            aliases[handle] = channelID
        }
        return aliases
    }

    func isDuplicateSource(kind: SourceKind, identifier: String) -> Bool {
        let aliases = youtubeAliasMap()
        let probe = FeedSource(kind: kind, identifier: identifier)
        return feedSources.contains { existing in
            guard existing.kind == kind, !existing.isArchived else { return false }
            if FeedSource.normalizedIdentifier(for: existing.identifier)
                == FeedSource.normalizedIdentifier(for: identifier) {
                return true
            }
            guard kind == .youtube else { return false }
            return !LeadSourcePromotion.youtubeAliasKeys(for: existing.identifier, aliases: aliases)
                .isDisjoint(with: LeadSourcePromotion.youtubeAliasKeys(for: probe.identifier, aliases: aliases))
        }
    }

    private func fetchAndEnqueue(
        leads: [ExpansionLead],
        session: Int,
        auth: Int,
        userID: String
    ) async {
        for lead in leads {
            if Task.isCancelled { return }
            let resetToken = feedResetGeneration
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard resetToken == feedResetGeneration, isSignedIn else { return }
            guard leadLedger.shouldFetch(lead) else { continue }
            if lead.kind == .youtubeChannel,
               let handle = LeadExtractor.normalizedYouTubeChannel(lead.value),
               handle.hasPrefix("@"),
               let handleURL = URL(string: "https://www.youtube.com/\(handle)"),
               let pageLeads = await loadPageLeads(from: handleURL) {
                guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
                if Task.isCancelled { return }
                let identity = pageLeads.youtubeIdentity
                if let channelID = identity.channelID {
                    leadLedger.linkYouTube(handle: identity.handle ?? handle, channelID: channelID)
                }
            }
            let fetchedAt = Date()
            leadLedger.markFetched(id: lead.id, at: fetchedAt)
            let canonicalID = leadLedger.canonicalLeadID(for: lead)
            if canonicalID != lead.id {
                leadLedger.markFetched(id: canonicalID, at: fetchedAt)
            }
            persistEngagement()
            let leadFetch: ExpansionLeadFetchResult
            do {
                let currentLead = leadLedger.lead(id: lead.id) ?? lead
                leadFetch = try await leadFetcher.fetchLead(for: currentLead, limit: 8)
            } catch {
                continue
            }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard resetToken == feedResetGeneration, isSignedIn else { return }
            guard !leadLedger.isDismissed(lead.id) else { continue }
            let candidates = leadFetch.candidates
            if leadFetch.notModified { continue }

            let kept: [Post]
            do {
                kept = try await LeadFilterGate.curatedPosts(
                    from: candidates,
                    lead: lead,
                    instructions: currentCurationInstructions(),
                    visible: posts,
                    localPosts: localPosts,
                    pendingPosts: pendingPosts,
                    engine: leadRelevanceFilter
                )
            } catch {
                continue
            }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard resetToken == feedResetGeneration, isSignedIn else { return }
            guard !leadLedger.isDismissed(lead.id) else { continue }
            // Persist validators only after curation, and only when this pass kept
            // every survivor. Truncating to `maxKeptPostsPerLeadFetch` must leave
            // the feed eligible for a later unconditional fetch of the overflow.
            if kept.count <= Self.maxKeptPostsPerLeadFetch,
               lead.kind == .rssFeed || lead.kind == .youtubeChannel {
                leadLedger.applyHTTPValidators(id: lead.id, validators: leadFetch.validators)
                let canonicalID = leadLedger.canonicalLeadID(for: lead)
                if canonicalID != lead.id {
                    leadLedger.applyHTTPValidators(id: canonicalID, validators: leadFetch.validators)
                }
                persistEngagement()
            }
            guard !kept.isEmpty else { continue }
            let incoming = kept.filter { post in
                !isPostDismissed(post)
                    && post.leadID.map { !leadLedger.isDismissed($0) } ?? true
            }
            let capped = Array(incoming.prefix(Self.maxKeptPostsPerLeadFetch))
            guard !capped.isEmpty else { continue }
            pendingPosts = PendingFeedQueue.enqueue(
                incoming: capped,
                visible: posts,
                existingPending: pendingPosts
            )
        }
    }

    func loadEngagement(forUserID userID: String) {
        engagementSnapshot = settingsStore.engagementSnapshot(forUserID: userID)
        leadLedger = LeadLedger(
            leads: engagementSnapshot.leads,
            dismissedIDs: Set(engagementSnapshot.dismissedLeadIDs),
            youtubeChannelAliases: engagementSnapshot.youtubeChannelAliases
        )
        dismissedPostIDs = Set(engagementSnapshot.dismissedPostIDs)
        dismissedCanonicalURLOrder = engagementSnapshot.dismissedCanonicalURLs
        dismissedCanonicalURLs = Set(dismissedCanonicalURLOrder)
        schedulerPreset = engagementSnapshot.schedulerPreset
        dwellRecordedPostIDs = []
        lightboxRecordedPostIDs = []
        videoRecordedPostIDs = []
        cardAppearElapsed = [:]
        videoPlayStartedElapsed = [:]
        dropDismissedLocalPostsIfNeeded()
    }

    func flushPendingPersistence() {
        settingsStore.flushPendingWrites()
    }

    private func persistEngagement() {
        guard let userID = feedSourcesUserID else { return }
        syncLeadsIntoSnapshot()
        engagementSnapshot.dismissedPostIDs = Array(dismissedPostIDs)
        engagementSnapshot.dismissedCanonicalURLs = dismissedCanonicalURLOrder
        engagementSnapshot.schedulerPreset = schedulerPreset
        try? settingsStore.saveEngagementSnapshot(engagementSnapshot, forUserID: userID)
    }

    private func rememberDismissed(_ post: Post) {
        rememberDismissedPost(post.id)
        rememberDismissedCanonicalURL(for: post.url)
    }

    private func rememberDismissedPost(_ postID: String) {
        let trimmed = postID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        dismissedPostIDs.insert(trimmed)
        if dismissedPostIDs.count > EngagementLimits.maxDismissedPosts {
            let overflow = dismissedPostIDs.count - EngagementLimits.maxDismissedPosts
            for id in dismissedPostIDs.sorted().prefix(overflow) {
                dismissedPostIDs.remove(id)
            }
        }
    }

    private func rememberDismissedCanonicalURL(for url: URL) {
        guard let key = Self.dismissalCanonicalKey(for: url) else { return }
        if dismissedCanonicalURLs.insert(key).inserted {
            dismissedCanonicalURLOrder.append(key)
        }
        while dismissedCanonicalURLOrder.count > EngagementLimits.maxDismissedCanonicalURLs {
            let oldest = dismissedCanonicalURLOrder.removeFirst()
            dismissedCanonicalURLs.remove(oldest)
        }
    }

    private func removeDismissedPostsFromFeed() {
        posts.removeAll { isPostDismissed($0) }
        pendingPosts.removeAll { isPostDismissed($0) }
        dropDismissedLocalPostsIfNeeded()
    }

    private func dropDismissedLocalPostsIfNeeded() {
        let before = localPosts.count
        localPosts.removeAll { isPostDismissed($0) }
        if localPosts.count != before {
            persistLocalPosts()
        }
    }

    private func syncLeadsIntoSnapshot() {
        engagementSnapshot.leads = leadLedger.leads
        engagementSnapshot.dismissedLeadIDs = Array(leadLedger.dismissedIDs)
        engagementSnapshot.youtubeChannelAliases = leadLedger.youtubeChannelAliases
        engagementSnapshot.schedulerPreset = schedulerPreset
    }

    func clearEngagement() {
        engagementSnapshot = .empty
        leadLedger = LeadLedger()
        dismissedPostIDs = []
        dismissedCanonicalURLs = []
        dismissedCanonicalURLOrder = []
        schedulerPreset = .default
        cardAppearElapsed = [:]
        dwellRecordedPostIDs = []
        lightboxRecordedPostIDs = []
        videoPlayStartedElapsed = [:]
        videoRecordedPostIDs = []
    }
}
