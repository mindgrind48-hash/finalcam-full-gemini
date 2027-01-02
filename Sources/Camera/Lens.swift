import AVFoundation

/// Physical cameras plus sensor crops. Physical devices are used so that RAW stays available.
enum Lens: String, CaseIterable, Identifiable {
    case ultraWide = "0.5", wide = "1", wide2x = "2", tele = "4", tele8x = "8", front = "Front"

    var id: String { rawValue }

    var deviceType: AVCaptureDevice.DeviceType {
        switch self {
        case .ultraWide: return .builtInUltraWideCamera
        case .wide, .wide2x, .front: return .builtInWideAngleCamera
        case .tele, .tele8x: return .builtInTelephotoCamera
        }
    }

    var position: AVCaptureDevice.Position { self == .front ? .front : .back }

    var crop: CGFloat { self == .wide2x || self == .tele8x ? 2 : 1 }

    var device: AVCaptureDevice? {
        AVCaptureDevice.default(deviceType, for: .video, position: position)
    }
}

enum CaptureFormat: String, CaseIterable, Identifiable {
    case heif = "HEIF", proRAW = "ProRAW", bayer = "RAW"
    var id: String { rawValue }
}
