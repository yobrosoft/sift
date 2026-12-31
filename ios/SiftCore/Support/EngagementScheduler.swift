import Foundation

/// Integer engagement math matching `formal/engagement/Engagement/Model.lean`.
/// Weights are micro-units in `[0, W_MAX]` with `W_MAX = 1_000_000` (= 1.0).
/// Time is integer nanoseconds. No floating-point operations appear in decay
/// or budget allocation.
public enum EngagementMath: Sendable {
    public static let weightMax: UInt64 = 1_000_000
    public static let defaultHalfLifeNs: UInt64 = 3 * 24 * 60 * 60 * 1_000_000_000
    public static let defaultPruneThreshold: UInt64 = 50_000
    public static let defaultCoreShare = 70
    public static let defaultLeadShare = 30
    public static let defaultMeteredShare = 10
    public static let defaultFetchCycleSize = 10
    public static let moreLikeThisBoost: UInt64 = 1_000_000

    public static func clampWeight(_ weight: UInt64) -> UInt64 {
        min(weight, weightMax)
    }

    public static func microWeight(fromUnit weight: Double) -> UInt64 {
        guard weight.isFinite else { return 0 }
        let clamped = min(1.0, max(0.0, weight))
        return clampWeight(UInt64((clamped * Double(weightMax)).rounded()))
    }

    public static func unitWeight(fromMicro weight: UInt64) -> Double {
        Double(clampWeight(weight)) / Double(weightMax)
    }

    public static func elapsedNs(now: Date, lastEngagedAt: Date) -> UInt64 {
        let seconds = now.timeIntervalSince(lastEngagedAt)
        guard seconds > 0 else { return 0 }
        let nanos = seconds * 1_000_000_000
        if nanos >= Double(UInt64.max) {
            return UInt64.max
        }
        return UInt64(nanos.rounded())
    }

    /// Integer exponential decay with linear interpolation of the fractional half-life.
    /// `halfLife = 0` is treated as fully decayed.
    public static func decayWeight(weight: UInt64, elapsedNs: UInt64, halfLifeNs: UInt64) -> UInt64 {
        if halfLifeNs == 0 {
            return 0
        }
        let k = elapsedNs / halfLifeNs
        let r = elapsedNs % halfLifeNs
        let cappedShift = min(k, 63)
        let base = weight / (UInt64(1) << cappedShift)
        if k > 63 {
            return 0
        }
        let factor = (2 * halfLifeNs) - r
        let denominator = 2 * halfLifeNs
        return multiplyDivide(base, factor, denominator)
    }

    public static func decayLeadWeight(
        weight: UInt64,
        now: Date,
        lastEngagedAt: Date,
        halfLifeNs: UInt64 = defaultHalfLifeNs
    ) -> UInt64 {
        decayWeight(
            weight: clampWeight(weight),
            elapsedNs: elapsedNs(now: now, lastEngagedAt: lastEngagedAt),
            halfLifeNs: halfLifeNs
        )
    }

    public static func reengage(weight: UInt64, boost: UInt64) -> UInt64 {
        clampWeight(clampWeight(weight) + boost)
    }

    public static func shouldPrune(weight: UInt64, threshold: UInt64 = defaultPruneThreshold) -> Bool {
        weight < threshold
    }

    public static func percent(_ n: Int, share: Int) -> Int {
        guard n > 0, share > 0 else { return 0 }
        return (n * share) / 100
    }

    public static func leadCap(n: Int, leadShare: Int) -> Int {
        percent(n, share: leadShare)
    }

    public static func meteredCap(n: Int, meteredShare: Int) -> Int {
        percent(n, share: meteredShare)
    }

    public static func coreFloor(n: Int, leadShare: Int) -> Int {
        n - leadCap(n: n, leadShare: leadShare)
    }

    /// `(a * b) / d` without overflowing `UInt64`.
    static func multiplyDivide(_ a: UInt64, _ b: UInt64, _ d: UInt64) -> UInt64 {
        guard d > 0 else { return 0 }
        let product = a.multipliedFullWidth(by: b)
        return d.dividingFullWidth(product).quotient
    }
}

/// Configurable fetch-budget presets. Balanced matches the Lean defaults exactly.
public enum SchedulerPreset: String, Codable, CaseIterable, Sendable, Hashable {
    case balanced
    case focused
    case exploratory

