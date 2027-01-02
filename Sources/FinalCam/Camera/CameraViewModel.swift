@preconcurrency import AVFoundation
import CameraEngine
import CoreGraphics
@preconcurrency import CoreLocation
@preconcurrency import CoreImage
import Foundation
@preconcurrency import ImageIO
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
    public let vaultStore: CaptureFirstVaultStore = CaptureFirstVaultStore()
    public let computationalOrchestrator: ComputationalCaptureOrchestrator = ComputationalCaptureOrchestrator()
    public let settingsStore: AppSettingsStore = AppSettingsStore()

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
    private var sessionEventTask: Task<Void, Never>?
    private var errorDismissTask: Task<Void, Never>?
    private var exposureSliderRevision: UInt64 = 0
    private var exposureSliderTask: Task<Void, Never>?
    private var wbSliderRevision: UInt64 = 0
    private var wbSliderTask: Task<Void, Never>?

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
            await applySavedSettingsDefaults()
            _ = try? await vaultStore.recoverIncompleteMerges()
            _ = await vaultStore.pruneOldBundles(keepingMostRecent: 8)
            motionMeter.start()
            await startSessionEventListener()
            await startViewfinderTelemetryLoop()
            await refreshLatestThumbnail()
        } catch {
            sessionState = .failed(message: error.localizedDescription)
            showBanner(error.localizedDescription)
        }
    }

    public func stop() async {
        cancelCountdown()
        reticleHideTask?.cancel()
        reticleHideTask = nil
        stopRecordingTimer()
        stopSessionEventListener()
        stopViewfinderTelemetryLoop()
        stopPriorityMeteringLoop()
        exposureSliderTask?.cancel()
        exposureSliderTask = nil
        wbSliderTask?.cancel()
        wbSliderTask = nil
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
            showBanner(error.localizedDescription)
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
        showBanner(nil)
        computationalMode = computationalMode.next()
        if computationalMode != .standard {
            var notices: [String] = []
            if flashPreference != .off {
                flashPreference = .off
                notices.append("Flash turned off")
            }
            if isPortraitModeEnabled {
                isPortraitModeEnabled = false
                notices.append("Portrait turned off")
            }
            if !notices.isEmpty {
                showBanner("\(notices.joined(separator: " & ")) for \(computationalMode.displayLabel) capture.")
            }
        }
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
                showBanner(error.localizedDescription)
            }
        } else {
            do {
                try await sessionActor.startVideoRecording()
                // Timer starts only when AVFoundation confirms `didStartRecordingTo` via sessionEventTask.
                isRecordingVideo = true
            } catch {
                isRecordingVideo = false
                stopRecordingTimer()
                showBanner("Video recording failed: \(error.localizedDescription)")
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
        }
    }

    // MARK: - Front-Camera Actions (Batch 4.6)

    public func toggleCenterStage() async {
        guard isFrontCameraActive, supportsCenterStage, !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setCenterStageEnabled(!isCenterStageEnabled)
        } catch {
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
        }
    }

    public func focusAt(normalizedPoint: NormalizedPoint, screenPoint: CGPoint, lock: Bool) async {
        guard !isSwitchingCamera else { return }
        showBanner(nil)

        do {
            capabilities = try await sessionActor.focus(atNormalizedPoint: normalizedPoint, lock: lock)
            showFocusReticle(at: screenPoint, locked: lock)
        } catch {
            clearFocusReticle()
            showBanner(error.localizedDescription)
        }
    }

    public func setManualFocus(lensPosition: Float) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        clearFocusReticle()

        do {
            capabilities = try await sessionActor.setManualFocus(lensPosition: lensPosition)
        } catch {
            showBanner(error.localizedDescription)
        }
    }

    public func resetAutoFocus() async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        clearFocusReticle()

        do {
            capabilities = try await sessionActor.resetAutoFocus()
        } catch {
            showBanner(error.localizedDescription)
        }
    }

    // MARK: - Exposure & White Balance Actions

    public func setExposureBias(_ ev: Float) async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.setExposureBias(ev)
        } catch {
            showBanner(error.localizedDescription)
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
        showBanner(nil)
        exposureSliderRevision &+= 1
        let revision = exposureSliderRevision
        exposureSliderTask?.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.sessionActor.setCustomExposure(iso: iso, durationSeconds: durationSeconds)
                guard !Task.isCancelled, revision == self.exposureSliderRevision else { return }
                self.capabilities = updated
            } catch {
                guard !Task.isCancelled, revision == self.exposureSliderRevision else { return }
                self.showBanner(error.localizedDescription)
            }
        }
        exposureSliderTask = task
        await task.value
    }

    public func resetAutoExposure() async {
        guard !isSwitchingCamera else { return }
        stopPriorityMeteringLoop()
        errorBanner = nil
        do {
            capabilities = try await sessionActor.resetAutoExposure()
        } catch {
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
            showBanner(error.localizedDescription)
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
        showBanner(nil)
        wbSliderRevision &+= 1
        let revision = wbSliderRevision
        wbSliderTask?.cancel()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let updated = try await self.sessionActor.setWhiteBalance(temperatureKelvin: temperatureKelvin, tint: tint)
                guard !Task.isCancelled, revision == self.wbSliderRevision else { return }
                self.capabilities = updated
            } catch {
                guard !Task.isCancelled, revision == self.wbSliderRevision else { return }
                self.showBanner(error.localizedDescription)
            }
        }
        wbSliderTask = task
        await task.value
    }

    public func resetAutoWhiteBalance() async {
        guard !isSwitchingCamera else { return }
        errorBanner = nil
        do {
            capabilities = try await sessionActor.resetAutoWhiteBalance()
        } catch {
            showBanner(error.localizedDescription)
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
        let captureLocation = activeCaptureLocation

        if isProcessZeroEnabled {
            do {
                let payload = try await sessionActor.captureProcessZeroPhoto(flashMode: activeFlash)
                if !payload.verifiedFormat.isRawContainer,
                   aspectRatio != .fourByThree,
                   let cropped = Self.cropJPEGData(payload.data, to: aspectRatio) {
                    let croppedPayload = CapturedPhotoPayload(
                        data: cropped,
                        fileExtension: "jpg",
                        isMirrored: payload.isMirrored,
                        capturedAt: payload.capturedAt,
                        verifiedFormat: .jpeg,
                        isRawPhoto: false
                    )
                    lastVerifiedCaptureFormat = .jpeg
                    lastFusionSummary = "Process Zero • JPEG (\(aspectRatio.displayLabel))"
                    _ = try await libraryService.saveCapturedPhoto(croppedPayload, location: captureLocation)
                } else {
                    lastVerifiedCaptureFormat = payload.verifiedFormat
                    lastFusionSummary = "Process Zero • \(payload.verifiedFormat.displayLabel)"
                    _ = try await libraryService.saveCapturedPhoto(payload, location: captureLocation)
                }
                await refreshLatestThumbnail()
            } catch {
                showBanner(error.localizedDescription)
            }
            return
        }

        // Phase 18 Mode 2: Handheld 15-frame Long Exposure (Smooth / Light Trails)
        if isLongExposureEnabled {
            do {
                if activeFlash != .off {
                    showBanner("Flash disabled during multi-frame Long Exposure.")
                }
                let config = LongExposureConfig(style: longExposureStyle, targetFrameCount: 15)
                var burstData: [Data] = []
                for _ in 0..<config.targetFrameCount {
                    let frame = try await sessionActor.capturePhoto(flashMode: .off)
                    burstData.append(frame.data)
                }
                let result = try await longExposureEngine.merge(frameDataList: burstData, config: config)
                let finalBytes = await finalizeRenderedPhoto(result.jpegData)
                let mergedPayload = CapturedPhotoPayload(
                    data: finalBytes,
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
                latestThumbnail = Self.makeDownsampledThumbnail(from: finalBytes)
                _ = try await libraryService.saveCapturedPhoto(mergedPayload, location: captureLocation)
                await refreshLatestThumbnail()
            } catch {
                showBanner(error.localizedDescription)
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
                let bracketResult = try await sessionActor.capturePhotoBracket(plan: plan, flashMode: .off)
                let framesData = bracketResult.frames.map(\.payload.data)
                let curve = Self.toneMappingCurve(for: selectedHDREngine)
                if let orchestrated = await computationalOrchestrator.fuseHDRWithToneMapAndGainMap(
                    framesData: framesData,
                    evOffsets: manualBracketEVOffsets,
                    curve: curve
                ) {
                    let finalized = await finalizeRenderedPhotoWithFormat(
                        orchestrated.imageData,
                        originalExtension: orchestrated.fileExtension
                    )
                    await persistSourceFramesToVault(
                        frames: bracketResult.frames.map(\.payload),
                        mergedData: finalized.data,
                        route: .twoStageAuraHDR5Frame
                    )
                    let fusedPayload = CapturedPhotoPayload(
                        data: finalized.data,
                        fileExtension: finalized.fileExtension,
                        isMirrored: isFrontCameraActive && isMirrorFrontPhotosEnabled,
                        capturedAt: Date(),
                        verifiedFormat: finalized.verifiedFormat,
                        isRawPhoto: false
                    )
                    lastVerifiedCaptureFormat = finalized.verifiedFormat
                    lastFusionSummary = String(
                        format: "EV Bracket %df (%@) • %.0f ms",
                        bracketResult.frames.count,
                        selectedHDREngine.shortBadge,
                        orchestrated.measuredMilliseconds
                    )
                    latestThumbnail = Self.makeDownsampledThumbnail(from: finalized.data)
                    _ = try await libraryService.saveCapturedPhoto(fusedPayload, location: captureLocation)
                    await refreshLatestThumbnail()
                } else if let fused = await hdrNightFusionActor.fuseHDR(framesData: framesData) {
                    let finalBytes = await finalizeRenderedPhoto(fused.jpegData)
                    await persistSourceFramesToVault(
                        frames: bracketResult.frames.map(\.payload),
                        mergedData: finalBytes,
                        route: .twoStageAuraHDR5Frame
                    )
                    let fusedPayload = CapturedPhotoPayload(
                        data: finalBytes,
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
                    latestThumbnail = Self.makeDownsampledThumbnail(from: finalBytes)
                    _ = try await libraryService.saveCapturedPhoto(fusedPayload, location: captureLocation)
                    await refreshLatestThumbnail()
                } else if let ref = bracketResult.pinnedReferenceFrame {
                    _ = try await libraryService.saveCapturedPhoto(ref.payload, location: captureLocation)
                    await refreshLatestThumbnail()
                }
            } catch {
                showBanner(error.localizedDescription)
            }
            return
        }

        let bracketPlan = CaptureBracketPlan.plan(
            for: computationalMode,
            isRawOrProRAWActive: activePhotoFormat.isRawContainer,
            thermalState: ProcessInfo.processInfo.thermalState
        )
        if let notice = bracketPlan.mutualExclusionNotice {
            showBanner(notice)
        }

        do {
            if bracketPlan.mode == .standard || bracketPlan.frameCount <= 1 {
                let payload = try await sessionActor.capturePhoto(
                    flashMode: activeFlash,
                    includeDepth: isPortraitModeEnabled
                )
                lastVerifiedCaptureFormat = payload.verifiedFormat
                lastFusionSummary = nil
                let portraitMatte = payload.depthPayload?.portraitEffectsMatte
                if isPortraitModeEnabled,
                   !payload.verifiedFormat.isRawContainer,
                   ProcessInfo.processInfo.thermalState != .critical,
                   let depthMap = payload.depthPayload?.depthMap,
                   let opticalOutput = await computationalOrchestrator.applyDepthOpticalBokeh(
                       jpegData: payload.data,
                       depthValues: depthMap.depthValuesInMeters(),
                       depthWidth: depthMap.width,
                       depthHeight: depthMap.height,
                       matteBytes: portraitMatte?.alphaBytes,
                       matteWidth: portraitMatte?.width,
                       matteHeight: portraitMatte?.height,
                       refocus: DepthRefocusEditParameters(
                           isEnabled: true,
                           simulatedApertureFStop: portraitConfig.simulatedApertureFNumber
                       )
                   ) {
                    let styledPortrait = await finalizeRenderedPhoto(opticalOutput.imageData)
                    lastFusionSummary = String(
                        format: "%@ • %.0f ms",
                        opticalOutput.engineSummary,
                        opticalOutput.measuredMilliseconds
                    )
                    let portraitPayload = CapturedPhotoPayload(
                        data: styledPortrait,
                        fileExtension: "jpg",
                        isMirrored: payload.isMirrored,
                        capturedAt: Date(),
                        verifiedFormat: .jpeg,
                        isRawPhoto: false,
                        depthPayload: payload.depthPayload
                    )
                    _ = try await libraryService.saveCapturedPhoto(portraitPayload, location: captureLocation)
                    latestThumbnail = Self.makeDownsampledThumbnail(from: styledPortrait)
                } else if isPortraitModeEnabled,
                   !payload.verifiedFormat.isRawContainer,
                   ProcessInfo.processInfo.thermalState != .critical,
                   let portraitOutput = await portraitBokehActor.renderPortrait(
                       from: payload.data,
                       config: portraitConfig
                   ),
                   portraitOutput.didDetectForegroundSubject {
                    // Apply active look preset + aspect crop to Portrait output
                    let styledPortrait = await finalizeRenderedPhoto(portraitOutput.jpegData)
                    let portraitPayload = CapturedPhotoPayload(
                        data: styledPortrait,
                        fileExtension: "jpg",
                        isMirrored: payload.isMirrored,
                        capturedAt: Date(),
                        verifiedFormat: .jpeg,
                        isRawPhoto: false
                    )
                    _ = try await libraryService.saveCapturedPhoto(portraitPayload, location: captureLocation)
                    latestThumbnail = Self.makeDownsampledThumbnail(from: styledPortrait)
                } else if !payload.verifiedFormat.isRawContainer,
                          (activeLookPreset != .natural || aspectRatio != .fourByThree),
                          ProcessInfo.processInfo.thermalState != .critical {
                    let styledBytes = await finalizeRenderedPhoto(payload.data)
                    let styledPayload = CapturedPhotoPayload(
                        data: styledBytes,
                        fileExtension: "jpg",
                        isMirrored: payload.isMirrored,
                        capturedAt: Date(),
                        verifiedFormat: .jpeg,
                        isRawPhoto: false
                    )
                    _ = try await libraryService.saveCapturedPhoto(styledPayload, location: captureLocation)
                    latestThumbnail = Self.makeDownsampledThumbnail(from: styledBytes)
                } else {
                    _ = try await libraryService.saveCapturedPhoto(payload, location: captureLocation)
                    latestThumbnail = Self.makeDownsampledThumbnail(from: payload.data)
                }
                await refreshLatestThumbnail()
            } else {
                if activeFlash != .off {
                    flashPreference = .off
                    showBanner("Flash disabled during \(bracketPlan.mode.displayLabel) multi-frame capture.")
                }
                let expBefore = exposureCapabilities
                let wasManualExposure = (expBefore.exposureMode == .customManual)
                let previousEV = expBefore.currentEV
                var burstPayloads: [CapturedPhotoPayload] = []
                burstPayloads.reserveCapacity(bracketPlan.frameCount)

                do {
                    for evOffset in bracketPlan.exposureBiasOffsetsEV {
                        if bracketPlan.mode == .autoHDR {
                            if wasManualExposure {
                                let scaledDuration = ExposureController.clampedDuration(
                                    expBefore.currentDurationSeconds * pow(2.0, Double(evOffset)),
                                    minSeconds: expBefore.minDurationSeconds,
                                    maxSeconds: expBefore.maxDurationSeconds
                                )
                                _ = try? await sessionActor.setCustomExposure(
                                    iso: expBefore.currentISO,
                                    durationSeconds: scaledDuration
                                )
                            } else {
                                _ = try? await sessionActor.setExposureBias(previousEV + evOffset)
                            }
                        }
                        let frame = try await sessionActor.capturePhoto(flashMode: .off)
                        burstPayloads.append(frame)
                    }
                } catch {
                    if bracketPlan.mode == .autoHDR {
                        if wasManualExposure {
                            if let restored = try? await sessionActor.setCustomExposure(
                                iso: expBefore.currentISO,
                                durationSeconds: expBefore.currentDurationSeconds
                            ) {
                                capabilities = restored
                            }
                        } else if let restored = try? await sessionActor.setExposureBias(previousEV) {
                            capabilities = restored
                        }
                    }
                    throw error
                }

                if bracketPlan.mode == .autoHDR {
                    if wasManualExposure {
                        if let restored = try? await sessionActor.setCustomExposure(
                            iso: expBefore.currentISO,
                            durationSeconds: expBefore.currentDurationSeconds
                        ) {
                            capabilities = restored
                        }
                    } else if let restored = try? await sessionActor.setExposureBias(previousEV) {
                        capabilities = restored
                    }
                }

                let burstFrames = burstPayloads.map(\.data)
                var orchestratedOutput: OrchestratedCaptureOutput?
                if bracketPlan.mode == .autoHDR {
                    if selectedHDREngine == .wronskiMFSR {
                        orchestratedOutput = await computationalOrchestrator.superResolveNightBurst(
                            framesData: burstFrames,
                            scaleFactor: 1.5
                        )
                    } else {
                        orchestratedOutput = await computationalOrchestrator.fuseHDRWithToneMapAndGainMap(
                            framesData: burstFrames,
                            evOffsets: bracketPlan.exposureBiasOffsetsEV,
                            curve: Self.toneMappingCurve(for: selectedHDREngine)
                        )
                    }
                } else {
                    orchestratedOutput = await computationalOrchestrator.superResolveNightBurst(
                        framesData: burstFrames,
                        scaleFactor: (selectedHDREngine == .wronskiMFSR) ? 1.5 : 1.0
                    )
                }

                if let orchestrated = orchestratedOutput {
                    let finalized = await finalizeRenderedPhotoWithFormat(
                        orchestrated.imageData,
                        originalExtension: orchestrated.fileExtension
                    )
                    await persistSourceFramesToVault(
                        frames: burstPayloads,
                        mergedData: finalized.data,
                        route: bracketPlan.mode == .autoHDR ? .twoStageAuraHDR5Frame : .nightMultiFrameBurst
                    )
                    let fusedPayload = CapturedPhotoPayload(
                        data: finalized.data,
                        fileExtension: finalized.fileExtension,
                        isMirrored: isFrontCameraActive && isMirrorFrontPhotosEnabled,
                        capturedAt: Date(),
                        verifiedFormat: finalized.verifiedFormat,
                        isRawPhoto: false
                    )
                    lastVerifiedCaptureFormat = fusedPayload.verifiedFormat
                    let portraitTag = (isPortraitModeEnabled && enableNightInPortrait && bracketPlan.mode == .nightMultiFrame) ? " + Night Portrait" : ""
                    lastFusionSummary = String(
                        format: "%@ [%@%@] • %.0f ms",
                        orchestrated.engineSummary,
                        selectedHDREngine.shortBadge,
                        portraitTag,
                        orchestrated.measuredMilliseconds
                    )
                    latestThumbnail = Self.makeDownsampledThumbnail(from: finalized.data)
                    _ = try await libraryService.saveCapturedPhoto(fusedPayload, location: captureLocation)
                    await refreshLatestThumbnail()
                    return
                }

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
                    let finalBytes = await finalizeRenderedPhoto(result.jpegData)
                    await persistSourceFramesToVault(
                        frames: burstPayloads,
                        mergedData: finalBytes,
                        route: bracketPlan.mode == .autoHDR ? .twoStageAuraHDR5Frame : .nightMultiFrameBurst
                    )
                    let fusedPayload = CapturedPhotoPayload(
                        data: finalBytes,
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
                    latestThumbnail = Self.makeDownsampledThumbnail(from: finalBytes)
                    _ = try await libraryService.saveCapturedPhoto(fusedPayload, location: captureLocation)
                    await refreshLatestThumbnail()
                } else if let fallbackPayload = burstPayloads.first {
                    lastVerifiedCaptureFormat = fallbackPayload.verifiedFormat
                    _ = try await libraryService.saveCapturedPhoto(fallbackPayload, location: captureLocation)
                    await refreshLatestThumbnail()
                }
            }
        } catch {
            showBanner(error.localizedDescription)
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

    // MARK: - Phase 2 Helpers: Auto-Dismiss Banner, Session Events, Aspect Crop, Vault & Downsampled Thumbnails

    private func showBanner(_ message: String?, autoDismissSeconds: Double = 4.5) {
        errorDismissTask?.cancel()
        errorDismissTask = nil
        errorBanner = message
        guard let message, !message.isEmpty else { return }
        errorDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(autoDismissSeconds))
            guard !Task.isCancelled, let self, self.errorBanner == message else { return }
            self.errorBanner = nil
        }
    }

    private func startSessionEventListener() async {
        stopSessionEventListener()
        let stream = await sessionActor.makeSessionEventStream()
        sessionEventTask = Task { @MainActor [weak self] in
            for await event in stream {
                guard !Task.isCancelled, let self else { break }
                switch event {
                case .runtimeError(let message):
                    self.sessionState = .failed(message: message)
                    self.showBanner(message)
                case .interrupted(let reason):
                    self.sessionState = .failed(message: reason)
                    self.showBanner(reason)
                case .interruptionEnded:
                    let name = self.capabilities?.activeLens.localizedName
                        ?? (self.activePosition == .front ? "Front Camera" : "Back Camera")
                    self.sessionState = .running(position: self.activePosition, deviceName: name)
                    self.showBanner(nil)
                case .recordingStarted:
                    self.isRecordingVideo = true
                    self.startRecordingTimer()
                case .recordingUnexpectedlyStopped(let payload, let errorMessage):
                    self.isRecordingVideo = false
                    self.stopRecordingTimer()
                    if let payload {
                        do {
                            _ = try await self.libraryService.saveRecordedVideo(payload)
                            await self.refreshLatestThumbnail()
                            self.showBanner(errorMessage ?? "Recording stopped automatically; clip saved.")
                        } catch {
                            self.showBanner("Video save failed: \(error.localizedDescription)")
                        }
                    } else if let errorMessage {
                        self.showBanner("Recording stopped: \(errorMessage)")
                    }
                }
            }
        }
    }

    private func stopSessionEventListener() {
        sessionEventTask?.cancel()
        sessionEventTask = nil
    }

    private var activeCaptureLocation: CLLocation? {
        guard isGeotaggingEnabled, let coord = locationProvider.latestCoordinate else {
            return nil
        }
        return CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: coord.latitude, longitude: coord.longitude),
            altitude: coord.altitudeMeters ?? 0.0,
            horizontalAccuracy: coord.horizontalAccuracyMeters,
            verticalAccuracy: coord.altitudeMeters != nil ? 10.0 : -1.0,
            timestamp: coord.timestamp
        )
    }

    private func applySavedSettingsDefaults() async {
        let saved = await settingsStore.load()
        proOverlayOptions.showLiveHistogram = saved.showLiveHistogramByDefault
        proOverlayOptions.showHorizonLevel = saved.showHorizonLevelByDefault
        proOverlayOptions.showZebraStripes = saved.showZebraStripesByDefault
        proOverlayOptions.zebraThreshold = Float(saved.zebraThreshold)
        proOverlayOptions.showFocusPeaking = saved.showFocusPeakingByDefault
    }

    private static func toneMappingCurve(for profile: HDREngineProfile) -> ToneMappingCurve {
        switch profile {
        case .hdrMergePoisson, .googleHDRPlus6f, .photonQuadESD4D, .appleSmartHDR:
            return .logLogisticSigmoid
        default:
            return .agXInspired
        }
    }

    /// Applies the active non-destructive look preset and matches the on-screen 16:9 or 1:1 crop.
    private func finalizeRenderedPhoto(_ jpegData: Data) async -> Data {
        let result = await finalizeRenderedPhotoWithFormat(jpegData, originalExtension: "jpg")
        return result.data
    }

    /// Preserves original HEIC/Gain Map container untouched when no look or crop is active;
    /// updates file extension and format truthfully to JPEG whenever re-encoding occurs.
    private func finalizeRenderedPhotoWithFormat(
        _ inputData: Data,
        originalExtension: String
    ) async -> (data: Data, fileExtension: String, verifiedFormat: PhotoFormatOption) {
        let normalizedExt = originalExtension.lowercased()
        if activeLookPreset == .natural && aspectRatio == .fourByThree {
            let fmt: PhotoFormatOption = (normalizedExt == "heic") ? .heif : .jpeg
            return (inputData, normalizedExt.isEmpty ? "jpg" : normalizedExt, fmt)
        }
        var working = inputData
        var didReencodeToJPEG = false
        if activeLookPreset != .natural,
           let styled = await imageProcessor.renderJPEGData(
               from: working,
               recipe: activeLookPreset.recipe,
               compressionQuality: 0.92
           ) {
            working = styled
            didReencodeToJPEG = true
        }
        if aspectRatio != .fourByThree,
           let cropped = Self.cropJPEGData(working, to: aspectRatio) {
            working = cropped
            didReencodeToJPEG = true
        }
        if didReencodeToJPEG {
            return (working, "jpg", .jpeg)
        }
        let fmt: PhotoFormatOption = (normalizedExt == "heic") ? .heif : .jpeg
        return (working, normalizedExt.isEmpty ? "jpg" : normalizedExt, fmt)
    }

    private func persistSourceFramesToVault(
        frames: [CapturedPhotoPayload],
        mergedData: Data,
        route: SceneProcessingRoute
    ) async {
        do {
            let bundle = try await vaultStore.createBundle(route: route)
            for (idx, frame) in frames.enumerated() {
                let ext = frame.fileExtension.isEmpty ? "heic" : frame.fileExtension
                _ = try? await vaultStore.storeAsset(
                    bundleID: bundle.id,
                    role: .burstFrame,
                    filename: "source_\(idx).\(ext)",
                    data: frame.data
                )
            }
            _ = try? await vaultStore.storeAsset(
                bundleID: bundle.id,
                role: .mergedOutput,
                filename: "merged_output.jpg",
                data: mergedData
            )
            _ = try? await vaultStore.updateStatus(bundleID: bundle.id, status: .mergedReady, errorMessage: nil)
            _ = await vaultStore.pruneOldBundles(keepingMostRecent: 8)
        } catch {
            AppLogger.camera.warning("Unable to persist multi-frame source frames to vault: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Downsamples image bytes directly via ImageIO without decoding the full 12–48 MP bitmap into RAM.
    public static func makeDownsampledThumbnail(from data: Data, maxPixelSize: CGFloat = 160) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, Int(maxPixelSize))
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgThumb)
    }

    /// Center-crops oriented JPEG bytes to match `CropAspectRatio` (16:9 or 1:1) while preserving EXIF metadata.
    public static func cropJPEGData(_ data: Data, to ratio: CropAspectRatio) -> Data? {
        guard ratio != .fourByThree else { return data }
        guard let ciImage = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            return nil
        }
        let cropBox = ratio.cropRect(forImageSize: ciImage.extent.size)
        let translated = CGRect(
            x: ciImage.extent.minX + cropBox.origin.x,
            y: ciImage.extent.minY + cropBox.origin.y,
            width: cropBox.width,
            height: cropBox.height
        )
        let cropped = ciImage.cropped(to: translated)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = CIContext(options: [.workingColorSpace: p3, .outputColorSpace: p3, .cacheIntermediates: false])
        guard let jpeg = ctx.jpegRepresentation(
            of: cropped,
            colorSpace: p3,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.92]
        ) else {
            return nil
        }
        let meta = MetadataPreservationManager.extractMetadata(from: data)
        if meta.isEmpty { return jpeg }
        return MetadataPreservationManager.embedMetadata(into: jpeg, sourceMetadata: meta, stripGPS: false) ?? jpeg
    }
}
