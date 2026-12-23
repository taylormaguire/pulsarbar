import Foundation

public enum SubscriptionRenewal {
    /// The saved date supplies the billing day, never the month. Preserve the 31st across short months.
    public static func monthlyDate(anchor: Date, at now: Date, calendar: Calendar = .current) -> Date? {
        let day = calendar.component(.day, from: anchor)
        let today = calendar.startOfDay(for: now)
        guard let month = calendar.dateInterval(of: .month, for: now)?.start else { return nil }
        for offset in 0...1 {
            guard let start = calendar.date(byAdding: .month, value: offset, to: month),
                  let days = calendar.range(of: .day, in: .month, for: start),
                  let date = calendar.date(byAdding: .day, value: min(day, days.count) - 1, to: start) else { continue }
            if date >= today { return date }
        }
        return nil
    }
    public static func reportedDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return date
    }
}
