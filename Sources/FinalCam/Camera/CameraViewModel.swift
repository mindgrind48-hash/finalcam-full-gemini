@preconcurrency import AVFoundation
import CameraEngine
import Foundation
import Observation
import SharedCore
import UIKit

/// Main-actor view model coordinating `CameraSessionActor` and `PhotoLibraryService`.
@MainActor
@Observable
public final class CameraViewModel {
    public let sessionActor: CameraSessionActor
    public let libraryService: PhotoLibraryService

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

    private var pinchStartDeviceZoom: Double?
    private var reticleHideTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?

    public var captureSession: AVCaptureSession {
        sessionActor.session
    }

    public var isCountingDown: Bool {
        countdownRemaining != nil
    }

    public var supportsFlash: Bool {
        capabilities?.supportsFlash ?? false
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
        libraryService: PhotoLibraryService = PhotoLibraryService()
    ) {
        self.sessionActor = sessionActor
        self.libraryService = libraryService
    }

    public func start() async {
        errorBanner = nil
        do {
            let nextState = try await sessionActor.startSession(position: activePosition)
            sessionState = nextState
            capabilities = await sessionActor.capabilities
            if !supportsFlash {
                flashPreference = .off
            }
            await refreshLatestThumbnail()
        } catch {
            sessionState = .failed(message: error.localizedDescription)
            errorBanner = error.localizedDescription
        }
    }

    public func stop() async {
        cancelCountdown()
        sessionState = await sessionActor.stopSession()
    }

    public func toggleCamera() async {
        guard !isSwitchingCamera, !isCapturing else { return }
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
        guard !isSwitchingCamera, !isCapturing else { return }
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
        errorBanner = nil
        do {
            capabilities = try await sessionActor.resetAutoExposure()
        } catch {
            errorBanner = error.localizedDescription
        }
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

    // MARK: - Shutter Capture (Immediate or Timed)

    public func triggerShutter() {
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

        do {
            let payload = try await sessionActor.capturePhoto(flashMode: activeFlash)
            if let previewImage = UIImage(data: payload.data) {
                latestThumbnail = previewImage
            }
            _ = try await libraryService.saveCapturedPhoto(payload)
            await refreshLatestThumbnail()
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
