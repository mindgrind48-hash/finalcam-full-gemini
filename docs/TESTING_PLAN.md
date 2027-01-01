# FinalCam — Testing & Quality Assurance Plan

**Version:** 1.0 (Phase 2 — Architecture)  
**CI Environment:** GitHub Actions `macos-26` (primary) / `macos-15` (fallback) with Xcode & iOS Simulator  
**Target Hardware Verification:** iPhone 17 Pro Max (physical device QA checklist)

---

## 1. Automated Test Pyramid (Runs on GitHub Actions macOS/Xcode CI)

Every batch from Phase 3 onward must pass automated `xcodebuild test` checks on the GitHub Actions macOS runner before being marked complete.

### 1.1 Unit Tests (`SharedCoreTests`, `CameraEngineTests`, `ModelLabTests`, `GalleryEditorTests`)
- **Capability & Clamping Logic:** Verify dynamic ISO, shutter speed, zoom factor, and ProRAW/bracket mutual-exclusion rules against mock `CameraCapabilitiesSnapshot` fixtures (including iPhone 17 Pro Max 48MP + 18MP Front profiles and degraded/older device profiles).
- **Format & Metadata Verification:** Feed real/synthetic ImageIO buffers (HEIF, JPEG, DNG) into `PhotoMetadataVerifier` and confirm that ordinary HEIF/JPEG files are **never** classified as RAW or ProRAW, and real DNG containers report accurate bit depth, dimensions, and UTI.
- **Non-Destructive Edit Recipe & Undo/Redo:** Verify `EditRecipe` JSON round-trip serialization, schema versioning, skin-smoothing ceiling (`<= 0.65`), `EditHistoryStack` undo/redo bounds, and original-file immutability.
- **Model Lab Security & Licensing:**
  - Verify `ModelRegistryValidator` **rejects** any manifest entry whose `licenseSPDX` is not in the permissive allowlist (`MIT`, `Apache-2.0`, `BSD-3-Clause`) or contains forbidden markers (`MITNC`, `CC-BY-NC`, `AMLR`).
  - Verify `SHA256FileVerifier` passes valid digests and deletes corrupted/tampered downloads before `MLModel.compileModel(at:)` is ever called.
  - Verify `MLMultiArray` stride reader handles non-contiguous padded strides without out-of-bounds reads or image skew.
- **Thermal & Memory Governor:** Verify burst frame caps drop under `.serious` thermal state and AI/HDR tasks suspend cleanly under `.critical` thermal state.

### 1.2 Synthetic Image Pipeline Tests (`ImagePipelineTests`)
- Execute deterministic Core Image and Metal compute tests on synthetic 16-bit linear test patterns (color checker patches, high-contrast hair/edge step patterns, synthetic noisy low-light bursts with sub-pixel shifts):
  - **Tone Curve:** Confirm highlight roll-off never produces `NaN`/`Inf` or harsh channel clipping.
  - **Frequency-Separation Skin/Texture Protection:** Confirm high-frequency test detail (simulating pores/hair) retains >80% energy when `textureProtection = 0.85` while mid-frequency blotches attenuate cleanly.
  - **HDR+ Alignment & Ghost Rejection:** Confirm shifted synthetic frames align to sub-pixel accuracy and a moving foreground test block is rejected without double-image ghosting.
  - **Bokeh & Hair-Edge Compositing:** Confirm sharp alpha edge transitions produce zero dark/bright haloing and simulated aperture `ƒ/1.4` produces wider Circle of Confusion than `ƒ/11`.

---

## 2. Static Analysis, Concurrency & License Audits (Automated in CI)

1. **Swift 6 Strict Concurrency:** Compile all modules with `SWIFT_STRICT_CONCURRENCY = complete` and treat data-race warnings as build failures.
2. **License Hygiene Gate:** Automated CI script scans the entire repository to fail the build if any forbidden string (`MITNC-1.0`, `NO CLAUDE`, `CC-BY-NC`, `StylePortCore`) appears in source files or manifests.
3. **Placeholder Gate:** Automated CI check ensures zero stub placeholders (such as omitted-code stubs or `fatalError("TODO")`) exist in committed code.

---

## 3. Physical iPhone 17 Pro Max Verification Checklist (On-Device QA)

Because the iOS Simulator has no physical camera sensors, A19 Pro Neural Engine, or LiDAR hardware, the following matrix must be verified on a real iPhone 17 Pro Max at each major hardware milestone (Phases 3–11):

| Phase | On-Device Verification Checks |
| :--- | :--- |
| **Phase 3 (Basic Camera)** | Permission prompt flow; smooth 60/120fps preview; front/rear flip without freeze; HEIF shutter capture saved to Photos; basic gallery view; background/foreground resume without session crash. |
| **Phase 4 (Controls)** | Dynamic lens switching (0.5x Ultra Wide, 1x Main, 2x crop, 4x Telephoto, 8x crop); smooth zoom ramping; tap-to-focus & manual lens position; manual ISO/shutter/WB; flash/timer/grid/orientation; 18MP Front Center Stage dynamic aspect ratio; 4K 60/120fps video + audio recording. |
| **Phase 5 (Photo Formats)** | Capture HEIF, JPEG, Bayer RAW (DNG), and genuine Apple ProRAW (DNG); inspect exported files in macOS/Windows EXIF tools to confirm true DNG bit depth, dimensions (12/24/48MP), and Display P3 profile. |
| **Phase 6 (Image Processing)** | Verify natural skin tones, pore/hair detail retention, clean highlight roll-off, and film grain on real daylight & indoor portraits. |
| **Phase 7 (HDR & Night)** | Capture high-contrast backlit scenes and dim handheld night scenes; verify zero ghosting on moving subjects, reduced shadow noise, and safe RAM/thermal behavior. |
| **Phase 8 (Portrait)** | Verify hardware depth + semantic hair/skin mattes vs. Vision fallback vs. optional AI depth/matting; inspect fine hair strands, glasses, and specular bokeh highlights; verify simulated aperture slider updates cleanly. |
| **Phase 9 (Model Lab)** | Download, SHA-256 verify, install, run sequentially, compare on same original photo, inspect real ms/MB telemetry, and delete an optional model cleanly; confirm no Jetsam crash across repeated runs. |
| **Phase 10 (Gallery & Editor)** | Verify original photo bytes remain untouched after edits; test undo/redo, hold-for-original, and exported file EXIF/GPS preservation. |
| **Phase 11 (Final QA)** | 15-minute continuous camera/video/portrait/Model Lab stress test monitoring Instruments/os_signpost memory & thermal state; zero memory leaks; final signed/unsigned IPA verification. |
