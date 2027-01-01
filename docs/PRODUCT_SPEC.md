# FinalCam — Product Specification & UI/UX Plan

**Version:** 1.0 (Phase 2 — Architecture)  
**Target Device:** iPhone 17 Pro Max (6.86" Super Retina XDR, ProMotion 120Hz, iOS 26+)  
**Bundle Identifier:** `com.mindgrind.freshcam`  

---

## 1. Product Vision & Quality Standard

FinalCam is a clean-room, precision iOS camera and computational photography application engineered for iPhone 17 Pro Max. Its design goal is **natural, DSLR-like photography** with transparent engineering:
- Realistic depth separation and smooth optical-style bokeh with preserved hair strands and facial pores.
- Clean highlight roll-off and shadow detail in Display P3 linear working space.
- Zero "plastic skin" over-smoothing, zero fake RAW/ProRAW badges, zero claims of physical aperture movement, and zero claims of accessing Apple's private Camera pipeline.
- Every visible control is either dynamically supported by the active hardware format or clearly disabled with an inline hardware explanation.

---

## 2. Information Architecture & Screen Map

FinalCam consists of **five primary surfaces**, all reachable in 1–2 taps from the viewfinder:

1. **Camera Viewfinder (Primary Screen)**
   - Full-bleed hardware-accelerated `AVCaptureVideoPreviewLayer` (zero main-thread frame copies).
   - **Top Utility Bar:** Flash mode (Auto/On/Off/Torch), Photo Format pill (`HEIF` / `JPEG` / `RAW` / `ProRAW` — dynamically filtered), Resolution pill (`12MP` / `24MP` / `48MP` — dynamically filtered), Aspect Ratio (`4:3` / `16:9` / `1:1` / Front Dynamic), Timer (`Off` / `3s` / `10s`), Thermal/Memory Status dot (visible only when `.serious` or `.critical`), and Settings/Model Lab shortcut.
   - **Viewfinder Overlays:** Tap-to-focus & exposure reticle with vertical EV drag slider, AF/AE Lock badge, optional Rule-of-Thirds / Square / Level horizon grid, live focus peaking toggle (when manual focus is active), and Front Center Stage Smart Framing toggle (iOS 26+ when `supportedDynamicAspectRatios` is non-empty).
   - **Pro Controls Drawer (Collapsible):** Manual Focus slider (`0.0–1.0` lens position), Exposure Bias (EV), Manual ISO & Shutter Speed (with live meter readout), Manual White Balance (Kelvin + Tint), and Simulated Aperture slider (`ƒ/1.4–ƒ/16`, explicitly labeled *"Simulated Depth of Field"* in Portrait mode).
   - **Zoom Pill Strip:** Dynamically generated from `virtualDeviceSwitchOverVideoZoomFactors` and physical lenses (e.g., `0.5x`, `1x`, `2x`, `4x`, `8x` on iPhone 17 Pro Max) with smooth pinch-to-zoom and optical-quality readout.
   - **Mode Selector Carousel:** `PHOTO` | `PORTRAIT` | `NIGHT` | `HDR+` | `VIDEO` | `MODEL LAB`.
   - **Bottom Capture Dock:** Recent photo thumbnail (opens Gallery), tactile Shutter / Record button (with burst/capture progress ring), and Front/Rear camera flip button.

2. **Gallery Browser**
   - Fast PhotoKit-backed grid filtered to **FinalCam Album** (with toggle for All Photos).
   - Accurate format badges derived from actual ImageIO UTI & metadata (`HEIF`, `JPEG`, `RAW`, `ProRAW`, `HDR+`, `NIGHT`, `PORTRAIT`, `VIDEO`).
   - Selection mode for batch export, delete, or opening in **Model Lab Comparison**.

3. **Photo Detail & Non-Destructive Editor**
   - Full-resolution Display P3 Metal/Core Image preview.
   - **Press-and-hold** anywhere on the image for instant **Original vs. Edited** comparison.
   - **Undo / Redo** stack with step counter and **Revert to Original** action (original asset bytes are never modified).
   - **Tool Tabs:**
     - *Light & Tone:* Exposure, Highlights, Shadows, Contrast, Black Point, White Point.
     - *Color:* Temperature, Tint, Natural Vibrance, Saturation.
     - *Detail & Skin:* Edge-Aware Sharpening, Luminance/Chroma NR, Optical Film Grain, Natural Skin Balance (with explicit Pore/Hair Texture Protection slider).
     - *Portrait Depth:* Simulated Aperture (`ƒ/1.4–ƒ/16`), Focus Point tap-to-refocus, Bokeh Shape (Circular / 6-Blade), Hair-Edge Refinement.
     - *Engine / Model:* Re-process the same original photo with Apple Native, Apple Vision, or an installed Model Lab AI model.
   - **Metadata Inspector Sheet:** Verified EXIF, TIFF, DNG/ProRAW tags, lens focal length, ISO, shutter speed, pixel dimensions, color space, and processing engine telemetry.
   - **Export Sheet:** Save non-destructive copy or export flattened HEIF/JPEG/PNG/DNG with preserved EXIF/GPS/Display P3 profile.

4. **Model Lab**
   - **Per-Feature Engine Picker:** Separate selectable engines for *Depth Estimation*, *Portrait & Hair Matting*, *Face/Skin Parsing*, and *Low-Light Denoising*:
     - `Auto Best` (transparently displays which concrete engine it selects)
     - `Apple Native` (Hardware `AVDepthData` / Semantic Mattes / `CIRAWFilter`)
     - `Apple Vision` (Built-in OS segmentation/matting fallback)
     - `Optional AI Models` (Verified permissive Core ML downloads)
   - **Model Manager:** Downloadable model catalog showing exact upstream repository, SPDX license (`MIT` / `Apache-2.0`), full license notice viewer, file size, expected SHA-256 digest, download progress, verification status, Update, and Delete controls.
   - **Side-by-Side Comparison & Live Benchmark:** Select any original photo from Gallery, run two or more engines sequentially (releasing memory between runs), view split-screen/swipe comparison, and inspect **actual measured telemetry** (`inferenceMs`, `peakMemoryDeltaMB`, `thermalState`, `computeUnits`). Never displays synthetic or hardcoded scores.

5. **Settings & Diagnostics**
   - Capture defaults (Default Format, ProRAW bit depth, Simultaneous RAW+HEIF, Grid/Level, Location tagging, Mirror Front Camera).
   - Hardware Capability Report (live readout of all discovered `AVCaptureDevice`s, supported dimensions, ProRAW status, depth formats, and video codecs on the current device).
   - Storage & Cache manager (Model Lab disk usage, temporary scratch cleanup).
   - License & Third-Party Notices viewer (`MIT` app license + all upstream notices).

---

## 3. Control Availability & Honesty Rules

| Control | Dynamic Availability Check | Disabled Behavior |
| :--- | :--- | :--- |
| **Apple ProRAW** | `photoOutput.isAppleProRAWSupported` && `!isBracketMode` | Disabled with tooltip: *"Not supported on active lens/mode (ProRAW cannot combine with multi-frame bracket)."* |
| **48MP Capture** | `activeFormat.supportedMaxPhotoDimensions` contains `>= 8064x6048` | Falls back to highest supported dimension; pill reflects real MP. |
| **Manual Focus** | `device.isLockingFocusWithCustomLensPositionSupported` | Hidden or disabled with explanation on fixed-focus devices. |
| **Manual ISO / Shutter** | `device.isExposureModeSupported(.custom)` | Clamped strictly to `activeFormat.minISO...maxISO` and `minExposureDuration...maxExposureDuration`. |
| **Simulated Aperture** | Portrait mode active (Hardware Depth, Vision, or AI Depth available) | Label always says **"Simulated Aperture"**; never claims physical aperture adjustment. |
| **Front Dynamic Framing** | iOS 26+ && `!activeFormat.supportedDynamicAspectRatios.isEmpty` | Hidden on devices/formats without dynamic aspect ratios. |
| **4K 120fps / ProRes** | `activeFormat.videoSupportedFrameRateRanges` & `availableVideoCodecTypes` | Disabled with explanation if external USB-C storage is required and absent. |
