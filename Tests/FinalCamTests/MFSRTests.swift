import Foundation
import ImageProcessing
import XCTest

final class MFSRTests: XCTestCase {
    private func makeSyntheticPattern(width: Int, height: Int, shiftX: Int = 0, shiftY: Int = 0) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let sx = min(max(x + shiftX, 0), width - 1)
                let sy = min(max(y + shiftY, 0), height - 1)
                let idx = (y * width + x) * 4
                let checker = ((sx / 2) + (sy / 2)) % 2 == 0
                bytes[idx] = checker ? 200 : 40
                bytes[idx + 1] = UInt8(min(255, sx * 12))
                bytes[idx + 2] = UInt8(min(255, sy * 12))
                bytes[idx + 3] = 255
            }
        }
        return bytes
    }

    func testDynamic1_5xOutputDimensionsScaleWithSourceResolution() {
        let config = MFSRConfiguration(scaleFactor: 1.5)
        let small = config.outputDimensions(forSourceWidth: 16, height: 12)
        XCTAssertEqual(small.width, 24)
        XCTAssertEqual(small.height, 18)

        let twelveMP = config.outputDimensions(forSourceWidth: 4032, height: 3024)
        XCTAssertEqual(twelveMP.width, 6048)
        XCTAssertEqual(twelveMP.height, 4536)
    }

    func testAlignmentDetectsKnownShiftAndRejectsCorruptedOutlier() {
        let width = 16
        let height = 16
        let refBytes = makeSyntheticPattern(width: width, height: height, shiftX: 0, shiftY: 0)
        let shiftedBytes = makeSyntheticPattern(width: width, height: height, shiftX: 1, shiftY: 0)
        let outlierBytes = [UInt8](repeating: 255, count: width * height * 4)

        let ref = MFSRBurstFrame(
            rgbaBytes: refBytes,
            metadata: BurstFrameCaptureMetadata(frameIndex: 0, timestampSeconds: 0.0, exposureDurationSeconds: 0.01, iso: 100, sharpnessScore: 1.0, width: width, height: height)
        )
        let shifted = MFSRBurstFrame(
            rgbaBytes: shiftedBytes,
            metadata: BurstFrameCaptureMetadata(frameIndex: 1, timestampSeconds: 0.03, exposureDurationSeconds: 0.01, iso: 100, sharpnessScore: 0.9, width: width, height: height)
        )
        let outlier = MFSRBurstFrame(
            rgbaBytes: outlierBytes,
            metadata: BurstFrameCaptureMetadata(frameIndex: 2, timestampSeconds: 0.06, exposureDurationSeconds: 0.01, iso: 100, sharpnessScore: 0.5, width: width, height: height)
        )

        let aligner = MFSRAlignmentEngine()
        let config = MFSRConfiguration(maxAllowedMotionPixels: 4.0, maxAllowedPhotometricResidual: 0.22)

        let shiftedVec = aligner.estimateAlignment(reference: ref, target: shifted, config: config)
        XCTAssertFalse(shiftedVec.isRejectedForMotion)
        XCTAssertEqual(shiftedVec.shiftX, -1.0, accuracy: 0.6)

        let outlierVec = aligner.estimateAlignment(reference: ref, target: outlier, config: config)
        XCTAssertTrue(outlierVec.isRejectedForMotion)
    }

    func testTiledProcessingMatchesSingleTileAndGPUCPUParity() async throws {
        let width = 12
        let height = 12
        let baseBytes = makeSyntheticPattern(width: width, height: height)
        let frame0 = MFSRBurstFrame(
            rgbaBytes: baseBytes,
            metadata: BurstFrameCaptureMetadata(frameIndex: 0, timestampSeconds: 0.0, exposureDurationSeconds: 0.01, iso: 100, sharpnessScore: 1.0, width: width, height: height)
        )
        let frame1 = MFSRBurstFrame(
            rgbaBytes: baseBytes,
            metadata: BurstFrameCaptureMetadata(frameIndex: 1, timestampSeconds: 0.02, exposureDurationSeconds: 0.01, iso: 100, sharpnessScore: 0.95, width: width, height: height)
        )

        let cpuEngine = WronskiMFSREngine(forceCPUFallback: true)
        let autoEngine = WronskiMFSREngine(forceCPUFallback: false)

        let smallTileCfg = MFSRConfiguration(scaleFactor: 1.5, tileSize: 8)
        let singleTileCfg = MFSRConfiguration(scaleFactor: 1.5, tileSize: 64)

        let tiledCPU = try await cpuEngine.superResolve(burst: [frame0, frame1], config: smallTileCfg, thermalState: .nominal)
        let singleCPU = try await cpuEngine.superResolve(burst: [frame0, frame1], config: singleTileCfg, thermalState: .nominal)
        let autoRes = try await autoEngine.superResolve(burst: [frame0, frame1], config: smallTileCfg, thermalState: .nominal)

        XCTAssertEqual(tiledCPU.outputWidth, 18)
        XCTAssertEqual(tiledCPU.outputHeight, 18)
        XCTAssertGreaterThan(tiledCPU.tilesProcessed, 1)
        XCTAssertEqual(singleCPU.tilesProcessed, 1)
        XCTAssertEqual(tiledCPU.rgbaBytes, singleCPU.rgbaBytes)

        // GPU/auto parity within +/- 2 LSB
        XCTAssertEqual(autoRes.rgbaBytes.count, tiledCPU.rgbaBytes.count)
        for idx in 0..<tiledCPU.rgbaBytes.count {
            let diff = abs(Int(autoRes.rgbaBytes[idx]) - Int(tiledCPU.rgbaBytes[idx]))
            XCTAssertLessThanOrEqual(diff, 2)
        }
    }

    func testThermalCriticalAndEmptyBurstThrowExpectedErrors() async {
        let engine = WronskiMFSREngine(forceCPUFallback: true)
        do {
            _ = try await engine.superResolve(burst: [], thermalState: .nominal)
            XCTFail("Expected .emptyBurst error.")
        } catch let error as MFSRError {
            XCTAssertEqual(error, .emptyBurst)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        let frame = MFSRBurstFrame(
            rgbaBytes: [UInt8](repeating: 128, count: 4 * 4 * 4),
            metadata: BurstFrameCaptureMetadata(frameIndex: 0, timestampSeconds: 0.0, exposureDurationSeconds: 0.01, iso: 100, width: 4, height: 4)
        )
        do {
            _ = try await engine.superResolve(burst: [frame], thermalState: .critical)
            XCTFail("Expected .thermalThrottled error.")
        } catch let error as MFSRError {
            XCTAssertEqual(error, .thermalThrottled)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
