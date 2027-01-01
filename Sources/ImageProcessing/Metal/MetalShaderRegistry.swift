import Foundation
@preconcurrency import Metal

/// Private anchor class used to locate `ImageProcessing.framework`'s bundle and `default.metallib`.
private final class MetalFrameworkBundleLocator {}

/// Known compute kernel names compiled into `ImageProcessing.framework`.
public enum MetalKernelName: String, CaseIterable, Sendable {
    case linearGainAndClamp = "finalcam_linear_gain_and_clamp"
    case luminanceHistogram64 = "finalcam_luminance_histogram_64"
    case demosaicBayer = "finalcam_demosaic_bayer"
    case quadBayerMerge = "finalcam_quad_bayer_merge"
    case mfsrAccumulateTile = "finalcam_mfsr_accumulate_tile"
    case mfsrNormalizeTile = "finalcam_mfsr_normalize_tile"
    case hdrStage1Radiance = "finalcam_hdr_stage1_radiance"
    case hdrStage2DetailRefine = "finalcam_hdr_stage2_detail_refine"
    case tonemapHDR = "finalcam_tonemap_hdr"
    case lanczos2Resample = "finalcam_lanczos2_resample"
    case richardsonLucyStep = "finalcam_richardson_lucy_step"
    case jointBilateralDepth = "finalcam_joint_bilateral_depth"
    case opticalBokehConvolve = "finalcam_optical_bokeh_convolve"
    case guidedFilterStats = "finalcam_guided_filter_stats"
    case guidedFilterApply = "finalcam_guided_filter_apply"
    case skinThreeBandReconstruct = "finalcam_skin_three_band_reconstruct"
    case photographicStyleGrade = "finalcam_apply_photographic_style"
}

/// Manages Metal shader library loading, runtime source compilation, and compute pipeline caching.
/// Owned internally by compute actors so Metal objects never cross concurrency domains.
final class MetalShaderRegistry {
    private let device: MTLDevice
    private var defaultLibrary: MTLLibrary?
    private var dynamicLibraries: [String: MTLLibrary] = [:]
    private var pipelineCache: [String: MTLComputePipelineState] = [:]
    private var libraryLoadErrorMessage: String?

    init(device: MTLDevice) {
        self.device = device
        loadFrameworkLibrary()
    }

    private func loadFrameworkLibrary() {
        let frameworkBundle = Bundle(for: MetalFrameworkBundleLocator.self)
        do {
            self.defaultLibrary = try device.makeDefaultLibrary(bundle: frameworkBundle)
            self.libraryLoadErrorMessage = nil
        } catch {
            if let fallback = device.makeDefaultLibrary() {
                self.defaultLibrary = fallback
                self.libraryLoadErrorMessage = nil
            } else {
                self.defaultLibrary = nil
                self.libraryLoadErrorMessage = error.localizedDescription
            }
        }
    }

    func registerSourceLibrary(key: String, source: String) throws {
        let options = MTLCompileOptions()
        options.mathMode = .fast
        do {
            let compiled = try device.makeLibrary(source: source, options: options)
            dynamicLibraries[key] = compiled
        } catch {
            throw MetalProcessingError.libraryLoadFailed(error.localizedDescription)
        }
    }

    func pipelineState(for functionName: String) throws -> MTLComputePipelineState {
        if let cached = pipelineCache[functionName] {
            return cached
        }

        let function: MTLFunction?
        if let defaultFn = defaultLibrary?.makeFunction(name: functionName) {
            function = defaultFn
        } else {
            function = dynamicLibraries.values.lazy.compactMap { $0.makeFunction(name: functionName) }.first
        }

        guard let resolvedFunction = function else {
            if defaultLibrary == nil, dynamicLibraries.isEmpty, let errMsg = libraryLoadErrorMessage {
                throw MetalProcessingError.libraryLoadFailed(errMsg)
            }
            throw MetalProcessingError.functionNotFound(functionName)
        }

        do {
            let pipeline = try device.makeComputePipelineState(function: resolvedFunction)
            pipelineCache[functionName] = pipeline
            return pipeline
        } catch {
            throw MetalProcessingError.pipelineCreationFailed(error.localizedDescription)
        }
    }

    var cachedPipelineNames: [String] {
        Array(pipelineCache.keys).sorted()
    }

    var hasLoadedDefaultLibrary: Bool {
        defaultLibrary != nil
    }

    func clearCache() {
        pipelineCache.removeAll()
        dynamicLibraries.removeAll()
    }
}
