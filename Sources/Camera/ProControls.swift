import AVFoundation

struct ManualSettings {
    var exposure = false
    var iso: Float = 100
    var shutter: Double = 1.0 / 120  // seconds
    var focus = false
    var lensPosition: Float = 0.5
    var whiteBalance = false
    var kelvin: Float = 5500
    var tint: Float = 0
}

struct DeviceLimits {
    var minISO: Float = 50, maxISO: Float = 3200
    var minShutter: Double = 1.0 / 8000, maxShutter: Double = 1.0 / 3
}

extension CameraModel {
    /// Applies the manual panel to the active device. Anything switched off returns to automatic.
    func applyManual() {
        let wanted = manual
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            defer { device.unlockForConfiguration() }
            let format = device.activeFormat

            if wanted.exposure, device.isExposureModeSupported(.custom) {
                let seconds = min(max(wanted.shutter, CMTimeGetSeconds(format.minExposureDuration)),
                                  CMTimeGetSeconds(format.maxExposureDuration))
                device.setExposureModeCustom(
                    duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000),
                    iso: min(max(wanted.iso, format.minISO), format.maxISO), completionHandler: nil)
            } else if device.exposureMode == .custom, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }

            if wanted.focus, device.isLockingFocusWithCustomLensPositionSupported {
                device.setFocusModeLocked(lensPosition: wanted.lensPosition, completionHandler: nil)
            } else if !wanted.focus, device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }

            if wanted.whiteBalance, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                var gains = device.deviceWhiteBalanceGains(for: .init(temperature: wanted.kelvin, tint: wanted.tint))
                let limit = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), limit)
                gains.greenGain = min(max(gains.greenGain, 1), limit)
                gains.blueGain = min(max(gains.blueGain, 1), limit)
                device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
            } else if !wanted.whiteBalance, device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        }
    }

    /// Long press: focus and meter at the point, then hold both.
    func lock(at point: CGPoint) {
        focus(at: point)
        queue.asyncAfter(deadline: .now() + 0.8) {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.status = "AE/AF locked. Tap to release." }
        }
    }

    /// `scale` is relative to the zoom at the start of the pinch.
    func pinch(scale: CGFloat, began: Bool) {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            if began { self.pinchStart = device.videoZoomFactor }
            let limit = min(device.maxAvailableVideoZoomFactor, 8)
            device.videoZoomFactor = min(max(self.pinchStart * scale, device.minAvailableVideoZoomFactor), limit)
            device.unlockForConfiguration()
        }
    }

    func setTorch(_ on: Bool) {
        queue.async {
            guard let device = self.input?.device, device.hasTorch,
                  (try? device.lockForConfiguration()) != nil else { return }
            device.torchMode = on && device.isTorchModeSupported(.on) ? .on : .off
            device.unlockForConfiguration()
        }
    }

    func setResolution(_ megapixels: Int) {
        queue.async {
            guard let device = self.input?.device else { return }
            let match = device.activeFormat.supportedMaxPhotoDimensions.first {
                Int(Double($0.width) * Double($0.height) / 1e6) == megapixels
            }
            if let match { self.output.maxPhotoDimensions = match }
        }
    }

    func setAids(zebras: Bool, peaking: Bool) {
        analyzer.queue.async {
            self.analyzer.zebras = zebras
            self.analyzer.peaking = peaking
        }
    }
}
