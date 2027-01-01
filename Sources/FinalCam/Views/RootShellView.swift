import CameraEngine
import SharedCore
import SwiftUI

/// Root navigation shell gating the live camera viewfinder behind `PermissionManager`.
public struct RootShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var permissions: PermissionManager

    @State private var cameraViewModel = CameraViewModel()
    @State private var thermalPolicy: ThermalPolicy = ThermalPolicy.current()
    @State private var isShowingGallery: Bool = false
    @State private var isShowingZoomSlider: Bool = false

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
            CameraPreviewView(session: cameraViewModel.captureSession)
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
                if isShowingZoomSlider && cameraViewModel.canZoom {
                    precisionZoomSlider
                }
                zoomPresetBar
                bottomCaptureDock
            }
        }
        .task {
            await cameraViewModel.start()
        }
    }

    @ViewBuilder
    private var topStatusBar: some View {
        VStack(spacing: 8) {
            HStack {
                lensPickerMenu

                Spacer()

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

    @ViewBuilder
    private var zoomPresetBar: some View {
        if let caps = cameraViewModel.capabilities, caps.zoomPresets.count > 1 || cameraViewModel.canZoom {
            HStack(spacing: 8) {
                ForEach(caps.zoomPresets) { preset in
                    let isSelected = abs(caps.currentDeviceZoomFactor - preset.deviceZoomFactor) < 0.15
                    Button {
                        Task { await cameraViewModel.selectZoomPreset(preset) }
                    } label: {
                        Text(preset.displayLabel)
                            .font(.caption.weight(isSelected ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? .yellow : .white)
                            .frame(minWidth: 38, minHeight: 34)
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
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isShowingZoomSlider.toggle()
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isShowingZoomSlider ? .yellow : .white)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .accessibilityLabel("Toggle Precision Zoom Slider")
                }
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

            // Primary shutter button
            Button {
                Task { await cameraViewModel.capturePhoto() }
            } label: {
                ZStack {
                    Circle()
                        .stroke(.white, lineWidth: 4)
                        .frame(width: 76, height: 76)
                    Circle()
                        .fill(cameraViewModel.isCapturing ? .white.opacity(0.5) : .white)
                        .frame(width: 64, height: 64)
                }
            }
            .disabled(cameraViewModel.isCapturing || cameraViewModel.isSwitchingCamera)
            .accessibilityLabel("Capture Photo")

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
