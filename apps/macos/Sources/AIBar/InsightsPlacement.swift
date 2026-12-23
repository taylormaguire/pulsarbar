import Foundation

enum InsightsPlacement: String, CaseIterable, Identifiable {
    case top, bottom
    var id: String { rawValue }
    var title: String { self == .top ? "Above providers" : "Below providers" }
}
