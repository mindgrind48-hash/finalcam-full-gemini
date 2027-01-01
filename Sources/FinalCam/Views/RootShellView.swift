import CameraEngine
import SharedCore
import SwiftUI

private enum CameraControlDrawer: Equatable {
    case zoom
    case manualFocus
    case exposureAndWB
}

/// Root navigation shell gating the live camera viewfinder behind `PermissionManager`.
public struct RootShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var permissions: PermissionManager

    @State private var cameraViewModel = CameraViewModel()
    @State private var thermalPolicy: ThermalPolicy = ThermalPolicy.current()
    @State private var isShowingGallery: Bool = false
    @State private var activeDrawer: CameraControlDrawer? = nil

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
                if permissions.canRunCamera {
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

            AspectRatioMaskOverlay(aspectRatio: cameraViewModel.aspectRatio)
                .ignoresSafeArea()

            ViewfinderGridOverlay(
                mode: cameraViewModel.gridMode,
                aspectRatio: cameraViewModel.aspectRatio
            )
            .ignoresSafeArea()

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

                if let focusBadge = cameraViewModel.focusModeBadge {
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

                Text("PHOTO")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.yellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: Capsule())
            }

            quickOptionsToolbar

            if cameraViewModel.capabilities != nil {
                HStack(spacing: 8) {
                    Text(cameraViewModel.exposureSummaryBadge)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualExposureActive ? .yellow : .white.opacity(0.85))
                    Text("•")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                    Text(cameraViewModel.isManualWhiteBalanceActive ? cameraViewModel.formattedKelvin : "AWB")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(cameraViewModel.isManualWhiteBalanceActive ? .yellow : .white.opacity(0.85))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.black.opacity(0.45), in: Capsule())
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

    private var quickOptionsToolbar: some View {
        HStack(spacing: 8) {
            // Flash toggle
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
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .disabled(!cameraViewModel.supportsFlash)
            .accessibilityLabel(cameraViewModel.supportsFlash ? "Flash \(cameraViewModel.flashPreference.displayLabel)" : "Flash unavailable on active lens")

            // Timer toggle
            Button {
                cameraViewModel.cycleTimer()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                    Text(cameraViewModel.timerOption.displayLabel)
                }
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(cameraViewModel.timerOption == .off ? .white : .yellow)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Shutter Timer \(cameraViewModel.timerOption.displayLabel)")

            // Aspect ratio guide toggle
            Button {
                cameraViewModel.cycleAspectRatio()
            } label: {
                Text(cameraViewModel.aspectRatio.displayLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(cameraViewModel.aspectRatio == .fourByThree ? .white : .yellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Aspect Ratio \(cameraViewModel.aspectRatio.displayLabel)")

            // Composition grid toggle
            Button {
                cameraViewModel.cycleGridMode()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "grid")
                    Text(cameraViewModel.gridMode.displayLabel)
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(cameraViewModel.gridMode == .off ? .white : .yellow)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
            }
            .accessibilityLabel("Grid \(cameraViewModel.gridMode.displayLabel)")
        }
    }

    @ViewBuilder
    private var lensPickerMenu: some View {
        if let caps = cameraViewModel.capabilities, caps.availableLenses.count > 1 {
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
        return VStack(spacing: 10) {
            // Exposure Bias (EV)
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
                    in: Double(min(exp.minEV, exp.maxEV))...Double(max(exp.minEV, exp.maxEV))
                )
                .tint(.yellow)

                Button("AE") {
                    Task { await cameraViewModel.resetAutoExposure() }
                }
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.white.opacity(0.18), in: Capsule())
            }

            // Manual ISO & Shutter Speed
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

            // White Balance (Kelvin & Tint)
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

    @ViewBuilder
    private var zoomPresetBar: some View {
        if let caps = cameraViewModel.capabilities {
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
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.black.opacity(0.35), in: Capsule())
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
            .accessibilityLabel("Open Gallery")

            Spacer()

            // Primary shutter button (tapping during countdown cancels timer)
            Button {
                cameraViewModel.triggerShutter()
            } label: {
                ZStack {
                    Circle()
                        .stroke(cameraViewModel.isCountingDown ? .yellow : .white, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    if cameraViewModel.isCountingDown {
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
            .accessibilityLabel(cameraViewModel.isCountingDown ? "Cancel Timer" : "Capture Photo")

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
            .disabled(cameraViewModel.isSwitchingCamera || cameraViewModel.isCapturing)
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
