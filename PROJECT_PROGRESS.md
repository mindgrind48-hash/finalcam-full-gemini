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
- **Phase 4 — Camera Controls (Batches 4.1–4.7 + ExposureController Type Fix):** COMPLETED — Fixed `Swift.max(low, Double(maxISO))` in `ExposureController.swift:66,75` (root cause of CI Run #5 and Run #6).
- **Phase 5 — Photo Formats (Batch 5.1):** COMPLETED — Genuine HEIF, JPEG, Bayer RAW (DNG), and Apple ProRAW (DNG) capture with byte-level header + `isRawPhoto` verification.
- **Phase 6 — Image Processing Engine (Batch 6.1):** COMPLETED — `ImageProcessing` framework (`ImageEditRecipe`, `ProcessingPreset`, Metal-backed Display P3 `ImageProcessingActor`, non-destructive Look preset wiring).
- **Phase 7 — HDR & Night Photography (Batch 7.1):** COMPLETED — `HDRNightModels`, `MultiFrameAlignmentEngine` (Vision translational registration + motion ghost rejection), `ExposureFusionEngine` (`HDRNightFusionActor`), and `Std`/`HDR`/`Night` viewfinder wiring with RAW/ProRAW mutual exclusion.
- **Phase 8 — Portrait Photography (Batch 8.1 — COMPLETED):**
  1. Added `Sources/ImageProcessing/PortraitModels.swift` (`PortraitDepthSource`, `PortraitRenderConfig` with `Sim ƒ/1.4...Sim ƒ/16.0` honest simulated aperture labeling and optical-inspired quadratic blur curve, and `PortraitRenderOutput` with real measured ms latency).
  2. Built `Sources/ImageProcessing/VisionPortraitMattingEngine.swift` using Apple Vision (`VNGeneratePersonSegmentationRequest`, `.accurate`) with hair-edge feathering to prevent cutout halos.
  3. Built `Sources/ImageProcessing/PortraitBokehRenderer.swift` (`PortraitBokehActor`, Metal-backed Display P3 `CIContext`) with disc bokeh, subtle specular highlight bloom preservation, and mask compositing that leaves original captures untouched.
  4. Wired Portrait toggle and explicitly labeled **"Simulated aperture (software bokeh — physical lens aperture is fixed)"** slider drawer into `CameraViewModel.swift` and `RootShellView.swift`.
  5. Added `Tests/FinalCamTests/PortraitPhotographyTests.swift`, updated `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, bumped version to `0.5.0`, and packaged `FinalCam_Phase8_Batch8_1.zip`.

---

## Current Build & Test Status

- **Phase 3 CI Build (Xcode 27.3):** PASSED on GitHub Actions.
- **Phase 4 Batch 4.5 / 4.7 CI Builds (Runs #5 & #6):** Both failed on the same `ExposureController.swift:66,75` `Swift.max(low, maxISO)` error — **already FIXED** in Phase 7 Batch 7.1 and carried forward here.
- **Phase 8 Batch 8.1 Local Verification:** PASSED static delimiter balance across all Swift files, zero placeholder tokens, and clean MIT / permissive license verification.
- **Phase 8 GitHub Actions Build:** Pending user push to `finalcam-full-gemini`.

---

## Known Errors / Blockers

- None currently open.

---

## Next Queued Phase & Batch (Waiting for User Approval)

- **Phase 9, Batch 9.1 — Model Lab Foundation (Permissive Registry, License Viewer, SHA-256 Download Verifier & Sequential Core ML Runner)** (max 5 tasks):
  1. Add `ModelLab` framework target to `project.yml` and create `ModelManifest.swift` listing ONLY audited permissive models (`apple/coreml-depth-anything-v2-small` Apache-2.0, `BiRefNet` MIT, `MODNet` Apache-2.0, `U-2-Net` Apache-2.0, `face-parsing` MIT, `NAFNet` MIT) plus Apple Native & Apple Vision tiers — strictly rejecting `MITNC-1.0`, `CC-BY-NC-4.0`, and research-only licenses at runtime via `ModelLicenseGuard`.
  2. Build `ModelDownloadManager.swift` (actor managing on-demand download state, `CryptoKit.SHA256` integrity verification, local storage cleanup/deletion, and keeping the initial IPA lean).
  3. Build `SequentialModelRunner.swift` (actor enforcing single-model-at-a-time Core ML execution, `ProcessInfo.thermalState` guard, immediate post-run memory release, and real measured latency/memory delta telemetry — zero fabricated benchmarks).
  4. Build `ModelLabView.swift` (accessible from the viewfinder top bar) displaying model tiers, license badges, install/delete controls, and Auto Best selector.
  5. Add `ModelLabTests.swift` (verifying permissive-only license enforcement, SHA-256 verification, and sequential runner state), update `PROJECT_PLAN.md` & `PROJECT_PROGRESS.md`, and package `FinalCam_Phase9_Batch9_1.zip`.
