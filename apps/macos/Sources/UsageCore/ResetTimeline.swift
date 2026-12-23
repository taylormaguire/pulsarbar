import Foundation

public enum UpcomingEventKind: String, Codable, Equatable, Sendable {
    case sessionReset
    case weeklyReset
    case manualResetExpiry
    case subscriptionRenewal

    public var badge: String {
        switch self {
        case .sessionReset: return "5h reset"
        case .weeklyReset: return "Weekly reset"
        case .manualResetExpiry: return "Reset voucher"
        case .subscriptionRenewal: return "Billing"
        }
    }
}

public struct UpcomingEvent: Identifiable, Equatable, Sendable {
    public let id: String
    public let provider: HistoryProvider
    public let title: String
    public let detail: String
    public let date: Date
    public let kind: UpcomingEventKind

    public init(id: String, provider: HistoryProvider, title: String, detail: String, date: Date, kind: UpcomingEventKind) {
        self.id = id
        self.provider = provider
        self.title = title
        self.detail = detail
        self.date = date
        self.kind = kind
    }
}

public struct BestHeadroomPick: Equatable, Sendable {
    public let provider: HistoryProvider
    public let accountID: UUID
    public let providerName: String
    public let headroomPercent: Double
    public let tightestWindow: String
    public let resetsAt: Date?
}

