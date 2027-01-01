import Foundation
import ImageProcessing
import XCTest

final class BayerRAWTests: XCTestCase {
    func testCFAPatternParsingAndChannelMapping() {
        XCTAssertEqual(BayerCFAPattern.fromDNGPatternBytes([0, 1, 1, 2]), .rggb)
        XCTAssertEqual(BayerCFAPattern.fromDNGPatternBytes([2, 1, 1, 0]), .bggr)
        XCTAssertEqual(BayerCFAPattern.fromDNGPatternBytes([1, 0, 2, 1]), .grbg)
        XCTAssertEqual(BayerCFAPattern.fromDNGPatternBytes([1, 2, 0, 1]), .gbrg)
        XCTAssertNil(BayerCFAPattern.fromDNGPatternBytes([0, 0, 0, 0]))

        XCTAssertEqual(BayerCFAPattern.rggb.channel(atX: 0, y: 0), 0)
        XCTAssertEqual(BayerCFAPattern.rggb.channel(atX: 1, y: 0), 1)
        XCTAssertEqual(BayerCFAPattern.rggb.channel(atX: 0, y: 1), 1)
        XCTAssertEqual(BayerCFAPattern.rggb.channel(atX: 1, y: 1), 2)
    }

    func test14BitPackedAnd16BitUnpackingRoundTrip() throws {
        // 4 known 14-bit samples: 0, 1024, 8192, 16383
        let originals: [UInt16] = [0, 1024, 8192, 16383]
        var bitBuffer: UInt64 = 0
        var bits = 0
        var packed: [UInt8] = []
        for s in originals {
            bitBuffer = (bitBuffer << 14) | UInt64(s)
            bits += 14
            while bits >= 8 {
                bits -= 8
                packed.append(UInt8((bitBuffer >> bits) & 0xFF))
            }
        }
        if bits > 0 {
            packed.append(UInt8((bitBuffer << (8 - bits)) & 0xFF))
        }
        XCTAssertEqual(packed.count, 7)

        let unpacked14 = try BayerDNGReader.unpack14BitPacked(packedBytes: packed, width: 2, height: 2)
        XCTAssertEqual(unpacked14, originals)

        // 16-bit little-endian round trip
        var leBytes: [UInt8] = []
        for s in originals {
            leBytes.append(UInt8(s & 0xFF))
            leBytes.append(UInt8((s >> 8) & 0xFF))
        }
        let unpacked16 = try BayerDNGReader.unpack16Bit(rawBytes: leBytes, width: 2, height: 2, bigEndian: false)
        XCTAssertEqual(unpacked16, originals)
    }

    func testQuadBayerMergeHalvesDimensionsAndAveragesQuads() throws {
        // 4x4 uniform-per-quad fixture
        let samples: [UInt16] = [
            100, 100, 200, 200,
            100, 100, 200, 200,
            300, 300, 400, 400,
            300, 300, 400, 400
        ]
        let meta = BayerRAWMetadata(
            width: 4,
            height: 4,
            cfaPattern: .rggb,
            bitDepth: .bit14,
            isQuadBayer: true
        )
        let merged = try BayerDNGReader.mergeQuadBayerCPU(BayerRAWFrame(samples: samples, metadata: meta))
        XCTAssertEqual(merged.metadata.width, 2)
        XCTAssertEqual(merged.metadata.height, 2)
        XCTAssertFalse(merged.metadata.isQuadBayer)
        XCTAssertEqual(merged.samples, [100, 200, 300, 400])
    }

    func testDemosaicUniformRGGBProducesExactBalancedColorAndMatchesCPU() async throws {
        let width = 4
        let height = 4
        let max14: UInt16 = 16383
        var samples = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let ch = BayerCFAPattern.rggb.channel(atX: x, y: y)
                if ch == 0 {
                    samples[y * width + x] = max14 // Full red
                } else if ch == 1 {
                    samples[y * width + x] = max14 / 2 // Half green
                } else {
                    samples[y * width + x] = 0 // Zero blue
                }
            }
        }
        let meta = BayerRAWMetadata(
            width: width,
            height: height,
            cfaPattern: .rggb,
            bitDepth: .bit14,
            blackLevel: 0.0,
            whiteLevel: Float(max14)
        )
        let frame = BayerRAWFrame(samples: samples, metadata: meta)

        let autoEngine = BayerDemosaicEngine(forceCPUFallback: false)
        let cpuEngine = BayerDemosaicEngine(forceCPUFallback: true)

        let autoRes = try await autoEngine.demosaic(frame: frame, thermalState: .nominal)
        let cpuRes = try await cpuEngine.demosaic(frame: frame, thermalState: .nominal)

        XCTAssertEqual(autoRes.width, width)
        XCTAssertEqual(autoRes.height, height)
        XCTAssertEqual(autoRes.rgbaBytes.count, width * height * 4)

        // Every pixel should reconstruct pure bright orange-red: R~255, G~128, B~0
        XCTAssertEqual(Int(cpuRes.rgbaBytes[0]), 255, accuracy: 1)
        XCTAssertEqual(Int(cpuRes.rgbaBytes[1]), 128, accuracy: 1)
        XCTAssertEqual(Int(cpuRes.rgbaBytes[2]), 0, accuracy: 1)

        // Parity between GPU/auto and CPU reference within +/- 1 LSB
        for idx in 0..<cpuRes.rgbaBytes.count {
            let diff = abs(Int(autoRes.rgbaBytes[idx]) - Int(cpuRes.rgbaBytes[idx]))
            XCTAssertLessThanOrEqual(diff, 1)
        }
    }

    func testReaderRejectsTruncatedAndNonDNGData() {
        let reader = BayerDNGReader()
        XCTAssertThrowsError(try reader.readMetadata(from: Data()))
        XCTAssertThrowsError(try BayerDNGReader.unpack14BitPacked(packedBytes: [0x01, 0x02], width: 4, height: 4))
    }
}
