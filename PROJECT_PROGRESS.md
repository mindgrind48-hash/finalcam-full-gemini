# FinalCam — Project Progress

**Last Updated:** 2027-01-01  
**Active Repository:** `https://github.com/mindgrind48-hash/finalcam-full-gemini`  
**Bundle Identifier:** `com.mindgrind.freshcam`  
**CI Runner & Toolchain:** `ubuntu-24.04-arm` + `owngoal-dev/xcodebuild-linux-action-arm64@v1.3.0` (`Xcode 27.3`, `iPhoneOS27.3.sdk`) + `XcodeGen 2.48.0`

---

## Completed Phases & Batches

- **Phase 1 — Research (Batch 1.1):** COMPLETED — iPhone 17 Pro Max hardware specs, public Apple APIs, Core ML model licensing audit (MIT/Apache-2.0 only; `MITNC-1.0` and `CC-BY-NC-4.0` rejected), and PowerShell GitHub guide.
- **Phase 2 — Architecture (Batch 2.1):** COMPLETED — Product specification, modular Swift 6 architecture, Sendable data models, and testing plan.
- **Phase 3 — Basic Camera & CI Foundation (Batches 3.1, 3.2 + Build Fix 1):** COMPLETED & **CI PASSED on GitHub Actions (Xcode 27.3)** — XcodeGen project, Swift 6 strict concurrency (`complete`), permissions gate, live preview, front/rear camera switching, shutter capture, PhotoKit gallery, and unit tests.
- **Phase 4 — Camera Controls (ALL 7 BATCHES COMPLETED):**
  - **Batch 4.1:** Camera Discovery & Lens Switching (`CameraDiscoveryService`, real fixed `lensAperture`, runtime zoom presets, `CameraDiscoveryTests`).
  - **Batch 4.2:** Smooth Zoom & Zoom Ramping (`ZoomController`, `rampZoom`/`cancelZoomRamp`, `MagnifyGesture`, precision slider, `CameraZoomTests`).
  - **Batch 4.3:** Focus, Tap-to-Focus & Manual Focus (`FocusController`, tap-to-focus & AF/AE lock, `setFocusModeLocked(lensPosition:)`, animated reticle, `CameraFocusTests`).
  - **Batch 4.4:** Exposure, ISO, Shutter Speed & White Balance (`ExposureController`, custom exposure & locked WB with safe RGB gain clamping, telemetry pill, `EV` Pro drawer, `CameraExposureTests`).
  - **Batch 4.5:** Flash, Timer, Aspect Ratio, Orientation & Grid (`CaptureOptions`, hardware-gated flash, cancellable countdown timer, `4:3`/`16:9`/`1:1` guides, `3×3`/`Phi` grid overlays, `CameraCaptureOptionsTests`).
  - **Batch 4.6:** Front-Camera Capabilities (`FrontCameraCapabilities`, runtime megapixel reporting, Center Stage `.cooperative` toggle, front photo mirroring toggle, `CameraFrontCapabilitiesTests`).
  - **Batch 4.7:** Video Recording (`VideoConfiguration.swift`, `VideoRecordingDelegate.swift`, runtime resolution/FPS/codec discovery, `AVCaptureMovieFileOutput` + gated audio input, PhotoKit video saving with temp-file cleanup, Photo/Video mode switcher, recording timer badge, and `CameraVideoTests`).

---

## Current Build & Test Status

- **Phase 3 CI Build (Xcode 27.3):** PASSED on GitHub Actions.
- **Phase 4 Complete Local Verification:** PASSED static brace/paren/bracket balance across all 34 Swift files, zero placeholder tokens, and clean MIT / permissive license verification.
- **Phase 4 Complete GitHub Actions Build:** Pending user push to `finalcam-full-gemini`.

---

## Known Errors / Blockers

- None currently open.

---

## Next Queued Phase & Batch (Waiting for User Approval)

- **Phase 5, Batch 5.1 — Photo Formats: HEIF, JPEG, Bayer RAW (DNG) & Genuine Apple ProRAW (DNG)** (max 5 tasks):
  1. Create `PhotoFormatOption.swift` (`PhotoFormatOption`: `.heif`, `.jpeg`, `.bayerRAW`, `.appleProRAW`, `PhotoFormatCapabilities`, and `PhotoFormatMetadataVerifier` that inspects actual captured bytes/UTType/DNG header so an ordinary processed photo is never mislabeled as RAW or ProRAW).
  2. Query runtime `availablePhotoCodecTypes`, `availableRawPhotoPixelFormatTypes`, `isAppleProRAWSupported`, and `isAppleProRAWEnabled` in `CameraSessionActor` + `CameraDiscoveryService`.
  3. Update `CameraSessionActor.capturePhoto` and `PhotoCaptureDelegate` to support HEIF, JPEG, Bayer RAW DNG (`rawPhotoPixelFormatType`), and genuine Apple ProRAW DNG (`isAppleProRAWPixelFormat`) with verified file extension and metadata.
  4. Wire format selector pill (showing only runtime-supported formats, with clear labels) into `CameraViewModel.swift` and `RootShellView.swift`, and preserve raw DNG resources untouched in `PhotoLibraryService.swift`.
  5. Add `PhotoFormatTests.swift`, update `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, and package `FinalCam_Phase5_Batch5_1.zip`.
