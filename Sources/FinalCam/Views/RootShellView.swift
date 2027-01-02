import CameraEngine
import CoreGraphics
import ImageProcessing
import SharedCore
import SwiftUI

private enum CameraControlDrawer: Equatable {
    case zoom
    case manualFocus
    case exposureAndWB
    case portrait
}

/// Root navigation shell gating the live camera viewfinder behind `PermissionManager`.
public struct RootShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var permissions: PermissionManager

    @State private var cameraViewModel = CameraViewModel()
    @State private var thermalPolicy: ThermalPolicy = ThermalPolicy.current()
    @State private var isShowingGallery: Bool = false
    @State private var isShowingModelLab: Bool = false
    @State private var isShowingSettings: Bool = false

    private var isAnySheetPresented: Bool {
        isShowingGallery || isShowingModelLab || isShowingSettings
    }
    @State private var activeDrawer: CameraControlDrawer? = nil
    @State private var upperDeckTab: UpperControlDeckTab? = nil

    public init(permissions: PermissionManager) {
        self.permissions = permissions
    }

    public var body: some View {
        Group {
            if permissions.canRunCamera {
                liveCameraView
            } else {
                PermissionGateView(permissions: permissions)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                permissions.refreshStatuses()
                thermalPolicy = ThermalPolicy.current()
                if permissions.canRunCamera && !isAnySheetPresented {
                    Task { await cameraViewModel.start() }
                }
            case .background:
                Task { await cameraViewModel.stop() }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalPolicy = ThermalPolicy.current()
        }
        .sheet(isPresented: $isShowingGallery) {
            BasicGalleryView(libraryService: cameraViewModel.libraryService)
        }
        .sheet(isPresented: $isShowingModelLab) {
            ModelLabView()
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsAndDiagnosticsView()
        }
        .onChange(of: isAnySheetPresented) { _, presented in
            if presented {
                cameraViewModel.cancelCountdown()
                Task { await cameraViewModel.stop() }
            } else if scenePhase == .active && permissions.canRunCamera {
                Task { await cameraViewModel.start() }
            }
        }
    }

    private var liveCameraView: some View {
        ZStack {
            CameraPreviewView(
                session: cameraViewModel.captureSession,
                onFocusTap: { normalized, screenPoint in
                    Task {
                        await cameraViewModel.focusAt(
                            normalizedPoint: normalized,
                            screenPoint: screenPoint,
                            lock: false
                        )
                    }
                },
                onFocusLock: { normalized, screenPoint in
                    Task {
                        await cameraViewModel.focusAt(
                            normalizedPoint: normalized,
                            screenPoint: screenPoint,
                            lock: true
                        )
                    }
                },
                onHardwareShutter: {
                    cameraViewModel.handleHardwareShutter()
                }
            )
            .ignoresSafeArea()
            .gesture(
                MagnifyGesture()
                    .onChanged { value in
                        let scale = Double(value.magnification)
                        Task { await cameraViewModel.updatePinchZoom(magnification: scale) }
                    }
                    .onEnded { _ in
                        cameraViewModel.endPinchZoom()
                    }
            )

            ViewfinderFXOverlayView(
                preset: cameraViewModel.activeLookPreset,
                isProcessZeroEnabled: cameraViewModel.isProcessZeroEnabled,
                isLongExposureEnabled: cameraViewModel.isLongExposureEnabled,
                isNightInPortraitActive: cameraViewModel.isNightInPortraitActive
            )

            if cameraViewModel.proOverlayOptions.showFocusPeaking,
               let peakingMap = cameraViewModel.liveTelemetry.focusPeaking {
                FocusPeakingCanvasOverlay(
                    peakingMap: peakingMap,
                    threshold: 0.25,
                    tintColor: .cyan
                )
            }

            if cameraViewModel.proOverlayOptions.showZebraStripes {
                ZebraClippingBannerOverlay(snapshot: cameraViewModel.liveTelemetry.histogram)
            }

            if cameraViewModel.captureMode == .photo {
                AspectRatioMaskOverlay(aspectRatio: cameraViewModel.aspectRatio)
                    .ignoresSafeArea()
            }

            ViewfinderGridOverlay(
                mode: cameraViewModel.gridMode,
                aspectRatio: cameraViewModel.captureMode == .photo ? cameraViewModel.aspectRatio : .sixteenByNine
            )
            .ignoresSafeArea()

            if cameraViewModel.proOverlayOptions.showHorizonLevel {
                HorizonLevelOverlayView(state: cameraViewModel.motionTelemetry.horizonLevel)
                    .allowsHitTesting(false)
            }

            if let reticlePoint = cameraViewModel.focusReticlePoint {
                focusReticleOverlay(at: reticlePoint, locked: cameraViewModel.isFocusReticleLocked)
            }

            if let remaining = cameraViewModel.countdownRemaining {
                CountdownOverlayView(secondsRemaining: remaining)
            }

            if cameraViewModel.showShutterFlash {
                Color.black.opacity(0.75)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topStatusBar
                Spacer()
                if cameraViewModel.isPinchingZoom {
                    Text(cameraViewModel.formattedDisplayZoom)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.yellow)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.65), in: Capsule())
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }
                if activeDrawer == .manualFocus {
                    manualFocusBar
                }
                if activeDrawer == .zoom && cameraViewModel.canZoom {
                    precisionZoomSlider
                }
                if activeDrawer == .exposureAndWB {
                    exposureAndWhiteBalanceDrawer
                }
                if activeDrawer == .portrait {
                    portraitSimulatedApertureDrawer
                }
                zoomPresetBar
                bottomCaptureDock
            }
        }
        .task {
            await cameraViewModel.start()
        }
    }

    private func toggleDrawer(_ drawer: CameraControlDrawer) {
        withAnimation(.easeInOut(duration: 0.18)) {
            activeDrawer = (activeDrawer == drawer) ? nil : drawer
        }
    }

    private func focusReticleOverlay(at point: CGPoint, locked: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(locked ? Color.yellow : Color.white, lineWidth: locked ? 2.2 : 1.6)
            .frame(width: 72, height: 72)
            .overlay(
                Circle()
                    .fill(locked ? Color.yellow : Color.white)
                    .frame(width: 4, height: 4)
            )
            .position(point)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var topStatusBar: some View {
        VStack(spacing: 8) {
            HStack {
                lensPickerMenu

                Spacer()

                if cameraViewModel.isRecordingVideo {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(.red)
                            .frame(width: 8, height: 8)
                        Text(cameraViewModel.formattedRecordingDuration)
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.red.opacity(0.8), in: Capsule())
                } else if let focusBadge = cameraViewModel.focusModeBadge {
                    Button {
                        Task { await cameraViewModel.resetAutoFocus() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(focusBadge)
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption2)
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.yellow, in: Capsule())
                    }
                    .accessibilityLabel("Reset Auto Focus")
                }

                if let caps = cameraViewModel.capabilities {
                    Text(String(format: "ƒ/%.2f", caps.activeLens.physicalApertureFNumber))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                }

                Button {
                    isShowingModelLab = true
                } label: {
                    Text("Lab")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.55), in: Capsule())
                }

                Button {
                    isShowingSettings = true
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Settings and Diagnostics")

                captureModeSwitcher
            }

            if cameraViewModel.captureMode == .photo {
                UpperControlDeckView(
                    selectedTab: $upperDeckTab,
                    selectedHDREngine: $cameraViewModel.selectedHDREngine,
                    dualZonePlan: cameraViewModel.dualZoneAIHDRPlan,
                    onSelectEngine: { engine in
                        cameraViewModel.selectHDREngine(engine)
                    }
                )
                quickOptionsToolbar
            } else {
                videoSettingsToolbar
            }

            if cameraViewModel.isFrontCameraActive {
                frontCameraToolbar
            }

            if cameraViewModel.capabilities != nil {
                HStack(spacing: 8) {
                    Text(cameraViewModel.exposurePriorityMode.displayBadge)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(cameraViewModel.exposurePriorityMode == .auto ? .white.opacity(0.85) : .yellow)
                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Text(cameraViewModel.exposureSummaryBadge)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualExposureActive ? .yellow : .white.opacity(0.85))
                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Text(cameraViewModel.isManualWhiteBalanceActive ? cameraViewModel.formattedKelvin : "AWB")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualWhiteBalanceActive ? .yellow : .white.opacity(0.85))
                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Text(cameraViewModel.motionTelemetry.stability.displayBadge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(cameraViewModel.motionTelemetry.isSteadyForCapture ? .green : .orange)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.black.opacity(0.45), in: Capsule())

                HStack(alignment: .top, spacing: 10) {
                    ProOverlayToolbarView(options: $cameraViewModel.proOverlayOptions)
                        .onChange(of: cameraViewModel.proOverlayOptions) { _, _ in
                            Task { await cameraViewModel.syncProOverlayTelemetryConfig() }
                        }

                    Spacer()

                    if cameraViewModel.proOverlayOptions.showLiveHistogram {
                        LiveHistogramOverlayView(snapshot: cameraViewModel.liveTelemetry.histogram)
                    }
                }
                .padding(.horizontal, 12)

                if cameraViewModel.proOverlayOptions.showFocusPeaking,
                   let peaking = cameraViewModel.liveTelemetry.focusPeaking {
                    Text(String(format: "PEAK EDGE %.0f%%", peaking.peakEdgeFraction * 100.0))
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.5), in: Capsule())
                }
            }

            if let notice = thermalPolicy.userNotice {
                Text(notice)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.yellow, in: Capsule())
            }

            if let errorBanner = cameraViewModel.errorBanner {
                Text(errorBanner)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.red.opacity(0.85), in: Capsule())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var captureModeSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(CaptureMode.allCases, id: \.self) { mode in
                let selected = cameraViewModel.captureMode == mode
                Button {
                    Task { await cameraViewModel.setCaptureMode(mode) }
                } label: {
                    Text(mode.displayLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(selected ? (mode == .video ? .red : .yellow) : .white.opacity(0.75))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(selected ? .black.opacity(0.8) : .clear, in: Capsule())
                }
                .disabled(cameraViewModel.isRecordingVideo || cameraViewModel.isCapturing)
            }
        }
        .padding(2)
        .background(.black.opacity(0.5), in: Capsule())
    }

    private var videoSettingsToolbar: some View {
        let video = cameraViewModel.videoCapabilities
        return HStack(spacing: 8) {
            Button {
                Task { await cameraViewModel.cycleVideoResolution() }
            } label: {
                Text(video.activeResolution.displayLabel)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .disabled(cameraViewModel.isRecordingVideo || video.supportedResolutions.count <= 1)
            .accessibilityLabel("Video Resolution \(video.activeResolution.displayLabel)")

            Button {
                Task { await cameraViewModel.cycleVideoFrameRate() }
            } label: {
                Text(video.activeFrameRate.displayLabel)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .disabled(cameraViewModel.isRecordingVideo || video.supportedFrameRates.count <= 1)
            .accessibilityLabel("Video Frame Rate \(video.activeFrameRate.displayLabel)")

            Button {
                Task { await cameraViewModel.cycleVideoCodec() }
            } label: {
                Text(video.activeCodec.displayLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .disabled(cameraViewModel.isRecordingVideo || video.supportedCodecs.count <= 1)
            .accessibilityLabel("Video Codec \(video.activeCodec.displayLabel)")

            HStack(spacing: 4) {
                Image(systemName: video.isAudioAttached ? "mic.fill" : "mic.slash.fill")
                Text(video.isAudioAttached ? "Audio" : "No Mic")
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(video.isAudioAttached ? .white.opacity(0.85) : .white.opacity(0.5))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(.black.opacity(0.45), in: Capsule())
        }
    }

    private var frontCameraToolbar: some View {
        HStack(spacing: 8) {
            if let mpBadge = cameraViewModel.frontResolutionBadge {
                Text(mpBadge)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.5), in: Capsule())
            }

            Button {
                Task { await cameraViewModel.toggleCenterStage() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person.crop.rectangle.stack")
                    Text(
                        cameraViewModel.supportsCenterStage
                        ? (cameraViewModel.isCenterStageEnabled ? "Center Stage On" : "Center Stage Off")
                        : "Center Stage N/A"
                    )
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(
                    !cameraViewModel.supportsCenterStage
                    ? .white.opacity(0.45)
                    : (cameraViewModel.isCenterStageEnabled ? .yellow : .white)
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .disabled(!cameraViewModel.supportsCenterStage)
            .accessibilityLabel("Toggle Center Stage")

            Button {
                Task { await cameraViewModel.toggleMirrorFrontPhotos() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    Text(cameraViewModel.isMirrorFrontPhotosEnabled ? "Mirror On" : "Mirror Off")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(cameraViewModel.isMirrorFrontPhotosEnabled ? .yellow : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Toggle Front Photo Mirroring")
        }
    }

    private var quickOptionsToolbar: some View {
        let formatCaps = cameraViewModel.photoFormatCapabilities
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
            // Photo output format selector (HEIF / JPEG / RAW / ProRAW)
            Button {
                Task { await cameraViewModel.cyclePhotoFormat() }
            } label: {
                Text(formatCaps.activeFormat.displayLabel)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(formatCaps.activeFormat.isRawContainer ? .yellow : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .disabled(formatCaps.supportedFormats.count <= 1 || cameraViewModel.isCapturing)
            .accessibilityLabel("Photo Format \(formatCaps.activeFormat.displayLabel)")

            // Multi-frame computational mode selector (Std / HDR / Night — disabled in RAW/ProRAW)
            Button {
                cameraViewModel.cycleComputationalMode()
            } label: {
                Text(cameraViewModel.computationalMode.displayLabel)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(
                        !cameraViewModel.isComputationalModeAvailable
                        ? .white.opacity(0.45)
                        : (cameraViewModel.computationalMode == .standard ? .white : .yellow)
                    )
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .disabled(!cameraViewModel.isComputationalModeAvailable || cameraViewModel.isCapturing)
            .accessibilityLabel("Computational Mode \(cameraViewModel.computationalMode.displayLabel)")

            // Non-destructive look preset selector (Natural / Crisp / Portrait / Filmic)
            Button {
                cameraViewModel.cycleLookPreset()
            } label: {
                Text(cameraViewModel.activeLookPreset.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(cameraViewModel.activeLookPreset == .natural ? .white : .yellow)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            .accessibilityLabel("Look Preset \(cameraViewModel.activeLookPreset.displayName)")

            Button {
                cameraViewModel.cycleFlash()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: cameraViewModel.flashPreference.symbolName)
                    Text(cameraViewModel.supportsFlash ? cameraViewModel.flashPreference.displayLabel : "No Flash")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(
                    !cameraViewModel.supportsFlash
                    ? .white.opacity(0.45)
                    : (cameraViewModel.flashPreference == .off ? .white : .yellow)
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .disabled(!cameraViewModel.supportsFlash)
            .accessibilityLabel(cameraViewModel.supportsFlash ? "Flash \(cameraViewModel.flashPreference.displayLabel)" : "Flash unavailable on active lens")

            Button {
                cameraViewModel.cycleTimer()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                    Text(cameraViewModel.timerOption.displayLabel)
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(cameraViewModel.timerOption == .off ? .white : .yellow)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Shutter Timer \(cameraViewModel.timerOption.displayLabel)")

            Button {
                cameraViewModel.cycleAspectRatio()
            } label: {
                Text(cameraViewModel.aspectRatio.displayLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(cameraViewModel.aspectRatio == .fourByThree ? .white : .yellow)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Aspect Ratio \(cameraViewModel.aspectRatio.displayLabel)")

            Button {
                cameraViewModel.cycleGridMode()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "grid")
                    Text(cameraViewModel.gridMode.displayLabel)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(cameraViewModel.gridMode == .off ? .white : .yellow)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Grid \(cameraViewModel.gridMode.displayLabel)")

            if cameraViewModel.torchState.isSupported {
                Button {
                    Task { await cameraViewModel.setTorch(enabled: !cameraViewModel.torchState.isEnabled) }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: cameraViewModel.torchState.isEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                        Text(cameraViewModel.torchState.isEnabled ? String(format: "%.0f%%", cameraViewModel.torchState.level * 100) : "Torch")
                    }
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(cameraViewModel.torchState.isEnabled ? .yellow : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: Capsule())
                }
                .rotationEffect(.degrees(cameraViewModel.hudRotationDegrees))
                .accessibilityLabel("Continuous Rear Torch")
            }

            Button {
                cameraViewModel.setGeotaggingEnabled(!cameraViewModel.isGeotaggingEnabled)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: cameraViewModel.isGeotaggingEnabled ? "location.fill" : "location.slash")
                    Text(cameraViewModel.isGeotaggingEnabled ? (cameraViewModel.hasGPSFix ? "GPS" : "GPS…") : "No GPS")
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(cameraViewModel.isGeotaggingEnabled ? .yellow : .white)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .rotationEffect(.degrees(cameraViewModel.hudRotationDegrees))
            .accessibilityLabel("Opt-In GPS Geotagging")

            Button {
                cameraViewModel.toggleProcessZero()
            } label: {
                Text("P0")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(cameraViewModel.isProcessZeroEnabled ? .black : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(cameraViewModel.isProcessZeroEnabled ? Color.yellow : Color.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Process Zero Mode")

            Button {
                cameraViewModel.toggleLongExposure()
            } label: {
                Text(cameraViewModel.isLongExposureEnabled ? "LE: \(cameraViewModel.longExposureStyle.displayLabel)" : "Long Exp")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(cameraViewModel.isLongExposureEnabled ? .yellow : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            .simultaneousGesture(LongPressGesture().onEnded { _ in
                cameraViewModel.cycleLongExposureStyle()
            })
            .accessibilityLabel("Handheld Long Exposure")

            Button {
                cameraViewModel.toggleManualBracket()
            } label: {
                Text(cameraViewModel.isManualBracketEnabled ? "EV \(cameraViewModel.manualBracketEVOffsets.count)f" : "Bracket")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(cameraViewModel.isManualBracketEnabled ? .yellow : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Manual EV Bracket")

            if !cameraViewModel.isFrontCameraActive {
                Button {
                    Task { await cameraViewModel.setPortrait8xZoom() }
                } label: {
                    Text("P 8×")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(cameraViewModel.isPortrait8xActive ? .black : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(cameraViewModel.isPortrait8xActive ? Color.yellow : Color.black.opacity(0.5), in: Capsule())
                }
                .accessibilityLabel("Portrait 8x 200mm Zoom")

                if cameraViewModel.isPortraitModeEnabled {
                    Button {
                        cameraViewModel.toggleNightInPortrait()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "moon.stars.fill")
                            Text("Night P")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(cameraViewModel.enableNightInPortrait ? .yellow : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.5), in: Capsule())
                    }
                    .accessibilityLabel("Night Sight in Portrait")
                }
            } else {
                Button {
                    Task { await cameraViewModel.toggleFrontResolutionPreset() }
                } label: {
                    Text(cameraViewModel.frontResolutionPreset.displayLabel)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(cameraViewModel.frontResolutionPreset == .mp18Square ? .yellow : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.5), in: Capsule())
                }
                .accessibilityLabel("Front Camera Resolution Preset")

                Button {
                    cameraViewModel.cycleDynamicFramingAspect()
                } label: {
                    Text("Frame \(cameraViewModel.dynamicFramingAspect.displayLabel)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.5), in: Capsule())
                }
                .accessibilityLabel("Dynamic Framing Aspect Ratio")
            }
            }
        }
    }

    @ViewBuilder
    private var lensPickerMenu: some View {
        if let caps = cameraViewModel.capabilities, caps.availableLenses.count > 1, !cameraViewModel.isRecordingVideo {
            Menu {
                ForEach(caps.availableLenses) { lens in
                    Button {
                        Task { await cameraViewModel.selectLens(lens) }
                    } label: {
                        HStack {
                            Text("\(lens.localizedName) (ƒ/\(String(format: "%.2f", lens.physicalApertureFNumber)))")
                            if lens.id == caps.activeLens.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(activeDeviceLabel)
                    Image(systemName: "chevron.down")
                        .font(.caption2)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())
            }
        } else {
            Text(activeDeviceLabel)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())
        }
    }

    private var manualFocusBar: some View {
        VStack(spacing: 4) {
            if cameraViewModel.supportsManualFocus {
                HStack(spacing: 10) {
                    Text("MF \(cameraViewModel.formattedLensPosition)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(.yellow)
                        .frame(minWidth: 60, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(cameraViewModel.currentLensPosition) },
                            set: { newPos in
                                Task { await cameraViewModel.setManualFocus(lensPosition: Float(newPos)) }
                            }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.yellow)

                    Button("AF") {
                        Task { await cameraViewModel.resetAutoFocus() }
                    }
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.18), in: Capsule())
                }
            } else {
                Text("Manual focus is not supported on the active lens.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
    }

    private var precisionZoomSlider: some View {
        HStack(spacing: 10) {
            Text(cameraViewModel.formattedDisplayZoom)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.yellow)
                .frame(minWidth: 42, alignment: .leading)

            Slider(
                value: Binding(
                    get: { cameraViewModel.zoomSliderProgress },
                    set: { newProgress in
                        Task { await cameraViewModel.setZoomSliderProgress(newProgress) }
                    }
                ),
                in: 0.0...1.0
            )
            .tint(.yellow)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.black.opacity(0.55), in: Capsule())
        .padding(.horizontal, 24)
        .padding(.bottom, 10)
    }

    private var exposureAndWhiteBalanceDrawer: some View {
        let exp = cameraViewModel.exposureCapabilities
        let lowEV = Double(Swift.min(exp.minEV, exp.maxEV))
        let highEV = Swift.max(lowEV + 0.1, Double(Swift.max(exp.minEV, exp.maxEV)))
        let canAdjustEV = exp.maxEV > exp.minEV
        return VStack(spacing: 10) {
            if exp.supportsCustomExposure {
                HStack(spacing: 6) {
                    ForEach(ExposurePriorityMode.allCases) { mode in
                        Button {
                            Task { await cameraViewModel.setExposurePriorityMode(mode) }
                        } label: {
                            Text(mode.displayBadge)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(cameraViewModel.exposurePriorityMode == mode ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(cameraViewModel.exposurePriorityMode == mode ? Color.yellow : Color.white.opacity(0.16))
                                )
                        }
                        .accessibilityLabel(mode.accessibilityLabel)
                    }
                    Spacer()
                }
            }

            if cameraViewModel.torchState.isSupported {
                HStack(spacing: 8) {
                    Image(systemName: cameraViewModel.torchState.isEnabled ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.caption2)
                        .foregroundStyle(cameraViewModel.torchState.isEnabled ? .yellow : .white)
                        .frame(width: 20, alignment: .leading)
                    Text(String(format: "Torch %.0f%%", cameraViewModel.torchLevel * 100.0))
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(cameraViewModel.torchState.isEnabled ? .yellow : .white)
                        .frame(width: 68, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(cameraViewModel.torchLevel) },
                            set: { newVal in
                                Task { await cameraViewModel.setTorch(enabled: true, level: Float(newVal)) }
                            }
                        ),
                        in: 0.05...1.0
                    )
                    .tint(.yellow)
                    Button(cameraViewModel.torchState.isEnabled ? "Off" : "On") {
                        Task { await cameraViewModel.setTorch(enabled: !cameraViewModel.torchState.isEnabled) }
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.18), in: Capsule())
                }
            }

            HStack(spacing: 8) {
                Text(cameraViewModel.formattedEV)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(.yellow)
                    .frame(width: 66, alignment: .leading)

                Slider(
                    value: Binding(
                        get: { Double(exp.currentEV) },
                        set: { newEV in
                            Task { await cameraViewModel.setExposureBias(Float(newEV)) }
                        }
                    ),
                    in: lowEV...highEV
                )
                .tint(.yellow)
                .disabled(!canAdjustEV)

                Button("AE") {
                    Task { await cameraViewModel.resetAutoExposure() }
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.white.opacity(0.18), in: Capsule())
            }

            if exp.supportsCustomExposure {
                HStack(spacing: 8) {
                    Text(cameraViewModel.formattedISO)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualExposureActive ? .yellow : .white)
                        .frame(width: 66, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { cameraViewModel.isoSliderProgress },
                            set: { newProgress in
                                Task { await cameraViewModel.setISOSliderProgress(newProgress) }
                            }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.yellow)
                }

                HStack(spacing: 8) {
                    Text(cameraViewModel.formattedShutterSpeed)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualExposureActive ? .yellow : .white)
                        .frame(width: 66, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { cameraViewModel.shutterSliderProgress },
                            set: { newProgress in
                                Task { await cameraViewModel.setShutterSliderProgress(newProgress) }
                            }
                        ),
                        in: 0.0...1.0
                    )
                    .tint(.yellow)
                }
            } else {
                Text("Manual ISO and shutter speed are not supported on the active lens.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }

            if exp.supportsLockedWhiteBalance {
                HStack(spacing: 8) {
                    Text(cameraViewModel.formattedKelvin)
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualWhiteBalanceActive ? .yellow : .white)
                        .frame(width: 66, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(exp.currentTemperatureKelvin) },
                            set: { newKelvin in
                                Task {
                                    await cameraViewModel.setWhiteBalance(
                                        temperatureKelvin: Float(newKelvin),
                                        tint: exp.currentTint
                                    )
                                }
                            }
                        ),
                        in: Double(ExposureController.minKelvin)...Double(ExposureController.maxKelvin)
                    )
                    .tint(.yellow)

                    Button("AWB") {
                        Task { await cameraViewModel.resetAutoWhiteBalance() }
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.white.opacity(0.18), in: Capsule())
                }

                HStack(spacing: 8) {
                    Text("Tint \(cameraViewModel.formattedTint)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualWhiteBalanceActive ? .yellow : .white)
                        .frame(width: 66, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(exp.currentTint) },
                            set: { newTint in
                                Task {
                                    await cameraViewModel.setWhiteBalance(
                                        temperatureKelvin: exp.currentTemperatureKelvin,
                                        tint: Float(newTint)
                                    )
                                }
                            }
                        ),
                        in: Double(ExposureController.minTint)...Double(ExposureController.maxTint)
                    )
                    .tint(.yellow)
                }
            } else {
                Text("Manual white balance is not supported on the active lens.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var portraitSimulatedApertureDrawer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    cameraViewModel.togglePortraitMode()
                } label: {
                    Text(cameraViewModel.isPortraitModeEnabled ? "Portrait On" : "Portrait Off")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(cameraViewModel.isPortraitModeEnabled ? .black : .white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(cameraViewModel.isPortraitModeEnabled ? Color.yellow : Color.white.opacity(0.18), in: Capsule())
                }

                Text(cameraViewModel.portraitConfig.formattedSimulatedAperture)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(.yellow)

                Spacer()
            }

            Slider(
                value: Binding(
                    get: { cameraViewModel.portraitConfig.simulatedApertureFNumber },
                    set: { cameraViewModel.setSimulatedAperture($0) }
                ),
                in: PortraitRenderConfig.minSimulatedFNumber...PortraitRenderConfig.maxSimulatedFNumber
            )
            .tint(.yellow)
            .disabled(!cameraViewModel.isPortraitModeEnabled)

            Text("Simulated aperture (software bokeh — physical lens aperture is fixed)")
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var zoomPresetBar: some View {
        if let caps = cameraViewModel.capabilities {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                ForEach(caps.zoomPresets) { preset in
                    let isSelected = abs(caps.currentDeviceZoomFactor - preset.deviceZoomFactor) < 0.15
                    Button {
                        Task { await cameraViewModel.selectZoomPreset(preset) }
                    } label: {
                        Text(preset.displayLabel)
                            .font(.caption.weight(isSelected ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? .yellow : .white)
                            .frame(minWidth: 36, minHeight: 34)
                            .background(
                                isSelected ? Color.black.opacity(0.8) : Color.black.opacity(0.45),
                                in: Circle()
                            )
                            .overlay(
                                Circle()
                                    .stroke(isSelected ? Color.yellow : Color.clear, lineWidth: 1.5)
                            )
                    }
                    .accessibilityLabel("Zoom \(preset.displayLabel)")
                }

                if cameraViewModel.canZoom {
                    Button {
                        toggleDrawer(.zoom)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(activeDrawer == .zoom ? .yellow : .white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .accessibilityLabel("Toggle Precision Zoom Slider")
                }

                Button {
                    toggleDrawer(.manualFocus)
                } label: {
                    Text("MF")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(activeDrawer == .manualFocus ? .yellow : .white)
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Toggle Manual Focus")

                Button {
                    toggleDrawer(.exposureAndWB)
                } label: {
                    Text("EV")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(
                            (activeDrawer == .exposureAndWB || cameraViewModel.isManualExposureActive || cameraViewModel.isManualWhiteBalanceActive)
                            ? .yellow : .white
                        )
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Toggle Exposure and White Balance Controls")

                Button {
                    toggleDrawer(.portrait)
                } label: {
                    Text("ƒ")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(
                            (activeDrawer == .portrait || cameraViewModel.isPortraitModeEnabled)
                            ? .yellow : .white
                        )
                        .frame(width: 34, height: 34)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Toggle Portrait Simulated Aperture Controls")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(.black.opacity(0.35), in: Capsule())
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private var bottomCaptureDock: some View {
        HStack {
            // Gallery thumbnail button
            Button {
                isShowingGallery = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.white.opacity(0.15))
                        .frame(width: 52, height: 52)
                    if let thumb = cameraViewModel.latestThumbnail {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .foregroundStyle(.white)
                    }
                }
            }
            .disabled(cameraViewModel.isRecordingVideo)
            .accessibilityLabel("Open Gallery")

            Spacer()

            // Primary shutter / record button
            Button {
                cameraViewModel.triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .stroke(cameraViewModel.isCountingDown ? .yellow : .white, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    if cameraViewModel.captureMode == .video {
                        if cameraViewModel.isRecordingVideo {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(.red)
                                .frame(width: 28, height: 28)
                        } else {
                            Circle()
                                .fill(.red)
                                .frame(width: 62, height: 62)
                        }
                    } else if cameraViewModel.isCountingDown {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(.yellow)
                            .frame(width: 28, height: 28)
                    } else {
                        Circle()
                            .fill(cameraViewModel.isCapturing ? .white.opacity(0.5) : .white)
                            .frame(width: 64, height: 64)
                    }
                }
            }
            .disabled(cameraViewModel.isCapturing || cameraViewModel.isSwitchingCamera)
            .accessibilityLabel(
                cameraViewModel.captureMode == .video
                ? (cameraViewModel.isRecordingVideo ? "Stop Recording" : "Start Recording")
                : (cameraViewModel.isCountingDown ? "Cancel Timer" : "Capture Photo")
            )

            Spacer()

            // Front / rear camera flip button
            Button {
                Task { await cameraViewModel.toggleCamera() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(.black.opacity(0.5), in: Circle())
            }
            .disabled(cameraViewModel.isSwitchingCamera || cameraViewModel.isCapturing || cameraViewModel.isRecordingVideo)
            .accessibilityLabel("Switch Camera")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.75)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private var activeDeviceLabel: String {
        switch cameraViewModel.sessionState {
        case let .running(_, deviceName):
            return deviceName
        case .configuring:
            return "Configuring Camera..."
        case let .interrupted(reason):
            return "Paused: \(reason)"
        case .stopped:
            return "Camera Paused"
        case .failed:
            return "Camera Unavailable"
        case .idle:
            return "FinalCam"
        }
    }
}
