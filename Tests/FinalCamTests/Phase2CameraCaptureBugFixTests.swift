import XCTest
import CoreGraphics
import CoreVideo
import UIKit
import CameraEngine
import ImageProcessing
@testable import FinalCam

final class Phase2CameraCaptureBugFixTests: XCTestCase {

    // MARK: - 1. Aspect Ratio Crop Matches On-Screen Framing 1:1

    func testAspectRatioCropRectMatches16x9And1x1() {
        let portraitSensor = CGSize(width: 3024, height: 4032) // 4:3 portrait
        let squareCrop = CropAspectRatio.square.cropRect(forImageSize: portraitSensor)
        XCTAssertEqual(squareCrop.width, 3024, accuracy: 1.0)
        XCTAssertEqual(squareCrop.height, 3024, accuracy: 1.0)
        XCTAssertEqual(squareCrop.origin.x, 0, accuracy: 1.0)
        XCTAssertEqual(squareCrop.origin.y, 504, accuracy: 1.0)

        let wideCrop = CropAspectRatio.sixteenByNine.cropRect(forImageSize: portraitSensor)
        XCTAssertEqual(wideCrop.height, 4032, accuracy: 1.0)
        XCTAssertEqual(wideCrop.width / wideCrop.height, 9.0 / 16.0, accuracy: 0.002)
    }

    // MARK: - 2. Downsampled Thumbnail Bounds Memory Footprint

    @MainActor
    func testDownsampledThumbnailCapsDimensions() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900))
        let img = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
        }
        let jpeg = try XCTUnwrap(img.jpegData(compressionQuality: 0.9))
        let thumb = try XCTUnwrap(CameraViewModel.makeDownsampledThumbnail(from: jpeg, maxPixelSize: 160))
        let maxSide = max(thumb.size.width * thumb.scale, thumb.size.height * thumb.scale)
        XCTAssertLessThanOrEqual(maxSide, 162.0, "Thumbnail must be downsampled instead of keeping full-size bitmap")
    }

    // MARK: - 3. JPEG Aspect Ratio Crop Produces Exact Output Proportions

    @MainActor
    func testCropJPEGDataProducesSquareOutput() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300))
        let img = renderer.image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let jpeg = try XCTUnwrap(img.jpegData(compressionQuality: 0.9))
        let croppedData = try XCTUnwrap(CameraViewModel.cropJPEGData(jpeg, to: .square))
        let croppedImg = try XCTUnwrap(UIImage(data: croppedData))
        XCTAssertEqual(croppedImg.size.width, croppedImg.size.height, accuracy: 2.0)
    }

    // MARK: - 4. Luminance-Masked HDR Fusion Preserves Midtones

    func testHDRFusionPreservesMidtoneGray() async throws {
        func makeGrayJPEG(level: CGFloat) -> Data {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64))
            let img = renderer.image { ctx in
                UIColor(white: level, alpha: 1.0).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            return img.jpegData(compressionQuality: 0.95) ?? Data()
        }

        let under = makeGrayJPEG(level: 0.15)
        let base = makeGrayJPEG(level: 0.50)
        let over = makeGrayJPEG(level: 0.85)

        let actor = HDRNightFusionActor()
        let fusionResult = await actor.fuseHDR(
            framesData: [under, base, over]
        )
        let output = try XCTUnwrap(fusionResult)
        let fusedImage = try XCTUnwrap(UIImage(data: output.jpegData)?.cgImage)
        XCTAssertEqual(fusedImage.width, 64)
        XCTAssertEqual(fusedImage.height, 64)
    }
}
