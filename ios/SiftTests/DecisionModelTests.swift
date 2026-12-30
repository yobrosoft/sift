import Foundation
import XCTest
@testable import SiftCore
#if canImport(SiftAppModel)
@testable import SiftAppModel
#elseif canImport(Sift)
@testable import Sift
#endif

final class DecisionModelTests: XCTestCase {
    func testDefaultDecisionModelModeIsExternal() {
        XCTAssertEqual(DecisionModelMode.default, .external)
        XCTAssertEqual(DecisionModelMode.resolved(from: nil), .external)
        XCTAssertEqual(DecisionModelMode.allCases, [.appleIntelligence, .external])
        XCTAssertEqual(DecisionModelMode.appleIntelligence.title, "Apple Intelligence")
        XCTAssertEqual(DecisionModelMode.appleIntelligence.subtitle, "On-device")
        XCTAssertEqual(DecisionModelMode.external.title, "External Model")
    }

    func testUnknownRawValueFallsBackToExternal() {
        XCTAssertEqual(DecisionModelMode.resolved(from: "not-a-mode"), .external)
        XCTAssertEqual(DecisionModelMode.resolved(from: ""), .external)
        XCTAssertEqual(DecisionModelMode.resolved(from: "  "), .external)
        XCTAssertEqual(DecisionModelMode.resolved(from: "appleIntelligence"), .appleIntelligence)
        XCTAssertEqual(DecisionModelMode.resolved(from: "external"), .external)
    }

    func testDecisionModelModePersistenceRoundTrip() {
        let suite = "sift.decision-model.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertEqual(store.loadDecisionModelMode(), .external)

        store.saveDecisionModelMode(.appleIntelligence)
        XCTAssertEqual(store.loadDecisionModelMode(), .appleIntelligence)
        XCTAssertEqual(defaults.string(forKey: UserDefaultsSettingsPersistence.decisionModelModeKey), "appleIntelligence")

        let reloaded = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertEqual(reloaded.loadDecisionModelMode(), .appleIntelligence)

        store.saveDecisionModelMode(.external)
        XCTAssertEqual(store.loadDecisionModelMode(), .external)
    }

    func testUnknownStoredDecisionModelModeFallsBackToExternal() {
        let suite = "sift.decision-model.unknown.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set("legacy-cloud", forKey: UserDefaultsSettingsPersistence.decisionModelModeKey)
        let store = SettingsStore(persistence: UserDefaultsSettingsPersistence(defaults: defaults), storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        XCTAssertEqual(store.loadDecisionModelMode(), .external)
    }

    func testAvailabilityHelperAlwaysReturnsAStatus() {
        let status = DecisionModelAvailability.current()
        switch status {
        case .available:
            XCTAssertTrue(status.isAvailable)
            XCTAssertNil(status.unavailableReason)
        case .unavailable(let reason):
            XCTAssertFalse(status.isAvailable)
            XCTAssertFalse(reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @MainActor
    func testAppModelPersistsDecisionModelModeThroughSettingsStore() {
        let persistence = InMemorySettingsPersistence()
        let secrets = InMemorySecretStore()
        let store = SettingsStore(secrets: secrets, persistence: persistence, storageDirectory: makeTestSnapshotDirectory(), debounceInterval: 0)
        let model = AppModel(settingsStore: store, secrets: secrets)

        XCTAssertEqual(model.decisionModelMode, .external)
        model.setDecisionModelMode(.appleIntelligence)
        XCTAssertEqual(model.decisionModelMode, .appleIntelligence)
        XCTAssertEqual(store.loadDecisionModelMode(), .appleIntelligence)
        XCTAssertEqual(persistence.decisionModelModeRawValue, "appleIntelligence")

        let reloaded = AppModel(settingsStore: store, secrets: secrets)
        XCTAssertEqual(reloaded.decisionModelMode, .appleIntelligence)
    }
}
