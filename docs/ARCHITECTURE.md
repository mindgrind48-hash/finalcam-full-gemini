# FinalCam — Technical Architecture, Concurrency & Resource Management

**Version:** 1.0 (Phase 2 — Architecture)  
**Language & Concurrency:** Swift 6.0 (Strict Concurrency Checking: `complete`)  
**Minimum Deployment Target:** iOS 18.0 (with `#available(iOS 26.0, *)` guards for iPhone 17 Pro Max `AVCaptureSmartFramingMonitor` and `supportedDynamicAspectRatios`)  

---

## 1. Modular Target Architecture

FinalCam is structured as an Xcode app target backed by clean, testable local Swift Packages (generated declaratively via `project.yml` / XcodeGen for reproducible Windows → GitHub Actions macOS builds):

```text
FinalCam (App Target — SwiftUI Views, Navigation, Lifecycle)
 ├── SharedCore        (Logging, Telemetry, Thermal/Memory Governor, Math, Edit Recipes, Error Types)
 ├── CameraEngine      (AVFoundation Session Actor, Device Discovery, Controls, Photo/Video/Burst Capture)
 ├── ImagePipeline     (Metal Shaders, Core Image Graph, Accelerate Stats, HDR+, Night, Portrait Bokeh)
 ├── ModelLab          (Model Registry, SHA-256 Downloader, Sequential Core ML Runner, Vision/Native Adapters)
 └── GalleryEditor     (PhotoKit Repository, Sidecar Recipe Store, Non-Destructive Editor, Export & Metadata)
```

### Dependency Rules (Strict Acyclic Graph)
- `SharedCore` depends on **no** other FinalCam modules (Foundation, OSLog, CryptoKit only).
- `CameraEngine`, `ImagePipeline`, `ModelLab`, and `GalleryEditor` depend on `SharedCore`.
- `ImagePipeline` may consume abstract `DepthProvider` / `MattingProvider` protocols defined in `SharedCore` (implemented by `ModelLab` adapters), avoiding circular dependencies.
- `FinalCam` (UI layer) composes all modules via `@MainActor` observable view models and never touches `AVCaptureSession` or `MTLCommandBuffer` directly on the main thread.

---

## 2. Swift 6 Concurrency & Isolation Model

| Domain | Execution Context | Responsibilities & Safety Rules |
| :--- | :--- | :--- |
| **UI & ViewModels** | `@MainActor` | SwiftUI state, gesture handling, HUD updates, preview layer hosting. Zero synchronous I/O, zero `session.startRunning()`, zero image encoding. |
| **Camera Session** | `CameraSessionActor` (custom serial `DispatchSerialQueue` executor) | Owns `AVCaptureSession`, `AVCaptureDevice`, `AVCapturePhotoOutput`, `AVCaptureMovieFileOutput`, and `RotationCoordinator`. All `beginConfiguration()` / `commitConfiguration()` blocks execute serialized on this actor. |
| **Photo & Burst Capture** | `CaptureCoordinator` (`actor`) | Tracks in-flight captures by `Int64` `uniqueID`, enforces bounded frame slots, pairs RAW + HEIF callbacks, and hands completed buffers to `ImagePipeline`. |
| **Metal & Core Image** | `RenderPipelineActor` (`actor`) | Owns single shared `MTLDevice`, `MTLCommandQueue`, compiled `MTLLibrary`, and Metal-backed `CIContext` (`workingColorSpace: extendedLinearDisplayP3`). |
| **AI Model Inference** | `ModelExecutionActor` (`actor`) | Strictly serializes Core ML model loading, tensor shape/stride validation, inference execution, and immediate model unloading. Guarantees **at most 1** optional AI model is resident in memory at any instant. |
| **Storage & PhotoKit** | `PhotoLibraryActor` (`actor`) | Performs `PHPhotoLibrary` writes, metadata inspection via `ImageIO`, and atomic JSON recipe persistence. |

---

## 3. Camera Session Lifecycle State Machine