    public static let `default`: SchedulerPreset = .balanced

    public var title: String {
        switch self {
        case .balanced: return "Balanced"
        case .focused: return "Focused"
        case .exploratory: return "Exploratory"
        }
    }

    public var subtitle: String {
        switch self {
        case .balanced:
            return "70% core sources, 20% free leads, 10% metered"
        case .focused:
            return "85% core sources, 10% free leads, 5% metered"
        case .exploratory:
            return "50% core sources, 35% free leads, 15% metered"
        }
    }

    public var coreShare: Int {
        switch self {
        case .balanced: return EngagementMath.defaultCoreShare
        case .focused: return 85
        case .exploratory: return 50
        }
    }

    public var leadShare: Int {
        switch self {
        case .balanced: return EngagementMath.defaultLeadShare
        case .focused: return 15
        case .exploratory: return 50
        }
    }

    public var meteredShare: Int {
        switch self {
        case .balanced: return EngagementMath.defaultMeteredShare
        case .focused: return 5
        case .exploratory: return 15
        }
    }

    public static func resolved(from rawValue: String?) -> SchedulerPreset {
        guard let rawValue else { return .default }
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return SchedulerPreset(rawValue: trimmed) ?? .default
    }
}

public struct FetchAllocation: Equatable, Sendable {
    public var core: [String]
    public var freeLeads: [String]
    public var meteredLeads: [String]

    public init(core: [String], freeLeads: [String], meteredLeads: [String]) {
        self.core = core
        self.freeLeads = freeLeads
        self.meteredLeads = meteredLeads
    }

    public var inferred: [String] { freeLeads + meteredLeads }
    public var scheduled: [String] { core + inferred }
    public var total: Int { scheduled.count }
}

/// Budgeted fetch-cycle allocation matching Lean `allocate`.
public enum FetchBudgetAllocator: Sendable {
    public static func allocate(
        n: Int,
        leadShare: Int,
        meteredShare: Int,
        core: [String],
        free: [String],
        metered: [String]
    ) -> FetchAllocation {
        let cycle = max(0, n)
        let lCap = EngagementMath.leadCap(n: cycle, leadShare: leadShare)
        let mCap = EngagementMath.meteredCap(n: cycle, meteredShare: meteredShare)
        let floor = EngagementMath.coreFloor(n: cycle, leadShare: leadShare)
        let reservedCount = min(core.count, max(0, floor))
        let reservedCore = Array(core.prefix(reservedCount))
        let remainingAfterReserve = cycle - reservedCore.count
        let leadBudget = min(lCap, remainingAfterReserve)
        let freeTake = Array(free.prefix(min(free.count, leadBudget)))
        let leadSlotsLeft = leadBudget - freeTake.count
        let meteredTake = Array(metered.prefix(min(metered.count, min(mCap, leadSlotsLeft))))
        let used = reservedCore.count + freeTake.count + meteredTake.count
        let leftover = max(0, cycle - used)
        let extraCore = Array(core.dropFirst(reservedCore.count).prefix(leftover))
        return FetchAllocation(
            core: reservedCore + extraCore,
            freeLeads: freeTake,
            meteredLeads: meteredTake
        )
    }

    public static func allocateDefault(
        n: Int,
        core: [String],
        free: [String],
        metered: [String]
    ) -> FetchAllocation {
        allocate(
            n: n,
            leadShare: EngagementMath.defaultLeadShare,
            meteredShare: EngagementMath.defaultMeteredShare,
            core: core,
            free: free,
            metered: metered
        )
    }
}

public enum LeadProvenance: Sendable {
    public static func label(for kind: LeadKind) -> String {
        switch kind {
        case .githubRepo:
            return "From a GitHub link you opened"
        case .rssFeed:
            return "From an RSS feed you opened"
        case .youtubeChannel:
            return "From a YouTube channel you watched"
        case .xAuthor:
            return "From an X author you engaged with"
        }
    }

    public static func displayLabel(_ raw: String, kind: LeadKind? = nil) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            if trimmed == "From a site you opened" {
                return label(for: .rssFeed)
            }
            return trimmed
        }
        if let kind {
            return label(for: kind)
        }
        return "From a source you opened"
    }
}
