import CoreGraphics
import ImageProcessing
import SwiftUI

/// Interactive 3-axis photographic style editor with preset selector, 2D Tone × Color drag pad,
/// intensity slider, and skin-undertone hue protection toggle.
public struct PhotographicStylePadView: View {
    @Binding public var parameters: PhotographicStyleParameters

    public init(parameters: Binding<PhotographicStyleParameters>) {
        self._parameters = parameters
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Photographic Style")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Reset") {
                    parameters = PhotographicStyleParameters()
                }
                .font(.caption.weight(.semibold))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotographicStylePreset.allCases) { preset in
                        let isSelected = parameters.preset == preset
                        Button {
                            var next = preset.defaultParameters
                            next.protectSkinUndertones = parameters.protectSkinUndertones
                            parameters = next
                        } label: {
                            Text(preset.displayName)
                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(isSelected ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                                )
                                .overlay(
                                    Capsule().stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // 2D Tone (Y) x Color (X) interactive control pad
            GeometryReader { geo in
                let size = geo.size
                let normX = (parameters.color + 1.0) * 0.5
                let normY = (1.0 - parameters.tone) * 0.5
                let handleX = CGFloat(normX) * size.width
                let handleY = CGFloat(normY) * size.height

                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.secondary.opacity(0.10))
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.secondary.opacity(0.28), lineWidth: 1)

                    // Center crosshairs
                    Path { p in
                        p.move(to: CGPoint(x: size.width * 0.5, y: 0))
                        p.addLine(to: CGPoint(x: size.width * 0.5, y: size.height))
                        p.move(to: CGPoint(x: 0, y: size.height * 0.5))
                        p.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
                    }
                    .stroke(Color.secondary.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.white, lineWidth: 2))
                        .position(x: handleX, y: handleY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let clampedX = min(max(value.location.x / max(size.width, 1), 0), 1)
                            let clampedY = min(max(value.location.y / max(size.height, 1), 0), 1)
                            parameters.color = Double(clampedX) * 2.0 - 1.0
                            parameters.tone = 1.0 - Double(clampedY) * 2.0
                            if parameters.paletteIntensity < 0.01 {
                                parameters.paletteIntensity = 0.85
                            }
                        }
                )
            }
            .frame(height: 140)
            .accessibilityLabel("Tone and Color control pad")

            HStack {
                Text(String(format: "Tone: %+d", Int((parameters.tone * 100.0).rounded())))
                Spacer()
                Text(String(format: "Color: %+d", Int((parameters.color * 100.0).rounded())))
                Spacer()
                Text(String(format: "Intensity: %d%%", Int((parameters.paletteIntensity * 100.0).rounded())))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            Slider(value: $parameters.paletteIntensity, in: 0.0...1.0, step: 0.01)

            Toggle("Protect Skin Undertones", isOn: $parameters.protectSkinUndertones)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
