import Foundation
import SiftCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor
extension AppModel {
    var hasUnsavedInstructionsEdits: Bool {
        instructionsDraft != (instructions?.instructions ?? "")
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
            instructionsState = .loaded
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            instructionsState = .failed(error.localizedDescription)
        }
    }

    func saveOnboardingPreferences() async {
        guard isConfigured else {
            onboardingError = SiftAPIError.notConfigured.localizedDescription
            return
        }
        let trimmed = onboardingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onboardingError = "Tell Sift what you want curated."
            return
        }

        let session = settingsGeneration
        isSavingOnboarding = true
        onboardingError = nil
        defer {
            if session == settingsGeneration {
                isSavingOnboarding = false
            }
        }

        do {
            let saved = try await makeClient().putInstructions(
                PutInstructionsRequest(instructions: trimmed, triggerRefresh: false)
            )
            guard session == settingsGeneration else { return }
            instructions = saved
            instructionsDraft = saved.instructions
            instructionsState = .loaded
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            onboardingError = error.localizedDescription
            return
        }

        let refreshSucceeded = await performRefresh(session: session, reloadFeed: false)
        guard session == settingsGeneration, isSignedIn else { return }
        awaitingFirstCuration = refreshSucceeded
        needsOnboarding = false
        onboardingDraft = ""
        onboardingError = nil
        await loadFeed(reset: true, preserveBannerError: true)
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
            instructionsState = .loaded

            if triggerRefreshOnSave {
                if let refresh = saved.refresh {
                    instructionsStatus = refresh.userFacingMessage
                    if refresh.status == "requested" {
                        beginRefreshLockIfNeeded()
                        let lockToken = refreshLockGeneration
                        refreshStatus = "Refreshing…"
                        if unlockRefreshLockIfNewPostsArrived(in: posts) == false {
                            startRefreshPolling(session: session, lockToken: lockToken)
                        }
                    }
                } else {
                    instructionsStatus = "Instructions saved."
                }
            } else {
                instructionsStatus = "Instructions saved."
            }
        } catch {
            guard session == settingsGeneration else { return }
            if isSessionExpired(error) {
                applySignedOutState(message: SiftAPIError.sessionExpired.localizedDescription)
                return
            }
            instructionsState = .failed(error.localizedDescription)
            instructionsStatus = error.localizedDescription
        }
    }
}
