@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import SharedCore

/// Actor isolating all `AVCaptureSession` configuration, lifecycle, lens selection,
/// zoom control, focus control, exposure/WB control, and capture mutations off the main thread.
public actor CameraSessionActor {
    public nonisolated let session: AVCaptureSession

    private let photoOutput = AVCapturePhotoOutput()
    private var activeInput: AVCaptureDeviceInput?
    private var activeDevice: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var inFlightDelegates: [Int64: PhotoCaptureDelegate] = [:]

    public private(set) var currentPosition: CameraPosition = .back
    public private(set) var state: CameraSessionState = .idle
    public private(set) var capabilities: CameraCapabilitiesSnapshot?
    private var currentFocusMode: FocusModeState = .continuousAuto
    private var currentExposureMode: ExposureModeState = .continuousAuto
    private var currentWhiteBalanceMode: WhiteBalanceModeState = .continuousAuto
    private var isConfigured: Bool = false

    public init() {
        self.session = AVCaptureSession()
    }

    /// Configures the session (if needed) and starts running off the main thread.
    public func startSession(position: CameraPosition? = nil) throws -> CameraSessionState {
        let targetPosition = position ?? currentPosition

        if !isConfigured || targetPosition != currentPosition {
            try configureSession(for: targetPosition, preferredDeviceID: nil)
        }

        if !session.isRunning {
            session.startRunning()
        }

        let name = activeDevice?.localizedName ?? "Camera"
        state = .running(position: currentPosition, deviceName: name)
        refreshCapabilitiesSnapshot()
        AppLogger.camera.info("Camera session running on \(name, privacy: .public)")
        return state
    }

    /// Stops the capture session cleanly when backgrounded or dismissed.
    public func stopSession() -> CameraSessionState {
        if session.isRunning {
            session.stopRunning()
        }
        state = .stopped
        AppLogger.camera.info("Camera session stopped")
        return state
    }

    /// Switches between rear and front cameras dynamically.
    public func toggleCameraPosition() throws -> CameraSessionState {
        let nextPosition = currentPosition.toggled
        try configureSession(for: nextPosition, preferredDeviceID: nil)
        if !session.isRunning {
            session.startRunning()
        }
        let name = activeDevice?.localizedName ?? "Camera"
        state = .running(position: currentPosition, deviceName: name)
        refreshCapabilitiesSnapshot()
        AppLogger.camera.info("Switched camera to \(name, privacy: .public)")
        return state
    }

    /// Switches to a specific discovered virtual or physical lens by `AVCaptureDevice.uniqueID`.
    public func selectLens(uniqueID: String) throws -> CameraSessionState {
        let discovered = CameraDiscoveryService.discoverDevices(for: currentPosition)
        guard let target = discovered.first(where: { $0.uniqueID == uniqueID }) else {
            throw CameraError.cameraUnavailable
        }

        try configureSession(for: currentPosition, preferredDeviceID: target.uniqueID)
        if !session.isRunning {
            session.startRunning()
        }

        let name = activeDevice?.localizedName ?? target.localizedName
        state = .running(position: currentPosition, deviceName: name)
        refreshCapabilitiesSnapshot()
        AppLogger.camera.info("Selected lens \(name, privacy: .public)")
        return state
    }

    /// Applies an immediate, hardware-clamped raw `videoZoomFactor` (used by pinch and precision slider).
    public func setZoomFactor(_ deviceZoom: Double) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        let clamped = min(
            max(CGFloat(deviceZoom), device.minAvailableVideoZoomFactor),
            device.maxAvailableVideoZoomFactor
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isRampingVideoZoom {
                device.cancelVideoZoomRamp()
            }
            device.videoZoomFactor = clamped
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        refreshCapabilitiesSnapshot(overrideZoomFactor: Double(clamped))
        return capabilities
    }

    /// Smoothly ramps hardware zoom toward a target `videoZoomFactor` at a clamped rate.
    public func rampZoom(to deviceZoom: Double, rate: Float = ZoomController.defaultPresetRampRate) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        let clamped = min(
            max(CGFloat(deviceZoom), device.minAvailableVideoZoomFactor),
            device.maxAvailableVideoZoomFactor
        )
        let safeRate = ZoomController.clampedRampRate(rate)

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isRampingVideoZoom {
                device.cancelVideoZoomRamp()
            }
            if abs(device.videoZoomFactor - clamped) < 0.01 {
                device.videoZoomFactor = clamped
            } else {
                device.ramp(toVideoZoomFactor: clamped, withRate: safeRate)
            }
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        refreshCapabilitiesSnapshot(overrideZoomFactor: Double(clamped))
        return capabilities
    }

    /// Cancels any active hardware zoom ramp (e.g., when a user begins pinching).
    public func cancelZoomRamp() -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else { return capabilities }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isRampingVideoZoom {
                device.cancelVideoZoomRamp()
            }
        } catch {
            AppLogger.camera.warning("Failed to cancel zoom ramp: \(error.localizedDescription, privacy: .public)")
        }
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Applies a dynamically discovered zoom preset using smooth hardware ramping.
    public func applyZoomPreset(_ preset: ZoomPreset, smooth: Bool = true) throws -> CameraCapabilitiesSnapshot? {
        if smooth {
            return try rampZoom(to: preset.deviceZoomFactor, rate: ZoomController.defaultPresetRampRate)
        } else {
            return try setZoomFactor(preset.deviceZoomFactor)
        }
    }

    /// Focuses (and optionally locks AF/AE) at a normalized `0.0...1.0` camera device point.
    public func focus(atNormalizedPoint point: NormalizedPoint, lock: Bool) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point.cgPoint
                let desiredFocusMode: AVCaptureDevice.FocusMode = lock ? .autoFocus : .continuousAutoFocus
                if device.isFocusModeSupported(desiredFocusMode) {
                    device.focusMode = desiredFocusMode
                }
            }

            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point.cgPoint
                let desiredExposureMode: AVCaptureDevice.ExposureMode = lock ? .autoExpose : .continuousAutoExposure
                if device.isExposureModeSupported(desiredExposureMode) {
                    device.exposureMode = desiredExposureMode
                }
            }

            device.isSubjectAreaChangeMonitoringEnabled = !lock
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentFocusMode = lock ? .lockedAuto : .autoPoint
        currentExposureMode = lock ? .lockedAuto : .continuousAuto
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Locks hardware lens position manually (`0.0` near ... `1.0` infinity) where supported.
    public func setManualFocus(lensPosition: Float) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }
        guard device.isLockingFocusWithCustomLensPositionSupported else {
            throw CameraError.unsupportedFormat(reason: "Manual focus is not supported on \(device.localizedName).")
        }

        let clamped = FocusController.clampedLensPosition(lensPosition)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setFocusModeLocked(lensPosition: clamped, completionHandler: nil)
            device.isSubjectAreaChangeMonitoringEnabled = false
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentFocusMode = .manual
        refreshCapabilitiesSnapshot(overrideLensPosition: clamped)
        return capabilities
    }

    /// Restores continuous autofocus and continuous autoexposure.
    public func resetAutoFocus() throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.isSubjectAreaChangeMonitoringEnabled = false
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentFocusMode = .continuousAuto
        currentExposureMode = .continuousAuto
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Applies an exposure compensation bias (EV) clamped to the active device's hardware range.
    public func setExposureBias(_ ev: Float) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        let clamped = ExposureController.clampedEV(
            ev,
            minEV: device.minExposureTargetBias,
            maxEV: device.maxExposureTargetBias
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.exposureMode == .custom, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
                currentExposureMode = .continuousAuto
            }
            device.setExposureTargetBias(clamped, completionHandler: nil)
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        refreshCapabilitiesSnapshot(overrideEV: clamped)
        return capabilities
    }

    /// Locks custom manual ISO and shutter speed where supported by the active device.
    public func setCustomExposure(iso: Float, durationSeconds: Double) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }
        guard device.isExposureModeSupported(.custom) else {
            throw CameraError.unsupportedFormat(reason: "Manual ISO and shutter speed are not supported on \(device.localizedName).")
        }

        let format = device.activeFormat
        let clampedISO = ExposureController.clampedISO(iso, minISO: format.minISO, maxISO: format.maxISO)
        let minDur = max(0.00001, format.minExposureDuration.seconds.isFinite ? format.minExposureDuration.seconds : 1.0 / 8000.0)
        let maxDur = max(minDur, format.maxExposureDuration.seconds.isFinite ? format.maxExposureDuration.seconds : 1.0)
        let clampedDur = ExposureController.clampedDuration(durationSeconds, minSeconds: minDur, maxSeconds: maxDur)
        let cmDuration = CMTimeMakeWithSeconds(clampedDur, preferredTimescale: 1_000_000_000)

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setExposureModeCustom(duration: cmDuration, iso: clampedISO, completionHandler: nil)
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentExposureMode = .customManual
        refreshCapabilitiesSnapshot(overrideISO: clampedISO, overrideDurationSeconds: clampedDur)
        return capabilities
    }

    /// Restores continuous autoexposure and resets exposure bias to 0.0 EV.
    public func resetAutoExposure() throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.setExposureTargetBias(0.0, completionHandler: nil)
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentExposureMode = .continuousAuto
        refreshCapabilitiesSnapshot(overrideEV: 0.0)
        return capabilities
    }

    /// Locks manual white balance using Kelvin temperature and tint where supported.
    public func setWhiteBalance(temperatureKelvin: Float, tint: Float) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }
        guard device.isWhiteBalanceModeSupported(.locked) else {
            throw CameraError.unsupportedFormat(reason: "Manual white balance is not supported on \(device.localizedName).")
        }

        let clampedK = ExposureController.clampedKelvin(temperatureKelvin)
        let clampedT = ExposureController.clampedTint(tint)
        let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: clampedK, tint: clampedT)
        let rawGains = device.deviceWhiteBalanceGains(for: tt)
        let safeTriplet = ExposureController.clampedGains(
            red: rawGains.redGain,
            green: rawGains.greenGain,
            blue: rawGains.blueGain,
            maxGain: device.maxWhiteBalanceGain
        )
        let safeGains = AVCaptureDevice.WhiteBalanceGains(
            redGain: safeTriplet.red,
            greenGain: safeTriplet.green,
            blueGain: safeTriplet.blue
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setWhiteBalanceModeLocked(with: safeGains, completionHandler: nil)
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentWhiteBalanceMode = .lockedManual
        refreshCapabilitiesSnapshot(overrideKelvin: clampedK, overrideTint: clampedT)
        return capabilities
    }

    /// Restores continuous automatic white balance.
    public func resetAutoWhiteBalance() throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        currentWhiteBalanceMode = .continuousAuto
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Returns the active gravity-based capture orientation derived from `RotationCoordinator`.
    public func currentCaptureOrientation() -> CaptureOrientation {
        guard let coordinator = rotationCoordinator else { return .portrait }
        return CaptureOrientation.from(rotationAngle: coordinator.videoRotationAngleForHorizonLevelCapture)
    }

    /// Captures a single HEIF (or JPEG fallback) still photo with gravity-based rotation and optional flash.
    public func capturePhoto(flashMode: FlashPreference = .off) async throws -> CapturedPhotoPayload {
        guard isConfigured, session.isRunning else {
            throw CameraError.captureFailed(reason: "Camera session is not running.")
        }

        if let connection = photoOutput.connection(with: .video) {
            if let coordinator = rotationCoordinator {
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = (currentPosition == .front)
            }
        }

        let supportsHEVC = photoOutput.availablePhotoCodecTypes.contains(.hevc)
        let settings: AVCapturePhotoSettings
        let fileExt: String
        if supportsHEVC {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            fileExt = "heic"
        } else {
            settings = AVCapturePhotoSettings()
            fileExt = "jpg"
        }

        let requestedFlash = flashMode.avFlashMode
        if photoOutput.supportedFlashModes.contains(requestedFlash) {
            settings.flashMode = requestedFlash
        } else {
            settings.flashMode = .off
        }

        settings.photoQualityPrioritization = .balanced
        let uniqueID = settings.uniqueID
        let mirrored = (currentPosition == .front)

        return try await withCheckedThrowingContinuation { continuation in
            let delegate = PhotoCaptureDelegate(
                isMirrored: mirrored,
                preferredExtension: fileExt,
                continuation: continuation
            ) { [weak self] finishedID in
                Task {
                    await self?.removeDelegate(for: finishedID)
                }
            }
            self.inFlightDelegates[uniqueID] = delegate
            self.photoOutput.capturePhoto(with: settings, delegate: delegate)
        }
    }

    private func removeDelegate(for uniqueID: Int64) {
        inFlightDelegates.removeValue(forKey: uniqueID)
    }

    private func refreshCapabilitiesSnapshot(
        overrideZoomFactor: Double? = nil,
        overrideLensPosition: Float? = nil,
        overrideEV: Float? = nil,
        overrideISO: Float? = nil,
        overrideDurationSeconds: Double? = nil,
        overrideKelvin: Float? = nil,
        overrideTint: Float? = nil
    ) {
        guard let device = activeDevice else {
            capabilities = nil
            return
        }
        let allDevices = CameraDiscoveryService.discoverDevices(for: currentPosition)
        let outputSupportsFlash = photoOutput.supportedFlashModes.contains(.on) || photoOutput.supportedFlashModes.contains(.auto)
        let baseSnapshot = CameraDiscoveryService.makeCapabilitiesSnapshot(
            activeDevice: device,
            position: currentPosition,
            allDevicesForPosition: allDevices,
            focusMode: currentFocusMode,
            exposureMode: currentExposureMode,
            whiteBalanceMode: currentWhiteBalanceMode,
            supportsFlash: outputSupportsFlash && device.hasFlash
        )

        let baseExp = baseSnapshot.exposure
        let mergedExp = ExposureCapabilities(
            minEV: baseExp.minEV,
            maxEV: baseExp.maxEV,
            minISO: baseExp.minISO,
            maxISO: baseExp.maxISO,
            minDurationSeconds: baseExp.minDurationSeconds,
            maxDurationSeconds: baseExp.maxDurationSeconds,
            supportsCustomExposure: baseExp.supportsCustomExposure,
            supportsLockedWhiteBalance: baseExp.supportsLockedWhiteBalance,
            currentEV: overrideEV ?? baseExp.currentEV,
            currentISO: overrideISO ?? baseExp.currentISO,
            currentDurationSeconds: overrideDurationSeconds ?? baseExp.currentDurationSeconds,
            currentTemperatureKelvin: overrideKelvin ?? baseExp.currentTemperatureKelvin,
            currentTint: overrideTint ?? baseExp.currentTint,
            exposureMode: currentExposureMode,
            whiteBalanceMode: currentWhiteBalanceMode
        )

        capabilities = CameraCapabilitiesSnapshot(
            activeLens: baseSnapshot.activeLens,
            availableLenses: baseSnapshot.availableLenses,
            zoomPresets: baseSnapshot.zoomPresets,
            baseWideZoomFactor: baseSnapshot.baseWideZoomFactor,
            currentDeviceZoomFactor: overrideZoomFactor ?? baseSnapshot.currentDeviceZoomFactor,
            minDeviceZoomFactor: baseSnapshot.minDeviceZoomFactor,
            maxDeviceZoomFactor: baseSnapshot.maxDeviceZoomFactor,
            switchOverDeviceZoomFactors: baseSnapshot.switchOverDeviceZoomFactors,
            supportsTapToFocus: baseSnapshot.supportsTapToFocus,
            supportsManualFocus: baseSnapshot.supportsManualFocus,
            currentFocusMode: baseSnapshot.currentFocusMode,
            currentLensPosition: overrideLensPosition ?? baseSnapshot.currentLensPosition,
            exposure: mergedExp,
            supportsFlash: baseSnapshot.supportsFlash
        )
    }

    private func configureSession(for position: CameraPosition, preferredDeviceID: String?) throws {
        state = .configuring
        currentFocusMode = .continuousAuto
        currentExposureMode = .continuousAuto
        currentWhiteBalanceMode = .continuousAuto

        let discovered = CameraDiscoveryService.discoverDevices(for: position)
        let chosenDevice: AVCaptureDevice?
        if let preferredDeviceID {
            chosenDevice = discovered.first(where: { $0.uniqueID == preferredDeviceID })
        } else {
            chosenDevice = discovered.first
        }

        guard let device = chosenDevice else {
            let err = CameraError.cameraUnavailable
            state = .failed(message: err.localizedDescription)
            throw err
        }

        let newInput: AVCaptureDeviceInput
        do {
            newInput = try AVCaptureDeviceInput(device: device)
        } catch {
            let err = CameraError.configurationFailed(reason: error.localizedDescription)
            state = .failed(message: err.localizedDescription)
            throw err
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        session.sessionPreset = .photo

        if let existingInput = activeInput {
            session.removeInput(existingInput)
        }

        guard session.canAddInput(newInput) else {
            if let existingInput = activeInput, session.canAddInput(existingInput) {
                session.addInput(existingInput)
            }
            let err = CameraError.configurationFailed(reason: "Unable to attach input for \(device.localizedName).")
            state = .failed(message: err.localizedDescription)
            throw err
        }
        session.addInput(newInput)

        if !session.outputs.contains(photoOutput) {
            guard session.canAddOutput(photoOutput) else {
                let err = CameraError.configurationFailed(reason: "Unable to attach AVCapturePhotoOutput.")
                state = .failed(message: err.localizedDescription)
                throw err
            }
            session.addOutput(photoOutput)
        }

        if let maxDimensions = device.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }) {
            photoOutput.maxPhotoDimensions = maxDimensions
        }

        // Start rear virtual multi-cameras at 1x Wide rather than 0.5x Ultra Wide.
        if position == .back,
           device.isVirtualDevice,
           device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
           let wideFactor = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            let targetZoom = min(max(CGFloat(truncating: wideFactor), device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = targetZoom
                device.unlockForConfiguration()
            } catch {
                AppLogger.camera.warning("Unable to initialize 1x default zoom: \(error.localizedDescription, privacy: .public)")
            }
        }

        activeInput = newInput
        activeDevice = device
        currentPosition = position
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        isConfigured = true
    }
}
