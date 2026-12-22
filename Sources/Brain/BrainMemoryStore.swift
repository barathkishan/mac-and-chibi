import Foundation

/// Lightweight, privacy-safe persisted state capturing hidden vitality, interaction warmth,
/// and coarse hourly activity habits. Never stores user text, window titles, or clipboard data.
public struct PersistedBrainState: Codable, Sendable, Equatable {
    public var stamina: Double
    public var vitality: Double
    public var lastSavedAt: Date
    public var petCount: Int
    public var throwCount: Int
    public var warmthBias: Double
    public var hourlyActivityCounts: [Int]
    public var hourlyFocusSeconds: [Double]
    public var hourlyActiveSeconds: [Double]
    public var lateNightStreakDays: Int
    public var lastLateNightDateKey: String?
    public var lastDecayDateKey: String?
    public var marathonSessionsCompleted: Int
    public var longestSessionSeconds: TimeInterval

    private enum CodingKeys: String, CodingKey {
        case stamina
        case vitality
        case lastSavedAt
        case petCount
        case throwCount
        case warmthBias
        case hourlyActivityCounts
        case hourlyFocusSeconds
        case hourlyActiveSeconds
        case lateNightStreakDays
        case lastLateNightDateKey
        case lastDecayDateKey
        case marathonSessionsCompleted
        case longestSessionSeconds
    }

    public init(
        stamina: Double = 0.90,
        vitality: Double = 0.92,
        lastSavedAt: Date = Date(),
        petCount: Int = 0,
        throwCount: Int = 0,
        warmthBias: Double = 0.0,
        hourlyActivityCounts: [Int] = Array(repeating: 0, count: 24),
        hourlyFocusSeconds: [Double] = Array(repeating: 0.0, count: 24),
        hourlyActiveSeconds: [Double] = Array(repeating: 0.0, count: 24),
        lateNightStreakDays: Int = 0,
        lastLateNightDateKey: String? = nil,
        lastDecayDateKey: String? = nil,
        marathonSessionsCompleted: Int = 0,
        longestSessionSeconds: TimeInterval = 0
    ) {
        self.stamina = Self.clampedUnit(stamina)
        self.vitality = Self.clampedUnit(vitality)
        self.lastSavedAt = lastSavedAt
        self.petCount = max(0, petCount)
        self.throwCount = max(0, throwCount)
        self.warmthBias = Self.clampedWarmth(warmthBias)
        self.hourlyActivityCounts = Self.normalizedHourlyCounts(hourlyActivityCounts)
        self.hourlyFocusSeconds = Self.normalizedHourlySeconds(hourlyFocusSeconds)
        self.hourlyActiveSeconds = Self.normalizedHourlySeconds(hourlyActiveSeconds)
        self.lateNightStreakDays = max(0, lateNightStreakDays)
        self.lastLateNightDateKey = Self.normalizedDateKey(lastLateNightDateKey)
        self.lastDecayDateKey = Self.normalizedDateKey(lastDecayDateKey)
        self.marathonSessionsCompleted = max(0, marathonSessionsCompleted)
        self.longestSessionSeconds = Self.nonNegativeFinite(longestSessionSeconds)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawStamina = try container.decodeIfPresent(Double.self, forKey: .stamina) ?? 0.90
        let rawVitality = try container.decodeIfPresent(Double.self, forKey: .vitality) ?? 0.92
        let rawLastSaved = try container.decodeIfPresent(Date.self, forKey: .lastSavedAt) ?? Date()
        let rawPetCount = try container.decodeIfPresent(Int.self, forKey: .petCount) ?? 0
        let rawThrowCount = try container.decodeIfPresent(Int.self, forKey: .throwCount) ?? 0
        let rawWarmthBias = try container.decodeIfPresent(Double.self, forKey: .warmthBias) ?? 0.0
        let rawHourly = try container.decodeIfPresent([Int].self, forKey: .hourlyActivityCounts)
            ?? Array(repeating: 0, count: 24)
        let rawFocusSeconds = try container.decodeIfPresent([Double].self, forKey: .hourlyFocusSeconds)
            ?? Array(repeating: 0.0, count: 24)
        let rawActiveSeconds = try container.decodeIfPresent([Double].self, forKey: .hourlyActiveSeconds)
            ?? Array(repeating: 0.0, count: 24)
        let rawLateNightStreakDays = try container.decodeIfPresent(Int.self, forKey: .lateNightStreakDays) ?? 0
        let rawLastLateNightDateKey = try container.decodeIfPresent(String.self, forKey: .lastLateNightDateKey)
        let rawLastDecayDateKey = try container.decodeIfPresent(String.self, forKey: .lastDecayDateKey)
        let rawMarathonSessions = try container.decodeIfPresent(Int.self, forKey: .marathonSessionsCompleted) ?? 0
        let rawLongestSession = try container.decodeIfPresent(TimeInterval.self, forKey: .longestSessionSeconds) ?? 0

        self.init(
            stamina: rawStamina,
            vitality: rawVitality,
            lastSavedAt: rawLastSaved,
            petCount: rawPetCount,
            throwCount: rawThrowCount,
            warmthBias: rawWarmthBias,
            hourlyActivityCounts: rawHourly,
            hourlyFocusSeconds: rawFocusSeconds,
            hourlyActiveSeconds: rawActiveSeconds,
            lateNightStreakDays: rawLateNightStreakDays,
            lastLateNightDateKey: rawLastLateNightDateKey,
            lastDecayDateKey: rawLastDecayDateKey,
            marathonSessionsCompleted: rawMarathonSessions,
            longestSessionSeconds: rawLongestSession
        )
    }

