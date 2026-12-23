import SwiftUI
import UsageCore

struct InsightsMessage: View {
    @Environment(\.compactUsageLayout) private var compactLayout
    let insights: UsageInsights
    var wideLayout = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Insights", systemImage: "text.bubble")
                .font(wideLayout ? .callout.weight(.semibold) : .caption.weight(.semibold))
            if wideLayout {
                HStack(alignment: .top, spacing: 28) {
                    Text(insights.usage).frame(maxWidth: .infinity, alignment: .leading)
                    Text(insights.spend).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            } else {
                Text(insights.usage)
                Text(insights.spend).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11.5))
        .monospacedDigit()
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(wideLayout ? 14 : compactLayout ? 10 : 12)
        .modifier(GlassSurface(radius: 10))
        .accessibilityElement(children: .combine)
        .help("Based on provider readings, not a model request. Pace estimates assume the current average burn rate continues. Reported usage spend excludes subscription fees and unrelated billing.")
    }
}
