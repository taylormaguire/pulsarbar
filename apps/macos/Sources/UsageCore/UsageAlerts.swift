import Foundation

public enum MenuBarDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case iconOnly
    case dualBars
    case highestPressure
    case pinnedProvider

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .iconOnly: return "Icon only"
        case .dualBars: return "Dual bars (5h + 7d)"
        case .highestPressure: return "Highest pressure %"
        case .pinnedProvider: return "Pinned provider %"
        }
    }
}

public struct MenuBarDualBars: Equatable, Sendable {
    public let provider: HistoryProvider
    public let burstFraction: Double
    public let weeklyFraction: Double
    public let highestUsedPercent: Double

    public init(provider: HistoryProvider, burstFraction: Double, weeklyFraction: Double, highestUsedPercent: Double) {
        self.provider = provider
        self.burstFraction = min(1, max(0, burstFraction))
        self.weeklyFraction = min(1, max(0, weeklyFraction))
        self.highestUsedPercent = min(100, max(0, highestUsedPercent))
    }
}

public enum DisplayCurrency: String, CaseIterable, Identifiable, Codable, Sendable {
    case usd = "USD"
    case eur = "EUR"
    case gbp = "GBP"
    case cad = "CAD"
    case aud = "AUD"
    case jpy = "JPY"

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .usd: return "USD ($)"
        case .eur: return "EUR (€)"
        case .gbp: return "GBP (£)"
        case .cad: return "CAD (CA$)"
        case .aud: return "AUD (A$)"
        case .jpy: return "JPY (¥)"
        }
    }

    /// Reference conversion multipliers from USD (local/offline, zero network calls).
    public var rateFromUSD: Double {
        switch self {
        case .usd: return 1.0
        case .eur: return 0.92
        case .gbp: return 0.79
        case .cad: return 1.38
        case .aud: return 1.54
        case .jpy: return 152.0
        }
    }

    public func format(usd: Double) -> String {
        let converted = usd * rateFromUSD
        switch self {
        case .usd: return converted.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
        case .eur: return converted.formatted(.currency(code: "EUR").locale(Locale(identifier: "en_IE")))
        case .gbp: return converted.formatted(.currency(code: "GBP").locale(Locale(identifier: "en_GB")))
        case .cad: return converted.formatted(.currency(code: "CAD").locale(Locale(identifier: "en_CA")))
        case .aud: return converted.formatted(.currency(code: "AUD").locale(Locale(identifier: "en_AU")))
        case .jpy: return converted.rounded().formatted(.currency(code: "JPY").precision(.fractionLength(0)).locale(Locale(identifier: "ja_JP")))
        }
    }
}

public enum MenuBarReadout {
    public static func shortCode(for provider: HistoryProvider) -> String {
        switch provider {
        case .claude: return "CLD"
        case .codex: return "CDX"
        case .amp: return "AMP"
        case .gemini: return "GEM"
        case .grok: return "GRK"
        }
    }

    public static func text(readings: [AccountUsageReading], mode: MenuBarDisplayMode,
                            pinnedProvider: HistoryProvider, showUsed: Bool, at now: Date) -> String? {
        guard mode != .iconOnly && mode != .dualBars else { return nil }
        let fresh = readings.filter { !$0.unavailable && $0.snapshot.map { now.timeIntervalSince($0.fetchedAt) <= 3600 } == true }
        var best: (provider: HistoryProvider, used: Double)?
        for reading in fresh {
            if mode == .pinnedProvider && reading.account.service != pinnedProvider { continue }
            guard let snapshot = reading.snapshot else { continue }
            let live = snapshot.windows.filter { w in
                w.resetDate(readAt: snapshot.fetchedAt).map { $0 > now } ?? true
            }
            let pool: [UsageWindow]
            if reading.account.service == .gemini {
                let geminiOnly = live.filter { $0.title.localizedCaseInsensitiveContains("gemini") }
                pool = geminiOnly.isEmpty ? live : geminiOnly
            } else {
                pool = live
            }
            for window in pool {
                if best == nil || window.usedPercent > best!.used {
                    best = (reading.account.service, window.usedPercent)
                }
            }
        }
        guard let best else { return nil }
        let displayValue = showUsed ? best.used : max(0, 100 - best.used)
        let rounded = Int(displayValue.rounded())
        switch mode {
        case .iconOnly, .dualBars:
            return nil
        case .highestPressure:
            return "\(shortCode(for: best.provider)) \(rounded)%"
        case .pinnedProvider:
            return "\(rounded)%"
        }
    }

