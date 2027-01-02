import ImageProcessing
import SwiftUI

/// Lightweight non-interactive live viewfinder FX preview overlay providing approximate visual feedback
/// for active Look Presets, Process Zero, Handheld Long Exposure, and Night-in-Portrait modes
/// without mutating the underlying `AVCaptureVideoPreviewLayer` or captured sensor data.
public struct ViewfinderFXOverlayView: View {
    public let preset: ProcessingPreset
    public let isProcessZeroEnabled: Bool
    public let isLongExposureEnabled: Bool
    public let isNightInPortraitActive: Bool

    public init(
        preset: ProcessingPreset,
        isProcessZeroEnabled: Bool = false,
        isLongExposureEnabled: Bool = false,
        isNightInPortraitActive: Bool = false
    ) {
        self.preset = preset
        self.isProcessZeroEnabled = isProcessZeroEnabled
        self.isLongExposureEnabled = isLongExposureEnabled
        self.isNightInPortraitActive = isNightInPortraitActive
    }

    public var body: some View {
        ZStack {
            if !isProcessZeroEnabled, let tint = presetTintOverlay {
                tint
                    .ignoresSafeArea()
                    .blendMode(presetBlendMode)
            }

            if isLongExposureEnabled {
                RadialGradient(
                    colors: [.clear, .black.opacity(0.28)],
                    center: .center,
                    startRadius: 120,
                    endRadius: 420
                )
                .ignoresSafeArea()
            }

            if isNightInPortraitActive {
                LinearGradient(
                    colors: [Color.indigo.opacity(0.12), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var presetTintOverlay: Color? {
        switch preset {
        case .natural:
            return nil
        case .crispDetail:
            return Color.crispPreviewTint
        case .softPortrait:
            return Color.pink.opacity(0.05)
        case .filmicNeutral:
            return Color.filmicPreviewTint
        }
    }

    private var presetBlendMode: BlendMode {
        switch preset {
        case .natural, .crispDetail, .softPortrait:
            return .softLight
        case .filmicNeutral:
            return .overlay
        }
    }
}

private extension Color {
    static let crispPreviewTint = Color(red: 0.88, green: 0.94, blue: 1.0).opacity(0.06)
    static let filmicPreviewTint = Color(red: 1.0, green: 0.78, blue: 0.45).opacity(0.08)
}
