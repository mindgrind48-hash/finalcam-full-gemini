import CoreGraphics
import Foundation
import ImageProcessing
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Non-destructive photo editor with live Core Image preview, presets, undo/redo history,
/// press-and-hold Original comparison, JSON sidecar persistence, and Save Edited Copy.
public struct PhotoEditorView: View {
    @Environment(\.dismiss) private var dismiss

    let asset: GalleryAssetItem
    let libraryService: PhotoLibraryService
    let onSavedCopy: (() -> Void)?

    private let imageProcessor = ImageProcessingActor()
    private let recipeStore = EditRecipeStore()
    private let orchestrator = ComputationalCaptureOrchestrator()

    @State private var originalData: Data?
    @State private var originalPreview: UIImage?
    @State private var editedPreview: UIImage?
    @State private var history = EditHistoryStack()
    @State private var workingRecipe = ImageEditRecipe.identity
    @State private var isShowingOriginal: Bool = false
    @State private var isSplitWipeEnabled: Bool = false
    @State private var splitFraction: CGFloat = 0.5
    @State private var isLoading: Bool = true
    @State private var isSaving: Bool = false
    @State private var statusBanner: String?
    @State private var renderTask: Task<Void, Never>?
    @State private var customLUT: ParsedCubeLUT?
    @State private var isImportingCubeLUT: Bool = false
    @State private var stripGPSOnExport: Bool = false
    private let bokehStore = BokehPreferenceStore()
    @State private var extendedBokeh: ExtendedBokehParameters = BokehPreferenceStore().load()
    @State private var burstCandidates: [BurstFrameCandidate] = []
    @State private var selectedBurstReferenceIndex: Int = 1

    public init(
        asset: GalleryAssetItem,
        libraryService: PhotoLibraryService,
        onSavedCopy: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.libraryService = libraryService
        self.onSavedCopy = onSavedCopy
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                previewCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)

                if let statusBanner {
                    Text(statusBanner)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(Color.white.opacity(0.08))
                }

