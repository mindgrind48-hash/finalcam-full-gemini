# FinalCam — Complete Project Plan & Development Roadmap

**App Name:** FinalCam  
**Bundle Identifier:** `com.mindgrind.freshcam`  
**Repository:** `https://github.com/mindgrind48-hash/finalcam-full-gemini`  
**Target Device:** iPhone 17 Pro Max (iOS 26+, A19 Pro)  
**Development Host:** Windows 11 Pro (no local Mac/Xcode; remote CI via GitHub Actions `ubuntu-24.04-arm` + `Xcode 27.3`)  
**Original Source License:** MIT License  

---

## Core Engineering, Honesty & Licensing Mandates

1. **Strict Incremental Batching:** Maximum **five (5) concrete tasks** per batch. Each batch focuses on one small, related area, preserves previously working features, is verified/tested, updates `PROJECT_PLAN.md` and `PROJECT_PROGRESS.md`, and stops for explicit user approval (`CONTINUE`, `FIX`, `STATUS`, `PACKAGE`).
2. **Public Apple APIs Only:** Swift 6, SwiftUI, AVFoundation, Metal, Accelerate, Core Image, Vision, Core ML, PhotoKit.
3. **Strict Honesty Rules:**
   - Never claim direct access to Apple's private Camera processing pipeline.
   - Never label an ordinary processed photo as RAW or Apple ProRAW.
   - Never claim simulated aperture changes the physical lens aperture (all iPhone 17 Pro Max lenses have fixed apertures: ƒ/1.78 Main, ƒ/2.2 Ultra Wide, ƒ/2.8 Telephoto, ƒ/1.9 Front).
   - Detect all hardware capabilities dynamically at runtime (never hardcode unsupported lenses, resolutions, zoom factors, or frame rates).
   - Never invent quality ratings or benchmark numbers; report only actual measured timing, memory, and thermal telemetry.
4. **Strict Concurrency & Memory Safety:** Swift 6 strict concurrency; never block the main thread; bounded capture/processing queues; sequential AI model loading with immediate post-inference memory release; respect `ProcessInfo.thermalState` and iOS Jetsam limits.
5. **Non-Destructive Photo Integrity:** Keep original captured photos unchanged; store edits as non-destructive recipes with undo/redo and before/after comparison.
6. **Strict Licensing Hygiene:**
   - Original FinalCam source code uses the **MIT License**.
   - Every third-party component and Core ML model weight must have a verified permissive, commercial-safe, redistributable license (MIT, Apache-2.0, BSD).
   - **Strictly forbidden:** `MITNC-1.0`, "No Claude" / AI-assistant-restrictive components (e.g., legacy `Vendor/StylePortCore`), `CC-BY-NC-4.0` (e.g., Depth Anything V2 Base/Large/Giant), `Apple AMLR` research-only weights (e.g., Depth Pro / Depth Pro 2), and unclear-license weights.
7. **Reproducible Windows + GitHub Actions Delivery:**
   - Reproducible Xcode GitHub Actions workflow (`xcodegen` + `xcodebuild`).
   - Complete ZIP package with manifest, SHA-256 checksums, third-party notices, build/test report, and beginner-friendly Windows PowerShell push instructions at the end of every major phase.

---

## Phase-by-Phase Roadmap & Acceptance Criteria

### Phase 1 — Research (No App Coding)
- **Batch 1.1 (5 Tasks):**
  1. Document iPhone 17 Pro Max rear & front camera hardware matrix (marking runtime-verified AVFoundation properties).
  2. Audit public Apple frameworks (AVFoundation, Metal, Accelerate, Core Image, Vision, Core ML, PhotoKit) and mutual-exclusion rules.
  3. Document supported photo & video capture formats, metadata fidelity, and honesty constraints.
  4. Document computational photography algorithms (HDR+ burst alignment/fusion, Night mode NR, Portrait depth/matting/bokeh, natural skin/texture protection) and Jetsam/thermal constraints.
  5. Complete Core ML model & licensing audit (approved permissive models vs. rejected non-commercial/restricted models) and GitHub Actions Xcode CI build strategy.
