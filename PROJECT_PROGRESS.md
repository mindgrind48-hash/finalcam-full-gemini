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
- **Phase 4 — Camera Controls (ALL 7 BATCHES COMPLETED):** Discovery & lens switching (4.1), smooth zoom & ramping (4.2), focus & manual lens position (4.3), exposure/ISO/shutter/WB (4.4), flash/timer/aspect/orientation/grid (4.5), front-camera Center Stage & mirroring (4.6), and video recording with dynamic 1080p/4K, FPS & codecs (4.7).
- **Phase 5 — Photo Formats (Batch 5.1 — COMPLETED):**
  1. Created `PhotoFormatOption.swift` (`HEIF`, `JPEG`, `RAW`, `ProRAW`), `PhotoFormatCapabilities`, and `PhotoFormatMetadataVerifier` (inspects actual JPEG/HEIF/TIFF-DNG magic bytes plus `AVCapturePhoto.isRawPhoto` so ordinary processed photos are never mislabeled as RAW or ProRAW).
  2. Enabled runtime `isAppleProRAWEnabled` where supported and dynamically discovered `availablePhotoCodecTypes` and `availableRawPhotoPixelFormatTypes` (`AVCapturePhotoOutput.isAppleProRAWPixelFormat`) in `CameraDiscoveryService` + `CameraSessionActor`.
  3. Implemented genuine HEIF, JPEG, Bayer RAW DNG, and Apple ProRAW DNG capture settings in `CameraSessionActor.capturePhoto` and byte-level format verification in `PhotoCaptureDelegate`.
  4. Preserved original DNG/HEIF/JPEG bytes untouched in `PhotoLibraryService.swift` and added the runtime-filtered Format selector pill (`HEIF`/`JPEG`/`RAW`/`ProRAW`) in `CameraViewModel.swift` and `RootShellView.swift`.
  5. Added `PhotoFormatTests.swift` (including anti-spoofing tests), updated `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, and packaged `FinalCam_Phase5_PhotoFormats.zip`.

---

## Current Build & Test Status

- **Phase 3 CI Build (Xcode 27.3):** PASSED on GitHub Actions.
- **Phase 5 Local Verification:** PASSED static brace/paren/bracket balance across all 36 Swift files, zero placeholder tokens, and clean MIT / permissive license verification.
- **Phase 5 GitHub Actions Build:** Pending user push to `finalcam-full-gemini`.

---

## Known Errors / Blockers

- None currently open.

---

## Next Queued Phase & Batch (Waiting for User Approval)

- **Phase 6, Batch 6.1 — Image Processing Foundation (`ImageProcessing` Module: Natural Color, Tone, Sharpening, NR, Film Grain & Texture Protection)** (max 5 tasks):
  1. Add the `ImageProcessing` framework target to `project.yml` and create `ImageEditRecipe.swift` (non-destructive, Codable, Sendable adjustment parameters: exposure, highlights, shadows, contrast, vibrance, warmth/tint, sharpening, noise reduction, film grain, skin smoothing with texture-protection strength).
  2. Build `CoreImagePipelineEngine.swift` (GPU-backed `CIContext` using Metal device with Display P3 working space, non-destructive filter graph for exposure/tone/highlights/shadows, natural color balance, unsharp mask, luminance noise reduction, subtle film grain, and frequency-separation skin smoothing that preserves high-frequency pores/hair texture).
  3. Build `ProcessingPreset.swift` with natural DSLR-like look presets (`Natural`, `Crisp Detail`, `Soft Portrait`, `Filmic Neutral`) that modify only `ImageEditRecipe` without mutating original captures.
  4. Wire non-destructive recipe preview rendering into `CameraViewModel` / `ImageProcessingService` actor (off the main thread, respecting `ThermalPolicy`).
  5. Add `ImageProcessingTests.swift` (verifying recipe clamping, identity pass-through, non-empty `CIImage`/`CGImage` rendering, and preset determinism), update `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, and package `FinalCam_Phase6_Batch6_1.zip`.
