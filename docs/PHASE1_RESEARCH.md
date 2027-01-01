# FinalCam — Phase 1 Research Dossier (iPhone 17 Pro Max)

**Date:** 2027-01-01  
**Target Device:** iPhone 17 Pro Max (iOS 26+, A19 Pro)  
**Scope:** Hardware capabilities, public Apple APIs, capture formats, computational photography pipelines, thermal/memory constraints, and reproducible Windows-to-GitHub-Actions macOS/Xcode CI build strategy.

---

## 1. iPhone 17 Pro Max Camera Hardware & Compute Matrix

Verified against official Apple Technical Specifications (`https://support.apple.com/en-in/125091`, `https://www.apple.com/am/iphone-17-pro/specs/`).

> **Dynamic Discovery Rule:** All hardware numbers below are reference specifications for iPhone 17 Pro Max. FinalCam **must never hardcode** lenses, zoom factors, resolutions, ISO/shutter bounds, or frame rates; every capability must be queried at runtime via `AVCaptureDevice.DiscoverySession`, `activeFormat`, and `AVCapturePhotoOutput` / `AVCaptureMovieFileOutput` properties.

### 1.1 Compute & Display Platform
- **SoC:** Apple A19 Pro
  - **CPU:** 6-core (2 performance + 4 efficiency cores)
  - **GPU:** 6-core GPU with Neural Accelerators + hardware-accelerated ray tracing
  - **Neural Engine:** 16-core Apple Neural Engine (ANE)
- **Display:** 6.86-inch (6.9-inch class) Super Retina XDR OLED, 2868 × 1320 (460 ppi), ProMotion up to 120Hz, Wide Color (Display P3), EDR/HDR capable.
- **Connectivity:** USB-C with USB 3 speeds up to 10 Gb/s (enables external SSD recording for 4K 120fps ProRes).

### 1.2 Rear Camera System (48MP Pro Fusion)
| Camera Module | Focal Length (35mm eq.) | Physical Aperture (Fixed) | Resolution Modes | Stabilization & Autofocus | Notes |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **48MP Fusion Main** | 24mm (1x) | ƒ/1.78 | 12MP / 24MP / 48MP | 2nd-gen sensor-shift OIS, 100% Focus Pixels | Enables 12MP optical-quality 2x Telephoto (48mm, ƒ/1.78) via center sensor crop |
| **48MP Fusion Ultra Wide** | 13mm (0.5x) | ƒ/2.2 (120° FOV) | 12MP / 48MP | Hybrid Focus Pixels | Supports 48MP macro photography & lens correction |
| **48MP Fusion Telephoto** | 100mm (4x) | ƒ/2.8 | 12MP / 48MP | 3D sensor-shift OIS & autofocus (tetraprism) | Enables 12MP optical-quality 8x Telephoto (200mm, ƒ/2.8) via center sensor crop |

- **Optical-Quality Zoom Range:** 0.5x (13mm) to 8x (200mm) — 16x total optical-quality range; digital zoom up to 40x for photos and 15x for video.
- **Flash:** Adaptive True Tone flash.
- **Depth Hardware:** LiDAR Scanner + stereo disparity from dual/triple virtual camera (`builtInTripleCamera` / `builtInDualWideCamera`).

### 1.3 Front Camera System
| Camera Module | Physical Aperture (Fixed) | Resolution | Autofocus & Features |
| :--- | :--- | :--- | :--- |
| **18MP Center Stage Camera** | ƒ/1.9 | Up to 18MP | Autofocus with Focus Pixels, Retina Flash, TrueDepth depth map, square-sensor dynamic aspect ratio framing (portrait & landscape capture without rotating phone via iOS 26 APIs) |

### 1.4 Video Hardware Capabilities (Reference — Verify Dynamically via `activeFormat`)
- **Dolby Vision HDR:** 4K at 24/25/30/60/100 (Main)/120 (Main) fps; 1080p at 25/30/60/120 (Main) fps; 720p at 30 fps.
- **Slo-mo:** 1080p up to 240 fps; 4K Dolby Vision up to 120 fps (Fusion Main).
- **Pro Codecs:** ProRes up to 4K 120 fps (with external USB-C storage), ProRes RAW, Apple Log 2, ACES, Genlock support.
- **Dual Capture:** Simultaneous front + rear capture up to 4K Dolby Vision at 30 fps (`AVCaptureMultiCamSession`).
- **Audio:** Four studio-quality microphones, Spatial Audio & stereo recording, wind noise reduction.

