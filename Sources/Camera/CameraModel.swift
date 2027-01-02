import AVFoundation
import CoreMotion
import Photos
import SwiftUI

/// All session and device work runs on `queue`; published values change on the main queue.
final class CameraModel: ObservableObject {
    @Published var lens: Lens = .wide
    @Published var format: CaptureFormat = .heif
    @Published var formats: [CaptureFormat] = [.heif]
    @Published var status = ""
    @Published var busy = false
    @Published var engine: HDREngine = .apple
    @Published var look: Look = .natural
    @Published var toneMapper: ToneMapper = .natural
    @Published var mergeFromRAW = false
    @Published var gainMap = true
    @Published var portrait = false
    @Published var portraitSettings = PortraitSettings()
    @Published var retouch = false
    @Published var skin = SkinSettings()
    @Published var manual = ManualSettings()
    @Published var limits = DeviceLimits()
    @Published var resolutions: [Int] = [12]
    @Published var megapixels = 12
    @Published var histogram: [Float] = []
    @Published var overlay: CGImage?
    @Published var roll: Double = 0
    @Published var timer = 0
    @Published var countdown = 0
    @Published var flash = false
    var pinchStart: CGFloat = 1
    let analyzer = LiveAnalyzer()
    private let video = AVCaptureVideoDataOutput()

    let session = AVCaptureSession()
    let output = AVCapturePhotoOutput()
    let queue = DispatchQueue(label: "finalcam.session")
    var input: AVCaptureDeviceInput?
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var processors: [Int64: PhotoProcessor] = [:]
    private var burst: BurstProcessor?
    private let merger = HDRMerger()
    private let portraitRenderer = PortraitRenderer()
    private let retoucher = SkinRetoucher()
    private let motion = CMMotionManager()
    private let mergeQueue = DispatchQueue(label: "finalcam.merge", qos: .userInitiated)
    let lenses = Lens.allCases.filter { $0.device != nil }

