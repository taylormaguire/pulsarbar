import AppKit
import SwiftUI
import UsageCore

struct AmpUsageSection: View {
    @Environment(\.compactUsageLayout) private var compactLayout
    @Environment(\.usageMeterDisplay) private var display
    let snapshot: AmpSnapshot?
    let error: String?
    let loading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: compactLayout ? 6 : 8) {
            HStack(spacing: 7) {
                Circle().fill(ProviderPalette.amp).frame(width: 10, height: 10).accessibilityHidden(true)
                Text("AMP Code").font(.system(size: 15, weight: .semibold))
                if let plan = snapshot?.plan { GlassPill(text: plan) }
                Spacer(minLength: 0)
                if loading { ProgressView().controlSize(.mini).accessibilityLabel("Refreshing AMP Code") }
                Button { NSWorkspace.shared.open(URL(string: "https://ampcode.com/settings")!) } label: {
                    Image(systemName: "arrow.up.right")
                }
                .modifier(GlassControl())
                .accessibilityLabel("Open AMP Code usage page")
            }
            .padding(.horizontal, 12)
            if let snapshot {
                if !snapshot.allowances.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(snapshot.allowances) { allowance in
                            allowanceMeter(allowance)
                        }
                    }
                    .padding(.horizontal, 12)
                .padding(.vertical, compactLayout ? 8 : 12)
                    .modifier(GlassSurface(radius: 10))
                }
                VStack(spacing: compactLayout ? 4 : 6) {
                    ForEach(snapshot.balances) { balance in
                        HStack {
                            Text(balance.title).foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Text(balance.formatted).fontWeight(.medium)
                        }
                        .font(.caption)
                        .help("AMP credit balance in USD; this is not a spend total.")
                    }
                    if let renewal = snapshot.renewalLabel {
                        HStack { Text(renewal); Spacer(minLength: 0); Text("USD · tier orb hours") }
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                            .help("AMP reports billing dates without an exact renewal time. Orb hours use the tier's default size and can differ from wall-clock runtime.")
                    }
                }
                .padding(.horizontal, 12)
                .opacity(error == nil ? 1 : 0.65)
            } else if error == nil {
                Text("Reading your existing AMP login…").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12)
            }
        }
        .monospacedDigit()
    }

    private func allowanceMeter(_ allowance: AmpAllowance) -> some View {
        let left = 100 - allowance.usedPercent
        let percentage = display == .used ? allowance.usedPercent : left
        let color: Color = error != nil ? .secondary : left < 10 ? .red : left < 25 ? .orange : ProviderPalette.amp
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(allowance.id == "orbs" ? "Orbs" : allowance.id == "agent" ? "Agent" : "Free")
                Spacer(minLength: 0)
                Text("\(percentage.formatted(.number.precision(.fractionLength(0...1))))% \(display.label)")
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(color).frame(width: geometry.size.width * percentage / 100)
                }
            }
            .frame(height: 6)
            Text(error == nil ? allowance.balance : "Previous reading · refresh needed")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("AMP \(allowance.title), \(allowance.balance) remaining, \(Int(allowance.usedPercent)) percent used")
    }
}