public enum ResetTimeline {
    public static func upcoming(
        readings: [AccountUsageReading],
        accounts: [TrackedAccount],
        at now: Date,
        horizonDays: Int = 35,
        limit: Int = 12,
        calendar: Calendar = .current
    ) -> [UpcomingEvent] {
        let horizon = now.addingTimeInterval(Double(horizonDays) * 86_400)
        var events: [UpcomingEvent] = []

        for (acctIdx, reading) in readings.enumerated() {
            guard !reading.unavailable, let snapshot = reading.snapshot,
                  now.timeIntervalSince(snapshot.fetchedAt) <= 86_400 else { continue }
            let acct = reading.account

            for (winIdx, window) in snapshot.windows.enumerated() {
                guard let reset = window.resetDate(readAt: snapshot.fetchedAt),
                      reset > now, reset <= horizon else { continue }
                let shortBucket = WidgetSnapshot.shortBucketLabel(from: window.title)
                let kind: UpcomingEventKind = (shortBucket == "5h" || !window.isWeekly) ? .sessionReset : .weeklyReset
                let used = Int(window.usedPercent.rounded())
                events.append(UpcomingEvent(
                    id: "win-\(acct.service.rawValue)-\(acctIdx)-\(winIdx)-\(Int(reset.timeIntervalSince1970))",
                    provider: acct.service,
                    title: "\(acct.service.name) · \(shortBucket)",
                    detail: "\(used)% used · resets \(UsageCountdown.label(until: reset, at: now))",
                    date: reset,
                    kind: kind
                ))
            }

            for (mrIdx, reset) in snapshot.manualResets.enumerated() {
                guard let expiry = reset.expiresAt, expiry > now, expiry <= horizon else { continue }
                events.append(UpcomingEvent(
                    id: "mreset-\(acct.service.rawValue)-\(acctIdx)-\(mrIdx)-\(Int(expiry.timeIntervalSince1970))",
                    provider: acct.service,
                    title: "\(acct.service.name) · \(reset.title) expires",
                    detail: "Unused manual reset · \(UsageCountdown.days(until: expiry, at: now))",
                    date: expiry,
                    kind: .manualResetExpiry
                ))
            }
        }

        for (acctIdx, acct) in accounts.enumerated() {
            guard let renewal = acct.renewalDate(at: now, calendar: calendar),
                  renewal >= calendar.startOfDay(for: now), renewal <= horizon else { continue }
            let costNote = acct.monthlyCostUSD.map {
                " · \($0.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US"))))/mo"
            } ?? ""
            events.append(UpcomingEvent(
                id: "bill-\(acct.service.rawValue)-\(acctIdx)-\(Int(renewal.timeIntervalSince1970))",
                provider: acct.service,
                title: "\(acct.service.name) subscription renews",
                detail: "\(renewal.formatted(date: .abbreviated, time: .omitted))\(costNote)",
                date: renewal,
                kind: .subscriptionRenewal
            ))
        }

        events.sort { $0.date < $1.date }
        return Array(events.prefix(limit))
    }

    /// Exports standards-compliant RFC 5545 `.ics` calendar reminders (excludes emails/account IDs).
    public static func exportICS(events: [UpcomingEvent], generatedAt now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let stamp = fmt.string(from: now)

        func escape(_ text: String) -> String {
            var out = ""
            out.reserveCapacity(text.count)
            for scalar in text.unicodeScalars {
                switch scalar {
                case "\\": out.append("\\\\")
                case ";": out.append("\\;")
                case ",": out.append("\\,")
                case "\n": out.append("\\n")
                case "\r": continue
                default:
                    if scalar.value >= 32 && scalar.value != 127 {
                        out.unicodeScalars.append(scalar)
                    }
                }
            }
            return out
        }

        func safeUID(_ raw: String, index: Int) -> String {
            let clean = String(raw.unicodeScalars.filter {
                ($0.value >= 48 && $0.value <= 57) || ($0.value >= 65 && $0.value <= 90)
                    || ($0.value >= 97 && $0.value <= 122) || $0 == "-" || $0 == "_"
            }.prefix(64))
            return clean.isEmpty ? "event-\(index)" : clean
        }

        var lines = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//PULSARBAR//Reset & Renewal Timeline//EN",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
        ]

        for (idx, event) in events.enumerated() {
            let start = fmt.string(from: event.date)
            let end = fmt.string(from: event.date.addingTimeInterval(1800))
            let uid = "\(safeUID(event.id, index: idx))@pulsarbar.local"
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(uid)")
            lines.append("DTSTAMP:\(stamp)")
            lines.append("DTSTART:\(start)")
            lines.append("DTEND:\(end)")
            lines.append("SUMMARY:\(escape("PULSARBAR: " + event.title))")
            lines.append("DESCRIPTION:\(escape(event.detail))")
            if event.kind == .manualResetExpiry || event.kind == .subscriptionRenewal {
                lines.append("BEGIN:VALARM")
                lines.append("TRIGGER:-P1D")
                lines.append("ACTION:DISPLAY")
                lines.append("DESCRIPTION:\(escape(event.title))")
                lines.append("END:VALARM")
            }
            lines.append("END:VEVENT")
        }

        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    public static func bestHeadroom(readings: [AccountUsageReading], at now: Date) -> BestHeadroomPick? {
        var candidates: [BestHeadroomPick] = []
        for reading in readings {
            guard !reading.unavailable, let snapshot = reading.snapshot,
                  now.timeIntervalSince(snapshot.fetchedAt) <= 3600 else { continue }
            let live = snapshot.windows.filter { w in
                w.resetDate(readAt: snapshot.fetchedAt).map { $0 > now } ?? true
            }
            // For Gemini / Antigravity, evaluate Gemini models only so partner 3P buckets don't penalize Gemini headroom.
            let pool: [UsageWindow]
            if reading.account.service == .gemini {
                let geminiOnly = live.filter { $0.title.localizedCaseInsensitiveContains("gemini") }
                pool = geminiOnly.isEmpty ? live : geminiOnly
            } else {
                pool = live
            }
            guard let tightest = pool.max(by: { $0.usedPercent < $1.usedPercent }) else { continue }
            let headroom = max(0, min(100, 100 - tightest.usedPercent))
            candidates.append(BestHeadroomPick(
                provider: reading.account.service,
                accountID: reading.account.id,
                providerName: reading.account.service.name,
                headroomPercent: headroom,
                tightestWindow: WidgetSnapshot.shortBucketLabel(from: tightest.title),
                resetsAt: tightest.resetDate(readAt: snapshot.fetchedAt)
            ))
        }
        guard candidates.count >= 2 else { return candidates.first }
        return candidates.max { lhs, rhs in
            if lhs.headroomPercent != rhs.headroomPercent { return lhs.headroomPercent < rhs.headroomPercent }
            return (lhs.resetsAt ?? .distantFuture) > (rhs.resetsAt ?? .distantFuture)
        }
    }
}