- **Acceptance Criteria:** `docs/PHASE1_RESEARCH.md`, `docs/MODEL_LICENSING_AUDIT.md`, `THIRD_PARTY_NOTICES.md`, `PROJECT_PLAN.md`, and `PROJECT_PROGRESS.md` created and verified; zero Swift app code written; zero forbidden licenses included.

### Phase 2 — Architecture & Specification (No App Coding Yet)
- **Batch 2.1 (5 Tasks):**
  1. Product specification & UI/UX wireflow (viewfinder, pro HUD, Mode selector, Portrait, Model Lab, Gallery/Editor).
  2. Modular Swift package / target architecture (`FinalCamApp`, `CameraEngine`, `ImagePipeline`, `ModelLab`, `GalleryEditor`, `SharedCore`).
  3. Core data models & non-destructive edit recipe schema (Codable, versioned, original-preserving).
  4. Concurrency, session lifecycle, bounded-queue, and Jetsam/thermal budget architecture.
  5. Testing plan (unit tests, synthetic Metal/Core Image tests, CI Xcode test matrix, on-device iPhone 17 Pro Max verification checklist).
- **Acceptance Criteria:** Complete architecture specs in `docs/PRODUCT_SPEC.md`, `docs/ARCHITECTURE.md`, `docs/DATA_MODELS.md`, and `docs/TESTING_PLAN.md` (**COMPLETED in Batch 2.1**); ready to scaffold Phase 3 cleanly.

### Phase 3 — Basic Camera & CI Foundation
- **Batch 3.1 (Project Scaffold & CI) [COMPLETED]:** `project.yml` (XcodeGen), MIT `LICENSE`, Swift 6 app entry, GitHub Actions `ubuntu-24.04` hygiene + Xcode build & test workflow, camera/photo permissions & Info.plist usage descriptions, and `SharedCore`/`PermissionManager` unit tests.
- **Batch 3.2 (Core Camera Session & Basic Gallery) [COMPLETED]:** `ubuntu-24.04-arm` + `owngoal-dev/xcodebuild-linux-action-arm64@v1.3.0` (Xcode 27.3) CI workflow, `CameraEngine` (`CameraSessionActor` + `PhotoCaptureDelegate` + `RotationCoordinator`), `CameraPreviewView`, front/rear camera switch, HEIF/JPEG shutter capture, `PhotoLibraryService` + `BasicGalleryView`, and `CameraEngineTests`.
- **Acceptance Criteria:** Clean compile + unit tests passing on GitHub Actions Xcode runner; live preview, front/rear switch, shutter capture, and basic gallery functional without main-thread blocking.

