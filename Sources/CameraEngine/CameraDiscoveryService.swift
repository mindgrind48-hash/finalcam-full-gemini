@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// Pure-logic + AVFoundation discovery service that dynamically queries hardware lenses,
/// zoom presets, exposure/WB limits, front-camera features, video recording, and photo format capabilities.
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

    /// Discovers runtime-supported still-photo output formats (HEIF, JPEG, Bayer RAW, genuine Apple ProRAW).
    public static func discoverPhotoFormatCapabilities(
        photoOutput: AVCapturePhotoOutput,
        requestedFormat: PhotoFormatOption
    ) -> PhotoFormatCapabilities {
        var supported: [PhotoFormatOption] = []

        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            supported.append(.heif)
        }
        if photoOutput.availablePhotoCodecTypes.contains(.jpeg) || supported.isEmpty {
            supported.append(.jpeg)
        }

        let rawFormats = photoOutput.availableRawPhotoPixelFormatTypes
        let hasBayerRAW = rawFormats.contains { !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }
        let hasAppleProRAW = photoOutput.isAppleProRAWSupported
            && photoOutput.isAppleProRAWEnabled
            && rawFormats.contains { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }

        if hasBayerRAW {
            supported.append(.bayerRAW)
        }
        if hasAppleProRAW {
            supported.append(.appleProRAW)
        }

        let resolved = supported.contains(requestedFormat) ? requestedFormat : supported[0]
        return PhotoFormatCapabilities(
            supportedFormats: supported,
            activeFormat: resolved,
            supportsBayerRAW: hasBayerRAW,
            supportsAppleProRAW: hasAppleProRAW
        )
    }

    /// Discovers runtime-supported video resolutions, frame rates, and codecs for a device.
    public static func discoverVideoCapabilities(
        for device: AVCaptureDevice,
        availableCodecTypes: [AVVideoCodecType],
        requestedResolution: VideoResolutionPreset,
        requestedFrameRate: VideoFrameRate,
        requestedCodec: VideoCodecOption,
        isAudioAttached: Bool
    ) -> VideoCapabilities {
        var resolutions: [VideoResolutionPreset] = []
        for preset in VideoResolutionPreset.allCases {
            let hasExactFormat = device.formats.contains { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                guard dims.width == preset.targetWidth && dims.height == preset.targetHeight else {
                    return false
                }
                return VideoFrameRate.allCases.contains { fps in
                    format.videoSupportedFrameRateRanges.contains { range in
                        Double(fps.rawValue) >= range.minFrameRate - 0.5 && Double(fps.rawValue) <= range.maxFrameRate + 0.5
                    }
                }
            }
            if hasExactFormat {
                resolutions.append(preset)
            }
        }
        if resolutions.isEmpty {
            resolutions = [.hd1080p]
        }

        let resolvedResolution = resolutions.contains(requestedResolution) ? requestedResolution : resolutions[0]

        var frameRates: [VideoFrameRate] = []
        for fps in VideoFrameRate.allCases {
            let supported = device.formats.contains { format in
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                guard dims.width == resolvedResolution.targetWidth,
                      dims.height == resolvedResolution.targetHeight else {
                    return false
                }
                return format.videoSupportedFrameRateRanges.contains { range in
                    Double(fps.rawValue) >= range.minFrameRate - 0.5 && Double(fps.rawValue) <= range.maxFrameRate + 0.5
                }
            }
            if supported {
                frameRates.append(fps)
            }
        }
        if frameRates.isEmpty {
            frameRates = [.fps30]
        }
        let resolvedFrameRate = frameRates.contains(requestedFrameRate) ? requestedFrameRate : frameRates[0]

        var codecs: [VideoCodecOption] = []
        for option in VideoCodecOption.allCases where availableCodecTypes.contains(option.avCodecType) {
            codecs.append(option)
        }
        if codecs.isEmpty {
            codecs = [.hevc, .h264]
        }
        let resolvedCodec = codecs.contains(requestedCodec) ? requestedCodec : codecs[0]

        return VideoCapabilities(
            supportedResolutions: resolutions,
            supportedFrameRates: frameRates,
            supportedCodecs: codecs,
            activeResolution: resolvedResolution,
            activeFrameRate: resolvedFrameRate,
            activeCodec: resolvedCodec,
            isAudioAttached: isAudioAttached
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
        supportsFlash: Bool? = nil,
        isMirrorFrontPhotosEnabled: Bool = true,
        captureMode: CaptureMode = .photo,
        videoCapabilities: VideoCapabilities = VideoCapabilities(),
        photoFormatCapabilities: PhotoFormatCapabilities = PhotoFormatCapabilities()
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

        let frontCaps: FrontCameraCapabilities?
        if position == .front {
            let maxDims = format.supportedMaxPhotoDimensions.max {
                Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
            }
            frontCaps = FrontCameraCapabilities(
                supportsCenterStage: format.isCenterStageSupported,
                isCenterStageEnabled: AVCaptureDevice.isCenterStageEnabled,
                isCenterStageActive: activeDevice.isCenterStageActive,
                supportsAutofocus: activeDevice.isFocusModeSupported(.continuousAutoFocus),
                maxPhotoWidth: Int(maxDims?.width ?? 0),
                maxPhotoHeight: Int(maxDims?.height ?? 0),
                isMirrorFrontPhotosEnabled: isMirrorFrontPhotosEnabled
            )
        } else {
            frontCaps = nil
        }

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
            supportsFlash: supportsFlash ?? (activeDevice.hasFlash && activeDevice.isFlashAvailable),
            frontCapabilities: frontCaps,
            captureMode: captureMode,
            video: videoCapabilities,
            photoFormats: photoFormatCapabilities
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

    /// Selects the highest-quality camera format matching the exact target resolution and frame rate,
    /// preferring wide-color P3/HLG, cinematic stabilization, phase-detection AF, and higher sensor readout.
    public static func selectBestVideoFormat(
        for device: AVCaptureDevice,
        resolution: VideoResolutionPreset,
        frameRate: VideoFrameRate
    ) -> AVCaptureDevice.Format? {
        let targetFPS = Double(frameRate.rawValue)
        let candidates = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width == resolution.targetWidth,
                  dims.height == resolution.targetHeight else {
                return false
            }
            return format.videoSupportedFrameRateRanges.contains { range in
                targetFPS >= range.minFrameRate - 0.5 && targetFPS <= range.maxFrameRate + 0.5
            }
        }
        return candidates.max { lhs, rhs in
            videoFormatQualityScore(lhs) < videoFormatQualityScore(rhs)
        }
    }

    private static func videoFormatQualityScore(_ format: AVCaptureDevice.Format) -> Int {
        var score = 0
        if format.supportedColorSpaces.contains(.P3_D65) { score += 40 }
        if format.supportedColorSpaces.contains(.HLG_BT2020) { score += 30 }
        if format.isVideoStabilizationModeSupported(.cinematicExtended) {
            score += 20
        } else if format.isVideoStabilizationModeSupported(.cinematic) {
            score += 15
        } else if format.isVideoStabilizationModeSupported(.standard) {
            score += 10
        }
        if format.autoFocusSystem == .phaseDetection { score += 15 }
        let maxPhotoMP = format.supportedMaxPhotoDimensions
            .map { Int($0.width) * Int($0.height) / 1_000_000 }
            .max() ?? 0
        score += min(maxPhotoMP, 48)
        return score
    }
}
