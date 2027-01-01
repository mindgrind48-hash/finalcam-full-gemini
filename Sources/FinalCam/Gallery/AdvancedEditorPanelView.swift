import ImageProcessing
import SwiftUI

/// Active non-destructive module tab inside `AdvancedEditorPanelView`.
public enum AdvancedEditorModule: String, CaseIterable, Identifiable, Sendable {
    case style = "Style"
    case skin = "Skin"
    case bokeh = "Bokeh"

    public var id: String { rawValue }
}

/// Unified non-destructive advanced editor panel uniting Photographic Styles (Phase 14),
/// Three-Band Skin Smoothing (Phase 12), and Optical Bokeh Profiles (Phase 11) on `ImageEditRecipe`.
public struct AdvancedEditorPanelView: View {
    @Binding public var recipe: ImageEditRecipe
    @Binding public var isShowingOriginal: Bool
    @State private var activeModule: AdvancedEditorModule = .style

    public init(
        recipe: Binding<ImageEditRecipe>,
        isShowingOriginal: Binding<Bool>
    ) {
        self._recipe = recipe
        self._isShowingOriginal = isShowingOriginal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Module", selection: $activeModule) {
                ForEach(AdvancedEditorModule.allCases) { module in
                    Text(module.rawValue).tag(module)
                }
            }
            .pickerStyle(.segmented)

            switch activeModule {
            case .style:
                PhotographicStylePadView(parameters: styleBinding)
            case .skin:
                SkinSmoothingControlsView(
                    parameters: skinBinding,
                    isShowingOriginal: $isShowingOriginal
                )
            case .bokeh:
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Simulated Optical Bokeh", isOn: bokehEnabledBinding)
                        .font(.subheadline.weight(.semibold))
                    if recipe.depthRefocus?.isEnabled == true {
                        BokehProfileSelectorView(
                            selectedProfile: bokehProfileBinding,
                            simulatedApertureFStop: bokehApertureBinding
                        )
                    } else {
                        Text("Enable simulated optical bokeh to choose among 8 lens PSF profiles and adjust simulated aperture without modifying the original photo.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var styleBinding: Binding<PhotographicStyleParameters> {
        Binding(
            get: { recipe.photographicStyle ?? PhotographicStyleParameters() },
            set: { recipe.photographicStyle = $0 }
        )
    }

    private var skinBinding: Binding<SkinSmoothingEditParameters> {
        Binding(
            get: { recipe.skinProcessing ?? SkinSmoothingEditParameters() },
            set: { recipe.skinProcessing = $0 }
        )
    }

    private var bokehEnabledBinding: Binding<Bool> {
        Binding(
            get: { recipe.depthRefocus?.isEnabled ?? false },
            set: { enabled in
                var current = recipe.depthRefocus ?? DepthRefocusEditParameters()
                current.isEnabled = enabled
                recipe.depthRefocus = current
            }
        )
    }

    private var bokehProfileBinding: Binding<OpticalBokehProfile> {
        Binding(
            get: { recipe.depthRefocus?.bokehProfile ?? .planar },
            set: { profile in
                var current = recipe.depthRefocus ?? DepthRefocusEditParameters(isEnabled: true)
                current.bokehProfile = profile
                recipe.depthRefocus = current
            }
        )
    }

    private var bokehApertureBinding: Binding<Double> {
        Binding(
            get: { recipe.depthRefocus?.simulatedApertureFStop ?? 2.8 },
            set: { fStop in
                var current = recipe.depthRefocus ?? DepthRefocusEditParameters(isEnabled: true)
                current.simulatedApertureFStop = fStop
                recipe.depthRefocus = current
            }
        )
    }
}
