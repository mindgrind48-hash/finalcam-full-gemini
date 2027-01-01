import ImageProcessing
import SwiftUI

/// Tabs inside the collapsible upper control deck (`HDR` / `PRO` / `FX` / `EV`).
public enum UpperControlDeckTab: String, CaseIterable, Sendable, Equatable, Identifiable {
    case hdr = "HDR"
    case pro = "PRO"
    case fx = "FX"
    case ev = "EV"

    public var id: String { rawValue }
}

/// Collapsible upper control deck exposing the 12-engine HDR Lab selector with `/100` guide scores
/// plus quick deck switching for PRO, FX, and EV controls.
public struct UpperControlDeckView: View {
    @Binding public var selectedTab: UpperControlDeckTab?
    @Binding public var selectedHDREngine: HDREngineProfile
    public let dualZonePlan: DualZoneAIHDRPlan?
    public let onSelectEngine: (HDREngineProfile) -> Void

    public init(
        selectedTab: Binding<UpperControlDeckTab?>,
        selectedHDREngine: Binding<HDREngineProfile>,
        dualZonePlan: DualZoneAIHDRPlan? = nil,
        onSelectEngine: @escaping (HDREngineProfile) -> Void = { _ in }
    ) {
        self._selectedTab = selectedTab
        self._selectedHDREngine = selectedHDREngine
        self.dualZonePlan = dualZonePlan
        self.onSelectEngine = onSelectEngine
    }

    public var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(UpperControlDeckTab.allCases) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedTab = (selectedTab == tab) ? nil : tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(selectedTab == tab ? .black : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(selectedTab == tab ? Color.yellow : Color.black.opacity(0.55))
                            )
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                Text("\(selectedHDREngine.shortBadge) \(selectedHDREngine.labGuideScoreOutOf100)/100")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .padding(.horizontal, 12)

            if selectedTab == .hdr {
                VStack(alignment: .leading, spacing: 6) {
                    if let plan = dualZonePlan {
                        Text("AI Dual-Zone: \(plan.recommendedEngine.shortBadge) • DR \(String(format: "%.1f", plan.dynamicRangeStops)) EV • \(plan.reason)")
                            .font(.caption2)
                            .foregroundStyle(.cyan)
                            .lineLimit(2)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(HDREngineProfile.allCases) { engine in
                                Button {
                                    selectedHDREngine = engine
                                    onSelectEngine(engine)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 4) {
                                            Text(engine.displayName)
                                                .font(.caption2.weight(.bold))
                                            Text("\(engine.labGuideScoreOutOf100)/100")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(selectedHDREngine == engine ? .black.opacity(0.75) : .yellow)
                                        }
                                        Text("\(engine.targetFrameCount)f\(engine.usesDiskStreaming ? " • Disk" : "")")
                                            .font(.caption2)
                                            .foregroundStyle(selectedHDREngine == engine ? .black.opacity(0.7) : .white.opacity(0.7))
                                    }
                                    .foregroundStyle(selectedHDREngine == engine ? .black : .white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(selectedHDREngine == engine ? Color.yellow : Color.black.opacity(0.65))
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Text(selectedHDREngine.architectureSummary)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                }
                .padding(10)
                .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12)
            }
        }
    }
}
