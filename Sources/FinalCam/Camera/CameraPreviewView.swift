@preconcurrency import AVFoundation
import CameraEngine
import CoreGraphics
import SwiftUI
import UIKit

/// Hardware-accelerated `AVCaptureVideoPreviewLayer` hosted in SwiftUI with zero main-thread
/// pixel copies and accurate layer-to-sensor tap-to-focus / long-press AF/AE lock conversion.
public struct CameraPreviewView: UIViewRepresentable {
    public let session: AVCaptureSession
    public let onFocusTap: (@MainActor (NormalizedPoint, CGPoint) -> Void)?
    public let onFocusLock: (@MainActor (NormalizedPoint, CGPoint) -> Void)?

    public init(
        session: AVCaptureSession,
        onFocusTap: (@MainActor (NormalizedPoint, CGPoint) -> Void)? = nil,
        onFocusLock: (@MainActor (NormalizedPoint, CGPoint) -> Void)? = nil
    ) {
        self.session = session
        self.onFocusTap = onFocusTap
        self.onFocusLock = onFocusLock
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onFocusTap: onFocusTap, onFocusLock: onFocusLock)
    }

    public func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        let longPress = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        tap.require(toFail: longPress)

        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(longPress)
        context.coordinator.containerView = view
        return view
    }

    public func updateUIView(_ uiView: PreviewContainerView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        context.coordinator.onFocusTap = onFocusTap
        context.coordinator.onFocusLock = onFocusLock
    }

    @MainActor
    public final class Coordinator: NSObject {
        weak var containerView: PreviewContainerView?
        var onFocusTap: (@MainActor (NormalizedPoint, CGPoint) -> Void)?
        var onFocusLock: (@MainActor (NormalizedPoint, CGPoint) -> Void)?

        init(
            onFocusTap: (@MainActor (NormalizedPoint, CGPoint) -> Void)?,
            onFocusLock: (@MainActor (NormalizedPoint, CGPoint) -> Void)?
        ) {
            self.onFocusTap = onFocusTap
            self.onFocusLock = onFocusLock
            super.init()
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let container = containerView else { return }
            let layerPoint = recognizer.location(in: container)
            let devicePoint = container.previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
            let normalized = NormalizedPoint(x: Double(devicePoint.x), y: Double(devicePoint.y))
            onFocusTap?(normalized, layerPoint)
        }

        @objc func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began, let container = containerView else { return }
            let layerPoint = recognizer.location(in: container)
            let devicePoint = container.previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
            let normalized = NormalizedPoint(x: Double(devicePoint.x), y: Double(devicePoint.y))
            onFocusLock?(normalized, layerPoint)
        }
    }
}

public final class PreviewContainerView: UIView {
    public override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    public var previewLayer: AVCaptureVideoPreviewLayer {
        guard let layer = self.layer as? AVCaptureVideoPreviewLayer else {
            preconditionFailure("Expected AVCaptureVideoPreviewLayer backing PreviewContainerView.")
        }
        return layer
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        previewLayer.frame = bounds
        if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90) {
            connection.videoRotationAngle = 90
        }
    }
}
