@preconcurrency import CoreML
import Foundation
import ModelLab
import XCTest

final class CoreMLInferenceAndComparisonTests: XCTestCase {
    func testCoreMLImageAdapterPreprocessesNCHWAndNHWCWithNormalization() throws {
        let adapter = CoreMLImageAdapter()
        // 2x2 solid RGBA pixel: (0.5, 0.25, 0.75, 1.0)
        var rgba = [Float](repeating: 0.0, count: 2 * 2 * 4)
        for i in 0..<4 {
            rgba[i * 4] = 0.5
            rgba[i * 4 + 1] = 0.25
            rgba[i * 4 + 2] = 0.75
            rgba[i * 4 + 3] = 1.0
        }

        let nchwSpec = CoreMLImagePreprocessSpec(
            targetWidth: 4,
            targetHeight: 4,
            layout: .nchw,
            channelMean: [0.0, 0.0, 0.0],
            channelStd: [1.0, 1.0, 1.0]
        )
        let nchwArray = try adapter.makeInputMultiArray(rgbaFloat: rgba, width: 2, height: 2, spec: nchwSpec)
        XCTAssertEqual(nchwArray.shape.map { $0.intValue }, [1, 3, 4, 4])
        XCTAssertEqual(nchwArray[[0, 0, 0, 0]].floatValue, 0.5, accuracy: 1e-4)
        XCTAssertEqual(nchwArray[[0, 1, 2, 2]].floatValue, 0.25, accuracy: 1e-4)
        XCTAssertEqual(nchwArray[[0, 2, 3, 3]].floatValue, 0.75, accuracy: 1e-4)

        let nhwcSpec = CoreMLImagePreprocessSpec(
            targetWidth: 2,
            targetHeight: 2,
            layout: .nhwc,
            channelMean: [0.5, 0.25, 0.75],
            channelStd: [0.5, 0.5, 0.5]
        )
        let nhwcArray = try adapter.makeInputMultiArray(rgbaFloat: rgba, width: 2, height: 2, spec: nhwcSpec)
        XCTAssertEqual(nhwcArray.shape.map { $0.intValue }, [1, 2, 2, 3])
        XCTAssertEqual(nhwcArray[[0, 0, 0, 0]].floatValue, 0.0, accuracy: 1e-5)
        XCTAssertEqual(nhwcArray[[0, 1, 1, 1]].floatValue, 0.0, accuracy: 1e-5)
        XCTAssertEqual(nhwcArray[[0, 1, 1, 2]].floatValue, 0.0, accuracy: 1e-5)
    }

    func testCoreMLImageAdapterDecodesDepthMapAndSanitizesNonFiniteValues() throws {
        let adapter = CoreMLImageAdapter()
        let outArray = try MLMultiArray(shape: [1, 1, 2, 2], dataType: .float32)
        let ptr = outArray.dataPointer.bindMemory(to: Float.self, capacity: 4)
        ptr[0] = 2.0
        ptr[1] = 6.0
        ptr[2] = 10.0
        ptr[3] = Float.nan

        let decoded = try adapter.decodeSingleChannelMap(from: outArray, normalization: .minMaxRescale)
        XCTAssertEqual(decoded.width, 2)
        XCTAssertEqual(decoded.height, 2)
        XCTAssertEqual(decoded.values.count, 4)
        XCTAssertTrue(decoded.values.allSatisfy { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 })
        // NaN was sanitized to 0.0, so range is [0.0, 10.0]
        XCTAssertEqual(decoded.values[0], 0.2, accuracy: 1e-5)
        XCTAssertEqual(decoded.values[1], 0.6, accuracy: 1e-5)
        XCTAssertEqual(decoded.values[2], 1.0, accuracy: 1e-5)
        XCTAssertEqual(decoded.values[3], 0.0, accuracy: 1e-5)
    }

    func testModelComparisonRunnerExecutesSequentiallyAndReportsHonestTelemetry() async throws {
        let runner = ModelComparisonRunner()
        let models = Array(ModelCatalog.allModels.prefix(2))
        XCTAssertEqual(models.count, 2)

        let width = 8
        let height = 8
        let source = [Float](repeating: 0.4, count: width * height * 4)

        let candidates: [ModelComparisonCandidate] = [
            ModelComparisonCandidate(model: models[0]) { pixels, _, _ in
                pixels.map { min($0 + 0.1, 1.0) }
            },
            ModelComparisonCandidate(model: models[1]) { pixels, _, _ in
                pixels.map { max($0 - 0.1, 0.0) }
            }
        ]

        let session = await runner.compareSequentially(
            sourceRGBAFloat: source,
            width: width,
            height: height,
            candidates: candidates,
            thermalState: .nominal
        )

        XCTAssertEqual(session.inputWidth, width)
        XCTAssertEqual(session.inputHeight, height)
        XCTAssertEqual(session.inputPixelDigest.count, 64)
        XCTAssertEqual(session.entries.count, 2)
        XCTAssertTrue(session.entries.allSatisfy { $0.succeeded })
        XCTAssertTrue(session.entries.allSatisfy { $0.measuredLatencyMilliseconds >= 0.0 })
        XCTAssertNotEqual(session.entries[0].outputPixelDigest, session.entries[1].outputPixelDigest)

        // Critical thermal state must cleanly abort both candidates without crashing
        let thermalSession = await runner.compareSequentially(
            sourceRGBAFloat: source,
            width: width,
            height: height,
            candidates: candidates,
            thermalState: .critical
        )
        XCTAssertTrue(thermalSession.entries.allSatisfy { !$0.succeeded })
        XCTAssertTrue(thermalSession.entries.allSatisfy { $0.thermalStateLabel == "Critical" })
    }
}