    /// Computes normalized 5-hour burst (top) and 7-day weekly (bottom) fill fractions for the dual-bar menu bar icon.
    public static func dualBars(readings: [AccountUsageReading], pinnedProvider: HistoryProvider,
                                showUsed: Bool, at now: Date) -> MenuBarDualBars? {
        let fresh = readings.filter { !$0.unavailable && $0.snapshot.map { now.timeIntervalSince($0.fetchedAt) <= 3600 } == true }
        let pinnedMatches = fresh.filter { $0.account.service == pinnedProvider }
        let candidates = pinnedMatches.isEmpty ? fresh : pinnedMatches

        var bestBurst: Double?
        var bestWeekly: Double?
        var highestUsed = 0.0
        var chosenProvider = pinnedProvider

        for reading in candidates {
            guard let snapshot = reading.snapshot else { continue }
            let live = snapshot.windows.filter { w in
                w.resetDate(readAt: snapshot.fetchedAt).map { $0 > now } ?? true
            }
            let pool: [UsageWindow]
            if reading.account.service == .gemini {
                let geminiOnly = live.filter { $0.title.localizedCaseInsensitiveContains("gemini") }
                pool = geminiOnly.isEmpty ? live : geminiOnly
            } else {
                pool = live
            }
            for w in pool {
                if w.usedPercent >= highestUsed {
                    highestUsed = w.usedPercent
                    chosenProvider = reading.account.service
                }
                let lower = w.title.lowercased()
                let isBurst = lower.contains("5-hour") || lower.contains("5h") || lower.contains("session")
                    || (w.resetDate(readAt: snapshot.fetchedAt).map { $0.timeIntervalSince(now) <= 6 * 3600 } ?? false)
                if isBurst {
                    bestBurst = max(bestBurst ?? 0, w.usedPercent)
                } else {
                    bestWeekly = max(bestWeekly ?? 0, w.usedPercent)
                }
            }
        }
        guard bestBurst != nil || bestWeekly != nil else { return nil }
        let burstUsed = bestBurst ?? bestWeekly ?? highestUsed
        let weeklyUsed = bestWeekly ?? bestBurst ?? highestUsed
        let burstFrac = (showUsed ? burstUsed : max(0, 100 - burstUsed)) / 100.0
        let weeklyFrac = (showUsed ? weeklyUsed : max(0, 100 - weeklyUsed)) / 100.0
        return MenuBarDualBars(provider: chosenProvider, burstFraction: burstFrac,
                               weeklyFraction: weeklyFrac, highestUsedPercent: highestUsed)
    }
}

public struct UsageAlertSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var warnThresholdPercent: Int
    public var notifyOnReset: Bool
    public var notifyOnExpiringCredits: Bool
    public var quietHoursEnabled: Bool
    public var quietStartHour: Int
    public var quietEndHour: Int
    /// Maps `"<accountUUID>.<windowID>"` (or `"<accountUUID>"`) to expiry date when snooze ends.
    public var snoozedUntil: [String: Date]

    public init(enabled: Bool = false, warnThresholdPercent: Int = 85,
                notifyOnReset: Bool = true, notifyOnExpiringCredits: Bool = true,
                quietHoursEnabled: Bool = false, quietStartHour: Int = 22, quietEndHour: Int = 8,
                snoozedUntil: [String: Date] = [:]) {
        self.enabled = enabled
        self.warnThresholdPercent = min(98, max(50, warnThresholdPercent))
        self.notifyOnReset = notifyOnReset
        self.notifyOnExpiringCredits = notifyOnExpiringCredits
        self.quietHoursEnabled = quietHoursEnabled
        self.quietStartHour = min(23, max(0, quietStartHour))
        self.quietEndHour = min(23, max(0, quietEndHour))
        self.snoozedUntil = snoozedUntil
    }

    public func isQuiet(at date: Date, calendar: Calendar = .current) -> Bool {
        guard quietHoursEnabled else { return false }
        let hour = calendar.component(.hour, from: date)
        if quietStartHour == quietEndHour { return false }
        if quietStartHour < quietEndHour {
            return hour >= quietStartHour && hour < quietEndHour
        }
        // Wraps across midnight (e.g. 22:00 -> 08:00).
        return hour >= quietStartHour || hour < quietEndHour
    }

    public func isSnoozed(accountID: UUID, windowKey: String, at date: Date) -> Bool {
        if let until = snoozedUntil[windowKey], until > date { return true }
        if let until = snoozedUntil[accountID.uuidString], until > date { return true }
        return false
    }
}

public enum UsageAlertCategory: String, Codable, Equatable, Sendable {
    case threshold
    case limitReached
    case limitReset
    case expiringCredit
}

public struct UsageAlert: Identifiable, Equatable, Sendable {
    public let id: String
    public let category: UsageAlertCategory
    public let title: String
    public let body: String
}

/// Pure, deterministic alert evaluator deduplicated per quota reset cycle.
public struct UsageAlertEvaluator: Sendable {
    private struct PriorState: Sendable {
        var usedPercent: Double
        var resetEpoch: Int?
    }

    private var priorWindows: [String: PriorState] = [:]
    private var notifiedKeys: Set<String> = []
    private var notifiedOrder: [String] = []
    private static let maxNotifiedKeys = 256

    public init(restoredKeys: [String] = []) {
        for key in restoredKeys.suffix(Self.maxNotifiedKeys) {
            if notifiedKeys.insert(key).inserted {
                notifiedOrder.append(key)
            }
        }
    }

    public var persistedKeys: [String] { notifiedOrder }