                editorControlsPanel
            }
            .background(Color.black)
            .navigationTitle("Edit Photo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        isSplitWipeEnabled.toggle()
                    } label: {
                        Image(systemName: isSplitWipeEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1")
                    }
                    .accessibilityLabel("Toggle Split-Screen Compare")

                    Menu {
                        Button("Copy Edit Recipe") {
                            EditRecipeClipboard.shared.copy(workingRecipe)
                            statusBanner = "Copied edit recipe to clipboard."
                        }
                        Button("Paste Edit Recipe") {
                            if let pasted = EditRecipeClipboard.shared.paste() {
                                workingRecipe = pasted
                                commitWorkingRecipe()
                                statusBanner = "Pasted edit recipe."
                            }
                        }
                        .disabled(!EditRecipeClipboard.shared.hasCopiedRecipe)
                        Toggle("Linear RAW Source (CIRAWFilter)", isOn: Binding(
                            get: { workingRecipe.useLinearRAWSource },
                            set: { newVal in
                                workingRecipe.useLinearRAWSource = newVal
                                commitWorkingRecipe()
                            }
                        ))
                        Toggle("Strip GPS Metadata on Export", isOn: $stripGPSOnExport)
                        Button("Import .cube 3D LUT...") {
                            isImportingCubeLUT = true
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }

                    Button {
                        performUndo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .disabled(!history.canUndo)

                    Button {
                        performRedo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .disabled(!history.canRedo)

                    Button(isSaving ? "Saving..." : "Save Copy") {
                        Task { await saveEditedCopy() }
                    }
                    .fontWeight(.semibold)
                    .disabled(isSaving || originalData == nil)
                }
            }
            .task(id: asset.id) {
                await loadInitialAsset()
            }
            .onDisappear {
                renderTask?.cancel()
            }
            .fileImporter(
                isPresented: $isImportingCubeLUT,
                allowedContentTypes: [UTType(filenameExtension: "cube") ?? .plainText, .data],
                allowsMultipleSelection: false
            ) { result in
                handleCubeLUTImport(result)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var previewCanvas: some View {
        ZStack {
            if isLoading {
                ProgressView("Loading Original...")
            } else if let orig = originalPreview {
                SplitCompareZoomCanvas(
                    originalImage: orig,
                    editedImage: editedPreview ?? orig,
                    isSplitWipeEnabled: $isSplitWipeEnabled,
                    splitFraction: $splitFraction,
                    isShowingOriginalHold: $isShowingOriginal
                )
            } else {
                ContentUnavailableView(
                    "Unable to Load Photo",
                    systemImage: "exclamationmark.triangle",
                    description: Text("Original image bytes could not be read from Photo Library.")
                )
            }

            VStack {
                HStack {
                    if isShowingOriginal {
                        Text("ORIGINAL")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.yellow, in: Capsule())
                    } else if !workingRecipe.isIdentity {
                        Text("EDITED • NON-DESTRUCTIVE")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.65), in: Capsule())
                    }
                    Spacer()
                    Text(asset.resolutionLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())
                }
                .padding(12)

                Spacer()

                Text("Press and hold photo to compare Original")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.bottom, 8)
            }
        }
    }

    private var editorControlsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Presets row
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ProcessingPreset.allCases) { preset in
                            Button {
                                applyPreset(preset)
                            } label: {
                                Text(preset.displayName)
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        workingRecipe == preset.recipe
                                            ? Color.yellow
                                            : Color.white.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(workingRecipe == preset.recipe ? .black : .white)
                            }
                        }

                        Button("Reset") {
                            resetRecipe()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.red.opacity(0.25), in: Capsule())
                        .foregroundStyle(.white)
                        .disabled(workingRecipe.isIdentity)
                    }
                    .padding(.horizontal, 14)
                }

                // Film Looks, Halation & Geometry (Phase 20)
                DisclosureGroup("Film Looks, Halation & Geometry") {
                    phase20FilmAndGeometrySection
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)

                // Pro Lab: Style, Skin & Optical Bokeh (Phases 11-14)
                DisclosureGroup("Pro Lab • Style, Skin & Bokeh") {
                    AdvancedEditorPanelView(
                        recipe: $workingRecipe,
                        isShowingOriginal: $isShowingOriginal
                    )
                    .onChange(of: workingRecipe) { _, _ in
                        commitWorkingRecipe()
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)

                // Simulated Optical Bokeh (12-Parameter Vogel Spiral Controls)
                DisclosureGroup("Simulated Optical Bokeh (12 Controls)") {
                    ExtendedBokehControlsView(
                        parameters: $extendedBokeh,
                        onCommit: {
                            bokehStore.save(extendedBokeh)
                            var refocus = workingRecipe.depthRefocus ?? DepthRefocusEditParameters()
                            refocus.isEnabled = true
                            refocus.simulatedApertureFStop = extendedBokeh.simulatedApertureFNumber
                            workingRecipe.depthRefocus = refocus
                            commitWorkingRecipe()
                            statusBanner = String(
                                format: "Bokeh updated: ƒ/%.1f • %.0fmm",
                                extendedBokeh.simulatedApertureFNumber,
                                extendedBokeh.virtualFocalLengthMM
                            )
                        }
                    )
                    .padding(.top, 6)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)

                // Burst Frame Sharpness Picker (only shown when real multi-frame burst candidates exist)
                if !burstCandidates.isEmpty {
                    DisclosureGroup("Burst Frame Picker") {
                        BurstFramePickerView(
                            candidates: burstCandidates,
                            selectedReferenceIndex: $selectedBurstReferenceIndex,
                            onSelectReference: { index in
                                statusBanner = "Pinned burst frame #\(index + 1) as merge reference."
                            }
                        )
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                }

                // Tone & Color Sliders
                VStack(spacing: 10) {
                    editorSlider(title: "Exposure", value: $workingRecipe.exposureEV, range: -2.0...2.0, format: "%+.2f EV")
                    editorSlider(title: "Highlights", value: $workingRecipe.highlights, range: -1.0...1.0, format: "%+.2f")
                    editorSlider(title: "Shadows", value: $workingRecipe.shadows, range: -1.0...1.0, format: "%+.2f")
                    editorSlider(title: "Contrast", value: $workingRecipe.contrast, range: 0.75...1.35, format: "%.2f")
                    editorSlider(title: "Vibrance", value: $workingRecipe.vibrance, range: -1.0...1.0, format: "%+.2f")
                    editorSlider(title: "Warmth", value: $workingRecipe.warmthKelvinShift, range: -1500.0...1500.0, format: "%+.0f K")
                    editorSlider(title: "Tint", value: $workingRecipe.tintShift, range: -50.0...50.0, format: "%+.0f")
                    editorSlider(title: "Sharpening", value: $workingRecipe.sharpening, range: 0.0...1.0, format: "%.2f")
                    editorSlider(title: "Noise Reduction", value: $workingRecipe.noiseReduction, range: 0.0...1.0, format: "%.2f")
                    editorSlider(title: "Film Grain", value: $workingRecipe.filmGrain, range: 0.0...1.0, format: "%.2f")
                    editorSlider(title: "Skin Smoothing", value: $workingRecipe.skinSmoothing, range: 0.0...1.0, format: "%.2f")
                    editorSlider(title: "Texture Protection", value: $workingRecipe.textureProtection, range: 0.0...1.0, format: "%.2f")
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 16)
            }
            .padding(.top, 12)
        }
        .frame(maxHeight: 280)
        .background(Color(white: 0.08))
    }

    private func editorSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: String
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: value,
                in: range,
                onEditingChanged: { editing in
                    if !editing {
                        commitWorkingRecipe()
                    }
                }
            )
            .tint(.yellow)
            .onChange(of: value.wrappedValue) { _, _ in
                schedulePreviewRender()
            }
        }
    }

    private func loadInitialAsset() async {
        isLoading = true
        statusBanner = nil

        let loadedData = await libraryService.loadOriginalPhotoData(for: asset.id)
        let savedRecipe = await recipeStore.loadRecipe(for: asset.id)

        originalData = loadedData
        history = EditHistoryStack(initialRecipe: savedRecipe)
        workingRecipe = savedRecipe

        if let loadedData {
            if let baseCG = await imageProcessor.renderCGImage(
                from: loadedData,
                recipe: .identity,
                maxDimension: 1400
            ) {
                originalPreview = UIImage(cgImage: baseCG)
            } else {
                originalPreview = UIImage(data: loadedData)
            }
            await renderPreviewNow(recipe: savedRecipe)
        }

        isLoading = false
    }

    private func applyPreset(_ preset: ProcessingPreset) {
        workingRecipe = preset.recipe
        commitWorkingRecipe()
    }

    private func resetRecipe() {
        workingRecipe = history.resetToOriginal()
        persistAndRender(recipe: workingRecipe)
    }

    private func performUndo() {
        workingRecipe = history.undo()
        persistAndRender(recipe: workingRecipe)
    }

    private func performRedo() {
        workingRecipe = history.redo()
        persistAndRender(recipe: workingRecipe)
    }

    private func commitWorkingRecipe() {
        history.push(workingRecipe)
        workingRecipe = history.currentRecipe
        persistAndRender(recipe: workingRecipe)
    }

    private func persistAndRender(recipe: ImageEditRecipe) {
        let assetID = asset.id
        Task {
            try? await recipeStore.saveRecipe(recipe, for: assetID)
        }
        schedulePreviewRender()
    }

    private func schedulePreviewRender() {
        renderTask?.cancel()
        let snapshot = workingRecipe
        renderTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled else { return }
            await renderPreviewNow(recipe: snapshot)
        }
    }

    private func renderPreviewNow(recipe: ImageEditRecipe) async {
        guard let originalData else { return }
        if recipe.isIdentity && customLUT == nil {
            editedPreview = originalPreview
            return
        }
        if let renderedCG = await imageProcessor.renderCGImage(
            from: originalData,
            recipe: recipe,
            maxDimension: 1400,
            customLUT: customLUT
        ) {
            editedPreview = UIImage(cgImage: renderedCG)
        }
    }

    private func saveEditedCopy() async {
        guard let originalData, !isSaving else { return }
        isSaving = true
        statusBanner = nil
        defer { isSaving = false }

        do {
            try await recipeStore.saveRecipe(workingRecipe, for: asset.id)
            let useOrchestratorSkin = workingRecipe.skinProcessing?.isEffectivelyActive == true
            var baseRecipe = workingRecipe
            if useOrchestratorSkin {
                // Avoid double skin smoothing: let orchestrator.applyProSkinProcessing handle Pro skin pass once.
                baseRecipe.skinProcessing = nil
            }
            guard var jpegData = await imageProcessor.renderJPEGData(
                from: originalData,
                recipe: baseRecipe,
                compressionQuality: 0.94,
                customLUT: customLUT,
                preserveMetadata: true,
                stripGPS: stripGPSOnExport
            ) else {
                statusBanner = "Could not render edited JPEG."
                return
            }
            if let skinParams = workingRecipe.skinProcessing, skinParams.isEffectivelyActive,
               let skinProcessed = await orchestrator.applyProSkinProcessing(
                   jpegData: jpegData,
                   parameters: skinParams,
                   stripGPS: stripGPSOnExport
               ) {
                jpegData = skinProcessed
            }
            _ = try await libraryService.saveEditedCopy(jpegData: jpegData, sourceIdentifier: asset.id)
            statusBanner = "Saved edited copy to FinalCam album (original untouched)."
            onSavedCopy?()
        } catch {
            statusBanner = error.localizedDescription
        }
    }

    private var phase20FilmAndGeometrySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        isImportingCubeLUT = true
                    } label: {
                        Label(customLUT?.title ?? "Import .cube", systemImage: "cube.transparent")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(workingRecipe.filmLook?.preset == .customCube ? .black : .cyan)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(
                                    workingRecipe.filmLook?.preset == .customCube
                                        ? Color.cyan
                                        : Color.cyan.opacity(0.18)
                                )
                            )
                    }
                    .buttonStyle(.plain)

                    ForEach(FilmLookPreset.builtInLooks) { look in
                        let isSelected = (workingRecipe.filmLook?.preset ?? .none) == look
                        Button {
                            var current = workingRecipe.filmLook ?? FilmLookParameters()
                            current.preset = look
                            workingRecipe.filmLook = current
                            commitWorkingRecipe()
                        } label: {
                            Text(look.displayName)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(isSelected ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(isSelected ? Color.yellow : Color.white.opacity(0.14))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Text("Halation")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 96, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { workingRecipe.filmLook?.halationStrength ?? 0.0 },
                        set: { val in
                            var current = workingRecipe.filmLook ?? FilmLookParameters()
                            current.halationStrength = val
                            workingRecipe.filmLook = current
                            schedulePreviewRender()
                        }
                    ),
                    in: 0.0...1.0,
                    onEditingChanged: { editing in
                        if !editing { commitWorkingRecipe() }
                    }
                )
                .tint(.orange)
            }

            HStack {
                Text(String(format: "Straighten %+.1f°", workingRecipe.geometry?.straightenDegrees ?? 0.0))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 96, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { workingRecipe.geometry?.straightenDegrees ?? 0.0 },
                        set: { val in
                            var g = workingRecipe.geometry ?? GeometryEditParameters()
                            g.straightenDegrees = val
                            workingRecipe.geometry = g
                            schedulePreviewRender()
                        }
                    ),
                    in: -15.0...15.0,
                    onEditingChanged: { editing in
                        if !editing { commitWorkingRecipe() }
                    }
                )
                .tint(.yellow)
            }

            HStack {
                Text("V-Perspective")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 96, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { workingRecipe.geometry?.verticalPerspective ?? 0.0 },
                        set: { val in
                            var g = workingRecipe.geometry ?? GeometryEditParameters()
                            g.verticalPerspective = val
                            workingRecipe.geometry = g
                            schedulePreviewRender()
                        }
                    ),
                    in: -1.0...1.0,
                    onEditingChanged: { editing in
                        if !editing { commitWorkingRecipe() }
                    }
                )
                .tint(.cyan)
            }
        }
        .padding(.top, 8)
    }

    private func handleCubeLUTImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            statusBanner = "LUT import failed: \(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            let didStart = url.startAccessingSecurityScopedResource()
            defer {
                if didStart { url.stopAccessingSecurityScopedResource() }
            }
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  let parsed = ParsedCubeLUT.parse(
                    cubeText: text,
                    fallbackTitle: url.deletingPathExtension().lastPathComponent
                  ) else {
                statusBanner = "Invalid or unsupported .cube 3D LUT file."
                return
            }
            customLUT = parsed
            var look = workingRecipe.filmLook ?? FilmLookParameters()
            look.preset = .customCube
            look.intensity = max(look.intensity, 0.85)
            look.customLUTName = parsed.title
            workingRecipe.filmLook = look
            commitWorkingRecipe()
            statusBanner = "Loaded .cube LUT: \(parsed.title) (\(parsed.dimension)³)"
        }
    }
}