    func start() {
        motion.gyroUpdateInterval = 0.05
        motion.startGyroUpdates()
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates(to: .main) { data, _ in
            if let g = data?.gravity { self.roll = atan2(g.x, -g.y) * 180 / .pi }
        }
        analyzer.report = { bins, image in
            self.publish {
                self.histogram = bins
                self.overlay = image
            }
        }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                self.publish { self.status = "Allow camera access in Settings" }
                return
            }
            let lens = self.lens
            self.queue.async {
                if self.input == nil { self.configure(lens) }
                if !self.session.isRunning { self.session.startRunning() }
            }
        }
    }

    func stop() {
        motion.stopGyroUpdates()
        motion.stopDeviceMotionUpdates()
        queue.async { self.session.stopRunning() }
    }

    func select(_ lens: Lens) {
        guard !busy else { return }
        self.lens = lens
        manual = ManualSettings()
        queue.async { self.configure(lens) }
    }

    private func configure(_ lens: Lens) {
        guard let device = lens.device, let newInput = try? AVCaptureDeviceInput(device: device) else {
            publish { self.status = "Lens unavailable" }
            return
        }
        session.beginConfiguration()
        session.sessionPreset = .photo
        if let input { session.removeInput(input) }
        input = nil
        if session.canAddInput(newInput) {
            session.addInput(newInput)
            input = newInput
        }
        if !session.outputs.contains(output), session.canAddOutput(output) {
            session.addOutput(output)
        }
        if !session.outputs.contains(video), session.canAddOutput(video) {
            video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String:
                                    kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            video.alwaysDiscardsLateVideoFrames = true
            video.setSampleBufferDelegate(analyzer, queue: analyzer.queue)
            session.addOutput(video)
        }
        session.commitConfiguration()
        guard input != nil else { return }

        output.maxPhotoQualityPrioritization = .quality
        if let largest = device.activeFormat.supportedMaxPhotoDimensions
            .max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            output.maxPhotoDimensions = largest
        }
        if output.isAppleProRAWSupported { output.isAppleProRAWEnabled = true }

        if (try? device.lockForConfiguration()) != nil {
            device.videoZoomFactor = min(max(lens.crop, device.minAvailableVideoZoomFactor), device.maxAvailableVideoZoomFactor)
            device.unlockForConfiguration()
        }
        rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        if let connection = video.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = device.position == .front
            }
        }
        let sizes = device.activeFormat.supportedMaxPhotoDimensions
            .map { Int(Double($0.width) * Double($0.height) / 1e6) }
        let current = output.maxPhotoDimensions
        let active = Int(Double(current.width) * Double(current.height) / 1e6)
        let format = device.activeFormat
        let limits = DeviceLimits(minISO: format.minISO, maxISO: format.maxISO,
                                  minShutter: CMTimeGetSeconds(format.minExposureDuration),
                                  maxShutter: CMTimeGetSeconds(format.maxExposureDuration))
        publish {
            self.limits = limits
            self.resolutions = Array(Set(sizes)).sorted()
            self.megapixels = active
        }

        var available: [CaptureFormat] = [.heif]
        let raw = output.availableRawPhotoPixelFormatTypes
        if raw.contains(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) { available.append(.proRAW) }
        // Bayer RAW is rejected by iOS at any zoom other than 1.
        if lens.crop == 1, raw.contains(where: AVCapturePhotoOutput.isBayerRAWPixelFormat) { available.append(.bayer) }
        publish {
            self.formats = available
            if !available.contains(self.format) { self.format = .heif }
        }
    }

    func focus(at point: CGPoint) {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) {
                device.focusPointOfInterest = point
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposurePointOfInterest = point
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        }
    }

    func setExposureBias(_ value: Float) {
        queue.async {
            guard let device = self.input?.device, (try? device.lockForConfiguration()) != nil else { return }
            let clamped = min(max(value, device.minExposureTargetBias), device.maxExposureTargetBias)
            device.setExposureTargetBias(clamped, completionHandler: nil)
            device.unlockForConfiguration()
        }
    }

    /// Shutter press, including the self-timer.
    func shutter() {
        guard !busy, countdown == 0 else { return }
        guard timer > 0 else {
            capture()
            return
        }
        countdown = timer
        Task { @MainActor in
            while self.countdown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self.countdown -= 1
            }
            self.capture()
        }
    }

    private func capture() {
        guard !busy else { return }
        busy = true
        let format = self.format
        let engine = manual.exposure ? HDREngine.apple : self.engine
        let manualExposure = manual.exposure
        let useFlash = flash
        let skinOptions = retouch ? skin : nil
        if format == .heif, portrait || (retouch && engine == .apple) {
            captureProcessed(skinOptions, portrait ? portraitSettings : nil,
                             manual: manualExposure, flash: useFlash)
            return
        }
        if format == .heif, engine != .apple {
            captureBurst(engine, look: look, curve: toneMapper,
                         raw: mergeFromRAW && formats.contains(.bayer),
                         gainMap: gainMap && !retouch, skin: skinOptions)
            return
        }
        queue.async {
            guard self.session.isRunning, let settings = self.settings(for: format) else {
                self.publish {
                    self.busy = false
                    self.status = "\(format.rawValue) is not available now"
                }
                return
            }
            self.applyRotation()
            if manualExposure, format == .heif { settings.photoQualityPrioritization = .speed }
            if useFlash, format == .heif, self.output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
            let id = settings.uniqueID
            let processor = PhotoProcessor(
                report: { message in self.publish { self.status = message } },
                finished: {
                    self.queue.async { self.processors[id] = nil }
                    self.publish { self.busy = false }
                }
            )
            self.processors[id] = processor
            self.output.capturePhoto(with: settings, delegate: processor)
        }
    }

    private func captureBurst(_ engine: HDREngine, look: Look, curve: ToneMapper, raw: Bool,
                              gainMap: Bool, skin: SkinSettings?) {
        status = "Hold still…"
        queue.async {
            guard self.session.isRunning, let device = self.input?.device,
                  self.output.maxBracketedCapturePhotoCount > 0,
                  self.output.availablePhotoCodecTypes.contains(.hevc) else {
                self.publish {
                    self.busy = false
                    self.status = "Multi-frame capture is not available on this camera"
                }
                return
            }
            let bayer = self.output.availableRawPhotoPixelFormatTypes
                .first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat)
            if raw, bayer == nil || device.videoZoomFactor != 1 {
                self.publish {
                    self.busy = false
                    self.status = "RAW merge is not available on this lens"
                }
                return
            }
            self.applyRotation()
            let chosen = engine == .auto ? self.route(device) : engine
            var wanted = chosen.exposures.map {
                min(max($0, device.minExposureTargetBias), device.maxExposureTargetBias)
            }
            var night: (duration: CMTime, iso: Float)?
            if chosen == .night, device.isExposureModeSupported(.custom) {
                let plan = self.nightPlan(device)
                night = (plan.duration, plan.iso)
                wanted = Array(repeating: 0, count: plan.count)
            }
            let size = self.output.maxBracketedCapturePhotoCount
            let chunks = stride(from: 0, to: wanted.count, by: size).map {
                Array(wanted[$0..<min($0 + size, wanted.count)])
            }
            let processor = BurstProcessor(chunks: chunks, request: { chunk, delegate in
                self.queue.async {
                    guard self.session.isRunning else {
                        delegate.next()
                        return
                    }
                    let bracket: [AVCaptureBracketedStillImageSettings] = chunk.map { bias -> AVCaptureBracketedStillImageSettings in
                        if let night {
                            return AVCaptureManualExposureBracketedStillImageSettings
                                .manualExposureSettings(exposureDuration: night.duration, iso: night.iso)
                        }
                        return AVCaptureAutoExposureBracketedStillImageSettings
                            .autoExposureSettings(exposureTargetBias: bias)
                    }
                    let settings = AVCapturePhotoBracketSettings(
                        rawPixelFormatType: raw ? (bayer ?? 0) : 0,
                        processedFormat: raw ? nil : [AVVideoCodecKey: AVVideoCodecType.hevc],
                        bracketedSettings: bracket)
                    settings.photoQualityPrioritization = .speed
                    self.output.capturePhoto(with: settings, delegate: delegate)
                }
            }, completed: { frames, exposures in
                self.queue.async { self.burst = nil }
                self.finish(frames: frames, exposures: exposures, requested: wanted.count,
                            engine: chosen, look: look, curve: curve, raw: raw, gainMap: gainMap, skin: skin)
            })
            self.burst = processor
            processor.next()
        }
    }

    /// Merges off the session queue. If the merge fails, the first frame is saved instead.
    private func finish(frames: [Data], exposures: [Float], requested: Int, engine: HDREngine, look: Look,
                        curve: ToneMapper, raw: Bool, gainMap: Bool,
                        skin: SkinSettings?) {
        publish { self.status = "Merging \(frames.count) frames…" }
        mergeQueue.async {
            guard let first = frames.first else {
                self.publish {
                    self.busy = false
                    self.status = "Capture was interrupted"
                }
                return
            }
            var data = first
            var message = "\(engine.rawValue): \(frames.count) of \(requested) frames"
            do {
                data = try self.merger.merge(frames: frames, exposures: exposures,
                                             look: look, shadowLift: engine.shadowLift,
                                             mode: engine.mergeMode, curve: curve, raw: raw,
                                             gainMap: gainMap)
                if let skin {
                    let result = try self.retoucher.render(data, settings: skin)
                    data = result.data
                    message += ". \(result.note)"
                }
            } catch {
                message = "Processing failed, saved the best available: \(error.localizedDescription)"
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            } completionHandler: { saved, error in
                self.publish {
                    self.busy = false
                    self.status = saved ? message : "Save failed: \(error?.localizedDescription ?? "permission denied")"
                }
            }
        }
    }

    /// One full-quality photo, then skin retouch and/or bokeh. The untouched original is saved too.
    private func captureProcessed(_ skin: SkinSettings?, _ portrait: PortraitSettings?,
                                  manual: Bool, flash: Bool) {
        status = "Hold still…"
        queue.async {
            guard self.session.isRunning, let settings = self.settings(for: .heif) else {
                self.publish {
                    self.busy = false
                    self.status = "HEIF capture is not available now"
                }
                return
            }
            self.applyRotation()
            if manual { settings.photoQualityPrioritization = .speed }
            if flash, self.output.supportedFlashModes.contains(.on) { settings.flashMode = .on }
            let processor = BurstProcessor(chunks: [[0]], request: { _, delegate in
                self.output.capturePhoto(with: settings, delegate: delegate)
            }, completed: { frames, _ in
                self.queue.async { self.burst = nil }
                self.finishProcessed(frames.first, skin: skin, portrait: portrait)
            })
            self.burst = processor
            processor.next()
        }
    }

    private func finishProcessed(_ original: Data?, skin: SkinSettings?, portrait: PortraitSettings?) {
        publish { self.status = "Processing…" }
        mergeQueue.async {
            guard let original else {
                self.publish {
                    self.busy = false
                    self.status = "Capture failed"
                }
                return
            }
            var current = original
            var notes: [String] = []
            // Skin first, so that the blur is applied to the retouched image.
            if let skin {
                do {
                    let result = try self.retoucher.render(current, settings: skin)
                    current = result.data
                    notes.append(result.note)
                } catch {
                    notes.append("Skin failed: \(error.localizedDescription)")
                }
            }
            if let portrait {
                do {
                    let result = try self.portraitRenderer.render(current, settings: portrait)
                    current = result.data
                    notes.append(result.note)
                } catch {
                    notes.append("Portrait failed: \(error.localizedDescription)")
                }
            }
            let rendered: Data? = current == original ? nil : current
            let message = notes.joined(separator: ". ")
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: original, options: nil)
                if let rendered {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: rendered, options: nil)
                }
            } completionHandler: { saved, error in
                self.publish {
                    self.busy = false
                    self.status = saved ? message : "Save failed: \(error?.localizedDescription ?? "permission denied")"
                }
            }
        }
    }

    /// Picks from light level and heat only. It does not analyse faces or subject motion.
    private func route(_ device: AVCaptureDevice) -> HDREngine {
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .serious || thermal == .critical { return .rescue }
        let light = CMTimeGetSeconds(device.exposureDuration) * Double(device.iso)
        if light > 8 { return .night }     // for example ISO 800 at 1/100 s and dimmer
        if light < 0.1 { return .bracket } // bright sun, where contrast is usually high
        return .burst
    }

    /// Longer shutter and lower ISO when the gyro says the phone is still.
    private func nightPlan(_ device: AVCaptureDevice) -> (duration: CMTime, iso: Float, count: Int) {
        let rate = motion.gyroData?.rotationRate
        let shake = rate.map { ($0.x * $0.x + $0.y * $0.y + $0.z * $0.z).squareRoot() } ?? 1
        let cap = shake < 0.015 ? 0.33 : (shake < 0.12 ? 0.125 : 0.0625)
        let format = device.activeFormat
        let light = CMTimeGetSeconds(device.exposureDuration) * Double(device.iso)
        var seconds = min(cap, CMTimeGetSeconds(format.maxExposureDuration))
        seconds = max(min(seconds, light / Double(format.minISO)), CMTimeGetSeconds(format.minExposureDuration))
        let iso = min(max(Float(light / seconds), format.minISO), format.maxISO)
        let hot = ProcessInfo.processInfo.thermalState != .nominal
        return (CMTime(seconds: seconds, preferredTimescale: 1_000_000), iso, hot ? 6 : 12)
    }

    private func applyRotation() {
        if let connection = output.connection(with: .video),
           let angle = rotation?.videoRotationAngleForHorizonLevelCapture,
           connection.isVideoRotationAngleSupported(angle) {
            connection.videoRotationAngle = angle
        }
    }

    private func settings(for format: CaptureFormat) -> AVCapturePhotoSettings? {
        let raw = output.availableRawPhotoPixelFormatTypes
        switch format {
        case .heif:
            guard output.availablePhotoCodecTypes.contains(.hevc) else { return nil }
            let settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
            settings.photoQualityPrioritization = .quality
            settings.maxPhotoDimensions = output.maxPhotoDimensions
            return settings
        case .proRAW:
            guard let type = raw.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) else { return nil }
            let settings = AVCapturePhotoSettings(rawPixelFormatType: type)
            settings.maxPhotoDimensions = output.maxPhotoDimensions
            return settings
        case .bayer:
            guard input?.device.videoZoomFactor == 1, let type = raw.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat) else { return nil }
            let settings = AVCapturePhotoSettings(rawPixelFormatType: type)
            settings.photoQualityPrioritization = .speed
            return settings
        }
    }

    private func publish(_ change: @escaping () -> Void) {
        DispatchQueue.main.async(execute: change)
    }
}
