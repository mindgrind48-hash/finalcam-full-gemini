# FinalCam — Project Progress

**Last Updated:** 2027-01-01  
**Release Version:** `1.0.0` (Build `19`)  
**Active Repository:** `https://github.com/mindgrind48-hash/finalcam-full-gemini`  
**Bundle Identifier:** `com.mindgrind.freshcam`  
**CI Runner & Toolchain:** `ubuntu-24.04-arm` + `owngoal-dev/xcodebuild-linux-action-arm64@v1.3.0` (`Xcode 27.3`, `iPhoneOS27.3.sdk`, `xcode-27.3-metal.tar.zst`) + `XcodeGen 2.48.0`

---

## Completed Foundation & Master Roadmap Batches

- **Phases 1–9 + Existing Non-Destructive Gallery/Editor:** COMPLETED & preserved intact.
- **Master Roadmap Phase 10 — Custom Metal Shaders & Advanced HDR Lab (Batches 10.1–10.6, Builds `12`–`17`):** COMPLETED.
- **Master Roadmap Phase 11 — Hardware Depth & Optical Bokeh:**
  - **Batch 11.1 (Native Depth Capture — Build `18`, COMPLETED):** `DepthCaptureCapabilities.swift`, `DepthCaptureExtractor.swift`, `DepthSidecarStore.swift`, `NativeDepthCaptureTests.swift`.
  - **Batch 11.2 (Depth Processing — Build `19`, COMPLETED):**
    1. **Joint-Bilateral Depth Refinement (`Sources/ImageProcessing/Metal/Shaders/DepthRefinementKernels.metal`, `Sources/ImageProcessing/Depth/JointBilateralDepthRefiner.swift`, `Sources/ImageProcessing/Metal/MetalShaderRegistry.swift`):** Registers and executes `finalcam_joint_bilateral_depth` on Metal GPU with full CPU parity fallback, combining spatial Gaussian weights, color-guide range weights, and subject-matte affinity weights to smooth noisy depth maps while preserving sharp color/depth discontinuities.
    2. **Edge-Aware Subject Boundary Preservation (`JointBilateralDepthRefiner.swift`, `DepthRefinementKernels.metal`):** Incorporates `AVPortraitEffectsMatte` (and optional semantic matte) affinity gating across subject boundaries so foreground/background depth bleeding is suppressed.
    3. **Tap-to-Refocus Engine (`Sources/ImageProcessing/Depth/DepthRefocusEngine.swift`):** Samples a robust 3×3 median depth/disparity neighborhood around normalized tap coordinates and computes per-pixel signed Circle-of-Confusion (CoC) fields from aperture `f`-number, focal plane depth, and focus transition width.
    4. **Non-Destructive Editor Integration (`Sources/ImageProcessing/ImageEditRecipe.swift`, `DepthRefocusEngine.swift`):** Extends `ImageEditRecipe` with backwards-compatible `depthRefocus: DepthRefocusEditParameters?` (preserving existing Codable recipes) and bridges `DepthSidecarBundle` into non-destructive refocus evaluation.
    5. **Depth Accuracy, Boundary Quality & Unsupported-Camera Fallback Tests (`Tests/FinalCamTests/DepthProcessingTests.swift`):** Verifies noise reduction vs. edge preservation, subject-matte anti-bleeding, tap-to-refocus CoC accuracy, `ImageEditRecipe` Codable backwards compatibility, and explicit `.depthUnavailable` fallback when hardware depth is absent.

---

## Current Build & Test Status

- **CI Run #14 (Xcode 27.3, Release iOS App):** **PASSED (`** BUILD SUCCEEDED **`)** for all 5 production targets.
- **Phase 11 Batch 11.2 (Build `19`) Local Verification:** Passed exact CI `hygiene-audit`, MSL compliance check, 0 missing explicit-module `CoreGraphics`/`CoreVideo` imports, 0 delimiter errors, 0 placeholder tokens across all 88 Swift files + 6 Metal shader files (24 unit-test suites).
- **GitHub Actions CI for Builds `12`–`19`:** Pending user push to `mindgrind48-hash/finalcam-full-gemini` (`main`).

---

## Known Errors / Blockers

- Awaiting GitHub Actions CI run confirmation on `main` for Build `19`.
