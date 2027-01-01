@preconcurrency import AVFoundation
import CameraEngine
import CoreGraphics
import Foundation
import ImageProcessing
import Observation
import SharedCore
import UIKit

/// Main-actor view model coordinating `CameraSessionActor` and `PhotoLibraryService`.
@MainActor
@Observable
public final class CameraViewModel {
    public let sessionActor: CameraSessionActor
    public let libraryService: PhotoLibraryService
    public let imageProcessor: ImageProcessingActor
    public let hdrNightFusionActor: HDRNightFusionActor
    public let portraitBokehActor: PortraitBokehActor
    public let longExposureEngine: HandheldLongExposureEngine

    public private(set) var sessionState: CameraSessionState = .idle
    public private(set) var activePosition: CameraPosition = .back
    public private(set) var capabilities: CameraCapabilitiesSnapshot?
    public private(set) var isCapturing: Bool = false
    public private(set) var isSwitchingCamera: Bool = false
    public private(set) var isPinchingZoom: Bool = false
    public private(set) var showShutterFlash: Bool = false
    public private(set) var focusReticlePoint: CGPoint?
    public private(set) var isFocusReticleLocked: Bool = false
    public private(set) var latestThumbnail: UIImage?
    public private(set) var errorBanner: String?

    // Capture options (Batch 4.5)
    public private(set) var flashPreference: FlashPreference = .off
    public private(set) var timerOption: ShutterTimerOption = .off
    public private(set) var aspectRatio: CropAspectRatio = .fourByThree
    public private(set) var gridMode: GridOverlayMode = .off
    public private(set) var countdownRemaining: Int?

    // Video recording state (Batch 4.7)
    public private(set) var captureMode: CaptureMode = .photo
    public private(set) var isRecordingVideo: Bool = false
    public private(set) var recordingElapsedSeconds: Int = 0

    // Verified capture format feedback (Batch 5.1)
    public private(set) var lastVerifiedCaptureFormat: PhotoFormatOption?

    // Non-destructive look preset (Batch 6.1 — originals remain untouched)
    public private(set) var activeLookPreset: ProcessingPreset = .natural

    // Multi-frame HDR & Night computational mode (Batch 7.1)
    public private(set) var computationalMode: ComputationalCaptureMode = .standard
    public private(set) var lastFusionSummary: String?

    // Portrait mode & simulated aperture bokeh (Batch 8.1 — physical aperture is fixed)
    public private(set) var isPortraitModeEnabled: Bool = false
    public private(set) var portraitConfig: PortraitRenderConfig = PortraitRenderConfig()

    // Phase 17: Live MotionMeter, Viewfinder Telemetry, Torch, Priority Exposure & Opt-in GPS
    public let motionMeter: MotionMeterService = MotionMeterService()
    public let locationProvider: LocationProvider = LocationProvider()
    public var proOverlayOptions: ProViewfinderOverlayOptions = ProViewfinderOverlayOptions()
    public private(set) var liveTelemetry: ViewfinderTelemetryPacket = .empty
    public private(set) var torchLevel: Float = 0.7

    // Phase 18: Process Zero, Handheld Long Exposure, Manual EV Brackets, Portrait 8x & Smart Framing
    public private(set) var isProcessZeroEnabled: Bool = false
    public private(set) var isLongExposureEnabled: Bool = false
    public private(set) var longExposureStyle: LongExposureStyle = .smooth
    public private(set) var isManualBracketEnabled: Bool = false
    public var manualBracketEVOffsets: [Float] = [-2.0, 0.0, 1.0]
    public var pinnedBracketReferenceIndex: Int = 1
    public private(set) var enableNightInPortrait: Bool = false
    public private(set) var isPortrait8xActive: Bool = false
    public private(set) var portrait8xNeedsAIDepth: Bool = false
    public private(set) var frontResolutionPreset: FrontResolutionPreset = .standard
    public private(set) var dynamicFramingAspect: DynamicFramingAspect = .portrait4x3

    // Phase 19: 12-Engine HDR Lab & Dual-Zone AI HDR Plan
    public var selectedHDREngine: HDREngineProfile = .auraHDR5f

    private var pinchStartDeviceZoom: Double?
    private var reticleHideTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?
    private var recordingTimerTask: Task<Void, Never>?
    private var telemetryTask: Task<Void, Never>?
    private var priorityMeteringTask: Task<Void, Never>?

    public var captureSession: AVCaptureSession {
        sessionActor.session
    }

    public var isCountingDown: Bool {
        countdownRemaining != nil
    }

    public var supportsFlash: Bool {
        capabilities?.supportsFlash ?? false
    }

    public var torchState: TorchState {
        capabilities?.torch ?? .unavailable
    }

    public var exposurePriorityMode: ExposurePriorityMode {
        capabilities?.exposurePriorityMode ?? .auto
    }

