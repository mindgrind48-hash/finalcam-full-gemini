import AVFoundation
import CoreGraphics

/// Histogram, highlight zebras and focus peaking from the live preview, about 8 times a second.
final class LiveAnalyzer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "finalcam.analyzer")
    var zebras = false  // set these on `queue`
    var peaking = false
    var report: (([Float], CGImage?) -> Void)?
    private var last = CMTime.zero

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard abs(CMTimeGetSeconds(CMTimeSubtract(time, last))) > 0.12,
              let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        last = time
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return }
        let fullWidth = CVPixelBufferGetWidthOfPlane(buffer, 0)
        let fullHeight = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let luma = base.assumingMemoryBound(to: UInt8.self)
        let step = max(1, fullWidth / 360)
        let width = fullWidth / step, height = fullHeight / step
        guard width > 2, height > 2 else { return }

        var bins = [Float](repeating: 0, count: 64)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<(height - 1) {
            for x in 0..<(width - 1) {
                let offset = y * step * row + x * step
                let value = Int(luma[offset])
                bins[value / 4] += 1
                let i = (y * width + x) * 4
                if peaking, abs(value - Int(luma[offset + step])) + abs(value - Int(luma[offset + step * row])) > 40 {
                    pixels[i + 1] = 255
                    pixels[i + 3] = 255
                } else if zebras, value > 247, ((x + y) / 3) % 2 == 0 {
                    pixels[i] = 220
                    pixels[i + 3] = 220
                }
            }
        }
        let peak = max(bins.max() ?? 1, 1)
        var overlay: CGImage?
        if zebras || peaking, let provider = CGDataProvider(data: Data(pixels) as CFData) {
            overlay = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        report?(bins.map { $0 / peak }, overlay)
    }
}
