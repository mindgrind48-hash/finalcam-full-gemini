import Foundation

/// Complete 12-engine HDR Lab catalog with explicit frame counts, EV ladders, and architecture metadata.
public enum HDREngineProfile: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case wronskiMFSR
    case auraHDR5f
    case indigo16fDiskStream
    case ntireTwoStage
    case proRAWRescue2Shot
    case googleHDRPlusEnhanced
    case hdrMergePoisson
    case googleHDRPlus6f
    case hybridMultiFrame
    case appleProRAWPure
    case photonQuadESD4D
    case appleSmartHDR

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .wronskiMFSR: return "Wronski MFSR 1.5×"
        case .auraHDR5f: return "AuraHDR 5f"
        case .indigo16fDiskStream: return "Indigo 16f Stream"
        case .ntireTwoStage: return "NTIRE Two-Stage"
        case .proRAWRescue2Shot: return "ProRAW -2.5 EV Rescue"
        case .googleHDRPlusEnhanced: return "HDR+ Enhanced"
        case .hdrMergePoisson: return "HDRMerge Poisson"
        case .googleHDRPlus6f: return "HDR+ 6f Wiener"
        case .hybridMultiFrame: return "Hybrid Multi-Frame"
        case .appleProRAWPure: return "Apple ProRAW Pure"
        case .photonQuadESD4D: return "Quad ESD4D"
        case .appleSmartHDR: return "Apple Smart HDR"
        }
    }

    public var shortBadge: String {
        switch self {
        case .wronskiMFSR: return "MFSR"
        case .auraHDR5f: return "AURA5"
        case .indigo16fDiskStream: return "IND16"
        case .ntireTwoStage: return "NTIRE"
        case .proRAWRescue2Shot: return "PR+RES"
        case .googleHDRPlusEnhanced: return "HDR+E"
        case .hdrMergePoisson: return "POIS"
        case .googleHDRPlus6f: return "HDR+6"
        case .hybridMultiFrame: return "HYB"
        case .appleProRAWPure: return "PR0"
        case .photonQuadESD4D: return "ESD4D"
        case .appleSmartHDR: return "SHDR"
        }
    }

    /// Reference comparative score out of 100 for the in-app HDR Lab guide.
    public var labGuideScoreOutOf100: Int {
        switch self {
        case .wronskiMFSR: return 96
        case .auraHDR5f: return 95
        case .indigo16fDiskStream: return 94
        case .ntireTwoStage: return 93
        case .proRAWRescue2Shot: return 92
        case .googleHDRPlusEnhanced: return 91
        case .hdrMergePoisson: return 90
        case .googleHDRPlus6f: return 89
        case .hybridMultiFrame: return 88
        case .appleProRAWPure: return 87
        case .photonQuadESD4D: return 86
        case .appleSmartHDR: return 85
        }
    }

    public var targetFrameCount: Int {
        switch self {
        case .wronskiMFSR: return 8
        case .auraHDR5f: return 5
        case .indigo16fDiskStream: return 16
        case .ntireTwoStage: return 5
        case .proRAWRescue2Shot: return 2
        case .googleHDRPlusEnhanced: return 9
        case .hdrMergePoisson: return 4
        case .googleHDRPlus6f: return 6
        case .hybridMultiFrame: return 6
        case .appleProRAWPure: return 1
        case .photonQuadESD4D: return 8
        case .appleSmartHDR: return 1
        }
    }

    public var usesDiskStreaming: Bool {
        self == .indigo16fDiskStream
    }

    public var defaultEVOffsets: [Float] {
        switch self {
        case .wronskiMFSR, .googleHDRPlus6f, .photonQuadESD4D:
            return [Float](repeating: -0.5, count: targetFrameCount)
        case .auraHDR5f, .ntireTwoStage:
            return [-3.0, -1.5, 0.0, 1.0, 2.0]
        case .indigo16fDiskStream:
            return [Float](repeating: -1.0, count: 16)
        case .proRAWRescue2Shot:
            return [0.0, -2.5]
        case .googleHDRPlusEnhanced:
            return [-2.0, -1.0, -1.0, 0.0, 0.0, 0.0, 0.0, 0.5, 1.0]
        case .hdrMergePoisson:
            return [-2.5, -1.0, 0.0, 1.5]
        case .hybridMultiFrame:
            return [-2.0, -1.0, 0.0, 0.0, 0.5, 1.5]
        case .appleProRAWPure, .appleSmartHDR:
            return [0.0]
        }
    }

    public var architectureSummary: String {
        switch self {
        case .wronskiMFSR: return "Sub-pixel kernel splat super-resolution (1.5×) + Wiener merge."
        case .auraHDR5f: return "5-frame wide EV bracket (-3..+2 EV) + Laplacian Mertens fusion."
        case .indigo16fDiskStream: return "16-frame disk-streamed underexposed Bayer burst for deep shadow SNR."
        case .ntireTwoStage: return "Two-stage alignment + ghost-rejected attention HDR reconstruction."
        case .proRAWRescue2Shot: return "0 EV ProRAW base + sequential -2.5 EV highlight-rescue frame."
        case .googleHDRPlusEnhanced: return "9-frame zero-lag burst with 2D FFT Wiener temporal merge."
        case .hdrMergePoisson: return "Poisson-weighted linear radiance merge for clean highlight roll-off."
        case .googleHDRPlus6f: return "6-frame fast handheld burst with 2D FFT Wiener denoising."
        case .hybridMultiFrame: return "Mixed short/medium bracket combining detail preservation & highlight recovery."
        case .appleProRAWPure: return "Single-frame Apple ProRAW DNG with untouched linear sensor headroom."
        case .photonQuadESD4D: return "8-frame Bayer burst with 4D spatial-temporal noise suppression."
        case .appleSmartHDR: return "Single-shot system Smart HDR HEIF/JPEG capture."
        }
    }
}

