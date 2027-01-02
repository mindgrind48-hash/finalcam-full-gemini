@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import SharedCore

/// Actor isolating all `AVCaptureSession` configuration, lifecycle, lens selection,
/// zoom control, focus control, exposure/WB control, front-camera controls, photo capture
/// (HEIF/JPEG/Bayer RAW/ProRAW), and video recording off the main thread.
/// Live session lifecycle and autonomous recording events emitted by `CameraSessionActor`.
public enum CameraSessionEvent: Sendable, Equatable {
    case runtimeError(message: String)
    case interrupted(reason: String)
    case interruptionEnded
    case recordingStarted
    case recordingUnexpectedlyStopped(payload: RecordedVideoPayload?, errorMessage: String?)
}

public actor CameraSessionActor {
    public nonisolated let session: AVCaptureSession

    private let photoOutput = AVCapturePhotoOutput()
    private let movieFileOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private let viewfinderSampler = ViewfinderFrameSampler()
    private let cameraControlBridge = CameraControlBridge()
    private var cameraControlStatus: CameraControlBridgeStatus = .unsupported
    private var torchState: TorchState = .unavailable
    private var exposurePriorityMode: ExposurePriorityMode = .auto
    private var lockedPriorityShutterSeconds: Double = 1.0 / 120.0
    private var lockedPriorityISO: Float = 100.0
    private var activeInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var activeDevice: AVCaptureDevice?
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var inFlightDelegates: [Int64: PhotoCaptureDelegate] = [:]
    private var inFlightBracketDelegates: [Int64: PhotoBracketCaptureDelegate] = [:]
    private var frontResolutionPreset: FrontResolutionPreset = .standard
    private var activeVideoDelegate: VideoRecordingDelegate?
    private var recordingStartDate: Date?
    private var sessionEventContinuation: AsyncStream<CameraSessionEvent>.Continuation?
    private var sessionObservers: [NSObjectProtocol] = []

    public private(set) var currentPosition: CameraPosition = .back
    public private(set) var state: CameraSessionState = .idle
    public private(set) var capabilities: CameraCapabilitiesSnapshot?
    public private(set) var captureMode: CaptureMode = .photo
    public private(set) var isRecordingVideo: Bool = false

    private var currentFocusMode: FocusModeState = .continuousAuto
    private var currentExposureMode: ExposureModeState = .continuousAuto
    private var currentWhiteBalanceMode: WhiteBalanceModeState = .continuousAuto
    private var mirrorFrontPhotos: Bool = true
    private var selectedPhotoFormat: PhotoFormatOption = .heif
    private var selectedVideoResolution: VideoResolutionPreset = .uhd4K
    private var selectedVideoFrameRate: VideoFrameRate = .fps30
    private var selectedVideoCodec: VideoCodecOption = .hevc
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

        installSessionObserversIfNeeded()
        let name = activeDevice?.localizedName ?? "Camera"
        state = .running(position: currentPosition, deviceName: name)
        refreshCapabilitiesSnapshot()
        AppLogger.camera.info("Camera session running on \(name, privacy: .public)")
        return state
    }

    /// Stops the capture session cleanly when backgrounded or dismissed.
    public func stopSession() -> CameraSessionState {
        if movieFileOutput.isRecording {
            movieFileOutput.stopRecording()
        }
        isRecordingVideo = false
        if session.isRunning {
            session.stopRunning()
        }
        removeSessionObservers()
        state = .stopped
        AppLogger.camera.info("Camera session stopped")
        return state
    }

    /// Selects a runtime-supported still photo output format (HEIF, JPEG, Bayer RAW, or Apple ProRAW).
    public func setPhotoFormat(_ format: PhotoFormatOption) throws -> CameraCapabilitiesSnapshot? {
        let photoCaps = CameraDiscoveryService.discoverPhotoFormatCapabilities(
            photoOutput: photoOutput,
            requestedFormat: format
        )
        guard photoCaps.supportedFormats.contains(format) else {
            throw CameraError.unsupportedFormat(reason: "\(format.displayLabel) is not supported on the active lens.")
        }
        selectedPhotoFormat = format
        refreshCapabilitiesSnapshot()
        AppLogger.camera.info("Selected photo format \(format.displayLabel, privacy: .public)")
        return capabilities
    }

    /// Switches between Photo and Video capture modes safely (blocked while actively recording).
    public func setCaptureMode(_ mode: CaptureMode) throws -> CameraCapabilitiesSnapshot? {
        guard !isRecordingVideo else {
            throw CameraError.videoRecordingFailed(reason: "Stop recording before switching capture mode.")
        }
        guard mode != captureMode else { return capabilities }

        captureMode = mode
        try configureSession(for: currentPosition, preferredDeviceID: activeDevice?.uniqueID)
        if !session.isRunning {
            session.startRunning()
        }
        let name = activeDevice?.localizedName ?? "Camera"
        state = .running(position: currentPosition, deviceName: name)
        refreshCapabilitiesSnapshot()
        AppLogger.camera.info("Switched capture mode to \(mode.displayLabel, privacy: .public)")
        return capabilities
    }

    /// Updates video resolution, frame rate, and codec against runtime-supported hardware formats.
    public func updateVideoSettings(
        resolution: VideoResolutionPreset? = nil,
        frameRate: VideoFrameRate? = nil,
        codec: VideoCodecOption? = nil
    ) throws -> CameraCapabilitiesSnapshot? {
        guard !isRecordingVideo else {
            throw CameraError.videoRecordingFailed(reason: "Stop recording before changing video settings.")
        }
        if let resolution { selectedVideoResolution = resolution }
        if let frameRate { selectedVideoFrameRate = frameRate }
        if let codec { selectedVideoCodec = codec }

        if captureMode == .video {
            try applyActiveVideoFormat()
        }
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Starts recording a video clip to a temporary `.mov` URL using the active codec and rotation.
    public func startVideoRecording() throws {
        guard captureMode == .video else {
            throw CameraError.videoRecordingFailed(reason: "Switch to Video mode before recording.")
        }
        guard isConfigured, session.isRunning else {
            throw CameraError.videoRecordingFailed(reason: "Camera session is not running.")
        }
        guard !isRecordingVideo, !movieFileOutput.isRecording else {
            return
        }

        guard let connection = movieFileOutput.connection(with: .video) else {
            throw CameraError.configurationFailed(reason: "Video output connection is unavailable.")
        }

        if let coordinator = rotationCoordinator {
            let angle = coordinator.videoRotationAngleForHorizonLevelCapture
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }
        if connection.isVideoMirroringSupported {
            connection.isVideoMirrored = (currentPosition == .front) && mirrorFrontPhotos
        }
        if connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .auto
        }

        let desiredCodec = selectedVideoCodec.avCodecType
        if movieFileOutput.availableVideoCodecTypes.contains(desiredCodec) {
            movieFileOutput.setOutputSettings([AVVideoCodecKey: desiredCodec], for: connection)
        }

        let filename = "FinalCam_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(6)).mov"
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(filename)

        let delegate = VideoRecordingDelegate(
            onStart: { [weak self] in
                Task {
                    await self?.handleVideoRecordingStarted()
                }
            },
            onComplete: { [weak self] result, wasAutonomousStop in
                Task {
                    await self?.handleVideoRecordingCompleted(result: result, wasAutonomousStop: wasAutonomousStop)
                }
            }
        )
        activeVideoDelegate = delegate
        recordingStartDate = nil
        isRecordingVideo = true
        movieFileOutput.startRecording(to: tempURL, recordingDelegate: delegate)
        AppLogger.camera.info("Started video recording at \(self.selectedVideoResolution.displayLabel, privacy: .public) \(self.selectedVideoFrameRate.displayLabel, privacy: .public)")
    }

    /// Stops the active video recording and returns the completed file payload for PhotoKit import.
    public func stopVideoRecording() async throws -> RecordedVideoPayload {
        guard let delegate = activeVideoDelegate else {
            isRecordingVideo = false
            throw CameraError.videoRecordingFailed(reason: "No active video recording to stop.")
        }

        let startDate = recordingStartDate ?? Date()
        defer {
            activeVideoDelegate = nil
            recordingStartDate = nil
            isRecordingVideo = false
        }

        delegate.markIntentionalStop()
        if movieFileOutput.isRecording {
            movieFileOutput.stopRecording()
        }

        let fileURL = try await delegate.waitForCompletion()
        let elapsed = Date().timeIntervalSince(startDate)

        let caps = capabilities?.video ?? VideoCapabilities()
        return RecordedVideoPayload(
            fileURL: fileURL,
            durationSeconds: elapsed,
            recordedAt: Date(),
            resolution: caps.activeResolution,
            frameRate: caps.activeFrameRate,
            codec: caps.activeCodec
        )
    }

    /// Returns a live stream of session errors, interruptions, and recording lifecycle transitions.
    public func makeSessionEventStream() -> AsyncStream<CameraSessionEvent> {
        sessionEventContinuation?.finish()
        return AsyncStream { continuation in
            self.sessionEventContinuation = continuation
        }
    }

    private func handleVideoRecordingStarted() {
        recordingStartDate = Date()
        isRecordingVideo = true
        sessionEventContinuation?.yield(.recordingStarted)
    }

    private func handleVideoRecordingCompleted(result: Result<URL, Error>, wasAutonomousStop: Bool) {
        let startDate = recordingStartDate ?? Date()
        isRecordingVideo = false
        guard wasAutonomousStop else { return }

        activeVideoDelegate = nil
        recordingStartDate = nil
        let elapsed = max(0.0, Date().timeIntervalSince(startDate))
        let caps = capabilities?.video ?? VideoCapabilities()

        switch result {
        case .success(let url):
            let payload = RecordedVideoPayload(
                fileURL: url,
                durationSeconds: elapsed,
                recordedAt: Date(),
                resolution: caps.activeResolution,
                frameRate: caps.activeFrameRate,
                codec: caps.activeCodec
            )
            sessionEventContinuation?.yield(.recordingUnexpectedlyStopped(payload: payload, errorMessage: nil))
        case .failure(let error):
            sessionEventContinuation?.yield(.recordingUnexpectedlyStopped(payload: nil, errorMessage: error.localizedDescription))
        }
    }

    private func installSessionObserversIfNeeded() {
        guard sessionObservers.isEmpty else { return }
        let center = NotificationCenter.default
        let runtimeObs = center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            let message = err?.localizedDescription ?? "Camera session encountered a runtime error."
            Task { await self?.handleSessionRuntimeError(message: message) }
        }
        let interruptObs = center.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            let reasonRaw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            let reasonText: String
            switch reasonRaw.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)) {
            case .videoDeviceNotAvailableInBackground:
                reasonText = "Camera paused in background."
            case .audioDeviceInUseByAnotherClient:
                reasonText = "Audio device is in use by another app."
            case .videoDeviceInUseByAnotherClient:
                reasonText = "Camera is in use by another app."
            case .videoDeviceNotAvailableWithMultipleForegroundApps:
                reasonText = "Camera unavailable in Split View."
            case .videoDeviceNotAvailableDueToSystemPressure:
                reasonText = "Camera paused due to system thermal pressure."
            default:
                reasonText = "Camera session was interrupted."
            }
            Task { await self?.handleSessionInterrupted(reason: reasonText) }
        }
        let endedObs = center.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: session,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.handleSessionInterruptionEnded() }
        }
        sessionObservers = [runtimeObs, interruptObs, endedObs]
    }

    private func removeSessionObservers() {
        let center = NotificationCenter.default
        for obs in sessionObservers {
            center.removeObserver(obs)
        }
        sessionObservers.removeAll()
    }

    private func handleSessionRuntimeError(message: String) {
        AppLogger.camera.error("AVCaptureSession runtime error: \(message, privacy: .public)")
        state = .failed(message: message)
        sessionEventContinuation?.yield(.runtimeError(message: message))
        if !session.isRunning && isConfigured {
            session.startRunning()
            if session.isRunning {
                let name = activeDevice?.localizedName ?? "Camera"
                state = .running(position: currentPosition, deviceName: name)
            }
        }
    }

    private func handleSessionInterrupted(reason: String) {
        AppLogger.camera.warning("AVCaptureSession interrupted: \(reason, privacy: .public)")
        state = .failed(message: reason)
        sessionEventContinuation?.yield(.interrupted(reason: reason))
    }

    private func handleSessionInterruptionEnded() {
        AppLogger.camera.info("AVCaptureSession interruption ended")
        let name = activeDevice?.localizedName ?? "Camera"
        if session.isRunning {
            state = .running(position: currentPosition, deviceName: name)
        }
        sessionEventContinuation?.yield(.interruptionEnded)
    }

    /// Switches between rear and front cameras dynamically.
    public func toggleCameraPosition() throws -> CameraSessionState {
        guard !isRecordingVideo else {
            throw CameraError.videoRecordingFailed(reason: "Stop recording before switching cameras.")
        }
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
        guard !isRecordingVideo else {
            throw CameraError.videoRecordingFailed(reason: "Stop recording before changing lenses.")
        }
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
        exposurePriorityMode = .manual
        lockedPriorityISO = clampedISO
        lockedPriorityShutterSeconds = clampedDur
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
        exposurePriorityMode = .auto
        refreshCapabilitiesSnapshot(overrideEV: 0.0)
        return capabilities
    }

    // MARK: - Phase 17: Torch, Priority Exposure (Tv/Sv) & Live Viewfinder Telemetry

    /// Configures continuous rear torch state and intensity (`0.0...1.0`) when supported by the active device.
    public func setTorch(enabled: Bool, level: Float = 0.7) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }
        guard device.hasTorch, device.isTorchAvailable else {
            torchState = .unavailable
            throw CameraError.unsupportedFormat(reason: "Continuous torch is not supported on \(device.localizedName).")
        }

        let clampedLevel = min(max(level.isFinite ? level : 0.7, 0.05), 1.0)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if enabled {
                try device.setTorchModeOn(level: clampedLevel)
                torchState = TorchState(isSupported: true, isEnabled: true, level: clampedLevel)
            } else {
                device.torchMode = .off
                torchState = TorchState(isSupported: true, isEnabled: false, level: 0.0)
            }
        } catch {
            throw CameraError.configurationFailed(reason: error.localizedDescription)
        }

        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Switches exposure priority mode between `AUTO`, Shutter-Priority (`Tv`), ISO-Priority (`Sv`), and `MAN`.
    public func setExposurePriorityMode(
        _ mode: ExposurePriorityMode,
        lockedShutterSeconds: Double? = nil,
        lockedISO: Float? = nil
    ) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice else {
            throw CameraError.cameraUnavailable
        }

        let format = device.activeFormat
        let minDur = max(0.00001, format.minExposureDuration.seconds.isFinite ? format.minExposureDuration.seconds : 1.0 / 8000.0)
        let maxDur = max(minDur, format.maxExposureDuration.seconds.isFinite ? format.maxExposureDuration.seconds : 1.0)

        if let lockedShutterSeconds {
            lockedPriorityShutterSeconds = ExposureController.clampedDuration(
                lockedShutterSeconds,
                minSeconds: minDur,
                maxSeconds: maxDur
            )
        } else {
            let cur = device.exposureDuration.seconds
            lockedPriorityShutterSeconds = ExposureController.clampedDuration(
                cur.isFinite && cur > 0 ? cur : 1.0 / 120.0,
                minSeconds: minDur,
                maxSeconds: maxDur
            )
        }

        if let lockedISO {
            lockedPriorityISO = ExposureController.clampedISO(lockedISO, minISO: format.minISO, maxISO: format.maxISO)
        } else {
            lockedPriorityISO = ExposureController.clampedISO(device.iso, minISO: format.minISO, maxISO: format.maxISO)
        }

        exposurePriorityMode = mode

        switch mode {
        case .auto:
            return try resetAutoExposure()
        case .manual:
            return try setCustomExposure(iso: lockedPriorityISO, durationSeconds: lockedPriorityShutterSeconds)
        case .shutterPriority, .isoPriority:
            guard device.isExposureModeSupported(.custom) else {
                exposurePriorityMode = .auto
                throw CameraError.unsupportedFormat(reason: "\(mode.accessibilityLabel) requires custom exposure support.")
            }
            let currentISO = ExposureController.clampedISO(device.iso, minISO: format.minISO, maxISO: format.maxISO)
            let currentDur = ExposureController.clampedDuration(
                device.exposureDuration.seconds.isFinite ? device.exposureDuration.seconds : 1.0 / 120.0,
                minSeconds: minDur,
                maxSeconds: maxDur
            )
            let targetISO = (mode == .isoPriority) ? lockedPriorityISO : currentISO
            let targetDur = (mode == .shutterPriority) ? lockedPriorityShutterSeconds : currentDur
            let cmDur = CMTimeMakeWithSeconds(targetDur, preferredTimescale: 1_000_000_000)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.setExposureModeCustom(duration: cmDur, iso: targetISO, completionHandler: nil)
            } catch {
                throw CameraError.configurationFailed(reason: error.localizedDescription)
            }
            currentExposureMode = .customManual
            refreshCapabilitiesSnapshot(overrideISO: targetISO, overrideDurationSeconds: targetDur)
            return capabilities
        }
    }

    /// Executes one closed-loop metering tick in `Tv` or `Sv` priority mode using `device.exposureTargetOffset`.
    @discardableResult
    public func stepPriorityExposureMetering() -> CameraCapabilitiesSnapshot? {
        guard exposurePriorityMode == .shutterPriority || exposurePriorityMode == .isoPriority,
              let device = activeDevice,
              device.isExposureModeSupported(.custom) else {
            return capabilities
        }

        let format = device.activeFormat
        let minDur = max(0.00001, format.minExposureDuration.seconds.isFinite ? format.minExposureDuration.seconds : 1.0 / 8000.0)
        let maxDur = max(minDur, format.maxExposureDuration.seconds.isFinite ? format.maxExposureDuration.seconds : 1.0)
        let currentDur = ExposureController.clampedDuration(
            device.exposureDuration.seconds.isFinite ? device.exposureDuration.seconds : lockedPriorityShutterSeconds,
            minSeconds: minDur,
            maxSeconds: maxDur
        )

        let step = ExposurePriorityMath.stepPriorityExposure(
            mode: exposurePriorityMode,
            exposureTargetOffset: device.exposureTargetOffset,
            currentISO: device.iso,
            currentDurationSeconds: currentDur,
            lockedShutterSeconds: lockedPriorityShutterSeconds,
            lockedISO: lockedPriorityISO,
            minISO: format.minISO,
            maxISO: format.maxISO,
            minDurationSeconds: minDur,
            maxDurationSeconds: maxDur
        )

        guard step.shouldApply else { return capabilities }

        let cmDur = CMTimeMakeWithSeconds(step.targetDurationSeconds, preferredTimescale: 1_000_000_000)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setExposureModeCustom(duration: cmDur, iso: step.targetISO, completionHandler: nil)
            refreshCapabilitiesSnapshot(overrideISO: step.targetISO, overrideDurationSeconds: step.targetDurationSeconds)
        } catch {
            AppLogger.camera.warning("Priority exposure tick failed: \(error.localizedDescription, privacy: .public)")
        }
        return capabilities
    }

    /// Returns a live stream of downsampled histogram, zebra, and optional focus-peaking telemetry packets.
    public func makeViewfinderTelemetryStream() -> AsyncStream<ViewfinderTelemetryPacket> {
        viewfinderSampler.makeStream()
    }

    /// Updates live viewfinder telemetry sampling flags without restarting the capture session.
    public func updateViewfinderTelemetryConfig(_ config: ViewfinderTelemetryConfig) {
        viewfinderSampler.updateConfig(config)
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

    /// Toggles Center Stage framing on supported front-camera hardware/formats.
    public func setCenterStageEnabled(_ enabled: Bool) throws -> CameraCapabilitiesSnapshot? {
        guard let device = activeDevice, currentPosition == .front else {
            throw CameraError.unsupportedFormat(reason: "Center Stage is only available on the front camera.")
        }
        guard device.activeFormat.isCenterStageSupported else {
            throw CameraError.unsupportedFormat(reason: "Center Stage is not supported on the active front camera format.")
        }

        AVCaptureDevice.centerStageControlMode = .cooperative
        AVCaptureDevice.isCenterStageEnabled = enabled
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Controls whether captured front-camera photos/videos are horizontally mirrored to match the viewfinder.
    public func setMirrorFrontPhotos(_ enabled: Bool) -> CameraCapabilitiesSnapshot? {
        mirrorFrontPhotos = enabled
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    /// Returns the active gravity-based capture orientation derived from `RotationCoordinator`.
    public func currentCaptureOrientation() -> CaptureOrientation {
        guard let coordinator = rotationCoordinator else { return .portrait }
        return CaptureOrientation.from(rotationAngle: coordinator.videoRotationAngleForHorizonLevelCapture)
    }

    /// Captures a single still photo in the active verified format (HEIF, JPEG, Bayer RAW DNG, or Apple ProRAW DNG).
    public func capturePhoto(flashMode: FlashPreference = .off, includeDepth: Bool = false) async throws -> CapturedPhotoPayload {
        guard isConfigured, session.isRunning else {
            throw CameraError.captureFailed(reason: "Camera session is not running.")
        }

        let shouldMirror = (currentPosition == .front) && mirrorFrontPhotos

        if let connection = photoOutput.connection(with: .video) {
            if let coordinator = rotationCoordinator {
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = shouldMirror
            }
        }

        let (settings, effectiveFormat) = try makePhotoSettings(for: selectedPhotoFormat, includeDepth: includeDepth)

        let requestedFlash = flashMode.avFlashMode
        if photoOutput.supportedFlashModes.contains(requestedFlash) {
            settings.flashMode = requestedFlash
        } else {
            settings.flashMode = .off
        }

        settings.photoQualityPrioritization = (effectiveFormat == .bayerRAW) ? .speed : .balanced
        let uniqueID = settings.uniqueID

        return try await withCheckedThrowingContinuation { continuation in
            let delegate = PhotoCaptureDelegate(
                isMirrored: shouldMirror,
                requestedFormat: effectiveFormat,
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

    // MARK: - Phase 18: Multi-Chunk Bracket Capture, Process Zero & Front Resolution Preset

    /// Captures a single lowest-processing photo ("Process Zero") on any active lens by prioritizing
    /// speed and disabling deferred/semantic processing where supported.
    public func captureProcessZeroPhoto(
        flashMode: FlashPreference = .off,
        config: ProcessZeroCaptureConfig = ProcessZeroCaptureConfig(isEnabled: true)
    ) async throws -> CapturedPhotoPayload {
        guard isConfigured, session.isRunning else {
            throw CameraError.captureFailed(reason: "Camera session is not running.")
        }

        let shouldMirror = (currentPosition == .front) && mirrorFrontPhotos
        configurePhotoConnection(shouldMirror: shouldMirror)

        let (settings, effectiveFormat) = try makePhotoSettings(for: selectedPhotoFormat, includeDepth: false)
        let requestedFlash = flashMode.avFlashMode
        settings.flashMode = photoOutput.supportedFlashModes.contains(requestedFlash) ? requestedFlash : .off
        if config.preferSpeedPrioritization {
            settings.photoQualityPrioritization = .speed
        }
        let uniqueID = settings.uniqueID

        return try await withCheckedThrowingContinuation { continuation in
            let delegate = PhotoCaptureDelegate(
                isMirrored: shouldMirror,
                requestedFormat: effectiveFormat,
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

    /// Captures a multi-chunk `AVCapturePhotoBracketSettings` burst supporting auto or manual per-frame EV offsets.
    public func capturePhotoBracket(
        plan: BracketCapturePlan,
        flashMode: FlashPreference = .off
    ) async throws -> BracketCaptureResult {
        guard isConfigured, session.isRunning, let device = activeDevice else {
            throw CameraError.captureFailed(reason: "Camera session is not running.")
        }

        let maxPerChunk = max(1, photoOutput.maxBracketedCapturePhotoCount)
        let chunks = BracketChunkPlanner.splitIntoChunks(
            evOffsets: plan.evOffsets,
            maxPerChunk: maxPerChunk,
            minEV: device.minExposureTargetBias,
            maxEV: device.maxExposureTargetBias
        )
        guard !chunks.isEmpty else {
            throw CameraError.captureFailed(reason: "Bracket plan has no exposure offsets.")
        }

        let shouldMirror = (currentPosition == .front) && mirrorFrontPhotos
        configurePhotoConnection(shouldMirror: shouldMirror)

        var allFrames: [BracketFramePayload] = []
        let effectiveFormat: PhotoFormatOption = photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .heif : .jpeg
        let formatDict: [String: Any] = [
            AVVideoCodecKey: (effectiveFormat == .heif ? AVVideoCodecType.hevc : AVVideoCodecType.jpeg)
        ]

        let wasManualExposure = (currentExposureMode == .customManual)
        let savedManualISO = device.iso
        let savedManualDuration = device.exposureDuration
        let minDurSec = max(1e-5, device.activeFormat.minExposureDuration.seconds)
        let maxDurSec = max(minDurSec, device.activeFormat.maxExposureDuration.seconds)
        let clampedISO = ExposureController.clampedISO(
            savedManualISO,
            minISO: device.activeFormat.minISO,
            maxISO: device.activeFormat.maxISO
        )

        for chunk in chunks {
            let bracketedSettings: [AVCaptureBracketedStillImageSettings] = chunk.evOffsets.map { ev in
                if wasManualExposure, device.isExposureModeSupported(.custom) {
                    let baseSec = savedManualDuration.seconds.isFinite && savedManualDuration.seconds > 0
                        ? savedManualDuration.seconds : (1.0 / 60.0)
                    let scaledSec = ExposureController.clampedDuration(
                        baseSec * pow(2.0, Double(ev)),
                        minSeconds: minDurSec,
                        maxSeconds: maxDurSec
                    )
                    let durCM = CMTime(seconds: scaledSec, preferredTimescale: 1_000_000)
                    return AVCaptureManualExposureBracketedStillImageSettings.manualExposureSettings(
                        exposureDuration: durCM,
                        iso: clampedISO
                    )
                } else {
                    return AVCaptureAutoExposureBracketedStillImageSettings.autoExposureSettings(exposureTargetBias: ev)
                }
            }
            let settings = AVCapturePhotoBracketSettings(
                rawPixelFormatType: 0,
                processedFormat: formatDict,
                bracketedSettings: bracketedSettings
            )
            settings.isLensStabilizationEnabled = photoOutput.isLensStabilizationDuringBracketedCaptureSupported
            // AVFoundation forbids flashMode != .off on AVCapturePhotoBracketSettings and throws NSInvalidArgumentException.
            _ = flashMode
            settings.flashMode = .off
            let uniqueID = settings.uniqueID

            let chunkFrames: [BracketFramePayload] = try await withCheckedThrowingContinuation { continuation in
                let delegate = PhotoBracketCaptureDelegate(
                    isMirrored: shouldMirror,
                    requestedFormat: effectiveFormat,
                    chunkStartIndex: chunk.startIndex,
                    evOffsets: chunk.evOffsets,
                    pinnedReferenceIndex: plan.pinnedReferenceIndex,
                    continuation: continuation
                ) { [weak self] finishedID in
                    Task {
                        await self?.removeBracketDelegate(for: finishedID)
                    }
                }
                self.inFlightBracketDelegates[uniqueID] = delegate
                self.photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
            allFrames.append(contentsOf: chunkFrames)
        }

        if wasManualExposure, device.isExposureModeSupported(.custom) {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.setExposureModeCustom(duration: savedManualDuration, iso: clampedISO, completionHandler: nil)
                currentExposureMode = .customManual
            } catch {
                AppLogger.camera.warning("Failed to restore manual exposure after bracket: \(error.localizedDescription, privacy: .public)")
            }
        }

        return BracketCaptureResult(
            frames: allFrames,
            pinnedReferenceIndex: plan.pinnedReferenceIndex,
            chunkCount: chunks.count
        )
    }

    /// Selects the front-camera resolution preset (including near-square 18 MP when runtime-supported).
    public func setFrontResolutionPreset(_ preset: FrontResolutionPreset) throws -> CameraCapabilitiesSnapshot? {
        guard currentPosition == .front, let device = activeDevice else {
            throw CameraError.unsupportedFormat(reason: "Front resolution preset is only available on the front camera.")
        }
        frontResolutionPreset = preset
        let dims = device.activeFormat.supportedMaxPhotoDimensions
        if preset == .mp18Square,
           let squareMax = dims
            .filter({ dim in
                let hi = Double(max(dim.width, dim.height))
                let lo = Double(max(1, min(dim.width, dim.height)))
                return (hi / lo) <= 1.10
            })
            .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            photoOutput.maxPhotoDimensions = squareMax
        } else if let largest = dims.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            photoOutput.maxPhotoDimensions = largest
        }
        refreshCapabilitiesSnapshot()
        return capabilities
    }

    private func configurePhotoConnection(shouldMirror: Bool) {
        if let connection = photoOutput.connection(with: .video) {
            if let coordinator = rotationCoordinator {
                let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = shouldMirror
            }
        }
    }

    private func removeBracketDelegate(for uniqueID: Int64) {
        inFlightBracketDelegates.removeValue(forKey: uniqueID)
    }

    private func makePhotoSettings(for format: PhotoFormatOption, includeDepth: Bool = false) throws -> (AVCapturePhotoSettings, PhotoFormatOption) {
        let settings: AVCapturePhotoSettings
        let resolvedFormat: PhotoFormatOption
        switch format {
        case .appleProRAW:
            guard photoOutput.isAppleProRAWSupported,
                  photoOutput.isAppleProRAWEnabled,
                  let proRAWPixelFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                      AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
                  }) else {
                throw CameraError.unsupportedFormat(reason: "Apple ProRAW is not supported on the active lens.")
            }
            settings = AVCapturePhotoSettings(rawPixelFormatType: proRAWPixelFormat)
            resolvedFormat = .appleProRAW

        case .bayerRAW:
            guard let bayerPixelFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
                !AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
            }) else {
                throw CameraError.unsupportedFormat(reason: "Bayer RAW is not supported on the active lens.")
            }
            settings = AVCapturePhotoSettings(rawPixelFormatType: bayerPixelFormat)
            resolvedFormat = .bayerRAW

        case .heif:
            if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                resolvedFormat = .heif
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                resolvedFormat = .jpeg
            }

        case .jpeg:
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
            resolvedFormat = .jpeg
        }

        // Select AVFoundation-safe maxPhotoDimensions:
        // - 12MP Bayer RAW and depth/matte delivery throw NSInvalidArgumentException if paired with 48MP maxPhotoDimensions.
        let wantsDepthDelivery = includeDepth && !resolvedFormat.isRawContainer && photoOutput.isDepthDataDeliveryEnabled
        let needsTwelveMPCap = (resolvedFormat == .bayerRAW) || wantsDepthDelivery

        if needsTwelveMPCap {
            if let device = activeDevice,
               let safe12MP = device.activeFormat.supportedMaxPhotoDimensions
                   .filter({ Int($0.width) * Int($0.height) <= 12_500_000 })
                   .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
                settings.maxPhotoDimensions = safe12MP
            }
        } else {
            let maxDims = photoOutput.maxPhotoDimensions
            if maxDims.width > 0 && maxDims.height > 0 {
                settings.maxPhotoDimensions = maxDims
            }
        }

        // Only request native depth & matte delivery when explicitly requested (e.g., Portrait mode).
        if wantsDepthDelivery {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
            if photoOutput.isPortraitEffectsMatteDeliveryEnabled {
                settings.isPortraitEffectsMatteDeliveryEnabled = true
                settings.embedsPortraitEffectsMatteInPhoto = true
            }
            if !photoOutput.enabledSemanticSegmentationMatteTypes.isEmpty {
                settings.enabledSemanticSegmentationMatteTypes = photoOutput.enabledSemanticSegmentationMatteTypes
            }
        }
        return (settings, resolvedFormat)
    }

    private func removeDelegate(for uniqueID: Int64) {
        inFlightDelegates.removeValue(forKey: uniqueID)
    }

    private func applyActiveVideoFormat() throws {
        guard let device = activeDevice else { return }
        let videoCaps = CameraDiscoveryService.discoverVideoCapabilities(
            for: device,
            availableCodecTypes: movieFileOutput.availableVideoCodecTypes,
            requestedResolution: selectedVideoResolution,
            requestedFrameRate: selectedVideoFrameRate,
            requestedCodec: selectedVideoCodec,
            isAudioAttached: audioInput != nil
        )
        selectedVideoResolution = videoCaps.activeResolution
        selectedVideoFrameRate = videoCaps.activeFrameRate
        selectedVideoCodec = videoCaps.activeCodec

        let matchingFormat = CameraDiscoveryService.selectBestVideoFormat(
            for: device,
            resolution: selectedVideoResolution,
            frameRate: selectedVideoFrameRate
        )

        if let matchingFormat {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.activeFormat = matchingFormat
                let frameDuration = CMTime(value: 1, timescale: CMTimeScale(selectedVideoFrameRate.rawValue))
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
            } catch {
                throw CameraError.configurationFailed(reason: error.localizedDescription)
            }
        }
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
        let photoCaps = CameraDiscoveryService.discoverPhotoFormatCapabilities(
            photoOutput: photoOutput,
            requestedFormat: selectedPhotoFormat
        )
        selectedPhotoFormat = photoCaps.activeFormat

        let videoCaps = CameraDiscoveryService.discoverVideoCapabilities(
            for: device,
            availableCodecTypes: movieFileOutput.availableVideoCodecTypes,
            requestedResolution: selectedVideoResolution,
            requestedFrameRate: selectedVideoFrameRate,
            requestedCodec: selectedVideoCodec,
            isAudioAttached: audioInput != nil
        )
        selectedVideoResolution = videoCaps.activeResolution
        selectedVideoFrameRate = videoCaps.activeFrameRate
        selectedVideoCodec = videoCaps.activeCodec

        let baseSnapshot = CameraDiscoveryService.makeCapabilitiesSnapshot(
            activeDevice: device,
            position: currentPosition,
            allDevicesForPosition: allDevices,
            focusMode: currentFocusMode,
            exposureMode: currentExposureMode,
            whiteBalanceMode: currentWhiteBalanceMode,
            supportsFlash: outputSupportsFlash && device.hasFlash,
            isMirrorFrontPhotosEnabled: mirrorFrontPhotos,
            captureMode: captureMode,
            videoCapabilities: videoCaps,
            photoFormatCapabilities: photoCaps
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
            supportsFlash: baseSnapshot.supportsFlash,
            frontCapabilities: baseSnapshot.frontCapabilities,
            captureMode: captureMode,
            video: videoCaps,
            photoFormats: photoCaps,
            torch: TorchState(
                isSupported: device.hasTorch && device.isTorchAvailable,
                isEnabled: device.torchMode == .on,
                level: device.torchMode == .on ? device.torchLevel : 0.0
            ),
            exposurePriorityMode: exposurePriorityMode,
            cameraControlStatus: cameraControlStatus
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
        var needsCommit = true
        defer {
            if needsCommit {
                session.commitConfiguration()
            }
        }

        if captureMode == .photo {
            session.sessionPreset = .photo
        } else {
            let targetPreset = selectedVideoResolution.sessionPreset
            if session.canSetSessionPreset(targetPreset) {
                session.sessionPreset = targetPreset
            } else {
                session.sessionPreset = .high
            }
        }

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

        // Attach audio input only in video mode when microphone access is granted.
        if captureMode == .video {
            if audioInput == nil,
               AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
               let mic = AVCaptureDevice.default(for: .audio),
               let micInput = try? AVCaptureDeviceInput(device: mic),
               session.canAddInput(micInput) {
                session.addInput(micInput)
                audioInput = micInput
            }
        } else if let existingAudio = audioInput {
            session.removeInput(existingAudio)
            audioInput = nil
        }

        // Attach appropriate output for the active capture mode.
        if captureMode == .photo {
            if session.outputs.contains(movieFileOutput) {
                session.removeOutput(movieFileOutput)
            }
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
            photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported
            photoOutput.isDepthDataDeliveryEnabled = photoOutput.isDepthDataDeliverySupported
            if photoOutput.isDepthDataDeliveryEnabled {
                photoOutput.isPortraitEffectsMatteDeliveryEnabled = photoOutput.isPortraitEffectsMatteDeliverySupported
                photoOutput.enabledSemanticSegmentationMatteTypes = photoOutput.availableSemanticSegmentationMatteTypes
            }
        } else {
            if session.outputs.contains(photoOutput) {
                session.removeOutput(photoOutput)
            }
            if !session.outputs.contains(movieFileOutput) {
                guard session.canAddOutput(movieFileOutput) else {
                    let err = CameraError.configurationFailed(reason: "Unable to attach AVCaptureMovieFileOutput.")
                    state = .failed(message: err.localizedDescription)
                    throw err
                }
                session.addOutput(movieFileOutput)
            }
        }

        // Start rear virtual multi-cameras at 1x Wide rather than 0.5x Ultra Wide.
        if position == .back,
           device.isVirtualDevice,
           device.constituentDevices.first?.deviceType == .builtInUltraWideCamera,
           let wideFactor = device.virtualDeviceSwitchOverVideoZoomFactors.first {
            let targetZoom = min(max(CGFloat(truncating: wideFactor), device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.videoZoomFactor = targetZoom
            } catch {
                AppLogger.camera.warning("Unable to initialize 1x default zoom: \(error.localizedDescription, privacy: .public)")
            }
        }

        // Attach throttled video data output for live histogram, zebra, and focus-peaking telemetry.
        if !session.outputs.contains(videoDataOutput) {
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            videoDataOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            videoDataOutput.setSampleBufferDelegate(viewfinderSampler, queue: viewfinderSampler.sampleQueue)
            if session.canAddOutput(videoDataOutput) {
                session.addOutput(videoDataOutput)
            }
        }

        // Attach iOS 18+ hardware Camera Control sliders when supported by the device.
        cameraControlStatus = cameraControlBridge.attachControls(
            to: session,
            device: device,
            onManualFocusChange: { [weak self] lensPos in
                Task {
                    _ = try? await self?.setManualFocus(lensPosition: lensPos)
                }
            }
        )

        torchState = TorchState(
            isSupported: device.hasTorch && device.isTorchAvailable,
            isEnabled: device.torchMode == .on,
            level: device.torchMode == .on ? device.torchLevel : 0.0
        )
        exposurePriorityMode = .auto

        activeInput = newInput
        activeDevice = device
        currentPosition = position
        rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        isConfigured = true

        session.commitConfiguration()
        needsCommit = false

        // Keep hardware exposure, focus, and white balance synchronized with reset auto UI state.
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        } catch {
            AppLogger.camera.warning("Unable to reset hardware auto controls after lens/mode switch: \(error.localizedDescription, privacy: .public)")
        }

        if captureMode == .video {
            try? applyActiveVideoFormat()
        }
    }
}