---

## 2. Public Apple Frameworks & API Constraints

FinalCam uses **public Apple frameworks only** — zero private frameworks, zero undocumented selectors, and zero claims of accessing Apple's private Camera app processing pipeline.

### 2.1 AVFoundation Capture APIs
- **Device Discovery:** `AVCaptureDevice.DiscoverySession` querying `.builtInTripleCamera`, `.builtInDualWideCamera`, `.builtInWideAngleCamera`, `.builtInUltraWideCamera`, `.builtInTelephotoCamera`, and `.builtInTrueDepthCamera` (`.front`).
- **Virtual vs. Physical Devices:**
  - `.builtInTripleCamera` enables seamless zoom transitions across 0.5x–4x+ via `virtualDeviceSwitchOverVideoZoomFactors` and hardware depth delivery.
  - Individual physical devices allow strict single-lens locking and full manual focus/exposure/ISO/WB control when the user explicitly selects a physical lens.
- **Orientation:** Use `AVCaptureDevice.RotationCoordinator` (introduced iOS 17+, replacing deprecated `AVCaptureConnection.videoOrientation`) for preview and photo/video rotation angles.
- **Front Camera Dynamic Framing (iOS 26+):** Use `AVCaptureSmartFramingMonitor` (`supportedFramings`, `enabledFramings`, `recommendedFraming`) and `AVCaptureDevice.setDynamicAspectRatio(_:completionHandler:)` when `activeFormat.supportedDynamicAspectRatios` is non-empty.
- **Photo Capture (`AVCapturePhotoOutput`):**
  - High-res photos: Set `maxPhotoDimensions` dynamically from `device.activeFormat.supportedMaxPhotoDimensions` (supports 12MP, 24MP, 48MP where reported).
  - Genuine Apple ProRAW: Check `photoOutput.isAppleProRAWSupported`, enable `photoOutput.isAppleProRAWEnabled = true` during session configuration, and select pixel formats verified via `photoOutput.isAppleProRAWPixelFormat(_:)`.
  - Standard Bayer RAW: Select pixel formats verified via `photoOutput.isBayerRAWPixelFormat(_:)`.
  - Depth & Mattes: Query `isDepthDataDeliverySupported`, `isPortraitEffectsMatteDeliverySupported`, and `availableSemanticSegmentationMatteTypes` (`.hair`, `.skin`, `.teeth`, `.glasses`).
- **Critical AVFoundation Mutual-Exclusion Rules:**
  1. **ProRAW vs. Bracketed Capture:** `AVCapturePhotoBracketSettings` cannot be combined with Apple ProRAW pixel formats; multi-frame HDR/Night brackets must use Bayer RAW or processed/uncompressed pixel buffers (`kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange` / `kCVPixelFormatType_32BGRA`).
  2. **Depth Delivery vs. High-Res / Multi-Lens:** Hardware depth delivery requires a depth-capable virtual device (e.g., `.builtInTripleCamera`, `.builtInDualCamera`, `.builtInTrueDepthCamera`) and a format with `supportedDepthDataFormats` non-empty; 48MP capture and hardware depth may be mutually exclusive on specific formats—always check runtime compatibility before enabling both.
  3. **Manual Controls vs. Virtual Auto-Switching:** When locking manual focus (`setFocusModeLocked`) or custom exposure (`setExposureModeCustom`), verify `isLockingFocusWithCustomLensPositionSupported` and `activeFormat.minISO`/`maxISO`/`minExposureDuration`/`maxExposureDuration` dynamically.

