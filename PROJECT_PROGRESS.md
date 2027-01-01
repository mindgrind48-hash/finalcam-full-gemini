# FinalCam — Project Progress

**Last Updated:** 2027-01-01  
**Active Repository:** `https://github.com/mindgrind48-hash/finalcam-full-gemini`  
**Bundle Identifier:** `com.mindgrind.freshcam`  
**CI Runner & Toolchain:** `ubuntu-24.04-arm` + `owngoal-dev/xcodebuild-linux-action-arm64@v1.3.0` (`Xcode 27.3`, `iPhoneOS27.3.sdk`) + `XcodeGen 2.48.0`

---

## Completed Phases & Batches

- **Phase 1 — Research (Batch 1.1):** COMPLETED — iPhone 17 Pro Max hardware specs, public Apple APIs, Core ML model licensing audit (MIT/Apache-2.0 only; `MITNC-1.0` and `CC-BY-NC-4.0` rejected), and PowerShell GitHub guide.
- **Phase 2 — Architecture (Batch 2.1):** COMPLETED — Product specification, modular Swift 6 architecture, Sendable data models, and testing plan.
- **Phase 3 — Basic Camera & CI Foundation (Batches 3.1, 3.2 + Build Fix 1):** COMPLETED & **CI PASSED on GitHub Actions (Xcode 27.3)**.
- **Phase 4 — Camera Controls (Batches 4.1–4.7 + ExposureController Type Fix):** COMPLETED — Discovery & lens switching, zoom & ramping, focus & manual focus, exposure/ISO/shutter/WB (fixed `Swift.max` Float/Double type mismatch at `ExposureController.swift:66,75` reported in CI Run #5), flash/timer/aspect/grid, front-camera Center Stage & mirroring, and video recording.
- **Phase 5 — Photo Formats (Batch 5.1):** COMPLETED — Genuine HEIF, JPEG, Bayer RAW (DNG), and Apple ProRAW (DNG) capture with byte-level header + `isRawPhoto` verification.
- **Phase 6 — Image Processing Engine (Batch 6.1):** COMPLETED — `ImageProcessing` framework (`ImageEditRecipe`, `ProcessingPreset`, Metal-backed Display P3 `ImageProcessingActor`, non-destructive Look preset wiring, and `ImageProcessingTests`).
- **Phase 7 — HDR & Night Photography (Batch 7.1 — COMPLETED):**
  1. Fixed the Xcode 27.3 compiler error in `Sources/CameraEngine/ExposureController.swift` (lines 66 & 75: `Swift.max(low, Double(maxISO))`) from CI Run #5 (`FinalCam_Batch_4.5_Build_Error_Log.txt`).
  2. Added `Sources/ImageProcessing/HDRNightModels.swift` (`ComputationalCaptureMode`, `CaptureBracketPlan` enforcing RAW/ProRAW mutual exclusion and `ProcessInfo.ThermalState` frame throttling, and `MultiFrameFusionOutput` with real measured latency).
  3. Built `Sources/ImageProcessing/MultiFrameAlignmentEngine.swift` using Apple Vision (`VNTranslationalImageRegistrationRequest`) + translational shift threshold ghost rejection.
  4. Built `Sources/ImageProcessing/ExposureFusionEngine.swift` (`HDRNightFusionActor` with Metal-backed Display P3 `CIContext`, multi-exposure HDR highlight/shadow fusion, and handheld Night temporal frame averaging with running-mean weights).
  5. Wired `Std`/`HDR`/`Night` mode into `CameraViewModel.swift` and `RootShellView.swift` (auto-disabled when RAW/ProRAW is active; fused output honestly labeled `.jpeg`), added `Tests/FinalCamTests/HDRNightTests.swift`, updated docs, and packaged `FinalCam_Phase7_Batch7_1.zip`.

---

## Current Build & Test Status

- **Phase 3 CI Build (Xcode 27.3):** PASSED on GitHub Actions.
- **Phase 4 Batch 4.5 CI Build (Run #5):** FAILED at `ExposureController.swift:66,75` (`Swift.max(low, maxISO)` Float/Double mismatch) — **FIXED in this batch** and audited across all 44 Swift files.
- **Phase 7 Batch 7.1 Local Verification:** PASSED static brace/paren/bracket balance across all Swift files, zero `Float`/`Double` `Swift.max`/`min` mismatches, zero placeholder tokens, and clean MIT / permissive license verification.
- **Phase 7 GitHub Actions Build:** Pending user push to `finalcam-full-gemini`.

---

## Known Errors / Blockers

- None currently open.

---

## Next Queued Phase & Batch (Waiting for User Approval)

- **Phase 8, Batch 8.1 — Portrait Photography Foundation (Depth, Apple Vision Person/Hair Matting & Honest Simulated Aperture Bokeh)** (max 5 tasks):
  1. Add `PortraitModels.swift` (`PortraitRenderConfig` with explicitly labeled `simulatedApertureFNumber` in `f/1.4...f/16.0`, `PortraitDepthSource` `.appleVisionFallback`/`.hardwareDepth`/`.optionalAIModel`, and `PortraitRenderOutput` with real measured ms latency).
  2. Build `VisionPortraitMattingEngine.swift` using Apple Vision (`VNGeneratePersonSegmentationRequest`) to generate a crisp foreground person/hair matte off the main thread without haloing.
  3. Build `PortraitBokehRenderer.swift` (`PortraitBokehActor`, Metal-backed Display P3 `CIContext`) combining hair-edge-protected matte compositing with physically inspired disc bokeh (`CIFilter.discBlur` / `CIFilter.maskedVariableBlur`) and specular highlight preservation.
  4. Wire Portrait mode toggle & explicitly labeled **"Simulated ƒ/2.8"** aperture slider into `CameraViewModel.swift` and `RootShellView.swift` (keeping original untouched captures preserved).
  5. Add `PortraitPhotographyTests.swift`, update `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, and package `FinalCam_Phase8_Batch8_1.zip`.
