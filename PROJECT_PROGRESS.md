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
- **Phase 5 — Photo Formats (Batch 5.1 — COMPLETED):** Genuine HEIF, JPEG, Bayer RAW (DNG), and Apple ProRAW (DNG) capture with byte-level header + `isRawPhoto` verification and untouched original PhotoKit saving.
- **Phase 6 — Image Processing Engine (Batch 6.1 — COMPLETED):**
  1. Added the `ImageProcessing` framework target to `project.yml` (`Sources/ImageProcessing`, linked into `FinalCam` and `FinalCamTests`, bumped version to `0.3.0`).
  2. Created `ImageEditRecipe.swift` (Sendable, Codable, clamped non-destructive recipe covering exposure, highlights, shadows, contrast, vibrance, warmth/tint, sharpening, noise reduction, film grain, skin smoothing, and texture protection).
  3. Created `ProcessingPreset.swift` with four restrained DSLR-inspired presets (`Natural`, `Crisp`, `Portrait`, `Filmic`) that leave original captures untouched.
  4. Built `CoreImagePipelineEngine.swift` (`ImageProcessingActor` with Metal-backed Display P3 `CIContext` and software fallback, exposure/highlights/shadows, natural WB, contrast/vibrance, noise reduction, texture-protected skin smoothing, restrained unsharp mask, organic soft-light film grain, plus off-main-thread `renderCGImage` and `renderJPEGData`).
  5. Wired non-destructive `activeLookPreset` and `ImageProcessingActor` preview rendering into `CameraViewModel.swift` & `RootShellView.swift` (saving original bytes untouched first), added `ImageProcessingTests.swift`, updated docs, and packaged `FinalCam_Phase6_Batch6_1.zip`.

---

## Current Build & Test Status

- **Phase 3 CI Build (Xcode 27.3):** PASSED on GitHub Actions.
- **Phase 6 Batch 6.1 Local Verification:** PASSED static brace/paren/bracket balance across all Swift files, zero placeholder tokens, and clean MIT / permissive license verification.
- **Phase 6 GitHub Actions Build:** Pending user push to `finalcam-full-gemini`.

---

## Known Errors / Blockers

- None currently open.

---

## Next Queued Phase & Batch (Waiting for User Approval)

- **Phase 7, Batch 7.1 — HDR & Night Photography Foundation (Multi-Frame Burst Capture, Alignment, Ghost Rejection & Exposure Fusion)** (max 5 tasks):
  1. Add `HDRNightPipeline` types (`CaptureBracketPlan`, `BurstFrame`, `HDRFusionMode`, `NightCaptureConfig`) respecting `AVCapturePhotoOutput` mutual-exclusion rules (never combining ProRAW with exposure bracketing) and `ThermalPolicy` frame caps.
  2. Build `MultiFrameAlignmentEngine.swift` (Core Image / Vision translational homography alignment + per-pixel motion/ghost rejection mask using `VNTranslationalImageRegistrationRequest`).
  3. Build `ExposureFusionEngine.swift` (Mertens-inspired well-exposedness/contrast/saturation weight fusion for natural HDR without halos, plus handheld Night temporal frame averaging & highlight protection).
  4. Wire `HDR` / `Night` capture mode toggle (`Off` / `Auto HDR` / `Night`) into `CameraSessionActor`, `CameraViewModel`, and `RootShellView` with bounded memory cleanup and untouched original base-frame preservation.
  5. Add `HDRNightTests.swift` (verifying bracket EV planning, mutual-exclusion safety, synthetic multi-frame fusion output, and thermal frame-cap degradation), update `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, and package `FinalCam_Phase7_Batch7_1.zip`.
