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
        case .vivid:
            return Color.orange.opacity(0.06)
        case .crispWarm:
            return Color.amberPreviewTint
        case .softPortrait:
            return Color.pink.opacity(0.05)
        case .monochrome:
            return Color.gray.opacity(0.32)
        }
    }

    private var presetBlendMode: BlendMode {
        switch preset {
        case .monochrome:
            return .saturation
        default:
            return .softLight
        }
    }
}

private extension Color {
    static let amberPreviewTint = Color(red: 1.0, green: 0.72, blue: 0.35).opacity(0.09)
}
