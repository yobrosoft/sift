import Foundation
import Observation
import SiftCore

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
    var isRefreshing = false
    var cooldown = CooldownSnapshot.default
    var now = Date()
    var showSettings = false
    var showInstructions = false
    var safariURL: URL?

    private let settingsStore: SettingsStore
    private let session: URLSession
    private var clockTask: Task<Void, Never>?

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

    func startClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.now = Date()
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

    func saveSettings(baseURLString: String, apiKey: String) throws {
        let next = AppSettings(baseURLString: baseURLString, apiKey: apiKey)
        try settingsStore.save(next)
        settings = try settingsStore.load()
        posts = []
        nextCursor = nil
        instructions = nil
        cooldown = .default
        refreshStatus = nil
        instructionsStatus = nil
        feedState = .idle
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

        if reset {
            feedState = .loading
        } else {
            guard nextCursor != nil, !isLoadingMore else { return }
            isLoadingMore = true
        }

        do {
            let client = try makeClient()
            let page = try await client.fetchFeed(
                limit: SiftAPIClient.defaultFeedLimit,
                cursor: reset ? nil : nextCursor
            )
            if reset {
                posts = page.posts
            } else {
                let existing = Set(posts.map(\.id))
                posts.append(contentsOf: page.posts.filter { !existing.contains($0.id) })
            }
            nextCursor = page.nextCursor
            feedState = .loaded
        } catch {
            if reset && posts.isEmpty {
                feedState = .failed(error.localizedDescription)
            } else {
                refreshStatus = error.localizedDescription
                if reset {
                    feedState = posts.isEmpty ? .failed(error.localizedDescription) : .loaded
                }
            }
        }
        isLoadingMore = false
    }

    func loadMoreIfNeeded(current post: Post) async {
        guard post.id == posts.last?.id else { return }
        await loadFeed(reset: false)
    }

    func loadInstructions() async {
        guard isConfigured else { return }
        instructionsState = .loading
        do {
            let document = try await makeClient().getInstructions()
            instructions = document
            instructionsDraft = document.instructions
            applyCooldown(document.cooldown)
            instructionsState = .loaded
        } catch {
            instructionsState = .failed(error.localizedDescription)
        }
    }

    func saveInstructions() async {
        guard isConfigured else {
            instructionsStatus = SiftAPIError.notConfigured.localizedDescription
            return
        }
        instructionsState = .loading
        instructionsStatus = nil
        do {
            let saved = try await makeClient().putInstructions(
                PutInstructionsRequest(
                    instructions: instructionsDraft,
                    triggerRefresh: triggerRefreshOnSave
                )
            )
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
            instructionsState = .failed(error.localizedDescription)
            instructionsStatus = error.localizedDescription
        }
    }

    func requestRefresh() async {
        guard isConfigured else {
            refreshStatus = SiftAPIError.notConfigured.localizedDescription
            showSettings = true
            return
        }
        if isCoolingDown {
            refreshStatus = cooldownLabel
            return
        }

        isRefreshing = true
        refreshStatus = nil
        defer { isRefreshing = false }

        do {
            let response = try await makeClient().refresh()
            applyCooldown(response.cooldown)
            refreshStatus = "Refresh requested."
            await loadFeed(reset: true)
        } catch let error as SiftAPIError {
            if case .cooldown(let snapshot, let message) = error {
                applyCooldown(snapshot)
                refreshStatus = cooldownLabel ?? message
            } else {
                refreshStatus = error.localizedDescription
            }
        } catch {
            refreshStatus = error.localizedDescription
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
        cooldown = merged
        now = Date()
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
