import Foundation
@preconcurrency import Metal

/// Private anchor class used to locate `ImageProcessing.framework`'s bundle and `default.metallib`.
private final class MetalFrameworkBundleLocator {}

/// Known compute kernel names compiled into `ImageProcessing.framework`.
public enum MetalKernelName: String, CaseIterable, Sendable {
    case linearGainAndClamp = "finalcam_linear_gain_and_clamp"
    case luminanceHistogram64 = "finalcam_luminance_histogram_64"
}

/// Manages Metal shader library loading, runtime source compilation, and compute pipeline caching.
/// Owned internally by `MetalComputeEngine` (actor-isolated) so Metal objects never cross concurrency domains.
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

    /// Loads `default.metallib` from `ImageProcessing.framework`, falling back to `device.makeDefaultLibrary()`.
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

    /// Registers a runtime-compiled MSL source library under a unique namespace key.
    func registerSourceLibrary(key: String, source: String) throws {
        let options = MTLCompileOptions()
        options.fastMathEnabled = true
        do {
            let compiled = try device.makeLibrary(source: source, options: options)
            dynamicLibraries[key] = compiled
        } catch {
            throw MetalProcessingError.libraryLoadFailed(error.localizedDescription)
        }
    }

    /// Returns a cached or freshly created `MTLComputePipelineState` for a registered kernel function.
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

    /// Returns all currently cached compute pipeline function names.
    var cachedPipelineNames: [String] {
        Array(pipelineCache.keys).sorted()
    }

    /// Indicates whether the compiled `ImageProcessing.framework` Metal library loaded successfully.
    var hasLoadedDefaultLibrary: Bool {
        defaultLibrary != nil
    }

    /// Clears cached pipeline states and dynamic libraries under memory pressure.
    func clearCache() {
        pipelineCache.removeAll()
        dynamicLibraries.removeAll()
    }
}