    /// Records a friendly interaction (e.g., double-click pat), gently warming disposition.
    public mutating func recordPet() {
        petCount += 1
        warmthBias = Self.clampedWarmth(warmthBias + 0.015)
    }

    /// Records a toss/throw interaction, gently cooling disposition toward playful caution.
    public mutating func recordThrow() {
        throwCount += 1
        warmthBias = Self.clampedWarmth(warmthBias - 0.010)
    }

    /// Records active presence during the given 24-hour clock bucket (`0...23`).
    public mutating func recordActivity(hour: Int) {
        guard hour >= 0 && hour < 24 else { return }
        if hourlyActivityCounts.count != 24 {
            hourlyActivityCounts = Self.normalizedHourlyCounts(hourlyActivityCounts)
        }
        hourlyActivityCounts[hour] += 1
    }

    /// Records a coarse time-weighted rhythm sample for learned focus hours, session length,
    /// daily decay, and late-night streak tracking.
    public mutating func recordRhythmSample(
        hour: Int,
        dateKey: String,
        dt: TimeInterval,
        isDeepFocus: Bool,
        isActive: Bool,
        continuousActiveSeconds: TimeInterval
    ) {
        let trimmedKey = dateKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return }

        let safeDT = dt.isFinite ? min(max(dt, 0.0), 60.0) : 0.0
        if hourlyFocusSeconds.count != 24 {
            hourlyFocusSeconds = Self.normalizedHourlySeconds(hourlyFocusSeconds)
        }
        if hourlyActiveSeconds.count != 24 {
            hourlyActiveSeconds = Self.normalizedHourlySeconds(hourlyActiveSeconds)
        }

        if let previousDecayKey = lastDecayDateKey, previousDecayKey != trimmedKey {
            let daysElapsed = Self.wholeDaysBetween(from: previousDecayKey, to: trimmedKey) ?? 1
            let clampedDays = Double(min(max(daysElapsed, 1), 30))
            let decayFactor = pow(0.94, clampedDays)
            for index in 0..<24 {
                hourlyFocusSeconds[index] *= decayFactor
                hourlyActiveSeconds[index] *= decayFactor
            }
            lastDecayDateKey = trimmedKey
        } else if lastDecayDateKey == nil {
            lastDecayDateKey = trimmedKey
        }

        if (0...23).contains(hour) {
            if isDeepFocus {
                hourlyFocusSeconds[hour] += safeDT
            }
            if isActive {
                hourlyActiveSeconds[hour] += safeDT
            }
        }

        longestSessionSeconds = max(longestSessionSeconds, Self.nonNegativeFinite(continuousActiveSeconds))

