@preconcurrency import AVFoundation
import Foundation
import SharedCore

/// Snapshot of hardware Camera Control attachment status for diagnostics and UI.
public struct CameraControlBridgeStatus: Sendable, Equatable {
    public let supportsControls: Bool
    public let attachedControlCount: Int
    public let hasZoomSlider: Bool
    public let hasExposureBiasSlider: Bool
    public let hasManualFocusSlider: Bool

    public init(
        supportsControls: Bool = false,
        attachedControlCount: Int = 0,
        hasZoomSlider: Bool = false,
        hasExposureBiasSlider: Bool = false,
        hasManualFocusSlider: Bool = false
    ) {
        self.supportsControls = supportsControls
        self.attachedControlCount = attachedControlCount
        self.hasZoomSlider = hasZoomSlider
        self.hasExposureBiasSlider = hasExposureBiasSlider
        self.hasManualFocusSlider = hasManualFocusSlider
    }

    public static let unsupported = CameraControlBridgeStatus()
}

/// Bridges iOS 18+ hardware Camera Control (`AVCaptureSession.controls`) to `AVCaptureSystemZoomSlider`,
/// `AVCaptureSystemExposureBiasSlider`, and a custom `AVCaptureSlider` for Manual Focus (`0.0...1.0`).
public final class CameraControlBridge: NSObject, AVCaptureSessionControlsDelegate, @unchecked Sendable {
    private let callbackQueue = DispatchQueue(label: "com.mindgrind.freshcam.cameraControlBridge")
    private let lock = NSLock()
    private var onManualFocusChange: (@Sendable (Float) -> Void)?
    private var onControlsActiveChange: (@Sendable (Bool) -> Void)?
    private var attachedControls: [AVCaptureControl] = []

    public override init() {
        super.init()
    }

    /// Configures and attaches supported hardware Camera Control sliders inside an active
    /// `session.beginConfiguration()` / `session.commitConfiguration()` transaction.
    @discardableResult
    public func attachControls(
        to session: AVCaptureSession,
        device: AVCaptureDevice,
        onManualFocusChange: @escaping @Sendable (Float) -> Void,
        onControlsActiveChange: (@Sendable (Bool) -> Void)? = nil
    ) -> CameraControlBridgeStatus {
        lock.lock()
        self.onManualFocusChange = onManualFocusChange
        self.onControlsActiveChange = onControlsActiveChange
        lock.unlock()

        guard session.supportsControls else {
            attachedControls = []
            return .unsupported
        }

        // Remove previously attached controls before re-attaching for the new device.
        for control in session.controls {
            session.removeControl(control)
        }
        attachedControls = []

        session.setControlsDelegate(self, queue: callbackQueue)

        var hasZoom = false
        var hasExposure = false
        var hasFocus = false

        let zoomSlider = AVCaptureSystemZoomSlider(device: device)
        if session.canAddControl(zoomSlider) {
            session.addControl(zoomSlider)
            attachedControls.append(zoomSlider)
            hasZoom = true
        }

        let exposureSlider = AVCaptureSystemExposureBiasSlider(device: device)
        if session.canAddControl(exposureSlider) {
            session.addControl(exposureSlider)
            attachedControls.append(exposureSlider)
            hasExposure = true
        }

        if device.isLockingFocusWithCustomLensPositionSupported {
            let focusSlider = AVCaptureSlider(
                "Focus",
                symbolName: "camera.metering.center.weighted",
                in: Float(0.0)...Float(1.0)
            )
            focusSlider.value = min(max(device.lensPosition, 0.0), 1.0)
            focusSlider.setActionQueue(callbackQueue) { [weak self] newValue in
                guard let self else { return }
                let clamped = min(max(newValue, 0.0), 1.0)
                self.lock.lock()
                let handler = self.onManualFocusChange
                self.lock.unlock()
                handler?(clamped)
            }
            if session.canAddControl(focusSlider) {
                session.addControl(focusSlider)
                attachedControls.append(focusSlider)
                hasFocus = true
            }
        }

        AppLogger.camera.info(
            "CameraControlBridge attached \(self.attachedControls.count, privacy: .public) hardware controls"
        )

        return CameraControlBridgeStatus(
            supportsControls: true,
            attachedControlCount: attachedControls.count,
            hasZoomSlider: hasZoom,
            hasExposureBiasSlider: hasExposure,
            hasManualFocusSlider: hasFocus
        )
    }

    /// Removes all controls managed by this bridge.
    public func detachControls(from session: AVCaptureSession) {
        guard session.supportsControls else { return }
        for control in session.controls {
            session.removeControl(control)
        }
        attachedControls = []
    }

    // MARK: - AVCaptureSessionControlsDelegate

    public func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {
        lock.lock()
        let handler = onControlsActiveChange
        lock.unlock()
        handler?(true)
    }

    public func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}

    public func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}

    public func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        lock.lock()
        let handler = onControlsActiveChange
        lock.unlock()
        handler?(false)
    }
}
