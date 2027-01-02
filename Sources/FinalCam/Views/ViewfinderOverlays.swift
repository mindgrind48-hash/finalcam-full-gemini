import CameraEngine
import CoreGraphics
import SwiftUI

/// Translucent composition grid overlay (Rule of Thirds or Golden Ratio) drawn inside the active framing rect.
public struct ViewfinderGridOverlay: View {
    public let mode: GridOverlayMode
    public let aspectRatio: CropAspectRatio

    public init(mode: GridOverlayMode, aspectRatio: CropAspectRatio) {
        self.mode = mode
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        GeometryReader { proxy in
            let positions = mode.normalizedLinePositions
            if !positions.isEmpty {
                let sensorRect = CropAspectRatio.fourByThree.framingRect(in: proxy.size)
                let inner = aspectRatio.framingRect(in: sensorRect.size)
                let rect = CGRect(
                    x: sensorRect.minX + inner.minX,
                    y: sensorRect.minY + inner.minY,
                    width: inner.width,
                    height: inner.height
                )
                Canvas { context, _ in
                    var path = Path()
                    for t in positions {
                        let x = rect.minX + rect.width * t
                        path.move(to: CGPoint(x: x, y: rect.minY))
                        path.addLine(to: CGPoint(x: x, y: rect.maxY))

                        let y = rect.minY + rect.height * t
                        path.move(to: CGPoint(x: rect.minX, y: y))
                        path.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                    context.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 0.75)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Subtle translucent framing mask indicating 16:9 or 1:1 composition bounds without cropping the underlying sensor preview.
public struct AspectRatioMaskOverlay: View {
    public let aspectRatio: CropAspectRatio

    public init(aspectRatio: CropAspectRatio) {
        self.aspectRatio = aspectRatio
    }

    public var body: some View {
        GeometryReader { proxy in
            if aspectRatio != .fourByThree {
                let sensorRect = CropAspectRatio.fourByThree.framingRect(in: proxy.size)
                let inner = aspectRatio.framingRect(in: sensorRect.size)
                let rect = CGRect(
                    x: sensorRect.minX + inner.minX,
                    y: sensorRect.minY + inner.minY,
                    width: inner.width,
                    height: inner.height
                )
                ZStack {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: proxy.size))
                        path.addRect(rect)
                    }
                    .fill(Color.black.opacity(0.42), style: FillStyle(eoFill: true))

                    Rectangle()
                        .stroke(Color.white.opacity(0.35), lineWidth: 1)
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Centered countdown badge displayed while a timed shutter capture is running.
public struct CountdownOverlayView: View {
    public let secondsRemaining: Int

    public init(secondsRemaining: Int) {
        self.secondsRemaining = secondsRemaining
    }

    public var body: some View {
        Text("\(secondsRemaining)")
            .font(.system(size: 88, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 12, x: 0, y: 4)
            .padding(.horizontal, 32)
            .padding(.vertical, 12)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .allowsHitTesting(false)
    }
}
