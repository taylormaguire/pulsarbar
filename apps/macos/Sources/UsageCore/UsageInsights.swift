import Foundation

public struct UsageInsights: Equatable, Sendable {
    public let usage: String
    public let spend: String

    public static func summarize(claude: UsageSnapshot?, codex: UsageSnapshot?, at now: Date,
                                 claudeUnavailable: Bool = false, codexUnavailable: Bool = false,
                                 amp: UsageSnapshot? = nil, ampUnavailable: Bool = false,
                                 gemini: UsageSnapshot? = nil, geminiUnavailable: Bool = false) -> Self {
        let readings = [("Claude", claudeUnavailable ? nil : claude), ("Codex", codexUnavailable ? nil : codex), ("AMP Code", ampUnavailable ? nil : amp), ("Antigravity", geminiUnavailable ? nil : gemini)]
            .compactMap { name, snapshot -> (String, UsageSnapshot)? in
                guard let snapshot, now.timeIntervalSince(snapshot.fetchedAt) <= 3600 else { return nil }
                return (name, snapshot)
            }
        var risks: [(priority: Int, left: Double, text: String)] = []
        for (name, snapshot) in readings {
            for window in snapshot.windows {
                guard window.resetDate(readAt: snapshot.fetchedAt).map({ $0 > now }) ?? true else { continue }
                let limit = window.title.replacingOccurrences(of: "Codex · ", with: "")
                if window.remainingPercent < 25 {
                    risks.append((0, window.remainingPercent, "\(name) \(limit.lowercased()) has only \(window.remainingPercent.formatted(.number.precision(.fractionLength(0...1))))% left."))
                } else if let pace = window.pace(at: now, readAt: snapshot.fetchedAt), let end = pace.projectedRunOut {
                    risks.append((1, window.remainingPercent, "\(name) \(limit.lowercased()) is ahead of pace; at this rate, it runs out ~\(end.formatted(.dateTime.weekday(.abbreviated).hour()))."))
                }
            }
            if let reset = snapshot.manualResets.filter({ $0.expiresAt.map { $0 > now && $0.timeIntervalSince(now) < 3 * 86400 } ?? false }).first,
               let expiry = reset.expiresAt {
                risks.append((2, 100, "A \(name) manual reset expires \(UsageCountdown.days(until: expiry, at: now))."))
            }
            for credit in snapshot.credits where credit.id == "cloud" {
                if let expiry = credit.expiryDate(readAt: snapshot.fetchedAt), expiry > now, expiry.timeIntervalSince(now) < 7 * 86400 {
                    risks.append((2, 100, "\(name) cloud session credits expire \(UsageCountdown.days(until: expiry, at: now))."))
                }
            }
        }
        let usage = risks.sorted {
            $0.priority == $1.priority ? $0.left < $1.left : $0.priority < $1.priority
        }.first?.text ?? (readings.isEmpty ? "Refresh usage to get current insights." : "No low limits or early run-out estimates in the current readings.")
        let usageCredit = readings.first(where: { $0.0 == "Claude" })?.1.credits.first(where: { $0.id == "usage" })
        let spend: String
        if let detail = usageCredit?.detail, detail.hasPrefix("Monthly spend: ") {
            spend = "Reported Claude usage spend: \(detail.dropFirst("Monthly spend: ".count))." + (usageCredit?.enabled == false ? " Usage credits are off." : "")
        } else {
            spend = "Usage spend isn’t reported. Credit balances aren’t spending totals."
        }
        return Self(usage: usage, spend: spend)
    }
}