### 2.2 Processing, ML & Storage Frameworks
- **Metal & Metal Performance Shaders (MPS):** Custom compute shaders for pyramidal burst alignment, ghost rejection, exposure fusion, frequency-separation skin/texture protection, and physically inspired bokeh rendering.
- **Accelerate (`vImage`, `vDSP`):** Fast CPU/AMX histogram analysis, tone-curve LUT generation, and buffer conversions.
- **Core Image (`CIContext` backed by Metal `MTLDevice`):** Color-managed Display P3 / extended linear sRGB rendering, `CIRAWFilter` for DNG/ProRAW decoding, and non-destructive editor preview graph.
- **Vision:** Built-in on-device fallbacks — `VNGeneratePersonSegmentationRequest` (`.accurate` / `.balanced`), `VNGenerateForegroundInstanceMaskRequest`, `VNDetectFaceLandmarksRequest`, `VNTranslationalImageRegistrationRequest`.
- **Core ML (`MLModel`):** Optional downloadable AI models in Model Lab, configured with `MLModelConfiguration.computeUnits = .cpuAndNeuralEngine` (or `.all` benchmarked per model), reading `MLMultiArray` shapes and `strides` explicitly (never assuming tightly packed strides).
- **PhotoKit (`PHPhotoLibrary`):** Save original HEIF/JPEG/DNG/ProRAW assets (supporting paired RAW + HEIF `PHAssetCreationRequest` resources) and read/write non-destructive edit adjustments without mutating original asset bytes.

---

## 3. Capture Formats, Metadata & Honesty Policy

| Format | Container / UTI | Bit Depth & Color Space | Honesty & Verification Requirement |
| :--- | :--- | :--- | :--- |
| **HEIF** | `.heic` (`public.heic`) | 8-bit or 10-bit Display P3 / HDR gain map | Default everyday format; verify EXIF, GPS, orientation, and color profile. |
| **JPEG** | `.jpg` (`public.jpeg`) | 8-bit Display P3 / sRGB | Maximum compatibility option. |
| **Bayer RAW** | `.dng` (`com.adobe.raw-image`) | 12-bit/14-bit mosaic Bayer sensor data | Only offered when `isBayerRAWPixelFormat` is present; never faked from HEIF/JPEG. |
| **Apple ProRAW** | `.dng` (`com.adobe.raw-image`) | 12-bit linear demosaiced DNG with Apple semantic/tone metadata | Only offered when `isAppleProRAWSupported == true` and `isAppleProRAWPixelFormat` is verified; never faked. |
| **Video (HEVC / H.264 / ProRes)** | `.mov` (`com.apple.quicktime-movie`) | 8-bit / 10-bit Dolby Vision / Apple Log 2 / ProRes | Offered strictly per runtime `availableVideoCodecTypes` and external storage check for 4K120 ProRes. |

**Mandatory Honesty Guardrails:**
1. UI labels for simulated aperture must explicitly read **"Simulated Aperture (ƒ/1.4–ƒ/16)"** and never claim to move physical iris blades.
2. UI labels for Apple Native / Vision / Custom Metal / Core ML pipelines must transparently name the active engine and never imply direct invocation of Apple's private Camera app pipeline.
3. Format badges in Gallery and Inspector must inspect the actual file UTI and ImageIO properties—never trust a filename extension alone.

---

## 4. Computational Photography Techniques & Resource Budgets

### 4.1 Natural Tone & Skin/Texture Protection (Phase 6)
- **Linear Working Space:** Perform exposure, highlight roll-off (filmic shoulder curve), shadow lift, and white balance in 16-bit half-float (`rgba16Float`) linear Display P3 to avoid muddy midtones and hue shifts.
- **Frequency Separation for Natural Skin:** Split luminance into low-frequency illumination/color and high-frequency pore/hair detail. Apply gentle bilateral/guided smoothing only to mid-frequency blotches within the skin matte while explicitly protecting high-frequency pores, eyelashes, eyebrows, and hair strands.
- **Anti-Plastic Rule:** Cap default smoothing strength conservatively and preserve micro-grain; provide an organic film-grain option rendered in Metal.

