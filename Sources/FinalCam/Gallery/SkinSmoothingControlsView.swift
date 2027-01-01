import SwiftUI
import CoreGraphics
import ImageProcessing

/// Non-destructive editor controls for 3-Band Skin Smoothing (Base, Blemish, Pore),
/// master strength adjustment, landmark feature protection, and instant Original comparison.
public struct SkinSmoothingControlsView: View {
    @Binding public var parameters: SkinSmoothingEditParameters
    @Binding public var isShowingOriginal: Bool

    public init(
        parameters: Binding<SkinSmoothingEditParameters>,
        isShowingOriginal: Binding<Bool>
    ) {
        self._parameters = parameters
        self._isShowingOriginal = isShowingOriginal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("Skin Texture", isOn: $parameters.isEnabled)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button {
                    isShowingOriginal.toggle()
                } label: {
                    Text(isShowingOriginal ? "ORIGINAL" : "COMPARE")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(isShowingOriginal ? Color.orange.opacity(0.25) : Color.secondary.opacity(0.18))
                        )
                        .foregroundStyle(isShowingOriginal ? .orange : .primary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Toggle original image comparison")
            }

            if parameters.isEnabled {
                sliderRow(title: "Strength", value: $parameters.overallStrength, range: 0.0...1.0)
                sliderRow(title: "Base Evenness", value: $parameters.baseSmoothing, range: 0.0...1.0)
                sliderRow(title: "Blemish Reduction", value: $parameters.blemishReduction, range: 0.0...1.0)
                sliderRow(title: "Pore Retention", value: $parameters.poreRetention, range: 0.0...1.25)
                sliderRow(title: "Redness Control", value: $parameters.rednessReduction, range: 0.0...1.0)

                Toggle("Protect Eyes, Lips & Hair", isOn: $parameters.protectFacialFeatures)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sliderRow(title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((value.wrappedValue * 100.0).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: 0.01)
        }
    }
}