    public var motionTelemetry: MotionTelemetrySnapshot {
        motionMeter.telemetry
    }

    public var hudRotationDegrees: Double {
        motionMeter.telemetry.hudRotationDegrees
    }

    public var isGeotaggingEnabled: Bool {
        locationProvider.isGeotaggingEnabled
    }

    public var hasGPSFix: Bool {
        locationProvider.latestCoordinate != nil
    }

    // MARK: - Photo Format Readouts (Batch 5.1)

    public var photoFormatCapabilities: PhotoFormatCapabilities {
        capabilities?.photoFormats ?? PhotoFormatCapabilities()
    }

    public var activePhotoFormat: PhotoFormatOption {
        photoFormatCapabilities.activeFormat
    }

    // MARK: - Video Readouts (Batch 4.7)

    public var videoCapabilities: VideoCapabilities {
        capabilities?.video ?? VideoCapabilities()
    }

    public var formattedRecordingDuration: String {
        VideoConfigurationValidator.formatDuration(seconds: recordingElapsedSeconds)
    }

    // MARK: - Front-Camera Readouts (Batch 4.6)

    public var isFrontCameraActive: Bool {
        activePosition == .front
    }

    public var frontCapabilities: FrontCameraCapabilities? {
        capabilities?.frontCapabilities
    }

    public var supportsCenterStage: Bool {
        frontCapabilities?.supportsCenterStage ?? false
    }

    public var isCenterStageEnabled: Bool {
        frontCapabilities?.isCenterStageEnabled ?? false
    }

    public var isMirrorFrontPhotosEnabled: Bool {
        frontCapabilities?.isMirrorFrontPhotosEnabled ?? true
    }

    public var frontResolutionBadge: String? {
        frontCapabilities?.formattedMaxResolution
    }

    public var formattedDisplayZoom: String {
        guard let caps = capabilities else { return "1×" }
        return CameraDiscoveryService.formatZoomLabel(caps.currentDisplayZoomMultiplier)
    }

    public var zoomSliderProgress: Double {
        guard let caps = capabilities else { return 0.0 }
        return ZoomController.sliderProgress(
            forDeviceZoom: caps.currentDeviceZoomFactor,
            minDeviceZoom: caps.minDeviceZoomFactor,
            maxDeviceZoom: caps.maxDeviceZoomFactor
        )
    }

    public var canZoom: Bool {
        guard let caps = capabilities else { return false }
        return caps.maxDeviceZoomFactor > caps.minDeviceZoomFactor + 0.05
    }

    public var supportsManualFocus: Bool {
        capabilities?.supportsManualFocus ?? false
    }

    public var currentLensPosition: Float {
        capabilities?.currentLensPosition ?? 0.5
    }

    public var formattedLensPosition: String {
        FocusController.formatLensPosition(currentLensPosition)
    }

    public var focusModeBadge: String? {
        capabilities?.currentFocusMode.displayBadge
    }

    // MARK: - Exposure & White Balance Readouts

    public var exposureCapabilities: ExposureCapabilities {
        capabilities?.exposure ?? ExposureCapabilities()
    }

    public var formattedEV: String {
        ExposureController.formatEV(exposureCapabilities.currentEV)
    }

    public var formattedISO: String {
        ExposureController.formatISO(exposureCapabilities.currentISO)
    }

    public var formattedShutterSpeed: String {
        ExposureController.formatShutterSpeed(exposureCapabilities.currentDurationSeconds)
    }

    public var formattedKelvin: String {
        ExposureController.formatKelvin(exposureCapabilities.currentTemperatureKelvin)
    }

    public var formattedTint: String {
        String(format: "%+.0f", exposureCapabilities.currentTint)
    }

    public var isoSliderProgress: Double {
        let exp = exposureCapabilities
        return ExposureController.sliderProgress(
            forISO: exp.currentISO,
            minISO: exp.minISO,
            maxISO: exp.maxISO
        )
    }

    public var shutterSliderProgress: Double {
        let exp = exposureCapabilities
        return ExposureController.sliderProgress(
            forDuration: exp.currentDurationSeconds,
            minSeconds: exp.minDurationSeconds,
            maxSeconds: exp.maxDurationSeconds
        )
    }

    public var isManualExposureActive: Bool {
        exposureCapabilities.exposureMode == .customManual
    }

    public var isManualWhiteBalanceActive: Bool {
        exposureCapabilities.whiteBalanceMode == .lockedManual
    }

    public var exposureSummaryBadge: String {
        let exp = exposureCapabilities
        let base = "\(formattedISO) • \(formattedShutterSpeed)"
        if abs(exp.currentEV) >= 0.05, exp.exposureMode != .customManual {
            return "\(base) • \(formattedEV)"
        }
        return base
    }

