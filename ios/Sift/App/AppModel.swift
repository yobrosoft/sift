import Foundation
import Observation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum LoadState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
}

@MainActor
@Observable
final class AppModel {
    var settings: AppSettings
    var posts: [Post] = []
    var nextCursor: String?
    var feedState: LoadState = .idle
    var isLoadingMore = false
    var instructions: InstructionsDocument?
    var instructionsDraft = ""
    var triggerRefreshOnSave = false
    var instructionsState: LoadState = .idle
    var instructionsStatus: String?
    var refreshStatus: String?
    var bannerError: String?
    var isRefreshing = false
    var cooldown = CooldownSnapshot.default
    var now = Date()
    var showSettings = false
    var showInstructions = false
    var safariURL: URL?

    private let settingsStore: SettingsStore
    private let session: URLSession
    private var clockTask: Task<Void, Never>?
    private var settingsGeneration = 0
    private var feedGeneration = 0
    private var cooldownWasActive = false

    init(
        settingsStore: SettingsStore = SettingsStore(
            secrets: KeychainSecretStore(),
            persistence: UserDefaultsSettingsPersistence()
        ),
        session: URLSession = .shared
    ) {
        self.settingsStore = settingsStore
        self.session = session
        self.settings = (try? settingsStore.load()) ?? AppSettings()
        startClock()
    }

    var isConfigured: Bool { settings.isConfigured }

    var remainingCooldownSeconds: Int {
        RefreshCooldown.remainingSeconds(from: cooldown, now: now)
    }

    var isCoolingDown: Bool { remainingCooldownSeconds > 0 }

    var cooldownLabel: String? {
        let remaining = remainingCooldownSeconds
        guard remaining > 0 else { return nil }
        let minutes = remaining / 60
        let seconds = remaining % 60
        if minutes > 0 {
            return String(format: "Refresh in %d:%02d", minutes, seconds)
        }
        return "Refresh in \(seconds)s"
    }

    /// Bottom-bar copy: transient errors stay visible during cooldown, the live
    /// countdown wins over success text, and leftover status is last.
    var bottomBarText: String? {
        bannerError ?? cooldownLabel ?? refreshStatus
    }

    var hasUnsavedInstructionsEdits: Bool {
        instructionsDraft != (instructions?.instructions ?? "")
    }