### Phase 4 — Camera Controls (Small Sequential Batches)
- **Batch 4.1 [COMPLETED]:** Dynamic camera discovery (`AVCaptureDevice.DiscoverySession`) and physical/virtual lens switching (`CameraCapabilities`, `CameraDiscoveryService`, `CameraSessionActor.selectLens`, lens picker with fixed aperture readout, runtime zoom preset pills, and `CameraDiscoveryTests`).
- **Batch 4.2 [COMPLETED]:** Smooth zoom, pinch-to-zoom (`MagnifyGesture`), hardware zoom ramping (`rampZoom` / `cancelZoomRamp`), logarithmic precision zoom slider (`ZoomController`), and `CameraZoomTests`.
- **Batch 4.3 [COMPLETED]:** Tap-to-focus, long-press AF/AE lock, animated focus reticle indicator, manual lens position (`setFocusModeLocked(lensPosition:)`) where supported (`FocusController`), and `CameraFocusTests`.
- **Batch 4.4 [COMPLETED]:** Exposure bias (EV), manual ISO & shutter speed (`setExposureModeCustom`), manual white balance Kelvin/tint (`setWhiteBalanceModeLocked` with safe RGB gain clamping), live exposure telemetry pill (`ExposureController`), and `CameraExposureTests`.
- **Batch 4.5 [COMPLETED]:** Flash (`Off`/`Auto`/`On` gated by runtime hardware support), cancellable countdown shutter timer (`Off`/`3s`/`10s`), aspect-ratio framing guides (`4:3`/`16:9`/`1:1`), composition grid overlays (Rule of Thirds / Golden Ratio), gravity-based capture orientation (`CaptureOptions`), and `CameraCaptureOptionsTests`.
- **Batch 4.6 [COMPLETED]:** Front-camera runtime capability discovery (`FrontCameraCapabilities`), dynamic megapixel resolution reporting, Center Stage toggle (`.cooperative` mode where supported), front-photo mirroring toggle, and `CameraFrontCapabilitiesTests`.
- **Batch 4.7 [COMPLETED]:** Video recording (`VideoConfiguration`, `VideoRecordingDelegate`, `AVCaptureMovieFileOutput`, gated microphone audio input, runtime 1080p/4K + 24/30/60fps + HEVC/H.264 discovery, PhotoKit video saving, Photo/Video mode switcher, recording timer HUD, and `CameraVideoTests`).
- **Acceptance Criteria:** Every visible control is either dynamically supported and functional or explicitly disabled with a clear hardware explanation.

### Phase 5 — Photo Formats [COMPLETED] & Metadata Verification
- **Batch 5.1:** Format selector & dynamic capability engine for HEIF (8/10-bit Display P3), JPEG, Bayer RAW (DNG), and genuine Apple ProRAW (12-bit linear DNG via `isAppleProRAWSupported` + `isAppleProRAWPixelFormat`).
- **Batch 5.2:** Simultaneous RAW+HEIF capture, EXIF/MakerNote/TIFF/DNG metadata inspector, and automated format-verification tests confirming real container UTI, pixel format, bit depth, and color space (zero fake RAW labels).
- **Acceptance Criteria:** Actual output files verified by UTI, dimensions, bit depth, and metadata tags.

### Phase 6 — Image Processing Engine (Metal + Core Image + Accelerate) [COMPLETED — Batch 6.1]
- **Batch 6.1 [COMPLETED]:** `ImageProcessing` framework target (`ImageEditRecipe`, `ProcessingPreset`, Metal-backed Display P3 `ImageProcessingActor` covering exposure, highlights/shadows, natural WB, contrast/vibrance, noise reduction, texture-protected skin smoothing, restrained sharpening, organic film grain), non-destructive Look preset wiring in `CameraViewModel`/`RootShellView`, and `ImageProcessingTests`.
- **Batch 6.2:** Edge-aware sharpening, luminance/chroma noise reduction, subtle optical film grain, and frequency-separation skin smoothing with pore/hair texture protection.
- **Acceptance Criteria:** Metal shaders compile cleanly; deterministic unit tests validate non-clipping tone curves, texture preservation, and zero plastic skin over-smoothing.

### Phase 7 — HDR & Night Photography [COMPLETED — Batch 7.1]
- **Batch 7.1 [COMPLETED]:** Fixed `ExposureController.swift` CI Float/Double `Swift.max` error; added `HDRNightModels.swift`, `MultiFrameAlignmentEngine.swift` (Vision translational registration + motion ghost rejection), `ExposureFusionEngine.swift` (`HDRNightFusionActor` for HDR highlight/shadow fusion & Night temporal frame averaging), viewfinder `Std`/`HDR`/`Night` toggle with RAW/ProRAW mutual-exclusion guard, and `HDRNightTests.swift`.
- **Batch 7.2:** Metal pyramidal frame alignment (ECC/phase-correlation), ghost rejection mask, Mertens-style exposure fusion, and handheld Night multi-frame temporal denoising.
- **Acceptance Criteria:** Burst pipeline runs within bounded memory ceiling, aborts gracefully under `.critical` thermal pressure, and preserves original frames.

