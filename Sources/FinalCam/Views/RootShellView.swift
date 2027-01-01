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

            if cameraViewModel.showShutterFlash {
                Color.black.opacity(0.75)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                topStatusBar
                Spacer()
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
                Text(activeDeviceLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.55), in: Capsule())

                Spacer()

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
