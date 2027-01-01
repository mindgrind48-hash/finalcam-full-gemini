# FinalCam — Core Data Models & Non-Destructive Recipe Schema

**Version:** 1.0 (Phase 2 — Architecture)  
**Design Principles:** `Sendable`, `Codable`, versioned schemas, original-asset immutability, zero fabricated telemetry, and runtime-discovered hardware bounds.

---

## 1. Runtime Hardware Capability Models (`SharedCore` / `CameraEngine`)

Every UI control binds strictly to a live `CameraCapabilitiesSnapshot` emitted by `CameraSessionActor` whenever the active device or format changes.

```swift
public struct CameraCapabilitiesSnapshot: Sendable, Equatable {
    public let deviceUniqueID: String
    public let position: CameraPosition          // .back, .front
    public let activeLensName: String            // e.g. "Triple Camera", "Fusion Main"
    public let physicalApertureFNumber: Float    // Read from AVCaptureDevice.lensAperture (fixed)
    public let minZoomFactor: CGFloat
    public let maxZoomFactor: CGFloat
    public let switchOverZoomFactors: [CGFloat]  // Dynamically from virtualDeviceSwitchOverVideoZoomFactors
    public let supportedPhotoDimensions: [PixelDimensions]
    public let supportedPhotoFormats: Set<PhotoCaptureFormat>
    public let isAppleProRAWSupported: Bool
    public let isBayerRAWSupported: Bool
    public let isDepthDeliverySupported: Bool
    public let isPortraitEffectsMatteSupported: Bool
    public let supportedSemanticMatteTypes: Set<SemanticMatteKind>
    public let supportsManualFocus: Bool
    public let supportsCustomExposure: Bool
    public let isoRange: ClosedRange<Float>?
    public let exposureDurationRangeSeconds: ClosedRange<Double>?
    public let supportsManualWhiteBalance: Bool
    public let supportsFlash: Bool
    public let supportsTorch: Bool
    public let supportedDynamicAspectRatios: [AspectRatioOption] // iOS 26+ front sensor
    public let supportedVideoModes: [VideoModeCapability]
}
```

### Enumerations
- `PhotoCaptureFormat`: `.heif`, `.jpeg`, `.bayerRAW`, `.appleProRAW` (never conflated).
- `CaptureMode`: `.photo`, `.portrait`, `.night`, `.hdrPlus`, `.video`.
- `ProcessingEngineChoice`: `.autoBest`, `.appleNative`, `.appleVision`, `.coreML(modelID: String)`.
- `AspectRatioOption`: `.fourByThree`, `.sixteenByNine`, `.oneByOne`, `.dynamicFront`.

---

## 2. Capture Request & Verified Asset Metadata

```swift
public struct CaptureRequest: Sendable {
    public let id: UUID
    public let mode: CaptureMode
    public let format: PhotoCaptureFormat
    public let saveSimultaneousHEIF: Bool
    public let targetDimensions: PixelDimensions
    public let flashMode: FlashSetting
    public let aspectRatio: AspectRatioOption
    public let portraitSimulatedFNumber: Float?   // Nil outside Portrait mode
    public let enginePreferences: EnginePreferences
}

public struct VerifiedPhotoMetadata: Sendable, Codable, Equatable {
    public let containerUTI: String               // Actual ImageIO UTI (e.g. "public.heic", "com.adobe.raw-image")
    public let verifiedFormat: PhotoCaptureFormat // Derived strictly from UTI + DNG/ProRAW tags
    public let width: Int
    public let height: Int
    public let bitDepth: Int
    public let colorSpaceName: String             // e.g. "Display P3"
    public let iso: Float?
    public let exposureDurationSeconds: Double?
    public let physicalApertureFNumber: Float?
    public let focalLength35mm: Int?
    public let hasHardwareDepth: Bool
    public let hasPortraitMatte: Bool
    public let capturedAt: Date
}
```

---

## 3. Non-Destructive Edit Recipe Schema (Versioned JSON Sidecar)

