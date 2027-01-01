@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Pure-logic + AVFoundation discovery service that dynamically queries hardware lenses
/// and computes optical-quality zoom presets without hardcoding unsupported hardware.
public enum CameraDiscoveryService {
    /// Discovers all available virtual and physical camera devices for a given position.
    public static func discoverDevices(for position: CameraPosition) -> [AVCaptureDevice] {
        let deviceTypes: [AVCaptureDevice.DeviceType]
        if position == .back {
            deviceTypes = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInUltraWideCamera,
                .builtInWideAngleCamera,
                .builtInTelephotoCamera
            ]
        } else {
            deviceTypes = [
                .builtInTrueDepthCamera,
                .builtInWideAngleCamera
            ]
        }

        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: position.avPosition
        )
        return session.devices
    }

    /// Maps an `AVCaptureDevice` to a Sendable `LensDescriptor`.
    public static func descriptor(for device: AVCaptureDevice, position: CameraPosition) -> LensDescriptor {
        let shortLabel: String
        switch device.deviceType {
        case .builtInTripleCamera:
            shortLabel = "Triple"
        case .builtInDualWideCamera, .builtInDualCamera:
            shortLabel = "Dual"
        case .builtInUltraWideCamera:
            shortLabel = "0.5×"
        case .builtInWideAngleCamera:
            shortLabel = position == .front ? "Front" : "1×"
        case .builtInTelephotoCamera:
            shortLabel = "Tele"
        case .builtInTrueDepthCamera:
            shortLabel = "Front"
        default:
            shortLabel = device.localizedName
        }

        return LensDescriptor(
            id: device.uniqueID,
            localizedName: device.localizedName,
            shortLabel: shortLabel,
            position: position,
            isVirtualDevice: device.isVirtualDevice,
            physicalApertureFNumber: device.lensAperture,
            minZoomFactor: Double(device.minAvailableVideoZoomFactor),
            maxZoomFactor: Double(device.maxAvailableVideoZoomFactor)
        )
    }

    /// Builds a complete runtime capability snapshot for the currently active `AVCaptureDevice`.
    public static func makeCapabilitiesSnapshot(
        activeDevice: AVCaptureDevice,
        position: CameraPosition,
        allDevicesForPosition: [AVCaptureDevice],
        focusMode: FocusModeState = .continuousAuto,
        exposureMode: ExposureModeState = .continuousAuto,
        whiteBalanceMode: WhiteBalanceModeState = .continuousAuto,
        supportsFlash: Bool? = nil
    ) -> CameraCapabilitiesSnapshot {
        let activeDescriptor = descriptor(for: activeDevice, position: position)
        let availableDescriptors = allDevicesForPosition.map { descriptor(for: $0, position: position) }

        let switchOvers = activeDevice.virtualDeviceSwitchOverVideoZoomFactors.map { Double(truncating: $0) }
        let startsWithUltraWide = activeDevice.constituentDevices.first?.deviceType == .builtInUltraWideCamera
        let supports48MP = activeDevice.activeFormat.supportedMaxPhotoDimensions.contains { dim in
            Int(dim.width) * Int(dim.height) >= 40_000_000
        }

        let (baseWide, presets) = buildZoomPresets(
            minDeviceZoom: Double(activeDevice.minAvailableVideoZoomFactor),
            maxDeviceZoom: Double(activeDevice.maxAvailableVideoZoomFactor),
            switchOverFactors: switchOvers,
            startsWithUltraWide: startsWithUltraWide,
            supportsHighResSensorCrop: supports48MP,
            position: position
        )

        let format = activeDevice.activeFormat
        let minDur = max(0.00001, format.minExposureDuration.seconds.isFinite ? format.minExposureDuration.seconds : 1.0 / 8000.0)
        let maxDur = max(minDur, format.maxExposureDuration.seconds.isFinite ? format.maxExposureDuration.seconds : 1.0)
        let currentDurRaw = activeDevice.exposureDuration.seconds
        let currentDur = ExposureController.clampedDuration(
            currentDurRaw.isFinite && currentDurRaw > 0 ? currentDurRaw : 1.0 / 60.0,
            minSeconds: minDur,
            maxSeconds: maxDur
        )

        var currentKelvin = ExposureController.defaultKelvin
        var currentTint: Float = 0.0
        let gains = activeDevice.deviceWhiteBalanceGains
        let maxGain = activeDevice.maxWhiteBalanceGain
        if maxGain >= 1.0,
           gains.redGain >= 1.0, gains.redGain <= maxGain,
           gains.greenGain >= 1.0, gains.greenGain <= maxGain,
           gains.blueGain >= 1.0, gains.blueGain <= maxGain {
            let tt = activeDevice.temperatureAndTintValues(for: gains)
            currentKelvin = ExposureController.clampedKelvin(tt.temperature)
            currentTint = ExposureController.clampedTint(tt.tint)
        }

        let exposureCaps = ExposureCapabilities(
            minEV: activeDevice.minExposureTargetBias,
            maxEV: activeDevice.maxExposureTargetBias,
            minISO: format.minISO,
            maxISO: format.maxISO,
            minDurationSeconds: minDur,
            maxDurationSeconds: maxDur,
            supportsCustomExposure: activeDevice.isExposureModeSupported(.custom),
            supportsLockedWhiteBalance: activeDevice.isWhiteBalanceModeSupported(.locked),
            currentEV: ExposureController.clampedEV(
                activeDevice.exposureTargetBias,
                minEV: activeDevice.minExposureTargetBias,
                maxEV: activeDevice.maxExposureTargetBias
            ),
            currentISO: ExposureController.clampedISO(
                activeDevice.iso,
                minISO: format.minISO,
                maxISO: format.maxISO
            ),
            currentDurationSeconds: currentDur,
            currentTemperatureKelvin: currentKelvin,
            currentTint: currentTint,
            exposureMode: exposureMode,
            whiteBalanceMode: whiteBalanceMode
        )

        return CameraCapabilitiesSnapshot(
            activeLens: activeDescriptor,
            availableLenses: availableDescriptors,
            zoomPresets: presets,
            baseWideZoomFactor: baseWide,
            currentDeviceZoomFactor: Double(activeDevice.videoZoomFactor),
            minDeviceZoomFactor: Double(activeDevice.minAvailableVideoZoomFactor),
            maxDeviceZoomFactor: Double(activeDevice.maxAvailableVideoZoomFactor),
            switchOverDeviceZoomFactors: switchOvers,
            supportsTapToFocus: activeDevice.isFocusPointOfInterestSupported,
            supportsManualFocus: activeDevice.isLockingFocusWithCustomLensPositionSupported,
            currentFocusMode: focusMode,
            currentLensPosition: FocusController.clampedLensPosition(activeDevice.lensPosition),
            exposure: exposureCaps,
            supportsFlash: supportsFlash ?? (activeDevice.hasFlash && activeDevice.isFlashAvailable)
        )
    }

    /// Pure deterministic helper (directly unit-testable without physical camera hardware)
    /// that derives display zoom presets from device switch-over factors and zoom bounds.
    public static func buildZoomPresets(
        minDeviceZoom: Double,
        maxDeviceZoom: Double,
        switchOverFactors: [Double],
        startsWithUltraWide: Bool,
        supportsHighResSensorCrop: Bool,
        position: CameraPosition
    ) -> (baseWideZoomFactor: Double, presets: [ZoomPreset]) {
        guard position == .back else {
            let clamped = max(1.0, minDeviceZoom)
            return (clamped, [ZoomPreset(displayLabel: "1×", displayMultiplier: 1.0, deviceZoomFactor: clamped)])
        }

        let baseWideFactor: Double
        if startsWithUltraWide, let firstSwitch = switchOverFactors.first, firstSwitch > 1.0 {
            baseWideFactor = firstSwitch
        } else {
            baseWideFactor = max(1.0, minDeviceZoom)
        }

        var rawDeviceFactors: [Double] = [minDeviceZoom]

        for factor in switchOverFactors where factor >= minDeviceZoom && factor <= maxDeviceZoom {
            rawDeviceFactors.append(factor)
        }

        if supportsHighResSensorCrop {
            let twoXFactor = baseWideFactor * 2.0
            if twoXFactor >= minDeviceZoom && twoXFactor <= maxDeviceZoom {
                rawDeviceFactors.append(twoXFactor)
            }
            if switchOverFactors.count >= 2, let teleSwitch = switchOverFactors.last {
                let teleTwoX = teleSwitch * 2.0
                if teleTwoX >= minDeviceZoom && teleTwoX <= maxDeviceZoom {
                    rawDeviceFactors.append(teleTwoX)
                }
            }
        }

        let sorted = rawDeviceFactors.sorted()
        var uniqueFactors: [Double] = []
        for factor in sorted {
            if let last = uniqueFactors.last, abs(last - factor) < 0.05 {
                continue
            }
            uniqueFactors.append(factor)
        }

        let presets = uniqueFactors.map { factor -> ZoomPreset in
            let display = factor / baseWideFactor
            return ZoomPreset(
                displayLabel: formatZoomLabel(display),
                displayMultiplier: display,
                deviceZoomFactor: factor
            )
        }

        return (baseWideFactor, presets)
    }

    public static func formatZoomLabel(_ displayMultiplier: Double) -> String {
        let roundedToTenth = (displayMultiplier * 10.0).rounded() / 10.0
        if abs(roundedToTenth - roundedToTenth.rounded()) < 0.05 {
            return "\(Int(roundedToTenth.rounded()))×"
        }
        return String(format: "%.1f×", roundedToTenth)
    }
}
