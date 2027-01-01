import Foundation

/// Non-destructive tap-to-refocus edit parameters persisted inside `ImageEditRecipe`.
/// Explicitly models simulated depth-of-field without claiming physical lens aperture changes.
public struct DepthRefocusEditParameters: Sendable, Equatable, Codable, Hashable {
    public var isEnabled: Bool
    /// Normalized horizontal tap coordinate (0.0 ... 1.0).
    public var focusPointX: Double
    /// Normalized vertical tap coordinate (0.0 ... 1.0).
    public var focusPointY: Double
    /// Simulated f-stop (1.4 ... 16.0). Smaller values yield stronger out-of-focus blur.
    public var simulatedApertureFStop: Double
    /// Optional explicit focus-plane depth value sampled from the refined depth map.
    public var sampledFocusDepth: Float?
    /// Depth transition band around the focus plane where pixels stay sharp.
    public var focusTransitionWidth: Float
    /// Selected optical PSF bokeh profile (defaults to `.planar` for backwards compatibility).
    public var bokehProfile: OpticalBokehProfile

    public init(
        isEnabled: Bool = false,
        focusPointX: Double = 0.5,
        focusPointY: Double = 0.5,
        simulatedApertureFStop: Double = 2.8,
        sampledFocusDepth: Float? = nil,
        focusTransitionWidth: Float = 0.15,
        bokehProfile: OpticalBokehProfile = .planar
    ) {
        self.isEnabled = isEnabled
        self.focusPointX = min(max(focusPointX.isFinite ? focusPointX : 0.5, 0.0), 1.0)
        self.focusPointY = min(max(focusPointY.isFinite ? focusPointY : 0.5, 0.0), 1.0)
        self.simulatedApertureFStop = min(max(simulatedApertureFStop.isFinite ? simulatedApertureFStop : 2.8, 1.4), 16.0)
        self.sampledFocusDepth = sampledFocusDepth
        self.focusTransitionWidth = max(0.02, focusTransitionWidth.isFinite ? focusTransitionWidth : 0.15)
        self.bokehProfile = bokehProfile
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled
        case focusPointX
        case focusPointY
        case simulatedApertureFStop
        case sampledFocusDepth
        case focusTransitionWidth
        case bokehProfile
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        let focusPointX = try container.decode(Double.self, forKey: .focusPointX)
        let focusPointY = try container.decode(Double.self, forKey: .focusPointY)
        let simulatedApertureFStop = try container.decode(Double.self, forKey: .simulatedApertureFStop)
        let sampledFocusDepth = try container.decodeIfPresent(Float.self, forKey: .sampledFocusDepth)
        let focusTransitionWidth = try container.decodeIfPresent(Float.self, forKey: .focusTransitionWidth) ?? 0.15
        let bokehProfile = try container.decodeIfPresent(OpticalBokehProfile.self, forKey: .bokehProfile) ?? .planar
        self.init(
            isEnabled: isEnabled,
            focusPointX: focusPointX,
            focusPointY: focusPointY,
            simulatedApertureFStop: simulatedApertureFStop,
            sampledFocusDepth: sampledFocusDepth,
            focusTransitionWidth: focusTransitionWidth,
            bokehProfile: bokehProfile
        )
    }
}

/// Outcome of tap-to-refocus Circle-of-Confusion computation, including honest fallback when depth is missing.
public enum DepthRefocusOutcome: Sendable, Equatable {
    case computed(focusDepth: Float, cocMap: [Float], width: Int, height: Int)
    case depthUnavailable(reason: String)
}

/// Computes robust tap-to-refocus focal planes and Circle-of-Confusion (CoC) maps
/// and connects them cleanly to `ImageEditRecipe`.
public struct DepthRefocusEngine: Sendable {
    public init() {}