Original captured files in PhotoKit (or FinalCam's local vault) are **never overwritten**. All adjustments are persisted as a small, versioned JSON `EditRecipe` linked to the original `PHAsset.localIdentifier` (and exported cleanly on demand).

```swift
public struct EditRecipe: Sendable, Codable, Equatable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let assetLocalIdentifier: String
    public let createdAt: Date
    public var updatedAt: Date

    // Light & Tone (linear Display P3 working space)
    public var exposureEV: Float          // -3.0 ... +3.0, default 0.0
    public var highlights: Float          // -1.0 ... +1.0, default 0.0
    public var shadows: Float             // -1.0 ... +1.0, default 0.0
    public var contrast: Float            // -1.0 ... +1.0, default 0.0
    public var blackPoint: Float          // -0.5 ... +0.5, default 0.0

    // Color
    public var temperatureKelvinOffset: Float // -2500 ... +2500, default 0.0
    public var tintOffset: Float              // -100 ... +100, default 0.0
    public var vibrance: Float                // -1.0 ... +1.0, default 0.0
    public var saturation: Float              // -1.0 ... +1.0, default 0.0

    // Detail & Natural Skin/Texture Protection
    public var sharpeningAmount: Float        // 0.0 ... 1.0, default 0.0
    public var noiseReductionLuminance: Float // 0.0 ... 1.0, default 0.0
    public var noiseReductionChroma: Float    // 0.0 ... 1.0, default 0.0
    public var filmGrainAmount: Float         // 0.0 ... 1.0, default 0.0
    public var skinSmoothingAmount: Float     // 0.0 ... 0.65 (capped to prevent plastic skin), default 0.0
    public var textureProtection: Float       // 0.0 ... 1.0 (protects pores/hair), default 0.85

    // Portrait (Simulated Depth of Field)
    public var portraitEnabled: Bool
    public var simulatedApertureFNumber: Float // 1.4 ... 16.0 (explicitly simulated)
    public var focusPointNormalized: NormalizedPoint?
    public var bokehBladeCount: Int           // 0 = circular, 6 = hexagonal

    // Engine & Model Selection used to render depth/matting/denoising
    public var depthEngine: ProcessingEngineChoice
    public var mattingEngine: ProcessingEngineChoice
    public var faceParsingEngine: ProcessingEngineChoice
    public var denoisingEngine: ProcessingEngineChoice
}
```

### Undo / Redo Stack
- `EditHistoryStack` stores immutable `EditRecipe` snapshots (bounded to 50 steps) with `undo()`, `redo()`, `canUndo`, `canRedo`, and `revertToOriginal()`.

---

## 4. Model Lab Manifest & Live Telemetry Models (`ModelLab`)

```swift
public struct AIModelDescriptor: Sendable, Codable, Identifiable, Equatable {
    public let id: String                         // e.g. "depth-anything-v2-small-fp16"
    public let displayName: String
    public let featureCategory: ModelFeatureCategory // .depth, .portraitMatting, .faceParsing, .denoising
    public let version: String
    public let upstreamRepositoryURL: URL
    public let licenseSPDX: String                // Strictly "MIT", "Apache-2.0", or "BSD-3-Clause"
    public let licenseNotice: String
    public let downloadURL: URL
    public let expectedByteSize: Int64
    public let expectedSHA256: String             // Verified via CryptoKit before MLModel compilation
    public let expectedInputShape: [Int]
    public let expectedOutputShape: [Int]
    public let precision: String                  // e.g. "FP16"
}

public struct ModelBenchmarkMeasurement: Sendable, Codable, Identifiable, Equatable {
    public let id: UUID
    public let assetLocalIdentifier: String
    public let engine: ProcessingEngineChoice
    public let measuredAt: Date
    public let modelLoadMs: Double                // Real ContinuousClock measurement
    public let inferenceMs: Double                // Real ContinuousClock measurement
    public let postProcessMs: Double
    public let peakMemoryDeltaMB: Double          // Real mach task_vm_info delta
    public let thermalState: String               // ProcessInfo.thermalState at run time
    public let computeUnitsUsed: String           // e.g. "cpuAndNeuralEngine"
    public let outputDimensions: PixelDimensions
}
```

> **Zero Fabricated Metrics Rule:** `ModelBenchmarkMeasurement` objects are instantiated **only** by the live benchmark runner after executing an actual inference pass on-device. No default, mock, or estimated benchmark numbers are ever shipped in the app.
