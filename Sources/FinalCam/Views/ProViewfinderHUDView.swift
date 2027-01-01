import CameraEngine
import CoreGraphics
import SwiftUI

/// User-configurable Pro viewfinder overlay switches.
public struct ProViewfinderOverlayOptions: Sendable, Equatable, Codable {
    public var showLiveHistogram: Bool
    public var showHorizonLevel: Bool
    public var showZebraStripes: Bool
    public var zebraThreshold: Float
    public var showFocusPeaking: Bool

    public init(
        showLiveHistogram: Bool = true,
        showHorizonLevel: Bool = true,
        showZebraStripes: Bool = false,
        zebraThreshold: Float = 0.95,
        showFocusPeaking: Bool = false
    ) {
        self.showLiveHistogram = showLiveHistogram
        self.showHorizonLevel = showHorizonLevel
        self.showZebraStripes = showZebraStripes
        self.zebraThreshold = min(max(zebraThreshold, 0.75), 1.0)
        self.showFocusPeaking = showFocusPeaking
    }
}

/// Visual focus-peaking overlay rendering live Sobel edge-energy highlights over the viewfinder.
public struct FocusPeakingCanvasOverlay: View {
    public let peakingMap: FocusPeakingMapResult
    public let threshold: Float
    public let tintColor: Color

    public init(
        peakingMap: FocusPeakingMapResult,
        threshold: Float = 0.25,
        tintColor: Color = .cyan
    ) {
        self.peakingMap = peakingMap
        self.threshold = min(max(threshold, 0.05), 0.95)
        self.tintColor = tintColor
    }

    public var body: some View {
        Canvas { context, size in
            let w = peakingMap.width
            let h = peakingMap.height
            guard w > 0, h > 0, peakingMap.edgeEnergy.count == w * h else { return }

            let cellW = size.width / CGFloat(w)
            let cellH = size.height / CGFloat(h)
            let dotW = max(cellW * 0.75, 2.0)
            let dotH = max(cellH * 0.75, 2.0)

            for y in 0..<h {
                let rowOffset = y * w
                for x in 0..<w {
                    let energy = peakingMap.edgeEnergy[rowOffset + x]
                    if energy >= threshold {
                        let alpha = min(max(Double((energy - threshold) / max(1.0 - threshold, 0.05)), 0.35), 0.92)
                        let rect = CGRect(
                            x: CGFloat(x) * cellW,
                            y: CGFloat(y) * cellH,
                            width: dotW,
                            height: dotH
                        )
                        context.fill(Path(ellipseIn: rect), with: .color(tintColor.opacity(alpha)))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Visual zebra overexposure border & stripe warning overlay active when highlight clipping exceeds 1%.
public struct ZebraClippingBannerOverlay: View {
    public let snapshot: ViewfinderHistogramSnapshot

    public init(snapshot: ViewfinderHistogramSnapshot) {
        self.snapshot = snapshot
    }

    public var body: some View {
        if snapshot.highlightClippedFraction > 0.01 {
            Canvas { context, size in
                let stripeSpacing: CGFloat = 14
                let borderThickness: CGFloat = 6
                let clippedOpacity = min(max(Double(snapshot.highlightClippedFraction) * 3.0, 0.28), 0.75)

                var path = Path()
                var x: CGFloat = -size.height
                while x < size.width + size.height {
                    // Top edge diagonal zebra hatch
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x + borderThickness, y: borderThickness))
                    // Bottom edge diagonal zebra hatch
                    path.move(to: CGPoint(x: x, y: size.height - borderThickness))
                    path.addLine(to: CGPoint(x: x + borderThickness, y: size.height))
                    x += stripeSpacing
                }
                context.stroke(
                    path,
                    with: .color(.red.opacity(clippedOpacity)),
                    lineWidth: 2.5
                )
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Compact 64-bin live luminance histogram overlay with shadow/highlight clipping indicators.
public struct LiveHistogramOverlayView: View {
    public let snapshot: ViewfinderHistogramSnapshot

    public init(snapshot: ViewfinderHistogramSnapshot) {
        self.snapshot = snapshot
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Canvas { context, size in
                let bins = snapshot.luminanceBins
                guard !bins.isEmpty else { return }
                let maxVal = max(bins.max() ?? 0.0, 1e-4)
                let barWidth = size.width / CGFloat(bins.count)

                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, value) in bins.enumerated() {
                    let normH = CGFloat(min(value / maxVal, 1.0)) * size.height
                    let x = CGFloat(index) * barWidth
                    path.addLine(to: CGPoint(x: x, y: size.height - normH))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                path.closeSubpath()

                context.fill(path, with: .color(.white.opacity(0.78)))
            }
            .frame(width: 112, height: 36)
            .padding(6)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                if snapshot.shadowClippedFraction > 0.02 {
                    Text(String(format: "SHD %.0f%%", snapshot.shadowClippedFraction * 100.0))
                        .foregroundStyle(.cyan)
                }
                if snapshot.highlightClippedFraction > 0.01 {
                    Text(String(format: "CLIP %.0f%%", snapshot.highlightClippedFraction * 100.0))
                        .foregroundStyle(.red)
                }
            }
            .font(.caption2.monospacedDigit().weight(.semibold))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Live exposure histogram")
    }
}

/// Minimalist horizon leveling indicator that snaps green within `±1°` of level.
public struct HorizonLevelOverlayView: View {
    public let state: HorizonLevelState

    public init(state: HorizonLevelState) {
        self.state = state
    }

    public var body: some View {
        if !state.isFacingFlat {
            let lineColor: Color = state.isLevel ? .green : .white.opacity(0.85)
            HStack(spacing: 6) {
                Rectangle()
                    .fill(lineColor)
                    .frame(width: 22, height: state.isLevel ? 2.0 : 1.5)
                Rectangle()
                    .fill(lineColor)
                    .frame(width: 48, height: state.isLevel ? 2.0 : 1.5)
                    .rotationEffect(.degrees(-state.rollDegrees))
                Rectangle()
                    .fill(lineColor)
                    .frame(width: 22, height: state.isLevel ? 2.0 : 1.5)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.isLevel ? "Horizon level" : String(format: "Horizon tilted %.1f degrees", state.rollDegrees))
        }
    }
}

/// Compact Pro HUD toggle strip for Histogram, Horizon Level, Zebras, and Focus Peaking.
public struct ProOverlayToolbarView: View {
    @Binding public var options: ProViewfinderOverlayOptions

    public init(options: Binding<ProViewfinderOverlayOptions>) {
        self._options = options
    }

    public var body: some View {
        HStack(spacing: 8) {
            toggleChip("HIST", isOn: $options.showLiveHistogram)
            toggleChip("LVL", isOn: $options.showHorizonLevel)
            toggleChip("ZEBRA", isOn: $options.showZebraStripes)
            toggleChip("PEAK", isOn: $options.showFocusPeaking)
        }
    }

    private func toggleChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(isOn.wrappedValue ? Color.yellow.opacity(0.28) : Color.black.opacity(0.45))
                )
                .foregroundStyle(isOn.wrappedValue ? .yellow : .white.opacity(0.85))
        }
        .buttonStyle(.plain)
    }
}
