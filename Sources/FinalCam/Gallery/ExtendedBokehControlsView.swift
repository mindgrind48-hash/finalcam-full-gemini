import Foundation
import ImageProcessing
import SwiftUI

/// Persists the user's last 12-parameter bokeh configuration when `rememberLastBokeh` is enabled.
public struct BokehPreferenceStore: Sendable {
    private let key = "com.mindgrind.freshcam.lastExtendedBokehParameters"

    public init() {}

    public func save(_ params: ExtendedBokehParameters) {
        guard params.rememberLastBokeh else { return }
        if let data = try? JSONEncoder().encode(params) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    public func load() -> ExtendedBokehParameters {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(ExtendedBokehParameters.self, from: data) else {
            return .defaults
        }
        return decoded
    }
}

/// Compact 12-parameter simulated bokeh control panel with framing zoom pills and Remember Last Bokeh.
public struct ExtendedBokehControlsView: View {
    @Binding public var parameters: ExtendedBokehParameters
    public let onCommit: () -> Void

    public init(
        parameters: Binding<ExtendedBokehParameters>,
        onCommit: @escaping () -> Void = {}
    ) {
        self._parameters = parameters
        self.onCommit = onCommit
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Simulated Optical Bokeh (12 Controls)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text(String(format: "ƒ/%.1f • %.0fmm", parameters.simulatedApertureFNumber, parameters.virtualFocalLengthMM))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.yellow)
            }

            HStack(spacing: 6) {
                Text("Framing")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
                ForEach(BokehFramingZoom.allCases) { zoom in
                    Button {
                        parameters.framingZoom = zoom
                        onCommit()
                    } label: {
                        Text(zoom.displayLabel)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(parameters.framingZoom == zoom ? .black : .white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                Capsule().fill(parameters.framingZoom == zoom ? Color.yellow : Color.white.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            sliderRow("Sim. Aperture", value: $parameters.simulatedApertureFNumber, range: 1.2...16.0, format: "ƒ/%.1f")
            sliderRow("Virtual Focal", value: $parameters.virtualFocalLengthMM, range: 24.0...200.0, format: "%.0f mm")
            sliderRow("Focus Plane", value: $parameters.focusDistance, range: 0.0...1.0, format: "%.2f")
            sliderRow("Focus Range", value: $parameters.focusRange, range: 0.02...0.50, format: "%.2f")
            sliderRow("Highlight Boost", value: $parameters.highlightBoost, range: 0.0...1.0, format: "%.2f")
            sliderRow("Bokeh Rim", value: $parameters.bokehRim, range: 0.0...1.0, format: "%.2f")
            sliderRow("Swirl", value: $parameters.bokehSwirl, range: 0.0...1.0, format: "%.2f")
            sliderRow("Cat's-Eye", value: $parameters.catEye, range: 0.0...1.0, format: "%.2f")
            sliderRow("Color Fringe", value: $parameters.colorFringe, range: 0.0...1.0, format: "%.2f")
            sliderRow("Flare", value: $parameters.flareStrength, range: 0.0...1.0, format: "%.2f")

            Toggle("Remember Last Bokeh", isOn: $parameters.rememberLastBokeh)
                .font(.caption)
                .tint(.yellow)
                .onChange(of: parameters.rememberLastBokeh) { _, _ in onCommit() }
        }
        .padding(12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: String
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 96, alignment: .leading)
            Slider(
                value: value,
                in: range,
                onEditingChanged: { editing in
                    if !editing { onCommit() }
                }
            )
            .tint(.yellow)
            Text(String(format: format, value.wrappedValue))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
        }
    }
}
