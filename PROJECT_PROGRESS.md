# FinalCam — Project Progress

**Last Updated:** 2027-01-01  
**Release Version:** `1.0.0` (Build `20`)  
**Active Repository:** `https://github.com/mindgrind48-hash/finalcam-full-gemini`  
**Bundle Identifier:** `com.mindgrind.freshcam`  
**CI Runner & Toolchain:** `ubuntu-24.04-arm` + `owngoal-dev/xcodebuild-linux-action-arm64@v1.3.0` (`Xcode 27.3`, `iPhoneOS27.3.sdk`, `xcode-27.3-metal.tar.zst`) + `XcodeGen 2.48.0`

---

## Completed Foundation & Master Roadmap Batches

- **Phases 1–9 + Existing Non-Destructive Gallery/Editor:** COMPLETED & preserved intact.
- **Master Roadmap Phase 10 — Custom Metal Shaders & Advanced HDR Lab (Batches 10.1–10.6, Builds `12`–`17`):** COMPLETED.
- **Master Roadmap Phase 11 — Hardware Depth & Optical Bokeh (ALL 3 BATCHES COMPLETED):**
  - **Batch 11.1 (Native Depth Capture — Build `18`, COMPLETED):** `DepthCaptureCapabilities.swift`, `DepthCaptureExtractor.swift`, `DepthSidecarStore.swift`, `NativeDepthCaptureTests.swift`.
  - **Batch 11.2 (Depth Processing — Build `19`, COMPLETED):** `DepthRefinementKernels.metal`, `JointBilateralDepthRefiner.swift`, `DepthRefocusEngine.swift`, updated `MetalShaderRegistry.swift` & `ImageEditRecipe.swift`, `DepthProcessingTests.swift`.
  - **Batch 11.3 (Eight Optical Bokeh Profiles — Build `20`, COMPLETED):**
    1. **Planar & Sonnar Optical PSF Profiles (`Sources/ImageProcessing/Depth/OpticalBokehProfile.swift`, `OpticalBokehKernels.metal`):** Physically parameterized circular double-Gauss disc (`planar`) and center-weighted apodized spherical-aberration disc (`sonnar`).
    2. **Biotar Swirl & Distagon Hexagonal Profiles (`OpticalBokehProfile.swift`, `OpticalBokehKernels.metal`):** Radially varying tangential cat's-eye optical vignetting (`biotarSwirl`) and 6-blade polygonal iris PSF (`distagonHexagonal`) with configurable blade curvature and rotation.
    3. **B-Speed Triangular & Cinematic Oval Profiles (`OpticalBokehProfile.swift`, `OpticalBokehKernels.metal`):** 3-blade rounded-triangle cinema iris (`bSpeedTriangular`) and 2.0× vertical anamorphic oval pupil (`cinematicOval`).
    4. **Cine-Flare Anamorphic & Mirotar Mirror-Ring Profiles (`OpticalBokehProfile.swift`, `OpticalBokehKernels.metal`, `OpticalBokehEngine.swift`):** 1.85× anamorphic oval PSF with directional horizontal specular flare streaks (`cineFlareAnamorphic`) and catadioptric annular mirror-ring PSF with central secondary-mirror obstruction (`mirotarMirrorRing`).
    5. **Profile Selector, Editor Integration & GPU/CPU Validation (`Sources/FinalCam/Gallery/BokehProfileSelectorView.swift`, `DepthRefocusEngine.swift`, `MetalShaderRegistry.swift`, `Tests/FinalCamTests/OpticalBokehTests.swift`):** Added live-drawn SwiftUI aperture profile selector, backwards-compatible `bokehProfile` persistence in `DepthRefocusEditParameters`, Metal compute kernel `finalcam_optical_bokeh_convolve` + CPU parity fallback, and unit tests verifying energy conservation, radial swirl anisotropy, oval elongation, horizontal flare streaks, mirror-ring central obstruction, and sharp focus preservation.

---

## Current Build & Test Status

- **CI Run #14 (Xcode 27.3, Release iOS App):** **PASSED (`** BUILD SUCCEEDED **`)** for all 5 production targets.
- **Phase 11 Batch 11.3 (Build `20`) Local Verification:** Passed exact CI `hygiene-audit`, MSL compliance check, 0 missing explicit-module `CoreGraphics`/`CoreVideo` imports, 0 delimiter errors, 0 placeholder tokens across all 92 Swift files + 7 Metal shader files (25 unit-test suites).
- **GitHub Actions CI for Builds `13`–`20`:** Pending user push to `mindgrind48-hash/finalcam-full-gemini` (`main`; Build 12 pushed as `2f0a7f2`).

---

## Known Errors / Blockers

- Awaiting GitHub Actions CI run confirmation on `main` for Build `20`.
