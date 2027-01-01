@testable import CameraEngine
import Foundation
import XCTest

final class PhotoFormatTests: XCTestCase {
    func testDetectsValidJPEGHeader() {
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x10])
        XCTAssertTrue(PhotoFormatMetadataVerifier.isValidJPEGHeader(jpegBytes))
        XCTAssertFalse(PhotoFormatMetadataVerifier.isValidDNGHeader(jpegBytes))

        let verified = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: jpegBytes,
            isRawPhotoFlag: false,
            wasProRAWRequested: false,
            fallback: .jpeg
        )
        XCTAssertEqual(verified, .jpeg)
    }

    func testDetectsValidHEIFHeader() {
        var heifBytes = Data([0x00, 0x00, 0x00, 0x18])
        heifBytes.append(contentsOf: "ftypheic".utf8)
        XCTAssertTrue(PhotoFormatMetadataVerifier.isValidHEIFHeader(heifBytes))

        let verified = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: heifBytes,
            isRawPhotoFlag: false,
            wasProRAWRequested: false,
            fallback: .heif
        )
        XCTAssertEqual(verified, .heif)
    }

    func testDetectsGenuineBayerRAWAndAppleProRAWDNGHeaders() {
        let littleEndianDNG = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00])
        let bigEndianDNG = Data([0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08])
        XCTAssertTrue(PhotoFormatMetadataVerifier.isValidDNGHeader(littleEndianDNG))
        XCTAssertTrue(PhotoFormatMetadataVerifier.isValidDNGHeader(bigEndianDNG))

        let bayer = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: littleEndianDNG,
            isRawPhotoFlag: true,
            wasProRAWRequested: false,
            fallback: .bayerRAW
        )
        XCTAssertEqual(bayer, .bayerRAW)
        XCTAssertEqual(bayer.fileExtension, "dng")

        let proRAW = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: bigEndianDNG,
            isRawPhotoFlag: true,
            wasProRAWRequested: true,
            fallback: .appleProRAW
        )
        XCTAssertEqual(proRAW, .appleProRAW)
        XCTAssertEqual(proRAW.fileExtension, "dng")
    }

    func testNeverFalselyLabelsProcessedImageAsRAWOrProRAW() {
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let spoofedAttempt = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: jpegBytes,
            isRawPhotoFlag: true,
            wasProRAWRequested: true,
            fallback: .appleProRAW
        )
        XCTAssertEqual(spoofedAttempt, .jpeg)

        let dngBytesWithoutRawFlag = Data([0x49, 0x49, 0x2A, 0x00, 0x08, 0x00])
        let unflaggedAttempt = PhotoFormatMetadataVerifier.verifyCapturedFormat(
            data: dngBytesWithoutRawFlag,
            isRawPhotoFlag: false,
            wasProRAWRequested: true,
            fallback: .appleProRAW
        )
        XCTAssertFalse(unflaggedAttempt.isRawContainer)
    }
}