/// Subject-priority dual-zone AI HDR metering plan separating subject exposure from highlight/sky rescue.
public struct DualZoneAIHDRPlan: Sendable, Equatable, Codable {
    public let recommendedEngine: HDREngineProfile
    public let highlightRescueEV: Float
    public let shadowLiftEV: Float
    public let evBracket: [Float]
    public let subjectLuma: Float
    public let highlightClipFraction: Float
    public let dynamicRangeStops: Float
    public let reason: String

    public init(
        recommendedEngine: HDREngineProfile,
        highlightRescueEV: Float,
        shadowLiftEV: Float,
        evBracket: [Float],
        subjectLuma: Float,
        highlightClipFraction: Float,
        dynamicRangeStops: Float,
        reason: String
    ) {
        self.recommendedEngine = recommendedEngine
        self.highlightRescueEV = highlightRescueEV
        self.shadowLiftEV = shadowLiftEV
        self.evBracket = evBracket
        self.subjectLuma = subjectLuma
        self.highlightClipFraction = highlightClipFraction
        self.dynamicRangeStops = dynamicRangeStops
        self.reason = reason
    }
}

/// Dual-zone subject-priority AI HDR scene analyzer.
public enum DualZoneSceneAnalyzer {
    /// Plans optimal HDR engine and asymmetric EV bracket balancing subject luminance vs. highlight clipping.
    public static func planAIHDR(
        subjectMeanLuma: Float,
        globalMeanLuma: Float,
        highlightClipFraction: Float,
        shadowCrushFraction: Float,
        motionMagnitude: Float,
        iso: Double,
        isProRAWSupported: Bool
    ) -> DualZoneAIHDRPlan {
        let subj = min(max(subjectMeanLuma.isFinite ? subjectMeanLuma : 0.45, 0.0), 1.0)
        let glob = min(max(globalMeanLuma.isFinite ? globalMeanLuma : 0.5, 0.0), 1.0)
        let clip = min(max(highlightClipFraction.isFinite ? highlightClipFraction : 0.0, 0.0), 1.0)
        let crush = min(max(shadowCrushFraction.isFinite ? shadowCrushFraction : 0.0, 0.0), 1.0)
        let motion = max(0.0, motionMagnitude.isFinite ? motionMagnitude : 0.0)

        let contrastGap = abs(glob - subj)
        let estimatedStops = min(16.0, 8.0 + clip * 12.0 + crush * 10.0 + contrastGap * 6.0)

        // Backlit portrait / strong highlight clip -> rescue highlights aggressively while protecting face exposure.
        let rescueEV: Float
        if clip > 0.08 {
            rescueEV = -3.0
        } else if clip > 0.02 {
            rescueEV = -2.0
        } else {
            rescueEV = -1.0
        }

        let liftEV: Float
        if subj < 0.28 || crush > 0.12 {
            liftEV = 1.5
        } else if subj < 0.40 {
            liftEV = 0.8
        } else {
            liftEV = 0.0
        }

        if motion > 0.35 {
            let engine: HDREngineProfile = isProRAWSupported ? .proRAWRescue2Shot : .googleHDRPlus6f
            return DualZoneAIHDRPlan(
                recommendedEngine: engine,
                highlightRescueEV: max(rescueEV, -2.5),
                shadowLiftEV: 0.0,
                evBracket: [0.0, max(rescueEV, -2.5)],
                subjectLuma: subj,
                highlightClipFraction: clip,
                dynamicRangeStops: estimatedStops,
                reason: "High scene motion — fast 2-shot/6f highlight rescue avoids ghosting."
            )
        }

        if iso >= 1200 {
            return DualZoneAIHDRPlan(
                recommendedEngine: .indigo16fDiskStream,
                highlightRescueEV: -1.0,
                shadowLiftEV: liftEV,
                evBracket: [Float](repeating: -1.0, count: 8),
                subjectLuma: subj,
                highlightClipFraction: clip,
                dynamicRangeStops: estimatedStops,
                reason: "Low-light high ISO — multi-frame underexposed temporal merge maximizes shadow SNR."
            )
        }

        if estimatedStops >= 11.5 {
            let bracket: [Float] = liftEV > 0.1 ? [rescueEV, rescueEV * 0.5, 0.0, liftEV] : [rescueEV, rescueEV * 0.5, 0.0]
            return DualZoneAIHDRPlan(
                recommendedEngine: .auraHDR5f,
                highlightRescueEV: rescueEV,
                shadowLiftEV: liftEV,
                evBracket: bracket,
                subjectLuma: subj,
                highlightClipFraction: clip,
                dynamicRangeStops: estimatedStops,
                reason: "High dynamic range (backlit subject + bright highlights) — dual-zone AuraHDR bracket."
            )
        }

        return DualZoneAIHDRPlan(
            recommendedEngine: .wronskiMFSR,
            highlightRescueEV: -0.5,
            shadowLiftEV: 0.0,
            evBracket: [-0.5, 0.0, 0.0],
            subjectLuma: subj,
            highlightClipFraction: clip,
            dynamicRangeStops: estimatedStops,
            reason: "Balanced dynamic range — Wronski MFSR 1.5× for maximum micro-detail."
        )
    }
}