        if (0...4).contains(hour) && isActive {
            if lastLateNightDateKey == trimmedKey {
                // Already counted for this calendar day.
            } else if let prevLateNight = lastLateNightDateKey,
                      Self.wholeDaysBetween(from: prevLateNight, to: trimmedKey) == 1 {
                lateNightStreakDays = max(1, lateNightStreakDays + 1)
                lastLateNightDateKey = trimmedKey
            } else {
                lateNightStreakDays = 1
                lastLateNightDateKey = trimmedKey
            }
        }
    }

    /// Returns `true` when the given clock hour (`0...23`) stands out as a learned deep-focus hour.
    public func isLearnedDeepFocusHour(_ hour: Int) -> Bool {
        guard (0...23).contains(hour), hourlyFocusSeconds.count == 24 else { return false }
        let total = hourlyFocusSeconds.reduce(0.0, +)
        return total >= 10_800.0 && hourlyFocusSeconds[hour] >= max(1_800.0, (total / 24.0) * 1.45)
    }

    public var isOnLateNightStreak: Bool { lateNightStreakDays >= 2 }

    private static func clampedUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0.90 }
        return min(max(value, 0.0), 1.0)
    }

    private static func clampedWarmth(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(max(value, -0.15), 0.15)
    }

    private static func nonNegativeFinite(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return max(0.0, value)
    }

    private static func normalizedDateKey(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizedHourlyCounts(_ counts: [Int]) -> [Int] {
        var result = Array(repeating: 0, count: 24)
        for index in 0..<min(counts.count, 24) {
            result[index] = max(0, counts[index])
        }
        return result
    }

    private static func normalizedHourlySeconds(_ values: [Double]) -> [Double] {
        var result = Array(repeating: 0.0, count: 24)
        for index in 0..<min(values.count, 24) {
            result[index] = nonNegativeFinite(values[index])
        }
        return result
    }

    private static func parseUTCDateKey(_ key: String) -> Date? {
        let parts = key.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        guard let utc = TimeZone(secondsFromGMT: 0) else { return nil }
        calendar.timeZone = utc
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 0
        components.minute = 0
        components.second = 0
        guard let date = calendar.date(from: components) else { return nil }
        let verified = calendar.dateComponents([.year, .month, .day], from: date)
        guard verified.year == year, verified.month == month, verified.day == day else {
            return nil
        }
        return date
    }

    private static func wholeDaysBetween(from startKey: String, to endKey: String) -> Int? {
        guard let startDate = parseUTCDateKey(startKey),
              let endDate = parseUTCDateKey(endKey) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        guard let utc = TimeZone(secondsFromGMT: 0) else { return nil }
        calendar.timeZone = utc
        return calendar.dateComponents([.day], from: startDate, to: endDate).day
    }
}

/// Atomic local JSON persistence store for `PersistedBrainState`.
/// Supports injectable `fileURL` and `isEnabled` so unit tests stay isolated and deterministic.
public final class BrainMemoryStore {
    public static let restRecoveryGapSeconds: TimeInterval = 900.0
    public static let defaultThrottleInterval: TimeInterval = 60.0

    public static var defaultFileURL: URL {
        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MacAndChibi", isDirectory: true)
            .appendingPathComponent("brain_state.json", isDirectory: false)
    }

    public let fileURL: URL
    public let isEnabled: Bool
    public let throttleInterval: TimeInterval
    public private(set) var lastWriteTimestamp: Date?

    public init(
        fileURL: URL? = nil,
        isEnabled: Bool = true,
        throttleInterval: TimeInterval = BrainMemoryStore.defaultThrottleInterval
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.isEnabled = isEnabled
        self.throttleInterval = max(0.0, throttleInterval.isFinite ? throttleInterval : Self.defaultThrottleInterval)
    }

    /// Loads persisted brain state from disk if enabled and valid.
    /// Automatically restores full stamina and high vitality after a >15 minute sleep/quit gap.
    public func load(now: Date = Date()) -> PersistedBrainState? {
        guard isEnabled else { return nil }
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }

        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            var state = try decoder.decode(PersistedBrainState.self, from: data)
            if now.timeIntervalSince(state.lastSavedAt) > Self.restRecoveryGapSeconds {
                state.stamina = 1.0
                state.vitality = max(state.vitality, 0.95)
            }
            return state
        } catch {
            return nil
        }
    }

    /// Persists state if at least `throttleInterval` seconds have elapsed since the previous write.
    @discardableResult
    public func saveIfNeeded(_ state: PersistedBrainState, now: Date = Date()) -> Bool {
        guard isEnabled else { return false }
        if let lastWrite = lastWriteTimestamp,
           now >= lastWrite,
           now.timeIntervalSince(lastWrite) < throttleInterval {
            return false
        }
        return save(state, now: now)
    }

    /// Immediately writes state atomically to disk (used on quit, sleep, or explicit flush).
    @discardableResult
    public func save(_ state: PersistedBrainState, now: Date = Date()) -> Bool {
        guard isEnabled else { return false }

        var payload = state
        payload.lastSavedAt = now

        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .secondsSince1970
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: [.atomic])
            lastWriteTimestamp = now
            return true
        } catch {
            return false
        }
    }
}