    func startClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.now = Date()
                self.clearExpiredCooldownStatus()
            }
        }
    }

    func makeClient() throws -> SiftAPIClient {
        let configuration = try SiftAPIConfiguration.parse(
            baseURLString: settings.baseURLString,
            apiKey: settings.apiKey
        )
        return SiftAPIClient(configuration: configuration, session: session)
    }

    func openPost(_ post: Post) {
        guard let url = WebURL.safariURL(from: post.url) else {
            bannerError = "This post does not have a valid web link."
            safariURL = nil
            return
        }
        bannerError = nil
        safariURL = url
    }

    func saveSettings(baseURLString: String, apiKey: String) throws {
        let next = AppSettings(baseURLString: baseURLString, apiKey: apiKey)
        try settingsStore.save(next)
        settings = try settingsStore.load()
        settingsGeneration += 1
        feedGeneration += 1
        posts = []
        nextCursor = nil
        instructions = nil
        instructionsDraft = ""
        cooldown = .default
        cooldownWasActive = false
        refreshStatus = nil
        bannerError = nil
        instructionsStatus = nil
        feedState = .idle
        isLoadingMore = false
        isRefreshing = false
        safariURL = nil
    }

    func bootstrap() async {
        guard isConfigured else {
            feedState = .idle
            return
        }
        async let feed: Void = loadFeed(reset: true)
        async let instructions: Void = loadInstructions()
        _ = await (feed, instructions)
    }

    func loadFeed(reset: Bool) async {
        guard isConfigured else {
            feedState = .idle
            posts = []
            nextCursor = nil
            return
        }

        let session = settingsGeneration
        let feedToken: Int
        if reset {
            feedGeneration += 1
            feedToken = feedGeneration
            feedState = .loading
            isLoadingMore = false
        } else {
            guard nextCursor != nil, !isLoadingMore, feedState != .loading else { return }
            feedToken = feedGeneration
            isLoadingMore = true
        }

        do {
            let client = try makeClient()
            let page = try await client.fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: reset ? nil : nextCursor
            )
            guard session == settingsGeneration, feedToken == feedGeneration else { return }
            if reset {
                posts = page.posts
            } else {
                let existing = Set(posts.map(\.id))
                posts.append(contentsOf: page.posts.filter { !existing.contains($0.id) })
            }
            nextCursor = page.nextCursor
            feedState = .loaded
            bannerError = nil
        } catch {
            guard session == settingsGeneration, feedToken == feedGeneration else { return }
            if reset && posts.isEmpty {
                feedState = .failed(error.localizedDescription)
            } else {
                bannerError = error.localizedDescription
                if reset {
                    feedState = posts.isEmpty ? .failed(error.localizedDescription) : .loaded
                }
            }
        }
        if feedToken == feedGeneration {
            isLoadingMore = false
        }
    }

    func loadMoreIfNeeded(current post: Post) async {
        guard post.id == posts.last?.id else { return }
        await loadFeed(reset: false)
    }

    func loadInstructions() async {
        guard isConfigured else { return }
        let session = settingsGeneration
        instructionsState = .loading
        do {
            let document = try await makeClient().getInstructions()
            guard session == settingsGeneration else { return }
            let preserveDraft = hasUnsavedInstructionsEdits
            instructions = document
            if !preserveDraft {
                instructionsDraft = document.instructions
            }
            applyCooldown(document.cooldown)
            instructionsState = .loaded
        } catch {
            guard session == settingsGeneration else { return }
            instructionsState = .failed(error.localizedDescription)
        }
    }

    func saveInstructions() async {
        guard isConfigured else {
            instructionsStatus = SiftAPIError.notConfigured.localizedDescription
            return
        }
        let session = settingsGeneration
        instructionsState = .loading
        instructionsStatus = nil
        do {
            let saved = try await makeClient().putInstructions(
                PutInstructionsRequest(
                    instructions: instructionsDraft,
                    triggerRefresh: triggerRefreshOnSave
                )
            )
            guard session == settingsGeneration else { return }
            instructions = saved
            instructionsDraft = saved.instructions
            applyCooldown(saved.cooldown)
            instructionsState = .loaded

            if triggerRefreshOnSave {
                if let refresh = saved.refresh {
                    instructionsStatus = refresh.userFacingMessage
                    applyCooldown(refresh.cooldown.merging(saved.cooldown))
                } else {
                    instructionsStatus = "Instructions saved."
                }
            } else {
                instructionsStatus = "Instructions saved."
            }
        } catch {
            guard session == settingsGeneration else { return }
            instructionsState = .failed(error.localizedDescription)
            instructionsStatus = error.localizedDescription
        }
    }

    func requestRefresh() async {
        guard isConfigured else {
            bannerError = SiftAPIError.notConfigured.localizedDescription
            showSettings = true
            return
        }
        if isCoolingDown {
            return
        }

        let session = settingsGeneration
        isRefreshing = true
        refreshStatus = nil
        bannerError = nil
        defer {
            if session == settingsGeneration {
                isRefreshing = false
            }
        }

        do {
            let response = try await makeClient().refresh()
            guard session == settingsGeneration else { return }
            applyCooldown(response.cooldown)
            if cooldownLabel == nil {
                refreshStatus = "Refresh requested."
            }
            await loadFeed(reset: true)
        } catch let error as SiftAPIError {
            guard session == settingsGeneration else { return }
            if case .cooldown(let snapshot, let message) = error {
                applyCooldown(snapshot)
                if cooldownLabel == nil {
                    bannerError = message
                }
            } else {
                bannerError = error.localizedDescription
            }
        } catch {
            guard session == settingsGeneration else { return }
            bannerError = error.localizedDescription
        }
    }

    func applyCooldown(_ snapshot: CooldownSnapshot) {
        var merged = snapshot
        if merged.lastRefreshRequestedAt == nil {
            merged.lastRefreshRequestedAt = cooldown.lastRefreshRequestedAt
        }
        if merged.cooldownSeconds == nil {
            merged.cooldownSeconds = cooldown.cooldownSeconds
        }
        cooldown = RefreshCooldown.anchored(merged, now: Date())
        now = Date()
        clearExpiredCooldownStatus()
    }

    func clearExpiredCooldownStatus() {
        if remainingCooldownSeconds > 0 {
            cooldownWasActive = true
            return
        }
        if let refreshStatus, refreshStatus.hasPrefix("Refresh in ") {
            self.refreshStatus = nil
        } else if cooldownWasActive, refreshStatus == "Refresh requested." {
            self.refreshStatus = nil
        }
        cooldownWasActive = false
    }
}

private extension CooldownSnapshot {
    func merging(_ other: CooldownSnapshot) -> CooldownSnapshot {
        CooldownSnapshot(
            retryAt: retryAt ?? other.retryAt,
            cooldownSeconds: cooldownSeconds ?? other.cooldownSeconds,
            retryAfterSeconds: retryAfterSeconds ?? other.retryAfterSeconds,
            lastRefreshRequestedAt: lastRefreshRequestedAt ?? other.lastRefreshRequestedAt
        )
    }
}
