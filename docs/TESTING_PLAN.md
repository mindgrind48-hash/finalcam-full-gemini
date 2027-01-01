# FinalCam — Testing & Quality Assurance Plan

**Version:** 1.0.0 (Phase 11 — Final Release QA)  
**CI Environment:** GitHub Actions `ubuntu-24.04-arm` + `owngoal-dev/xcodebuild-linux-action-arm64@v1.3.0` (`Xcode 27.3`, `iPhoneOS27.3.sdk`) + `XcodeGen 2.48.0`  
**Target Hardware Verification:** iPhone 17 Pro Max (iOS 26+, A19 Pro physical device QA checklist)

---

## 1. Automated Test Pyramid (Runs on GitHub Actions CI)

Every release commit compiles all 6 targets (`SharedCore`, `CameraEngine`, `ImageProcessing`, `ModelLab`, `FinalCam`, `FinalCamTests`) with `SWIFT_VERSION = 6.0` and `SWIFT_STRICT_CONCURRENCY = complete`.

### 1.1 Unit Test Suites (`Tests/FinalCamTests` — 16 Test Files)
- **SharedCore & Permissions:** `SharedCoreTests`, `PermissionManagerTests`.
- **Camera Engine & Controls:** `CameraEngineTests`, `CameraDiscoveryTests`, `CameraZoomTests`, `CameraFocusTests`, `CameraExposureTests`, `CameraCaptureOptionsTests`, `CameraFrontCapabilitiesTests`, `CameraVideoTests`, `PhotoFormatTests`.
- **Image Processing, HDR/Night & Portrait:** `ImageProcessingTests`, `HDRNightTests`, `PortraitPhotographyTests`.
- **Model Lab & Non-Destructive Editor:** `ModelLabTests`, `NonDestructiveEditorTests`.

### 1.2 Static Analysis, Concurrency & License Audits (Automated in CI)
1. **Swift 6 Strict Concurrency & Explicit Modules:** Compile all modules with `SWIFT_STRICT_CONCURRENCY = complete` and `-explicit-module-build`.
2. **License Hygiene Gate:** Automated `hygiene-audit` job scans `Sources/` and `Tests/` to fail the build if any forbidden token or placeholder appears.
3. **Zero Fabricated Metrics:** Telemetry surfaces (`MultiFrameFusionOutput`, `PortraitRenderOutput`, `ModelRunTelemetry`) report only real measured wall-clock milliseconds via `ContinuousClock` and live `ProcessInfo.thermalState`.

---

## 2. Physical iPhone 17 Pro Max Verification Checklist (On-Device QA)

Because CI runners have no physical camera sensors, A19 Pro Neural Engine, or LiDAR hardware, verify the following matrix on a real iPhone 17 Pro Max after sideloading/signing the build:

| Phase | On-Device Verification Checks |
| :--- | :--- |
| **Phase 3 (Basic Camera)** | Permission prompt flow; smooth 60/120fps preview; front/rear flip without freeze; HEIF shutter capture saved to Photos; gallery browser; background/foreground resume without session crash. |
| **Phase 4 (Controls)** | Dynamic lens switching (0.5x Ultra Wide, 1x Main, 2x crop, 4x Telephoto, 8x crop); smooth zoom ramping; tap-to-focus & manual lens position; manual ISO/shutter/WB; flash/timer/grid/orientation; 18MP Front Center Stage toggle & mirroring; 4K 60fps video + audio recording. |
| **Phase 5 (Photo Formats)** | Capture HEIF, JPEG, Bayer RAW (DNG), and genuine Apple ProRAW (DNG); inspect exported files to confirm true DNG bit depth, dimensions (12/24/48MP), and Display P3 profile. |
| **Phase 6 (Image Processing)** | Verify natural skin tones, pore/hair detail retention, clean highlight roll-off, and subtle film grain across daylight and indoor portraits. |
| **Phase 7 (HDR & Night)** | Capture high-contrast backlit scenes and dim handheld night scenes; verify ghost rejection on moving subjects, reduced shadow noise, EV restoration, and RAW/ProRAW mutual exclusion. |
| **Phase 8 (Portrait)** | Verify Vision person matte + hair-edge feathering + disc bokeh + specular bloom; confirm simulated aperture slider (`Sim ƒ/1.4`–`Sim ƒ/16.0`) updates cleanly with honest labeling. |
| **Phase 9 (Model Lab)** | Inspect execution tiers, verify SHA-256 install/delete behavior, confirm strict one-model-at-a-time execution and `.critical` thermal abort, and verify real latency telemetry. |
| **Phase 10 (Gallery & Editor)** | Verify original photo bytes remain untouched after edits; test undo/redo, reset, press-and-hold Original comparison, JSON sidecar reload, and Save Copy into FinalCam album. |
| **Phase 11 (Final QA)** | 15-minute continuous camera/video/portrait/editor stress test monitoring Instruments memory & thermal state; zero memory leaks; signed/unsigned IPA verification. |
