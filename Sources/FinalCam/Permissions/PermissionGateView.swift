import SwiftUI
import UIKit

/// Permission onboarding and Settings fallback screen displayed until Camera access is granted.
public struct PermissionGateView: View {
    @Environment(\.openURL) private var openURL
    @Bindable var permissions: PermissionManager

    public init(permissions: PermissionManager) {
        self.permissions = permissions
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "camera.aperture")
                    .font(.system(size: 56, weight: .light))
                    .foregroundStyle(.white)

                VStack(spacing: 8) {
                    Text("FinalCam")
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(.white)

                    Text("Camera access is required for live viewfinder preview and capture. Photo Library access lets you save and non-destructively edit your photos.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }

                VStack(alignment: .leading, spacing: 12) {
                    statusRow(title: "Camera", state: permissions.cameraAccess)
                    statusRow(title: "Photo Library", state: permissions.photoLibraryAccess)
                }
                .padding(16)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .padding(.horizontal, 24)

                if permissions.needsSettingsRedirect {
                    Button {
                        openAppSettings()
                    } label: {
                        Text("Open iOS Settings")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .padding(.horizontal, 24)
                } else {
                    Button {
                        Task {
                            await permissions.requestRequiredPermissions()
                        }
                    } label: {
                        if permissions.isRequesting {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        } else {
                            Text("Continue")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.white)
                    .foregroundStyle(.black)
                    .disabled(permissions.isRequesting)
                    .padding(.horizontal, 24)
                }

                Spacer()
            }
        }
    }

    @ViewBuilder
    private func statusRow(title: String, state: AccessState) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
            Spacer()
            Text(label(for: state))
                .font(.caption.weight(.semibold))
                .foregroundStyle(color(for: state))
        }
    }

    private func label(for state: AccessState) -> String {
        switch state {
        case .notDetermined: return "Not Requested"
        case .authorized: return "Allowed"
        case .limited: return "Limited"
        case .denied: return "Denied"
        case .restricted: return "Restricted"
        }
    }

    private func color(for state: AccessState) -> Color {
        switch state {
        case .authorized, .limited: return .green
        case .notDetermined: return .white.opacity(0.65)
        case .denied, .restricted: return .orange
        }
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        openURL(url)
    }
}
