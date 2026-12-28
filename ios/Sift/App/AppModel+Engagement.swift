import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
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

    func dismissPost(_ post: Post) {
        recordEngagement(post, kind: .dismiss)
        dismissedPostIDs.insert(post.id)
        posts.removeAll { $0.id == post.id }
        pendingPosts.removeAll { $0.id == post.id }
        persistEngagement()
    }

    /// Test hook for dwell / playback evaluation without driving SwiftUI timers.
    func recordEngagementForTesting(_ post: Post, kind: EngagementKind) {
        recordEngagement(post, kind: kind)
    }

    var engagementEventsForTesting: [EngagementEvent] { engagementSnapshot.events }

    var expansionLeadsForTesting: [ExpansionLead] { leadLedger.leads }

    private func recordEngagement(_ post: Post, kind: EngagementKind) {
        guard isSignedIn, let userID = feedSourcesUserID else { return }
        let event = EngagementCapture.event(for: post, kind: kind)
        engagementSnapshot.events.append(event)
        engagementSnapshot.events = Array(engagementSnapshot.events.suffix(EngagementLimits.maxEvents))

        if kind == .dismiss {
            muteLeads(from: post)
            persistEngagement()
            let session = settingsGeneration
            let auth = authGeneration
            leadTaskBox.add(Task { [weak self] in
                await self?.muteDiscoveredLeads(
                    from: post,
                    session: session,
                    auth: auth,
                    userID: userID
                )
            })
            return
        }

        persistEngagement()
        guard kind.isPositive else { return }

        let session = settingsGeneration
        let auth = authGeneration
        let weight = kind.weight ?? 0
        leadTaskBox.add(Task { [weak self] in
            await self?.extractAndBufferLeads(
                from: post,
                weight: weight,
                session: session,
                auth: auth,
                userID: userID
            )
        })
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
        var html: String?
        if shouldFetchPageHTML(for: post.url) {
            html = try? await leadFetcher.fetchHTML(from: post.url)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        if Task.isCancelled { return }
        linkYouTubeAliases(fromHTML: html)
        let extracted = LeadExtractor.leads(from: post, html: html, pageURL: post.url, weight: 0)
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

        var html: String?
        if shouldFetchPageHTML(for: post.url) {
            html = try? await leadFetcher.fetchHTML(from: post.url)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }

        if html == nil, let videoID = MediaClassifier.youtubeVideoID(from: post),
           let watchURL = URL(string: "https://www.youtube.com/watch?v=\(videoID)") {
            html = try? await leadFetcher.fetchHTML(from: watchURL)
        }
        guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
        if Task.isCancelled { return }
        linkYouTubeAliases(fromHTML: html)

        let extracted = LeadExtractor.leads(
            from: post,
            html: html,
            pageURL: post.url,
            weight: weight
        )
        var upserted: [ExpansionLead] = []
        for lead in extracted {
            if leadLedger.isDismissed(lead.id) {
                continue
            }
            if let stored = leadLedger.upsert(lead), stored.isActive {
                upserted.append(stored)
            }
        }
        syncLeadsIntoSnapshot()
        persistEngagement()

        await fetchAndEnqueue(
            leads: LeadFetchScheduler.dueLeads(from: leadLedger).filter { due in
                upserted.contains(where: { $0.id == due.id })
            },
            session: session,
            auth: auth,
            userID: userID
        )
    }

    private func linkYouTubeAliases(fromHTML html: String?) {
        guard let html else { return }
        let identity = LeadExtractor.youtubeIdentity(fromHTML: html)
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
        await fetchAndEnqueue(
            leads: LeadFetchScheduler.dueLeads(from: leadLedger),
            session: session,
            auth: auth,
            userID: userID
        )
    }

    private func fetchAndEnqueue(
        leads: [ExpansionLead],
        session: Int,
        auth: Int,
        userID: String
    ) async {
        for lead in leads {
            if Task.isCancelled { return }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard leadLedger.shouldFetch(lead) else { continue }
            if lead.kind == .youtubeChannel,
               let handle = LeadExtractor.normalizedYouTubeChannel(lead.value),
               handle.hasPrefix("@"),
               let channelID = try? await leadFetcher.canonicalYouTubeChannelID(for: handle) {
                leadLedger.linkYouTube(handle: handle, channelID: channelID)
            }
            let fetchedAt = Date()
            leadLedger.markFetched(id: lead.id, at: fetchedAt)
            let canonicalID = leadLedger.canonicalLeadID(for: lead)
            if canonicalID != lead.id {
                leadLedger.markFetched(id: canonicalID, at: fetchedAt)
            }
            persistEngagement()
            let candidates: [CandidatePost]
            do {
                candidates = try await leadFetcher.fetchCandidates(for: lead, limit: 8)
            } catch {
                continue
            }
            guard isCurrentBackgroundSession(settings: session, auth: auth, userID: userID) else { return }
            guard !leadLedger.isDismissed(lead.id) else { continue }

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
            guard !kept.isEmpty else { continue }
            pendingPosts = PendingFeedQueue.enqueue(
                incoming: kept.filter { !dismissedPostIDs.contains($0.id) },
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
        dwellRecordedPostIDs = []
        lightboxRecordedPostIDs = []
        videoRecordedPostIDs = []
        cardAppearElapsed = [:]
        videoPlayStartedElapsed = [:]
    }

    private func persistEngagement() {
        guard let userID = feedSourcesUserID else { return }
        syncLeadsIntoSnapshot()
        engagementSnapshot.dismissedPostIDs = Array(dismissedPostIDs)
        try? settingsStore.saveEngagementSnapshot(engagementSnapshot, forUserID: userID)
    }

    private func syncLeadsIntoSnapshot() {
        engagementSnapshot.leads = leadLedger.leads
        engagementSnapshot.dismissedLeadIDs = Array(leadLedger.dismissedIDs)
        engagementSnapshot.youtubeChannelAliases = leadLedger.youtubeChannelAliases
    }

    func clearEngagement() {
        engagementSnapshot = .empty
        leadLedger = LeadLedger()
        dismissedPostIDs = []
        cardAppearElapsed = [:]
        dwellRecordedPostIDs = []
        lightboxRecordedPostIDs = []
        videoPlayStartedElapsed = [:]
        videoRecordedPostIDs = []
    }
}
