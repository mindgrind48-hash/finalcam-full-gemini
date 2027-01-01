@preconcurrency import AVFoundation
import CoreVideo
import Foundation

/// Combined real-time viewfinder telemetry packet computed from a downsampled video preview buffer.
public struct ViewfinderTelemetryPacket: Sendable, Equatable {
    public let histogram: ViewfinderHistogramSnapshot
    public let focusPeaking: FocusPeakingMapResult?
    public let timestampSeconds: Double

    public init(
        histogram: ViewfinderHistogramSnapshot,
        focusPeaking: FocusPeakingMapResult? = nil,
        timestampSeconds: Double = 0.0
    ) {
        self.histogram = histogram
        self.focusPeaking = focusPeaking
        self.timestampSeconds = timestampSeconds
    }

    public static let empty = ViewfinderTelemetryPacket(histogram: .empty)
}

/// Configuration for `ViewfinderFrameSampler`.
public struct ViewfinderTelemetryConfig: Sendable, Equatable {
    public var isEnabled: Bool
    public var includeFocusPeaking: Bool
    public var zebraThreshold: Float
    public var focusPeakingThreshold: Float
    public var targetSampleIntervalSeconds: Double

    public init(
        isEnabled: Bool = true,
        includeFocusPeaking: Bool = false,
        zebraThreshold: Float = 0.97,
        focusPeakingThreshold: Float = 0.25,
        targetSampleIntervalSeconds: Double = 1.0 / 6.0
    ) {
        self.isEnabled = isEnabled
        self.includeFocusPeaking = includeFocusPeaking
        self.zebraThreshold = min(max(zebraThreshold, 0.75), 1.0)
        self.focusPeakingThreshold = min(max(focusPeakingThreshold, 0.05), 0.95)
        self.targetSampleIntervalSeconds = max(1.0 / 15.0, targetSampleIntervalSeconds)
    }
}

/// Off-main-thread `AVCaptureVideoDataOutputSampleBufferDelegate` that throttles and downsamples
/// BGRA preview frames to `64×48` RGBA8 to compute live histograms, highlight zebra fractions,
/// and optional focus-peaking edge maps without blocking capture.
public final class ViewfinderFrameSampler: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let sampleQueue = DispatchQueue(label: "com.mindgrind.freshcam.viewfinderTelemetry", qos: .utility)

    private let lock = NSLock()
    private let analyzer = ViewfinderTelemetryAnalyzer()
    private var config = ViewfinderTelemetryConfig()
    private var lastSampleTimestamp: Double = -1.0
    private var streamToken: UInt64 = 0
    private var continuation: AsyncStream<ViewfinderTelemetryPacket>.Continuation?

    private let targetWidth: Int = 64
    private let targetHeight: Int = 48

    public override init() {
        super.init()
    }

    /// Updates sampling options safely from any actor or queue.
    public func updateConfig(_ newConfig: ViewfinderTelemetryConfig) {
        lock.lock()
        config = newConfig
        lock.unlock()
    }

    /// Creates a live stream of `ViewfinderTelemetryPacket` updates (buffering only the newest packet).
    public func makeStream() -> AsyncStream<ViewfinderTelemetryPacket> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            self.lock.lock()
            let previous = self.continuation
            self.streamToken &+= 1
            let token = self.streamToken
            self.continuation = continuation
            self.lock.unlock()

            // Finish any previous stream outside the lock to prevent re-entrant deadlock.
            previous?.finish()

            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                if self.streamToken == token {
                    self.continuation = nil
                }
                self.lock.unlock()
            }
        }
    }

    /// Pure helper to downsample an interleaved BGRA8 pixel buffer into an RGBA8 buffer of `(outWidth × outHeight)`.
    public static func downsampleBGRAtoRGBA(
        sourceBaseAddress: UnsafePointer<UInt8>,
        sourceWidth: Int,
        sourceHeight: Int,
        bytesPerRow: Int,
        outWidth: Int,
        outHeight: Int
    ) -> [UInt8] {
        guard sourceWidth > 0, sourceHeight > 0, outWidth > 0, outHeight > 0, bytesPerRow >= sourceWidth * 4 else {
            return []
        }

        var rgba = [UInt8](repeating: 255, count: outWidth * outHeight * 4)
        for dy in 0..<outHeight {
            let sy = min((dy * sourceHeight) / outHeight, sourceHeight - 1)
            let rowPtr = sourceBaseAddress.advanced(by: sy * bytesPerRow)
            let dstRowBase = dy * outWidth * 4
            for dx in 0..<outWidth {
                let sx = min((dx * sourceWidth) / outWidth, sourceWidth - 1)
                let srcOffset = sx * 4
                let dstOffset = dstRowBase + dx * 4
                // BGRA -> RGBA
                rgba[dstOffset] = rowPtr[srcOffset + 2]
                rgba[dstOffset + 1] = rowPtr[srcOffset + 1]
                rgba[dstOffset + 2] = rowPtr[srcOffset]
                rgba[dstOffset + 3] = 255
            }
        }
        return rgba
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        guard now.isFinite else { return }

        lock.lock()
        let activeConfig = config
        let lastTime = lastSampleTimestamp
        let activeContinuation = continuation
        if activeConfig.isEnabled && (lastTime < 0 || (now - lastTime) >= activeConfig.targetSampleIntervalSeconds) {
            lastSampleTimestamp = now
        } else {
            lock.unlock()
            return
        }
        lock.unlock()

        guard let activeContinuation else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        let rgba = Self.downsampleBGRAtoRGBA(
            sourceBaseAddress: base.assumingMemoryBound(to: UInt8.self),
            sourceWidth: width,
            sourceHeight: height,
            bytesPerRow: bytesPerRow,
            outWidth: targetWidth,
            outHeight: targetHeight
        )
        guard !rgba.isEmpty else { return }

        let histogram = analyzer.analyzeHistogram(
            rgbaBytes: rgba,
            width: targetWidth,
            height: targetHeight,
            zebraThreshold: activeConfig.zebraThreshold
        )
        let peaking: FocusPeakingMapResult? = activeConfig.includeFocusPeaking
            ? analyzer.computeFocusPeaking(
                rgbaBytes: rgba,
                width: targetWidth,
                height: targetHeight,
                threshold: activeConfig.focusPeakingThreshold
            )
            : nil

        let packet = ViewfinderTelemetryPacket(
            histogram: histogram,
            focusPeaking: peaking,
            timestampSeconds: now
        )
        activeContinuation.yield(packet)
    }
}