### 4.2 HDR+ Inspired Multi-Frame & Night Photography (Phase 7)
- **Bounded Burst Capture:** Capture 3–9 short-exposure frames (adaptive to scene luminance and motion) into a **strictly bounded ring buffer** (max 4–6 frames resident in RAM simultaneously; stream/accumulate on GPU to stay well below Jetsam limits).
- **Alignment & Ghost Rejection:** Multi-scale Gaussian pyramid tile alignment in Metal (L1/L2 tile matching with sub-pixel parabolic refinement) + per-tile robustness weight to reject moving subjects/leaves (preventing double-image ghosting).
- **Exposure Fusion & Temporal NR:** Mertens-style multi-scale Laplacian pyramid exposure fusion for high dynamic range scenes; temporal Wiener/robust-mean merge for Night photography followed by chroma-weighted spatial denoising.

### 4.3 Portrait Depth, Hair Matting & Optical Bokeh (Phase 8)
- **Layered Segmentation Stack:**
  1. **Apple Native:** Hardware `AVDepthData` + `AVPortraitEffectsMatte` + `AVSemanticSegmentationMatte` (`.hair`, `.skin`, `.teeth`, `.glasses`).
  2. **Apple Vision Fallback:** `VNGeneratePersonSegmentationRequest` + `VNGenerateForegroundInstanceMaskRequest` (works on any photo, including non-depth lenses or imported shots).
  3. **Optional AI Models (Model Lab):** Downloadable permissive Core ML depth (`Depth Anything V2 Small`) and high-res hair matting (`BiRefNet-Lite` / `MODNet`) + 19-class face parsing (`BiSeNet`).
- **Hair-Edge Protection:** Fuse soft alpha matte with foreground color decontamination (un-premultiplying background spill along fine hair strands) before compositing over defocused background.
- **Realistic Bokeh:** Physically inspired depth-dependent Circle of Confusion (CoC) scatter/gather kernel in Metal with specular highlight weighting (cat's-eye / soft circular bokeh discs) and depth-transition anti-bleeding so foreground edges do not leak into background blur.

### 4.4 iOS Thermal Pressure & Jetsam Memory Guardrails
- **Memory Budget:** Keep steady-state camera preview + UI under ~200–300 MB. Peak during 48MP Metal processing or single Core ML inference must stay well within safe iOS Jetsam headroom (target < 1.2–1.5 GB transient peak on iPhone 17 Pro Max).
- **Sequential AI Execution:** Never hold two large Core ML models resident simultaneously. Load model → run inference → extract compact output buffer (`CVPixelBuffer` / `MTLTexture`) → immediately release `MLModel` instance.
- **Thermal Governor (`ProcessInfo.processInfo.thermalState`):**
  - `.nominal` / `.fair`: Full pipeline enabled.
  - `.serious`: Reduce HDR/Night burst frame count (e.g., 9 → 4), downscale live preview processing, warn user in Model Lab before heavy batch benchmarks.
  - `.critical`: Suspend background AI/HDR processing, keep basic shutter & preview responsive, notify user clearly.

---

## 5. Reproducible Remote Build Strategy (Windows 11 Pro → GitHub Actions macOS/Xcode)

Because the development machine is **Windows 11 Pro** with no local Mac or Xcode:
1. **Verified GitHub Actions Runners** (confirmed via `actions/runner-images`):
   - Primary runner: `macos-26` (macOS 26.x, Xcode 26/27, iOS 26 SDK) — ideal for iPhone 17 Pro Max / iOS 26 APIs (`AVCaptureSmartFramingMonitor`, `supportedDynamicAspectRatios`).
   - Fallback runner: `macos-15` (macOS 15.8.x, Xcode 26.3 / 16.4; supported through late 2027).
2. **Project Generation:** Define the Xcode project declaratively via `project.yml` (**XcodeGen**), so Windows developers never have to manually edit fragile `.pbxproj` XML files. GitHub Actions installs `xcodegen`, generates `FinalCam.xcodeproj`, compiles with `xcodebuild`, runs unit tests on an iOS Simulator, and packages an unsigned `.ipa` artifact (`CODE_SIGNING_ALLOWED=NO`) for build verification—plus optional signed `.ipa` export when the user supplies signing secrets in GitHub Actions.
3. **Truthful Build Reporting:** FinalCam will never claim a build or `.ipa` succeeded unless an actual GitHub Actions macOS/Xcode workflow run completes with exit code `0`.