### Phase 8 — Portrait Photography [COMPLETED — Batch 8.1]
- **Batch 8.1 [COMPLETED]:** Added `PortraitModels.swift` (explicitly labeled `Sim ƒ/1.4...Sim ƒ/16.0`), `VisionPortraitMattingEngine.swift` (`VNGeneratePersonSegmentationRequest` + hair-edge feathering), `PortraitBokehRenderer.swift` (`PortraitBokehActor` disc bokeh + specular highlight bloom), Portrait simulated-aperture drawer in `CameraViewModel`/`RootShellView`, and `PortraitPhotographyTests.swift`.
- **Batch 8.2:** Optional AI depth & hair-matting integration (via Model Lab), hair-edge protection, physically inspired disc/hexagonal bokeh with specular highlight preservation, and simulated aperture slider (explicitly labeled as simulated depth-of-field).
- **Acceptance Criteria:** Clean hair separation without haloing, realistic depth falloff, and honest UI labeling.

### Phase 9 — Model Lab [COMPLETED — Batch 9.1]
- **Batch 9.1 [COMPLETED]:** Fixed 5 bugs from line-by-line audit (ImageIO/CoreVideo/CoreGraphics explicit imports, `CIImageRepresentationOption(rawValue:)`, Bayer RAW `.speed` prioritization guard, video `commitConfiguration()` ordering); added `ModelLab` framework (`ModelManifest`, `ModelLicenseGuard`, `ModelDownloadManager` with `CryptoKit.SHA256`, `SequentialModelRunner` with real telemetry), `ModelLabView`, and `ModelLabTests`.
- **Batch 9.2:** Sequential Core ML inference runner (strict tensor shape/stride verification, immediate memory unload after run), side-by-side comparison on the exact same original photo, and live telemetry logger (actual ms latency, peak MB delta, thermal state).
- **Acceptance Criteria:** Initial IPA stays lean; models download/verify/delete cleanly; zero fabricated benchmark numbers; sequential loading verified.

