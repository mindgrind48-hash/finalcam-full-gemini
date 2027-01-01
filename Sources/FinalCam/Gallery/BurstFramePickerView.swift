import ImageProcessing
import SwiftUI

/// Interactive Burst Frame Picker strip allowing users to inspect per-frame sharpness scores
/// and pin the sharpest un-blinked frame as the reference for HDR/MFSR re-merging.
public struct BurstFramePickerView: View {
    public let candidates: [BurstFrameCandidate]
    @Binding public var selectedReferenceIndex: Int
    public let onSelectReference: (Int) -> Void

    public init(
        candidates: [BurstFrameCandidate],
        selectedReferenceIndex: Binding<Int>,
        onSelectReference: @escaping (Int) -> Void = { _ in }
    ) {
        self.candidates = candidates
        self._selectedReferenceIndex = selectedReferenceIndex
        self.onSelectReference = onSelectReference
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Burst Frame Picker")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Text("Ref #\(selectedReferenceIndex + 1)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.yellow)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(candidates) { candidate in
                        let isSelected = candidate.frameIndex == selectedReferenceIndex
                        Button {
                            selectedReferenceIndex = candidate.frameIndex
                            onSelectReference(candidate.frameIndex)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text("#\(candidate.frameIndex + 1)")
                                        .font(.caption2.weight(.bold))
                                    if candidate.isRecommendedSharpest {
                                        Text("BEST")
                                            .font(.system(size: 9, weight: .black))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(Color.green, in: Capsule())
                                    }
                                }
                                Text(String(format: "%+.1f EV", candidate.evOffset))
                                    .font(.caption2.monospacedDigit())
                                Text(String(format: "Sharp %.2f", candidate.sharpnessScore * 100.0))
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(isSelected ? .black.opacity(0.75) : .white.opacity(0.65))
                            }
                            .foregroundStyle(isSelected ? .black : .white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(isSelected ? Color.yellow : Color.white.opacity(0.14))
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }
}
