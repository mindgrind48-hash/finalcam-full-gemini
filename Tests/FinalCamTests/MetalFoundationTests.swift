import Foundation
import ImageProcessing
import XCTest

final class MetalFoundationTests: XCTestCase {
    func testCapabilityDetectionReportsHonestUnavailableInForcedFallbackMode() async {
        let fallbackEngine = MetalComputeEngine(forceCPUFallback: true)
        let caps = await fallbackEngine.capabilities
        XCTAssertFalse(caps.isHardwareGPUAvailable)
        XCTAssertEqual(caps.gpuFamilyTier, .unavailable)
        XCTAssertEqual(caps.maxThreadsPerThreadgroupWidth, 0)
    }

    func testLinearGainCPUFallbackProducesExactExpectedPixels() async throws {
        let engine = MetalComputeEngine(forceCPUFallback: true)
        // 2x2 RGBA8 fixture: mid-gray (100, 100, 100, 255)
        let input: [UInt8] = [
            100, 100, 100, 255,
            50, 100, 150, 255,
            200, 200, 200, 255,
            0, 0, 0, 255
        ]
        let params = LinearGainParameters(gainR: 1.5, gainG: 1.0, gainB: 0.5, offset: 0.0)
        let result = try await engine.applyLinearGain(
            rgbaBytes: input,
            width: 2,
            height: 2,
            parameters: params,
            thermalState: .nominal
        )

        XCTAssertEqual(result.width, 2)
        XCTAssertEqual(result.height, 2)
        XCTAssertEqual(result.rgbaBytes.count, 16)
        if case .coreImageCPUFallback = result.executionPath {
            // Expected honest fallback path
        } else {
            XCTFail("Expected .coreImageCPUFallback when forceCPUFallback is true.")
        }

        // Pixel 0: (100*1.5=150, 100*1.0=100, 100*0.5=50, 255)
        XCTAssertEqual(Int(result.rgbaBytes[0]), 150, accuracy: 1)
        XCTAssertEqual(Int(result.rgbaBytes[1]), 100, accuracy: 1)
        XCTAssertEqual(Int(result.rgbaBytes[2]), 50, accuracy: 1)
        XCTAssertEqual(result.rgbaBytes[3], 255)

        // Pixel 2: red clamped to 255
        XCTAssertEqual(result.rgbaBytes[8], 255)
        XCTAssertGreaterThanOrEqual(result.measuredMilliseconds, 0.0)
    }

    func testAutoEngineGPUOrFallbackMatchesCPUReferenceAndReusesPool() async throws {
        let autoEngine = MetalComputeEngine(maxPooledBytes: 8 * 1024 * 1024, forceCPUFallback: false)
        let cpuEngine = MetalComputeEngine(forceCPUFallback: true)

        let width = 8
        let height = 8
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for idx in 0..<(width * height) {
            let base = idx * 4
            rgba[base] = UInt8((idx * 3) % 256)
            rgba[base + 1] = UInt8((idx * 5) % 256)
            rgba[base + 2] = UInt8((idx * 7) % 256)
            rgba[base + 3] = 255
        }

        let params = LinearGainParameters(gainR: 1.15, gainG: 0.95, gainB: 1.05, offset: 0.02)

        // Run twice so GPU pool reuse is exercised when Metal is available
        let firstAuto = try await autoEngine.applyLinearGain(
            rgbaBytes: rgba,
            width: width,
            height: height,
            parameters: params,
            thermalState: .nominal
        )
        let secondAuto = try await autoEngine.applyLinearGain(
            rgbaBytes: rgba,
            width: width,
            height: height,
            parameters: params,
            thermalState: .nominal
        )
        let cpuRef = try await cpuEngine.applyLinearGain(
            rgbaBytes: rgba,
            width: width,
            height: height,
            parameters: params,
            thermalState: .nominal
        )

        XCTAssertEqual(firstAuto.rgbaBytes.count, cpuRef.rgbaBytes.count)
        XCTAssertEqual(secondAuto.rgbaBytes.count, cpuRef.rgbaBytes.count)

        // Verify parity within +/- 1 LSB between GPU and CPU reference
        for idx in 0..<cpuRef.rgbaBytes.count {
            let diff = abs(Int(firstAuto.rgbaBytes[idx]) - Int(cpuRef.rgbaBytes[idx]))
            XCTAssertLessThanOrEqual(diff, 1)
        }

        // If GPU executed both passes, pool should record texture cache hits
        if case .metalGPU = secondAuto.executionPath {
            let stats = await autoEngine.resourcePoolStats()
            XCTAssertGreaterThanOrEqual(stats.textureCacheHits, 1)
            await autoEngine.purgeResources()
            let postPurge = await autoEngine.resourcePoolStats()
            XCTAssertEqual(postPurge.pooledTextureCount, 0)
            XCTAssertEqual(postPurge.pooledEstimatedBytes, 0)
        }
    }

    func testLuminanceHistogram64SumsToExactPixelCount() async throws {
        let engine = MetalComputeEngine(forceCPUFallback: false)
        let width = 4
        let height = 4
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        for idx in 0..<(width * height) {
            let base = idx * 4
            let shade = UInt8(idx * 16)
            rgba[base] = shade
            rgba[base + 1] = shade
            rgba[base + 2] = shade
            rgba[base + 3] = 255
        }

        let hist = try await engine.computeLuminanceHistogram64(
            rgbaBytes: rgba,
            width: width,
            height: height,
            thermalState: .nominal
        )

        XCTAssertEqual(hist.bins.count, 64)
        XCTAssertEqual(hist.pixelCount, 16)
        let sum = hist.bins.reduce(0) { $0 + Int($1) }
        XCTAssertEqual(sum, 16)
    }

    func testThermalCriticalAndInvalidDimensionsThrowExpectedErrors() async {
        let engine = MetalComputeEngine(forceCPUFallback: true)
        let validPixel: [UInt8] = [128, 128, 128, 255]

        do {
            _ = try await engine.applyLinearGain(
                rgbaBytes: validPixel,
                width: 1,
                height: 1,
                parameters: LinearGainParameters(),
                thermalState: .critical
            )
            XCTFail("Expected .thermalThrottled error.")
        } catch let error as MetalProcessingError {
            XCTAssertEqual(error, .thermalThrottled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await engine.applyLinearGain(
                rgbaBytes: [],
                width: 0,
                height: 4,
                parameters: LinearGainParameters(),
                thermalState: .nominal
            )
            XCTFail("Expected .invalidDimensions error.")
        } catch let error as MetalProcessingError {
            XCTAssertEqual(error, .invalidDimensions(width: 0, height: 4))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