```text
[.idle]
  ──(requestPermissions)──▶ [.authorizing]
  ──(denied/restricted)──▶ [.unauthorized(reason)]
  ──(granted)────────────▶ [.configuring]
  ──(config succeeded)───▶ [.running(activeDevice, capabilities)]
  ──(sessionInterrupted)─▶ [.interrupted(reason)] ──(interruptionEnded)──▶ [.running]
  ──(backgrounded)───────▶ [.stopped] ──(foregrounded)──▶ [.running]
  ──(unrecoverableError)─▶ [.failed(CameraError)]
```

### Lifecycle Protection Rules
1. Observe `AVCaptureSession.wasInterruptedNotification`, `interruptionEndedNotification`, and `runtimeErrorNotification` to recover gracefully from phone calls, Split View, or hardware resets.
2. On `scenePhase == .background`, stop `AVCaptureSession` asynchronously on `CameraSessionActor`, cancel any active timer or uncommitted burst, and release cached preview textures.
3. On lens switch or format change, wrap all device/output mutations in `session.beginConfiguration()` / `commitConfiguration()`, re-query `DeviceCapabilities`, and clamp/disable unsupported controls immediately so the UI never holds stale ISO, zoom, or ProRAW states.

---

## 4. Bounded Frame Queue & Jetsam Memory Governor

To protect iOS Jetsam limits on 48MP photos and multi-frame HDR/Night bursts:

1. **Bounded Burst Ring Buffer:**
   - Maximum **6 full-resolution frames** permitted in flight during HDR+/Night capture; under `.serious` thermal state or low memory warning, capped dynamically to **3–4 frames**.
   - Frames are accumulated progressively into a single `MTLTexture` (`rgba16Float`) accumulator on GPU and released immediately after alignment/merge rather than holding all raw `CVPixelBuffer`s until the end.
2. **Memory Pressure Handling:**
   - Subscribe to `UIApplication.didReceiveMemoryWarningNotification` and `DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])`.
   - On `.warning`: Purge `CIContext` caches (`clearCaches()`), release non-visible gallery thumbnails, and abort background Model Lab pre-warm.
   - On `.critical`: Abort active HDR+/Night burst or AI inference cleanly, free `MTLTexture` pools, keep basic single-frame shutter operational.
3. **Thermal Governor (`ThermalPolicy`):**
   - `.nominal` / `.fair`: Full resolution (up to 48MP), full burst count (up to 9 streamed frames), all Model Lab engines available.
   - `.serious`: Cap HDR/Night bursts to 4 frames, throttle live preview histogram/focus-peaking cadence to 15 fps, display subtle amber thermal indicator.
   - `.critical`: Disable multi-frame HDR+/Night & AI inference temporarily, fall back to single-frame HEIF/JPEG capture, show clear non-blocking banner explaining thermal cooldown.
4. **Core ML Tensor Shape & Stride Safety:**
   - Every Core ML adapter in `ModelLab` must explicitly inspect `multiArray.shape`, `multiArray.strides`, and `multiArray.dataType` (`float16`, `float32`, `int32`) before reading pointer memory. Never assume row-major contiguous layout (`stride == width`).
5. **Sequential AI Model Lifecycle:**
   - `ModelExecutionActor.run(modelID:on:)` follows a strict `defer` cleanup pattern: load compiled `.mlmodelc` → run prediction → copy result into compact `CVPixelBuffer` (e.g., 1-channel `OneComponent16Half` depth/alpha map) → set `model = nil` before returning.

---

## 5. GitHub Actions Remote Build Architecture (Windows 11 Pro Host)

Since no local Mac/Xcode is available:
- **Project Definition:** `project.yml` (XcodeGen) checked into Git; no brittle hand-edited `.xcodeproj` diffs required from Windows.
- **CI Workflow (`.github/workflows/ios-ci.yml` — created in Phase 3, Batch 3.1):**
  - Runs on `macos-26` (primary) with fallback option `macos-15`.
  - Steps: Checkout → Verify `xcode-select` & SDK versions → Install `xcodegen` → Generate `FinalCam.xcodeproj` → Build & run unit tests (`xcodebuild test` on iOS Simulator) → Build unsigned Release `.app` & package unsigned `.ipa` (`CODE_SIGNING_ALLOWED=NO`) for artifact verification → Upload build log, `.xcresult`, and `.ipa` artifact.
  - Optional signed `.ipa` job triggered only when user configures Apple signing secrets in GitHub repository settings.
