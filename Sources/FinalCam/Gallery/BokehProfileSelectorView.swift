import SwiftUI
import CoreGraphics
import ImageProcessing

/// Non-destructive optical bokeh profile selector for the FinalCam editor.
/// Displays all 8 physically modeled lens PSF profiles with live-drawn aperture icons.
public struct BokehProfileSelectorView: View {
    @Binding public var selectedProfile: OpticalBokehProfile
    @Binding public var simulatedApertureFStop: Double

    public init(
        selectedProfile: Binding<OpticalBokehProfile>,
        simulatedApertureFStop: Binding<Double>
    ) {
        self._selectedProfile = selectedProfile
        self._simulatedApertureFStop = simulatedApertureFStop
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Optical Bokeh Profile")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text(String(format: "f/%.1f", simulatedApertureFStop))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(OpticalBokehProfile.allCases) { profile in
                        let isSelected = profile == selectedProfile
                        Button {
                            selectedProfile = profile
                        } label: {
                            VStack(spacing: 6) {
                                BokehPSFBadgeView(profile: profile, isSelected: isSelected)
                                    .frame(width: 44, height: 44)
                                Text(profile.displayName)
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(profile.displayName): \(profile.opticalSummary)")
                    }
                }
            }

            Text(selectedProfile.opticalSummary)
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Text("Aperture")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $simulatedApertureFStop, in: 1.4...16.0, step: 0.1)
            }
        }
    }
}

/// Renders a miniature optical aperture glyph representing each profile's PSF shape.
private struct BokehPSFBadgeView: View {
    let profile: OpticalBokehProfile
    let isSelected: Bool

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 6)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = min(rect.width, rect.height) * 0.5
            let strokeColor: Color = isSelected ? .accentColor : .primary
            let fillColor: Color = strokeColor.opacity(0.28)

            switch profile {
            case .planar:
                let circle = Path(ellipseIn: rect)
                context.fill(circle, with: .color(fillColor))
                context.stroke(circle, with: .color(strokeColor), lineWidth: 1.5)
            case .sonnar:
                let outer = Path(ellipseIn: rect)
                let inner = Path(ellipseIn: rect.insetBy(dx: 5, dy: 5))
                context.fill(outer, with: .color(fillColor.opacity(0.6)))
                context.fill(inner, with: .color(strokeColor.opacity(0.45)))
                context.stroke(outer, with: .color(strokeColor), lineWidth: 1.2)
            case .biotarSwirl:
                let catEye = Path(ellipseIn: CGRect(x: center.x - radius * 0.65, y: center.y - radius, width: radius * 1.3, height: radius * 2.0))
                var rotated = context
                rotated.translateBy(x: center.x, y: center.y)
                rotated.rotate(by: .degrees(32))
                rotated.translateBy(x: -center.x, y: -center.y)
                rotated.fill(catEye, with: .color(fillColor))
                rotated.stroke(catEye, with: .color(strokeColor), lineWidth: 1.5)
            case .distagonHexagonal:
                let hex = polygonPath(center: center, radius: radius, sides: 6, rotation: .pi / 6.0)
                context.fill(hex, with: .color(fillColor))
                context.stroke(hex, with: .color(strokeColor), lineWidth: 1.5)
            case .bSpeedTriangular:
                let tri = polygonPath(center: center, radius: radius, sides: 3, rotation: -.pi / 2.0)
                context.fill(tri, with: .color(fillColor))
                context.stroke(tri, with: .color(strokeColor), lineWidth: 1.5)
            case .cinematicOval:
                let oval = Path(ellipseIn: CGRect(x: center.x - radius * 0.52, y: center.y - radius, width: radius * 1.04, height: radius * 2.0))
                context.fill(oval, with: .color(fillColor))
                context.stroke(oval, with: .color(strokeColor), lineWidth: 1.5)
            case .cineFlareAnamorphic:
                let oval = Path(ellipseIn: CGRect(x: center.x - radius * 0.54, y: center.y - radius, width: radius * 1.08, height: radius * 2.0))
                context.fill(oval, with: .color(fillColor))
                context.stroke(oval, with: .color(strokeColor), lineWidth: 1.5)
                var streak = Path()
                streak.move(to: CGPoint(x: 2, y: center.y))
                streak.addLine(to: CGPoint(x: size.width - 2, y: center.y))
                context.stroke(streak, with: .color(Color.cyan), lineWidth: 2.0)
            case .mirotarMirrorRing:
                let outer = Path(ellipseIn: rect)
                let inner = Path(ellipseIn: rect.insetBy(dx: radius * 0.54, dy: radius * 0.54))
                context.stroke(outer, with: .color(strokeColor), lineWidth: 2.0)
                context.stroke(inner, with: .color(strokeColor), lineWidth: 1.5)
            }
        }
    }

    private func polygonPath(center: CGPoint, radius: CGFloat, sides: Int, rotation: CGFloat) -> Path {
        var path = Path()
        for i in 0..<sides {
            let angle = rotation + CGFloat(i) * (2.0 * .pi / CGFloat(sides))
            let pt = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        path.closeSubpath()
        return path
    }
}