    public init(
        sessionActor: CameraSessionActor = CameraSessionActor(),
        libraryService: PhotoLibraryService = PhotoLibraryService(),
        imageProcessor: ImageProcessingActor = ImageProcessingActor(),
        hdrNightFusionActor: HDRNightFusionActor = HDRNightFusionActor(),
        portraitBokehActor: PortraitBokehActor = PortraitBokehActor(),
        longExposureEngine: HandheldLongExposureEngine = HandheldLongExposureEngine()
    ) {
        self.sessionActor = sessionActor
        self.libraryService = libraryService
        self.imageProcessor = imageProcessor
        self.hdrNightFusionActor = hdrNightFusionActor
        self.portraitBokehActor = portraitBokehActor
        self.longExposureEngine = longExposureEngine
    }

    public func start() async {
        errorBanner = nil
        do {
            let nextState = try await sessionActor.startSession(position: activePosition)
            sessionState = nextState
            capabilities = await sessionActor.capabilities
            captureMode = await sessionActor.captureMode
            if !supportsFlash {
                flashPreference = .off
            }
            motionMeter.start()
            await startViewfinderTelemetryLoop()
            await refreshLatestThumbnail()
        } catch {
            sessionState = .failed(message: error.localizedDescription)
            errorBanner = error.localizedDescription
        }
    }

    public func stop() async {
        cancelCountdown()
        reticleHideTask?.cancel()
        reticleHideTask = nil
        stopRecordingTimer()
        stopViewfinderTelemetryLoop()
        stopPriorityMeteringLoop()
        motionMeter.stop()
        if isRecordingVideo {
            _ = try? await sessionActor.stopVideoRecording()
            isRecordingVideo = false
        }
        sessionState = await sessionActor.stopSession()
    }

    // MARK: - Photo Format Actions (Batch 5.1)

