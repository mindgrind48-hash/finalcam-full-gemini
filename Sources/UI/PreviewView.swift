import AVFoundation
import AVKit
import SwiftUI

struct PreviewView: UIViewRepresentable {
    let session: AVCaptureSession
    let onTap: (CGPoint) -> Void
    let onLongPress: (CGPoint) -> Void
    let onPinch: (CGFloat, Bool) -> Void
    let onShutter: () -> Void

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
        var onTap: ((CGPoint) -> Void)?
        var onLongPress: ((CGPoint) -> Void)?
        var onPinch: ((CGFloat, Bool) -> Void)?

        @objc func pressed(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began else { return }
            onLongPress?(preview.captureDevicePointConverted(fromLayerPoint: gesture.location(in: self)))
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            onPinch?(gesture.scale, gesture.state == .began)
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            onTap?(preview.captureDevicePointConverted(fromLayerPoint: gesture.location(in: self)))
        }
    }

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.preview.session = session
        view.preview.videoGravity = .resizeAspect
        view.onTap = onTap
        view.addGestureRecognizer(UITapGestureRecognizer(target: view, action: #selector(LayerView.tapped(_:))))
        view.onLongPress = onLongPress
        view.onPinch = onPinch
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: view, action: #selector(LayerView.pressed(_:))))
        view.addGestureRecognizer(UIPinchGestureRecognizer(target: view, action: #selector(LayerView.pinched(_:))))
        // Volume buttons and Camera Control act as the shutter.
        let shutter = onShutter
        view.addInteraction(AVCaptureEventInteraction { event in
            if event.phase == .ended { shutter() }
        })
        return view
    }

    func updateUIView(_ view: LayerView, context: Context) {}
}