    private mutating func markNotified(_ key: String) -> Bool {
        guard notifiedKeys.insert(key).inserted else { return false }
        notifiedOrder.append(key)
        if notifiedOrder.count > Self.maxNotifiedKeys {
            let overflow = notifiedOrder.count - Self.maxNotifiedKeys
            for old in notifiedOrder.prefix(overflow) {
                notifiedKeys.remove(old)
            }
            notifiedOrder.removeFirst(overflow)
        }
        return true
    }

    public mutating func evaluate(readings: [AccountUsageReading], settings: UsageAlertSettings, at now: Date,
                                  calendar: Calendar = .current) -> [UsageAlert] {
        let quietNow = settings.isQuiet(at: now, calendar: calendar)
        var emitted: [UsageAlert] = []
        for reading in readings {
            guard !reading.unavailable, let snapshot = reading.snapshot,
                  now.timeIntervalSince(snapshot.fetchedAt) <= 3600 else { continue }
            let account = reading.account
            for window in snapshot.windows {
                let windowKey = "\(account.id.uuidString).\(window.id)"
                let reset = window.resetDate(readAt: snapshot.fetchedAt)
                let resetEpoch = reset.map { Int($0.timeIntervalSince1970 / 300) * 300 }
                let prior = priorWindows[windowKey]
                priorWindows[windowKey] = PriorState(usedPercent: window.usedPercent, resetEpoch: resetEpoch)

                guard settings.enabled, !quietNow,
                      !settings.isSnoozed(accountID: account.id, windowKey: windowKey, at: now) else { continue }
                let label = "\(account.service.name) · \(window.title)"
                let cycleTag = resetEpoch.map(String.init) ?? "open"

                if settings.notifyOnReset, let prior {
                    let wasHigh = prior.usedPercent >= 60
                    let droppedLow = window.usedPercent <= 15 && prior.usedPercent - window.usedPercent >= 45
                    let newCycle = prior.resetEpoch != nil && resetEpoch != nil && resetEpoch! > prior.resetEpoch! + 300
                    if wasHigh && (droppedLow || newCycle) {
                        let key = "reset:\(windowKey):\(cycleTag)"
                        if markNotified(key) {
                            emitted.append(UsageAlert(
                                id: key,
                                category: .limitReset,
                                title: "\(account.service.name) limit reset",
                                body: "\(window.title) is back to \(Int(window.remainingPercent.rounded()))% remaining."
                            ))
                        }
                    }
                }

                if reset.map({ $0 <= now }) == true { continue }

                if window.usedPercent >= 100 {
                    let key = "limit:\(windowKey):\(cycleTag)"
                    if markNotified(key) {
                        let countdown = reset.map { " Resets \(UsageCountdown.label(until: $0, at: now))." } ?? ""
                        emitted.append(UsageAlert(
                            id: key,
                            category: .limitReached,
                            title: "\(account.service.name) limit reached",
                            body: "\(label) hit 100%.\(countdown)"
                        ))
                    }
                } else if window.usedPercent >= Double(settings.warnThresholdPercent) {
                    let key = "warn:\(windowKey):\(cycleTag):\(settings.warnThresholdPercent)"
                    if markNotified(key) {
                        let remaining = Int(window.remainingPercent.rounded())
                        let countdown = reset.map { " Resets \(UsageCountdown.label(until: $0, at: now))." } ?? ""
                        emitted.append(UsageAlert(
                            id: key,
                            category: .threshold,
                            title: "\(account.service.name) at \(Int(window.usedPercent.rounded()))%",
                            body: "\(label) has \(remaining)% left.\(countdown)"
                        ))
                    }
                }
            }

            if settings.enabled && !quietNow && settings.notifyOnExpiringCredits
                && !settings.isSnoozed(accountID: account.id, windowKey: account.id.uuidString, at: now) {
                for reset in snapshot.manualResets {
                    guard let expiry = reset.expiresAt, expiry > now,
                          expiry.timeIntervalSince(now) <= 48 * 3600 else { continue }
                    let key = "manual-reset:\(account.id.uuidString):\(reset.id):\(Int(expiry.timeIntervalSince1970 / 3600))"
                    if markNotified(key) {
                        emitted.append(UsageAlert(
                            id: key,
                            category: .expiringCredit,
                            title: "\(account.service.name) manual reset expiring soon",
                            body: "\(reset.title) expires \(UsageCountdown.label(until: expiry, at: now))."
                        ))
                    }
                }
                for credit in snapshot.credits where credit.id == "cloud" {
                    guard let expiry = credit.expiryDate(readAt: snapshot.fetchedAt),
                          expiry > now, expiry.timeIntervalSince(now) <= 48 * 3600 else { continue }
                    let key = "cloud-credit:\(account.id.uuidString):\(Int(expiry.timeIntervalSince1970 / 3600))"
                    if markNotified(key) {
                        emitted.append(UsageAlert(
                            id: key,
                            category: .expiringCredit,
                            title: "\(account.service.name) cloud credits expiring",
                            body: "\(credit.balance) expires \(UsageCountdown.label(until: expiry, at: now))."
                        ))
                    }
                }
            }
        }
        return emitted
    }
}