    public func cyclePhotoFormat() async {
        guard !isCapturing, !isSwitchingCamera else { return }
        let caps = photoFormatCapabilities
        let next = VideoConfigurationValidator.nextOption(
            after: caps.activeFormat,
            in: caps.supportedFormats
        )
        guard next != caps.activeFormat else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setPhotoFormat(next)
            if next.isRawContainer && computationalMode != .standard {
                computationalMode = .standard
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Portrait Mode & Simulated Aperture (Batch 8.1)

    public func togglePortraitMode() {
        guard !isCapturing, !isSwitchingCamera else { return }
        isPortraitModeEnabled.toggle()
        if isPortraitModeEnabled && activePhotoFormat.isRawContainer {
            errorBanner = "Portrait simulated bokeh applies to HEIF/JPEG previews; RAW/ProRAW originals stay untouched."
        } else {
            errorBanner = nil
        }
    }

    public func setSimulatedAperture(_ fNumber: Double) {
        portraitConfig = PortraitRenderConfig(
            simulatedApertureFNumber: fNumber,
            hairEdgeProtection: portraitConfig.hairEdgeProtection,
            specularHighlightBoost: portraitConfig.specularHighlightBoost
        )
    }

    // MARK: - HDR & Night Multi-Frame Mode (Batch 7.1)

    public var isComputationalModeAvailable: Bool {
        !activePhotoFormat.isRawContainer
    }

    public func cycleComputationalMode() {
        guard !isCapturing, !isSwitchingCamera else { return }
        guard isComputationalModeAvailable else {
            computationalMode = .standard
            errorBanner = "Multi-frame HDR/Night is unavailable while RAW or ProRAW is active."
            return
        }
        errorBanner = nil
        computationalMode = computationalMode.next()
    }

    // MARK: - Non-Destructive Look Preset (Batch 6.1)

    public func cycleLookPreset() {
        let all = ProcessingPreset.allCases
        guard let idx = all.firstIndex(of: activeLookPreset) else {
            activeLookPreset = .natural
            return
        }
        activeLookPreset = all[(idx + 1) % all.count]
    }

    // MARK: - Capture Mode & Video Controls (Batch 4.7)

    public func setCaptureMode(_ mode: CaptureMode) async {
        guard mode != captureMode, !isRecordingVideo, !isCapturing, !isSwitchingCamera else { return }
        cancelCountdown()
        isSwitchingCamera = true
        errorBanner = nil
        defer { isSwitchingCamera = false }

        do {
            capabilities = try await sessionActor.setCaptureMode(mode)
            captureMode = mode
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func cycleVideoResolution() async {
        guard !isRecordingVideo, !isSwitchingCamera else { return }
        let caps = videoCapabilities
        let next = VideoConfigurationValidator.nextOption(
            after: caps.activeResolution,
            in: caps.supportedResolutions
        )
        guard next != caps.activeResolution else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.updateVideoSettings(resolution: next)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func cycleVideoFrameRate() async {
        guard !isRecordingVideo, !isSwitchingCamera else { return }
        let caps = videoCapabilities
        let next = VideoConfigurationValidator.nextOption(
            after: caps.activeFrameRate,
            in: caps.supportedFrameRates
        )
        guard next != caps.activeFrameRate else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.updateVideoSettings(frameRate: next)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func cycleVideoCodec() async {
        guard !isRecordingVideo, !isSwitchingCamera else { return }
        let caps = videoCapabilities
        let next = VideoConfigurationValidator.nextOption(
            after: caps.activeCodec,
            in: caps.supportedCodecs
        )
        guard next != caps.activeCodec else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.updateVideoSettings(codec: next)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func toggleVideoRecording() async {
        guard captureMode == .video, !isSwitchingCamera else { return }
        errorBanner = nil

        if isRecordingVideo {
            stopRecordingTimer()
            isRecordingVideo = false
            do {
                let payload = try await sessionActor.stopVideoRecording()
                _ = try await libraryService.saveRecordedVideo(payload)
                await refreshLatestThumbnail()
            } catch {
                errorBanner = error.localizedDescription
            }
        } else {
            do {
                try await sessionActor.startVideoRecording()
                isRecordingVideo = true
                startRecordingTimer()
            } catch {
                isRecordingVideo = false
                errorBanner = error.localizedDescription
            }
        }
    }

    private func startRecordingTimer() {
        stopRecordingTimer()
        recordingElapsedSeconds = 0
        recordingTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.recordingElapsedSeconds += 1
            }
        }
    }

    private func stopRecordingTimer() {
        recordingTimerTask?.cancel()
        recordingTimerTask = nil
        recordingElapsedSeconds = 0
    }

    public func toggleCamera() async {
        guard !isSwitchingCamera, !isCapturing, !isRecordingVideo else { return }
        cancelCountdown()
        isSwitchingCamera = true
        errorBanner = nil
        pinchStartDeviceZoom = nil
        clearFocusReticle()
        defer { isSwitchingCamera = false }

        do {
            let nextState = try await sessionActor.toggleCameraPosition()
            sessionState = nextState
            activePosition = await sessionActor.currentPosition
            capabilities = await sessionActor.capabilities
            if !supportsFlash {
                flashPreference = .off
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func selectLens(_ lens: LensDescriptor) async {
        guard !isSwitchingCamera, !isCapturing, !isRecordingVideo else { return }
        cancelCountdown()
        isSwitchingCamera = true
        errorBanner = nil
        pinchStartDeviceZoom = nil
        clearFocusReticle()
        defer { isSwitchingCamera = false }

        do {
            let nextState = try await sessionActor.selectLens(uniqueID: lens.id)
            sessionState = nextState
            capabilities = await sessionActor.capabilities
            if !supportsFlash {
                flashPreference = .off
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Front-Camera Actions (Batch 4.6)

    public func toggleCenterStage() async {
        guard isFrontCameraActive, supportsCenterStage, !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setCenterStageEnabled(!isCenterStageEnabled)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func toggleMirrorFrontPhotos() async {
        guard isFrontCameraActive, !isSwitchingCamera else { return }
        errorBanner = nil
        capabilities = await sessionActor.setMirrorFrontPhotos(!isMirrorFrontPhotosEnabled)
    }

    // MARK: - Quick Capture Options (Batch 4.5)

    public func cycleFlash() {
        guard supportsFlash else {
            flashPreference = .off
            return
        }
        flashPreference = flashPreference.next()
    }

    public func cycleTimer() {
        cancelCountdown()
        timerOption = timerOption.next()
    }

    public func cycleAspectRatio() {
        aspectRatio = aspectRatio.next()
    }

    public func cycleGridMode() {
        gridMode = gridMode.next()
    }

    public func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = nil
    }

    // MARK: - Zoom & Focus

    public func selectZoomPreset(_ preset: ZoomPreset) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.applyZoomPreset(preset, smooth: true)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updatePinchZoom(magnification: Double) async {
        guard let caps = capabilities, canZoom, !isSwitchingCamera else { return }

        if pinchStartDeviceZoom == nil {
            isPinchingZoom = true
            let currentCaps = await sessionActor.cancelZoomRamp() ?? caps
            pinchStartDeviceZoom = currentCaps.currentDeviceZoomFactor
        }

        guard let startZoom = pinchStartDeviceZoom else { return }
        let target = ZoomController.pinchTargetDeviceZoom(
            startDeviceZoom: startZoom,
            magnification: magnification,
            minDeviceZoom: caps.minDeviceZoomFactor,
            maxDeviceZoom: caps.maxDeviceZoomFactor
        )

        do {
            capabilities = try await sessionActor.setZoomFactor(target)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func endPinchZoom() {
        pinchStartDeviceZoom = nil
        isPinchingZoom = false
    }

    public func setZoomSliderProgress(_ progress: Double) async {
        guard let caps = capabilities, canZoom, !isSwitchingCamera else { return }
        let target = ZoomController.deviceZoom(
            forSliderProgress: progress,
            minDeviceZoom: caps.minDeviceZoomFactor,
            maxDeviceZoom: caps.maxDeviceZoomFactor
        )
        do {
            capabilities = try await sessionActor.setZoomFactor(target)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func focusAt(normalizedPoint: NormalizedPoint, screenPoint: CGPoint, lock: Bool) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        showFocusReticle(at: screenPoint, locked: lock)

        do {
            capabilities = try await sessionActor.focus(atNormalizedPoint: normalizedPoint, lock: lock)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func setManualFocus(lensPosition: Float) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        clearFocusReticle()

        do {
            capabilities = try await sessionActor.setManualFocus(lensPosition: lensPosition)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func resetAutoFocus() async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        clearFocusReticle()

        do {
            capabilities = try await sessionActor.resetAutoFocus()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Exposure & White Balance Actions

    public func setExposureBias(_ ev: Float) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setExposureBias(ev)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func setISOSliderProgress(_ progress: Double) async {
        guard !isSwitchingCamera else { return }
        let exp = exposureCapabilities
        let targetISO = ExposureController.iso(
            forSliderProgress: progress,
            minISO: exp.minISO,
            maxISO: exp.maxISO
        )
        await setCustomExposure(iso: targetISO, durationSeconds: exp.currentDurationSeconds)
    }

    public func setShutterSliderProgress(_ progress: Double) async {
        guard !isSwitchingCamera else { return }
        let exp = exposureCapabilities
        let targetDur = ExposureController.duration(
            forSliderProgress: progress,
            minSeconds: exp.minDurationSeconds,
            maxSeconds: exp.maxDurationSeconds
        )
        await setCustomExposure(iso: exp.currentISO, durationSeconds: targetDur)
    }

    public func setCustomExposure(iso: Float, durationSeconds: Double) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setCustomExposure(iso: iso, durationSeconds: durationSeconds)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func resetAutoExposure() async {
        guard !isSwitchingCamera else { return }
        stopPriorityMeteringLoop()
        errorBanner = nil
        do {
            capabilities = try await sessionActor.resetAutoExposure()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Phase 17: Torch, Priority Exposure (Tv/Sv), Telemetry & Opt-In GPS

    public func setTorch(enabled: Bool, level: Float? = nil) async {
        guard !isSwitchingCamera else { return }
        let targetLevel = level ?? torchLevel
        torchLevel = min(max(targetLevel, 0.05), 1.0)
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setTorch(enabled: enabled, level: torchLevel)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func setExposurePriorityMode(_ mode: ExposurePriorityMode) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            let exp = exposureCapabilities
            capabilities = try await sessionActor.setExposurePriorityMode(
                mode,
                lockedShutterSeconds: exp.currentDurationSeconds,
                lockedISO: exp.currentISO
            )
            if mode == .shutterPriority || mode == .isoPriority {
                startPriorityMeteringLoop()
            } else {
                stopPriorityMeteringLoop()
            }
        } catch {
            stopPriorityMeteringLoop()
            errorBanner = error.localizedDescription
        }
    }

    public func syncProOverlayTelemetryConfig() async {
        let needsSampling = proOverlayOptions.showLiveHistogram
            || proOverlayOptions.showZebraStripes
            || proOverlayOptions.showFocusPeaking
        await sessionActor.updateViewfinderTelemetryConfig(
            ViewfinderTelemetryConfig(
                isEnabled: needsSampling,
                includeFocusPeaking: proOverlayOptions.showFocusPeaking,
                zebraThreshold: proOverlayOptions.zebraThreshold
            )
        )
    }

    public func setGeotaggingEnabled(_ enabled: Bool) {
        locationProvider.setGeotaggingEnabled(enabled)
    }

    public func handleHardwareShutter() {
        if captureMode == .video {
            Task { await toggleVideoRecording() }
        } else {
            triggerShutter()
        }
    }

    // MARK: - Phase 18: Process Zero, Long Exposure, Manual EV Brackets, Portrait 8x & Smart Framing

    public var dualZoneAIHDRPlan: DualZoneAIHDRPlan {
        let hist = liveTelemetry.histogram
        return DualZoneSceneAnalyzer.planAIHDR(
            subjectMeanLuma: hist.meanLuminance,
            globalMeanLuma: hist.meanLuminance,
            highlightClipFraction: hist.highlightClippedFraction,
            shadowCrushFraction: hist.shadowClippedFraction,
            motionMagnitude: Float(motionTelemetry.gyroMagnitudeRadPerSec),
            iso: Double(exposureCapabilities.currentISO),
            isProRAWSupported: photoFormatCapabilities.supportedFormats.contains(.appleProRAW)
        )
    }

    public func selectHDREngine(_ engine: HDREngineProfile) {
        selectedHDREngine = engine
        manualBracketEVOffsets = engine.defaultEVOffsets
    }

    public var isNightInPortraitActive: Bool {
        PortraitZoomRouter.shouldUseNightInPortrait(
            isPortraitModeEnabled: isPortraitModeEnabled,
            enableNightInPortrait: enableNightInPortrait,
            currentISO: exposureCapabilities.currentISO
        )
    }

    public func toggleProcessZero() {
        isProcessZeroEnabled.toggle()
        if isProcessZeroEnabled {
            isLongExposureEnabled = false
            isManualBracketEnabled = false
            computationalMode = .standard
        }
    }

    public func toggleLongExposure() {
        isLongExposureEnabled.toggle()
        if isLongExposureEnabled {
            isProcessZeroEnabled = false
            isManualBracketEnabled = false
            computationalMode = .standard
        }
    }

    public func cycleLongExposureStyle() {
        longExposureStyle = (longExposureStyle == .smooth) ? .lightTrails : .smooth
    }

    public func toggleManualBracket() {
        isManualBracketEnabled.toggle()
        if isManualBracketEnabled {
            isProcessZeroEnabled = false
            isLongExposureEnabled = false
        }
    }

    public func toggleNightInPortrait() {
        enableNightInPortrait.toggle()
    }

    public func setPortrait8xZoom() async {
        guard !isSwitchingCamera, let caps = capabilities else { return }
        let resolution = PortraitZoomRouter.resolvePortrait8xZoom(
            baseWideZoomFactor: caps.baseWideZoomFactor,
            minDeviceZoomFactor: caps.minDeviceZoomFactor,
            maxDeviceZoomFactor: caps.maxDeviceZoomFactor
        )
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setZoomFactor(resolution.targetDeviceZoomFactor)
            isPortraitModeEnabled = true
            isPortrait8xActive = resolution.reachedFull8x
            portrait8xNeedsAIDepth = resolution.requiresAIDepthFallback
            if resolution.requiresAIDepthFallback {
                errorBanner = "Portrait 8× (200mm): AI Depth fallback active for background separation."
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func toggleFrontResolutionPreset() async {
        guard isFrontCameraActive, !isSwitchingCamera else { return }
        let next: FrontResolutionPreset = (frontResolutionPreset == .standard) ? .mp18Square : .standard
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setFrontResolutionPreset(next)
            frontResolutionPreset = next
            if next == .mp18Square {
                dynamicFramingAspect = .square1x1
                aspectRatio = .square
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func cycleDynamicFramingAspect() {
        let all = DynamicFramingAspect.allCases
        if let idx = all.firstIndex(of: dynamicFramingAspect) {
            dynamicFramingAspect = all[(idx + 1) % all.count]
        } else {
            dynamicFramingAspect = .portrait4x3
        }
        aspectRatio = dynamicFramingAspect.mappedCropAspectRatio
    }

    private func startViewfinderTelemetryLoop() async {
        telemetryTask?.cancel()
        await syncProOverlayTelemetryConfig()
        let stream = await sessionActor.makeViewfinderTelemetryStream()
        telemetryTask = Task { @MainActor [weak self] in
            for await packet in stream {
                guard !Task.isCancelled, let self else { break }
                self.liveTelemetry = packet
            }
        }
    }

    private func stopViewfinderTelemetryLoop() {
        telemetryTask?.cancel()
        telemetryTask = nil
    }

    private func startPriorityMeteringLoop() {
        priorityMeteringTask?.cancel()
        priorityMeteringTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { break }
                if let updated = await self.sessionActor.stepPriorityExposureMetering() {
                    self.capabilities = updated
                }
            }
        }
    }

    private func stopPriorityMeteringLoop() {
        priorityMeteringTask?.cancel()
        priorityMeteringTask = nil
    }

    public func setWhiteBalance(temperatureKelvin: Float, tint: Float) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setWhiteBalance(temperatureKelvin: temperatureKelvin, tint: tint)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func resetAutoWhiteBalance() async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.resetAutoWhiteBalance()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Shutter Capture (Photo Immediate/Timed or Video Record/Stop)

    public func triggerShutter() {
        if captureMode == .video {
            Task { await toggleVideoRecording() }
            return
        }

        if isCountingDown {
            cancelCountdown()
            return
        }
        guard !isCapturing, !isSwitchingCamera else { return }

        let delaySeconds = timerOption.seconds
        if delaySeconds <= 0 {
            Task { await capturePhotoNow() }
            return
        }

        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: delaySeconds, through: 1, by: -1) {
                if Task.isCancelled {
                    self.countdownRemaining = nil
                    return
                }
                self.countdownRemaining = remaining
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else {
                self.countdownRemaining = nil
                return
            }
            self.countdownRemaining = nil
            self.countdownTask = nil
            await self.capturePhotoNow()
        }
    }

    public func capturePhotoNow() async {
        guard !isCapturing, !isSwitchingCamera else { return }
        isCapturing = true
        errorBanner = nil
        defer { isCapturing = false }

        triggerShutterFlash()
        let activeFlash = supportsFlash ? flashPreference : .off

        // Phase 18 Mode 1: Process Zero (lowest-processing capture on any active lens)
        if isProcessZeroEnabled {
            do {
                let payload = try await sessionActor.captureProcessZeroPhoto(flashMode: activeFlash)
                lastVerifiedCaptureFormat = payload.verifiedFormat
                lastFusionSummary = "Process Zero • \(payload.verifiedFormat.displayLabel)"
                _ = try await libraryService.saveCapturedPhoto(payload)
                await refreshLatestThumbnail()
            } catch {
                errorBanner = error.localizedDescription
            }
            return
        }

        // Phase 18 Mode 2: Handheld 15-frame Long Exposure (Smooth / Light Trails)
        if isLongExposureEnabled {
            do {
                let config = LongExposureConfig(style: longExposureStyle, targetFrameCount: 15)
                var burstData: [Data] = []
                for _ in 0..<config.targetFrameCount {
                    let frame = try await sessionActor.capturePhoto(flashMode: .off)
                    burstData.append(frame.data)
                }
                let result = try await longExposureEngine.merge(frameDataList: burstData, config: config)
                let mergedPayload = CapturedPhotoPayload(
                    data: result.jpegData,
                    fileExtension: "jpg",
                    isMirrored: isFrontCameraActive && isMirrorFrontPhotosEnabled,
                    capturedAt: Date(),
                    verifiedFormat: .jpeg,
                    isRawPhoto: false
                )
                lastVerifiedCaptureFormat = .jpeg
                lastFusionSummary = String(
                    format: "Long Exp %@ %d/%d • %.0f ms",
                    result.style.displayLabel,
                    result.alignedFrameCount,
                    result.inputFrameCount,
                    result.measuredProcessingMilliseconds
                )
                if let preview = UIImage(data: result.jpegData) {
                    latestThumbnail = preview
                }
                _ = try await libraryService.saveCapturedPhoto(mergedPayload)
                await refreshLatestThumbnail()
            } catch {
                errorBanner = error.localizedDescription
            }
            return
        }

        // Phase 18 Mode 3: Multi-chunk Manual EV Bracket Capture
        if isManualBracketEnabled {
            do {
                let plan = BracketCapturePlan(
                    evOffsets: manualBracketEVOffsets,
                    pinnedReferenceIndex: pinnedBracketReferenceIndex,
                    isManualEV: true
                )
                let bracketResult = try await sessionActor.capturePhotoBracket(plan: plan, flashMode: activeFlash)
                let framesData = bracketResult.frames.map(\.payload.data)
                if let fused = await hdrNightFusionActor.fuse(frames: framesData, mode: .hdrBracket) {
                    let fusedPayload = CapturedPhotoPayload(
                        data: fused.jpegData,
                        fileExtension: "jpg",
                        isMirrored: isFrontCameraActive && isMirrorFrontPhotosEnabled,
                        capturedAt: Date(),
                        verifiedFormat: .jpeg,
                        isRawPhoto: false
                    )
                    lastVerifiedCaptureFormat = .jpeg
                    lastFusionSummary = String(
                        format: "EV Bracket %df (%d chunks) • %.0f ms",
                        bracketResult.frames.count,
                        bracketResult.chunkCount,
                        fused.measuredProcessingMilliseconds
                    )
                    if let preview = UIImage(data: fused.jpegData) {
                        latestThumbnail = preview
                    }
                    _ = try await libraryService.saveCapturedPhoto(fusedPayload)
                    await refreshLatestThumbnail()
                } else if let ref = bracketResult.pinnedReferenceFrame {
                    _ = try await libraryService.saveCapturedPhoto(ref.payload)
                    await refreshLatestThumbnail()
                }
            } catch {
                errorBanner = error.localizedDescription
            }
            return
        }

        let bracketPlan = CaptureBracketPlan.plan(
            for: computationalMode,
            isRawOrProRAWActive: activePhotoFormat.isRawContainer,
            thermalState: ProcessInfo.processInfo.thermalState
        )
        if let notice = bracketPlan.mutualExclusionNotice {
            errorBanner = notice
        }

        do {
            if bracketPlan.mode == .standard || bracketPlan.frameCount <= 1 {
                let payload = try await sessionActor.capturePhoto(flashMode: activeFlash)
                lastVerifiedCaptureFormat = payload.verifiedFormat
                lastFusionSummary = nil
                // Always save the original untouched capture bytes first.
                _ = try await libraryService.saveCapturedPhoto(payload)
                if isPortraitModeEnabled,
                   !payload.verifiedFormat.isRawContainer,
                   ProcessInfo.processInfo.thermalState != .critical,
                   let portraitOutput = await portraitBokehActor.renderPortrait(
                       from: payload.data,
                       config: portraitConfig
                   ),
                   portraitOutput.didDetectForegroundSubject {
                    let portraitPayload = CapturedPhotoPayload(
                        data: portraitOutput.jpegData,
                        fileExtension: "jpg",
                        isMirrored: payload.isMirrored,
                        capturedAt: Date(),
                        verifiedFormat: .jpeg,
                        isRawPhoto: false
                    )
                    _ = try await libraryService.saveCapturedPhoto(portraitPayload)
                    if let portraitThumb = UIImage(data: portraitOutput.jpegData) {
                        latestThumbnail = portraitThumb
                    }
                } else if activeLookPreset != .natural,
                   !payload.verifiedFormat.isRawContainer,
                   ProcessInfo.processInfo.thermalState != .critical,
                   let styledCG = await imageProcessor.renderCGImage(
                       from: payload.data,
                       recipe: activeLookPreset.recipe,
                       maxDimension: 320
                   ) {
                    latestThumbnail = UIImage(cgImage: styledCG)
                } else if let previewImage = UIImage(data: payload.data) {
                    latestThumbnail = previewImage
                }
                await refreshLatestThumbnail()
            } else {
                let previousEV = exposureCapabilities.currentEV
                var burstPayloads: [CapturedPhotoPayload] = []
                burstPayloads.reserveCapacity(bracketPlan.frameCount)

                do {
                    for evOffset in bracketPlan.exposureBiasOffsetsEV {
                        if bracketPlan.mode == .autoHDR {
                            _ = try? await sessionActor.setExposureBias(previousEV + evOffset)
                        }
                        let frame = try await sessionActor.capturePhoto(flashMode: .off)
                        burstPayloads.append(frame)
                    }
                } catch {
                    if bracketPlan.mode == .autoHDR,
                       let restored = try? await sessionActor.setExposureBias(previousEV) {
                        capabilities = restored
                    }
                    throw error
                }

                if bracketPlan.mode == .autoHDR,
                   let restored = try? await sessionActor.setExposureBias(previousEV) {
                    capabilities = restored
                }

                let burstFrames = burstPayloads.map(\.data)
                let fusionOutput: MultiFrameFusionOutput?
                if bracketPlan.mode == .autoHDR {
                    fusionOutput = await hdrNightFusionActor.fuseHDR(
                        framesData: burstFrames,
                        maxShiftPixels: bracketPlan.maxAllowedShiftPixels
                    )
                } else {
                    fusionOutput = await hdrNightFusionActor.fuseNightBurst(
                        framesData: burstFrames,
                        maxShiftPixels: bracketPlan.maxAllowedShiftPixels
                    )
                }

                if let result = fusionOutput {
                    let fusedPayload = CapturedPhotoPayload(
                        data: result.jpegData,
                        fileExtension: "jpg",
                        isMirrored: isFrontCameraActive && isMirrorFrontPhotosEnabled,
                        capturedAt: Date(),
                        verifiedFormat: .jpeg,
                        isRawPhoto: false
                    )
                    lastVerifiedCaptureFormat = .jpeg
                    lastFusionSummary = String(
                        format: "%@ %d/%d frames • %.0f ms",
                        result.mode.displayLabel,
                        result.alignedFrameCount,
                        result.inputFrameCount,
                        result.measuredProcessingMilliseconds
                    )
                    if let preview = UIImage(data: result.jpegData) {
                        latestThumbnail = preview
                    }
                    _ = try await libraryService.saveCapturedPhoto(fusedPayload)
                    await refreshLatestThumbnail()
                } else if let fallbackPayload = burstPayloads.first {
                    lastVerifiedCaptureFormat = fallbackPayload.verifiedFormat
                    _ = try await libraryService.saveCapturedPhoto(fallbackPayload)
                    await refreshLatestThumbnail()
                }
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func refreshLatestThumbnail() async {
        let recent = await libraryService.fetchRecentAssets(limit: 1)
        guard let first = recent.first else { return }
        if let thumb = await libraryService.loadImage(for: first.id, targetSize: CGSize(width: 160, height: 160)) {
            latestThumbnail = thumb
        }
    }

    private func showFocusReticle(at point: CGPoint, locked: Bool) {
        reticleHideTask?.cancel()
        focusReticlePoint = point
        isFocusReticleLocked = locked

        if !locked {
            reticleHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1400))
                guard !Task.isCancelled else { return }
                self?.focusReticlePoint = nil
            }
        }
    }

    private func clearFocusReticle() {
        reticleHideTask?.cancel()
        focusReticlePoint = nil
        isFocusReticleLocked = false
    }

    private func triggerShutterFlash() {
        showShutterFlash = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            self?.showShutterFlash = false
        }
    }
}
