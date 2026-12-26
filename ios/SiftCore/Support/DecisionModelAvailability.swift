import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum DecisionModelAvailability: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }

    /// Reports whether Apple Intelligence can be used on this OS and device.
    /// Compiles on iOS 17+ and Xcode 16 by guarding FoundationModels behind `canImport`.
    public static func current() -> DecisionModelAvailability {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            return currentOnSupportedOS()
        }
        #endif
        return .unavailable(reason: "Apple Intelligence requires iOS 26 or later.")
    }

    #if canImport(FoundationModels)
    @available(iOS 26, macOS 26, *)
    private static func currentOnSupportedOS() -> DecisionModelAvailability {
        switch SystemLanguageModel.default.availability {
        case .available:
            return .available
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible:
                return .unavailable(reason: "This device does not support Apple Intelligence.")
            case .appleIntelligenceNotEnabled:
                return .unavailable(reason: "Apple Intelligence is turned off on this device.")
            case .modelNotReady:
                return .unavailable(reason: "Apple Intelligence is still getting ready on this device.")
            @unknown default:
                return .unavailable(reason: "Apple Intelligence is unavailable on this device.")
            }
        @unknown default:
            return .unavailable(reason: "Apple Intelligence is unavailable on this device.")
        }
    }
    #endif
}