    /// Samples the median depth in a 3x3 neighborhood around normalized tap `(x, y)` to reject single-pixel noise.
    public func sampleFocusPlaneDepth(
        in depthMap: [Float],
        width: Int,
        height: Int,
        normalizedX: Double,
        normalizedY: Double
    ) -> Float? {
        guard width > 0, height > 0, depthMap.count == width * height else { return nil }
        let cx = min(max(Int((normalizedX * Double(width)).rounded(.down)), 0), width - 1)
        let cy = min(max(Int((normalizedY * Double(height)).rounded(.down)), 0), height - 1)

        var neighborhood: [Float] = []
        neighborhood.reserveCapacity(9)
        for dy in -1...1 {
            let ny = min(max(cy + dy, 0), height - 1)
            for dx in -1...1 {
                let nx = min(max(cx + dx, 0), width - 1)
                let v = depthMap[ny * width + nx]
                if v.isFinite {
                    neighborhood.append(v)
                }
            }
        }
        guard !neighborhood.isEmpty else { return nil }
        neighborhood.sort()
        return neighborhood[neighborhood.count / 2]
    }

    /// Computes a normalized `[0.0, 1.0]` Circle-of-Confusion (CoC) blur map for a refined depth map.
    /// Returns `.depthUnavailable` gracefully on unsupported cameras or photos without depth sidecars.
    public func computeCircleOfConfusion(
        refinedDepth: [Float]?,
        width: Int,
        height: Int,
        parameters: DepthRefocusEditParameters
    ) -> DepthRefocusOutcome {
        guard let depth = refinedDepth, width > 0, height > 0, depth.count == width * height else {
            return .depthUnavailable(reason: "This photo does not include a native or refined depth map for tap-to-refocus.")
        }

        guard let focusDepth = parameters.sampledFocusDepth
                ?? sampleFocusPlaneDepth(
                    in: depth,
                    width: width,
                    height: height,
                    normalizedX: parameters.focusPointX,
                    normalizedY: parameters.focusPointY
                ) else {
            return .depthUnavailable(reason: "Unable to sample a finite depth value at the selected focus point.")
        }

        // Normalize depth span so transition width stays consistent across relative disparity & absolute depth
        var lo = Float.greatestFiniteMagnitude
        var hi = -Float.greatestFiniteMagnitude
        for v in depth where v.isFinite {
            lo = min(lo, v)
            hi = max(hi, v)
        }
        let span = max(hi - lo, 1e-4)
        let apertureStrength = Float(1.4 / max(parameters.simulatedApertureFStop, 1.4))
        let deadZone = parameters.focusTransitionWidth * span * 0.25
        let scaleDenom = max(parameters.focusTransitionWidth * span, 1e-4)

        var coc = [Float](repeating: 0.0, count: width * height)
        for i in 0..<(width * height) {
            let d = depth[i].isFinite ? depth[i] : focusDepth
            let delta = max(0.0, abs(d - focusDepth) - deadZone)
            let rawCoC = (delta / scaleDenom) * apertureStrength
            coc[i] = min(max(rawCoC, 0.0), 1.0)
        }

        return .computed(focusDepth: focusDepth, cocMap: coc, width: width, height: height)
    }

    /// Updates a non-destructive `ImageEditRecipe` with a new tap-to-refocus point, simulated f-stop, and optical bokeh profile.
    public func applyTapToRefocus(
        to recipe: ImageEditRecipe,
        normalizedX: Double,
        normalizedY: Double,
        simulatedApertureFStop: Double,
        bokehProfile: OpticalBokehProfile = .planar,
        refinedDepth: [Float]?,
        width: Int,
        height: Int
    ) -> ImageEditRecipe {
        var updated = recipe
        let sampled = refinedDepth.flatMap {
            sampleFocusPlaneDepth(in: $0, width: width, height: height, normalizedX: normalizedX, normalizedY: normalizedY)
        }
        updated.depthRefocus = DepthRefocusEditParameters(
            isEnabled: sampled != nil,
            focusPointX: normalizedX,
            focusPointY: normalizedY,
            simulatedApertureFStop: simulatedApertureFStop,
            sampledFocusDepth: sampled,
            bokehProfile: bokehProfile
        )
        return updated
    }
}