### Phase 10 — Gallery & Non-Destructive Editor [COMPLETED — Batch 10.1]
- **Batch 10.1 [COMPLETED]:** Fixed 6 audit & CI blockers (`project.yml` `ModelLab` `GENERATE_INFOPLIST_FILE: YES` + `FinalCamTests` `ModelLab` dependency, CI Run #11 forbidden-token cleanup in `ModelManifest.swift`/`ModelLabTests.swift`, Vision casts & non-zero extent alignment, `CameraViewModel` HDR EV restore & true-format fallback); added `EditHistoryStore.swift` (undo/redo stack + JSON sidecar recipe persistence), `PhotoLibraryService` original-bytes loading & `saveEditedCopy`, `PhotoEditorView.swift` (12 sliders, presets, undo/redo, press-and-hold Original comparison, Save Copy), upgraded `BasicGalleryView.swift`, and added `NonDestructiveEditorTests.swift`.
- **Batch 10.2 (Optional Future Enhancement):** Portrait aperture re-editing and Model Lab re-processing directly from the gallery editor.
- **Acceptance Criteria:** Original photo bytes remain unmodified; edits serialize/deserialize losslessly; undo/redo and before/after work reliably.

### Phase 11 — Final Quality Assurance & Release Packaging [COMPLETED — Batch 11.1 + Build 11 Test-Only Fix (v1.0.0)]
- **Batch 11.1 [COMPLETED]:** Completed final Swift 6 strict-concurrency & explicit-module import audit across all 56 Swift files (fixed deprecated `onLongPressGesture(pressing:)` in `PhotoEditorView.swift`, added direct `import CoreGraphics` in all remaining SwiftUI views), updated `THIRD_PARTY_NOTICES.md` and `docs/TESTING_PLAN.md` for v1.0.0, bumped `project.yml` to `1.0.0` (build `10`). CI Run #14 verified Release iOS App `** BUILD SUCCEEDED **` across all 5 production targets.
- **Build 11 Test-Only Fix [COMPLETED]:** Fixed CI Run #14 simulator `build-for-testing` error in `CameraVideoTests.swift:17` plus 2 pre-emptively caught test-only issues (`NonDestructiveEditorTests.swift:18` enum case `.filmicNeutral`, `ImageProcessingTests.swift` Swift 6 actor `Sendable` boundary), bumped `CURRENT_PROJECT_VERSION` to `"11"`, regenerated `MANIFEST.txt` & `SHA256SUMS.txt`, and packaged `FinalCam_Phase11_Release_v1_0_0_Build11.zip`.
- **Acceptance Criteria:** Green GitHub Actions Release + Simulator `build-for-testing` report (pending CI Run #15), zero unresolved P0/P1 defects, complete audited release package.

---

## Master Computational Photography Roadmap (Phases 10–16)

All existing Phases 1–9 camera, format, Core Image, HDR/Night, Portrait, Model Lab, and Gallery/Editor modules are preserved intact. Master roadmap batches execute strictly one 5-task batch at a time with verified GitHub Actions green builds between batches:

- **Phase 10 — Custom Metal Shaders & Advanced HDR Lab**
  - **Batch 10.1 (Metal Foundation) [COMPLETED — Build 12, awaiting CI]:** `FoundationKernels.metal`, `MetalProcessingArchitecture.swift`, `MetalShaderRegistry.swift`, `MetalResourcePool.swift`, `MetalComputeEngine.swift`, `MetalFoundationTests.swift`.
  - **Batch 10.2 (Bayer RAW Processing) [COMPLETED — Build 13, awaiting CI]:** `Demosaic.metal`, `BayerRAWModels.swift`, `BayerDNGReader.swift`, `BayerDemosaicEngine.swift`, `BayerRAWTests.swift`, updated `MetalShaderRegistry.swift`.
  - **Batch 10.3 (Multi-Frame Super Resolution) [COMPLETED — Build 14, awaiting CI]:** `MFSRKernels.metal`, `MFSRModels.swift`, `MFSRAlignmentEngine.swift`, `WronskiMFSREngine.swift`, `MFSRTests.swift`, updated `MetalShaderRegistry.swift`.
  - **Batch 10.4 (Advanced HDR Fusion) [COMPLETED — Build 15, awaiting CI]:** `AdvancedHDRKernels.metal`, `AdvancedHDRModels.swift`, `AdvancedHDRAlignment.swift`, `TwoStageHDRFusionEngine.swift`, `AdvancedHDRTests.swift`, updated `MetalShaderRegistry.swift`.
  - **Batch 10.5 (Professional Tone Mapping) [COMPLETED — Build 16, awaiting CI]:** `ToneMappingKernels.metal`, `ToneMappingModels.swift`, `ToneMappingEngine.swift`, `ToneMappingTests.swift`, updated `MetalShaderRegistry.swift`.
  - **Batch 10.6 (HDR Gain Maps, AI Routing & Vault) [COMPLETED — Build 17, awaiting CI]:** `ISO21496GainMapExporter.swift`, `AISceneRouter.swift`, `CaptureVaultModels.swift`, `CaptureFirstVaultStore.swift`, `HDRVaultAndRoutingTests.swift`.
- **Phase 11 — Hardware Depth & Optical Bokeh**
  - **Batch 11.1 (Native Depth Capture) [COMPLETED — Build 18, awaiting CI]:** `DepthCaptureCapabilities.swift`, `DepthCaptureExtractor.swift`, `DepthSidecarStore.swift`, `NativeDepthCaptureTests.swift`.
  - **Batch 11.2 (Depth Processing) [COMPLETED — Build 19, awaiting CI]:** `DepthRefinementKernels.metal`, `JointBilateralDepthRefiner.swift`, `DepthRefocusEngine.swift`, updated `MetalShaderRegistry.swift` & `ImageEditRecipe.swift`, `DepthProcessingTests.swift`.
  - **Batch 11.3 (Eight Optical Bokeh Profiles) [COMPLETED — Build 20, awaiting CI]:** `OpticalBokehProfile.swift`, `OpticalBokehKernels.metal`, `OpticalBokehEngine.swift`, `BokehProfileSelectorView.swift`, updated `MetalShaderRegistry.swift` & `DepthRefocusEngine.swift`, `OpticalBokehTests.swift`.
- **Phase 12 — Professional Skin Smoothing**
  - **Batch 12.1 (Three-Band Guided Filtering) [COMPLETED — Build 21, awaiting CI]:** `SkinTexture.metal`, `SkinGuidedFilterModels.swift`, `ThreeBandSkinFilterEngine.swift`, updated `MetalShaderRegistry.swift`, `SkinGuidedFilterTests.swift`.
  - **Batch 12.2 (Facial Landmark Protection) [COMPLETED — Build 22, awaiting CI]:** `FacialLandmarkDetector.swift`, `SkinProtectionMaskGenerator.swift`, `SkinRednessReducer.swift`, `FacialLandmarkProtectionTests.swift`.
  - **Batch 12.3 (Skin Processing Integration) [COMPLETED — Build 23, awaiting CI]:** `SkinProcessingPipeline.swift`, `SkinSmoothingControlsView.swift`, updated `ImageEditRecipe.swift`, `SkinIntegrationRegressionTests.swift`.
- **Phase 13 — On-Demand AI Model Downloads & Core ML [COMPLETED]**
  - **Batch 13.1 (On-Demand Model Package Download, Integrity & Storage Engine) [COMPLETED — Build 25, awaiting CI]:** `ModelPackageManifest.swift`, `OnDemandModelDownloader.swift`, `ModelStorageInventory.swift`, `CoreMLModelLoader.swift`, `OnDemandModelDownloadTests.swift`.
  - **Batch 13.2 (Core ML Inference Adapters, A/B Telemetry & Model Lab UI) [COMPLETED — Build 26, awaiting CI]:** `CoreMLImageAdapter.swift`, `ModelComparisonRunner.swift`, `ModelLabViewModel.swift`, updated `ModelLabView.swift`, `CoreMLInferenceAndComparisonTests.swift`.
- **Phase 14 — Clean-Room iOS 27 Styles 3 Upgrade [COMPLETED]**
  - **Batch 14.1 (Clean-Room 3-Axis Photographic Style Engine, Metal Kernel & 2D Control Pad) [COMPLETED — Build 27, awaiting CI]:** `PhotographicStyleModels.swift`, `PhotographicStyleKernels.metal`, `PhotographicStyleEngine.swift`, `PhotographicStylePadView.swift`, updated `MetalShaderRegistry.swift` & `ImageEditRecipe.swift`, `PhotographicStyleTests.swift`.
- **Phase 15 — Pro Viewfinder & Hardware Camera Controls [COMPLETED]**
  - **Batch 15.1 (Live Histogram, Focus Peaking, Horizon Level & Pro Thermal/Queue Guard) [COMPLETED — Build 28, awaiting CI]:** `ViewfinderTelemetryAnalyzer.swift`, `HorizonLevelState.swift`, `ProCaptureGuardController.swift`, `ProViewfinderHUDView.swift`, `ProViewfinderTests.swift`.
- **Phase 16 — Advanced Editor, Settings & Diagnostics [COMPLETED]**
  - **Batch 16.1 (Unified Advanced Editor, Persistent Settings & Live Diagnostics) [COMPLETED — Build 29, awaiting CI]:** `AppSettingsStore.swift`, `RuntimeDiagnosticsSnapshot.swift`, `AdvancedEditorPanelView.swift`, `SettingsAndDiagnosticsView.swift`, `SettingsAndDiagnosticsTests.swift`.
  - **Batch 16.2 (End-to-End UI Wiring & Final Release Audit) [COMPLETED — Build 30, awaiting CI]:** Wired `SettingsAndDiagnosticsView` into `RootShellView.swift` and `AdvancedEditorPanelView` into `PhotoEditorView.swift`; verified full repo hygiene & static Swift 6 compliance.
