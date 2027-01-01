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
    public private(set) var latestThumbnail: UIImage?
    public private(set) var errorBanner: String?

    private var pinchStartDeviceZoom: Double?

    public var captureSession: AVCaptureSession {
        sessionActor.session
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
            await refreshLatestThumbnail()
        } catch {
            sessionState = .failed(message: error.localizedDescription)
            errorBanner = error.localizedDescription
        }
    }

    public func stop() async {
        sessionState = await sessionActor.stopSession()
    }

    public func toggleCamera() async {
        guard !isSwitchingCamera, !isCapturing else { return }
        isSwitchingCamera = true
        errorBanner = nil
        pinchStartDeviceZoom = nil
        defer { isSwitchingCamera = false }

        do {
            let nextState = try await sessionActor.toggleCameraPosition()
            sessionState = nextState
            activePosition = await sessionActor.currentPosition
            capabilities = await sessionActor.capabilities
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func selectLens(_ lens: LensDescriptor) async {
        guard !isSwitchingCamera, !isCapturing else { return }
        isSwitchingCamera = true
        errorBanner = nil
        pinchStartDeviceZoom = nil
        defer { isSwitchingCamera = false }

        do {
            let nextState = try await sessionActor.selectLens(uniqueID: lens.id)
            sessionState = nextState
            capabilities = await sessionActor.capabilities
        } catch {
            errorBanner = error.localizedDescription
        }
    }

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

    public func capturePhoto() async {
        guard !isCapturing, !isSwitchingCamera else { return }
        isCapturing = true
        errorBanner = nil
        defer { isCapturing = false }

        triggerShutterFlash()

        do {
            let payload = try await sessionActor.capturePhoto()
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

    private func triggerShutterFlash() {
        showShutterFlash = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            self?.showShutterFlash = false
        }
    }
}
