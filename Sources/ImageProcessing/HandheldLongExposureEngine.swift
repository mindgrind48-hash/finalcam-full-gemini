import CoreGraphics
@preconcurrency import CoreImage
import Foundation
@preconcurrency import ImageIO
import SharedCore

/// Handheld multi-frame long-exposure compositing style.
public enum LongExposureStyle: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case smooth
    case lightTrails

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .smooth: return "Smooth"
        case .lightTrails: return "Trails"
        }
    }

    public var subtitle: String {
        switch self {
        case .smooth: return "Silky water & crowd blur (temporal average)"
        case .lightTrails: return "Bright trails & fireworks (maximum lighten)"
        }
    }
}

/// Configuration for `HandheldLongExposureEngine`.
public struct LongExposureConfig: Sendable, Equatable, Codable {
    public let style: LongExposureStyle
    public let targetFrameCount: Int
    public let maxAllowedShiftPixels: Double

    public init(
        style: LongExposureStyle = .smooth,
        targetFrameCount: Int = 15,
        maxAllowedShiftPixels: Double = 48.0
    ) {
        self.style = style
        self.targetFrameCount = min(max(targetFrameCount, 3), 24)
        self.maxAllowedShiftPixels = max(8.0, maxAllowedShiftPixels.isFinite ? maxAllowedShiftPixels : 48.0)
    }
}

/// Output of `HandheldLongExposureEngine.merge(frames:config:)`.
public struct LongExposureResult: Sendable {
    public let jpegData: Data
    public let style: LongExposureStyle
    public let inputFrameCount: Int
    public let alignedFrameCount: Int
    public let rejectedFrameCount: Int
    public let measuredProcessingMilliseconds: Double

    public init(
        jpegData: Data,
        style: LongExposureStyle,
        inputFrameCount: Int,
        alignedFrameCount: Int,
        rejectedFrameCount: Int,
        measuredProcessingMilliseconds: Double
    ) {
        self.jpegData = jpegData
        self.style = style
        self.inputFrameCount = inputFrameCount
        self.alignedFrameCount = alignedFrameCount
        self.rejectedFrameCount = rejectedFrameCount
        self.measuredProcessingMilliseconds = measuredProcessingMilliseconds
    }
}

/// Actor implementing handheld 15-frame rigidly aligned Long Exposure (`Smooth` average & `Trails` max-lighten).
public actor HandheldLongExposureEngine {
    private let ciContext: CIContext

    public init() {
        self.ciContext = CIContext(options: [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) as Any,
            .cacheIntermediates: false
        ])
    }

    /// Rigidly aligns handheld burst frames against frame 0 and merges them into a simulated long exposure.
    public func merge(
        frameDataList: [Data],
        config: LongExposureConfig = LongExposureConfig()
    ) throws -> LongExposureResult {
        let start = CFAbsoluteTimeGetCurrent()

        let decoded: [CIImage] = frameDataList.compactMap { data in
            guard !data.isEmpty else { return nil }
            return CIImage(data: data, options: [.applyOrientationProperty: true])
        }

        guard let reference = decoded.first else {
            throw CameraError.captureFailed(reason: "Long exposure requires at least one valid frame.")
        }

        var alignedFrames: [CIImage] = [reference]
        var rejectedCount = 0

        for candidate in decoded.dropFirst() {
            let outcome = MultiFrameAlignmentEngine.align(
                candidate: candidate,
                to: reference,
                maxAllowedShiftPixels: config.maxAllowedShiftPixels
            )
            if let aligned = outcome.alignedImage {
                alignedFrames.append(aligned)
            } else {
                rejectedCount += 1
            }
        }

        let merged: CIImage
        switch config.style {
        case .smooth:
            merged = compositeSmoothAverage(frames: alignedFrames, extent: reference.extent)
        case .lightTrails:
            merged = compositeLightTrails(frames: alignedFrames, extent: reference.extent)
        }

        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let rawJPEG = ciContext.jpegRepresentation(
            of: merged.cropped(to: reference.extent),
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.94]
        ) else {
            throw CameraError.captureFailed(reason: "Failed to encode long-exposure JPEG output.")
        }
        let jpegData: Data = {
            if let refData = frameDataList.first {
                let meta = MetadataPreservationManager.extractMetadata(from: refData)
                if !meta.isEmpty, let withMeta = MetadataPreservationManager.embedMetadata(into: rawJPEG, sourceMetadata: meta, stripGPS: false) {
                    return withMeta
                }
            }
            return rawJPEG
        }()

        let elapsedMS = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        return LongExposureResult(
            jpegData: jpegData,
            style: config.style,
            inputFrameCount: decoded.count,
            alignedFrameCount: alignedFrames.count,
            rejectedFrameCount: rejectedCount,
            measuredProcessingMilliseconds: elapsedMS
        )
    }

    /// Running equal-weight temporal average (`alpha = 1 / k`) for smooth water and motion blur.
    private func compositeSmoothAverage(frames: [CIImage], extent: CGRect) -> CIImage {
        guard var accumulator = frames.first else { return CIImage.empty() }
        for (idx, frame) in frames.dropFirst().enumerated() {
            let k = CGFloat(idx + 2)
            let alpha = 1.0 / k
            let weighted = frame.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)
            ])
            accumulator = weighted.composited(over: accumulator).cropped(to: extent)
        }
        return accumulator
    }

    /// Iterative per-channel maximum (`CILightenBlendMode`) for handheld light trails and fireworks.
    private func compositeLightTrails(frames: [CIImage], extent: CGRect) -> CIImage {
        guard var accumulator = frames.first else { return CIImage.empty() }
        for frame in frames.dropFirst() {
            accumulator = frame
                .applyingFilter("CILightenBlendMode", parameters: [
                    kCIInputBackgroundImageKey: accumulator
                ])
                .cropped(to: extent)
        }
        return accumulator
    }
}
