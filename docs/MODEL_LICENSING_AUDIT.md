# FinalCam — Core ML Model & Third-Party Licensing Audit

**Date:** 2027-01-01  
**Policy:** Every model weight and third-party library considered for FinalCam must have a verified upstream repository, explicit license, redistribution permission, and commercial-use permission. Non-commercial, research-only, unclear-license, and AI-assistant-restrictive (`MITNC-1.0`, "No Claude") components are **strictly rejected**.

---

## 1. App Original Source License
- **FinalCam First-Party Code:** **MIT License** (permissive, commercial-safe, clean-room implementation).
- **Initial IPA Footprint Strategy:** Keep the base IPA lean (Apple Native AVFoundation/Metal/Core Image + Apple Vision built-in OS models = 0 MB extra model bloat). Optional Core ML models are downloaded on-demand in **Model Lab**, verified via **SHA-256**, stored in app-managed storage, and support install, update, and deletion.

---

## 2. APPROVED Core ML Models (Permissive, Commercial-Safe, Redistributable)

| Feature Category | Model Name | Upstream Repository | Verified License | Commercial Use | Redistribution | Notes for Model Lab Integration |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **Monocular Depth** | **Depth Anything V2 Small** (`DepthAnythingV2SmallF16`) | `https://huggingface.co/apple/coreml-depth-anything-v2-small` (upstream `DepthAnything/Depth-Anything-V2`) | **Apache-2.0** | **YES** | **YES** | **ONLY the Small variant is Apache-2.0.** Compact (~50 MB FP16), ideal for optional AI depth in Portrait mode. Keep Apache-2.0 notice. |
| **High-Res Portrait & Hair Matting** | **BiRefNet / BiRefNet-Lite / BiRefNet-V2** | `https://github.com/ZhengPeng7/BiRefNet` & `https://github.com/ZhengPeng7/BiRefNet-V2` | **MIT License** | **YES** | **YES** | Author explicitly confirms released weights may be used commercially under MIT. Convert/package Core ML FP16 cleanly with verified SHA-256 and preserve MIT notice. |
| **Portrait Matting (Fast Alternative)** | **MODNet** | `https://github.com/ZHKKKe/MODNet` | **Apache-2.0** | **YES** | **YES** | Lightweight trimap-free portrait matting model; strong speed/quality comparison baseline against Apple Vision and BiRefNet. |
| **Salient Object / Portrait Mask** | **U²-Net / U²-Netp** | `https://github.com/xuebinqin/U-2-Net` | **Apache-2.0** | **YES** | **YES** | Classic lightweight segmentation option (`U²-Netp` ~4.7 MB) for fast low-memory comparison in Model Lab. |
| **19-Class Face / Skin / Hair Parsing** | **BiSeNet Face Parsing** | `https://github.com/zllrunning/face-parsing.PyTorch` | **MIT License** | **YES** | **YES** | Separates skin, hair, brows, eyes, lips, glasses for natural skin smoothing & pore/eye/hair protection. Must convert cleanly from MIT upstream weights (do not rely on unlicensed third-party mirrors). |
| **Optional AI Denoising / Restoration** | **NAFNet** | `https://github.com/megvii-research/NAFNet` | **MIT License** | **YES** | **YES** | Strong candidate for optional tiled AI Night/Low-Light denoising in Model Lab; requires FP16 Core ML tiled conversion and strict on-device Jetsam memory benchmarking before shipping. |

### Built-In Apple Engines (Zero Download, Always Available)
1. **Apple Native Hardware Engine:** `AVDepthData`, `AVPortraitEffectsMatte`, `AVSemanticSegmentationMatte` (`.hair`, `.skin`, `.teeth`, `.glasses`), `CIRAWFilter` — public Apple OS frameworks.
2. **Apple Vision Fallback Engine:** `VNGeneratePersonSegmentationRequest`, `VNGenerateForegroundInstanceMaskRequest`, `VNDetectFaceLandmarksRequest` — built into iOS, zero download size, zero third-party license risk.
3. **Auto Best Selector:** Dynamically selects the highest-quality available engine for the captured photo (e.g., Hardware Depth + Semantic Mattes when present, else installed verified AI model if enabled, else Apple Vision fallback), always disclosing which engine actually ran.

---

## 3. EXPLICITLY REJECTED Components & Models (Do NOT Include)

| Component / Model | Upstream / Source | License / Issue | Reason for Rejection |
| :--- | :--- | :--- | :--- |
| **StylePortCore** | Legacy `FinalCam_Build55` (`Vendor/StylePortCore/`) | **`MITNC-1.0` ("NO CLAUDE")** | Non-standard AI-assistant-restrictive & non-commercial clause. Permanently excluded; zero code reused. |
| **Depth Anything V2 Base / Large / Giant** | `DepthAnything/Depth-Anything-V2` | **`CC-BY-NC-4.0`** | Explicitly **Non-Commercial** only. Only `Small` is Apache-2.0. |
| **Apple Depth Pro & Depth Pro 2** | `apple/ml-depth-pro`, `apple/ml-depth-pro-2` | **Apple AMLR (`LICENSE_MODEL`)** | Model weights restricted to **non-commercial scientific research & academic development** only (and H+ weights are 3.5 GB). |
| **BRIA RMBG (v1.4 / v2.0 / v3.0)** | BRIA AI | **Non-Commercial / Commercial License Required** | Not permissively licensed for free commercial redistribution. |
| **Unverified Third-Party Hugging Face / GitHub Mirrors** | Various | **Unclear / Missing License** | Rejected unless the exact Core ML conversion repo explicitly declares MIT/Apache-2.0/BSD AND matches verified permissive upstream weights. |

---

## 4. Model Lab Verification & Governance Protocol (Phase 9)

1. **Manifest-Driven Downloads:** Every downloadable model entry in `ModelRegistry.json` must record:
   - `id`, `displayName`, `featureCategory`, `version`
   - `upstreamURL`, `licenseSPDX` (`MIT` or `Apache-2.0`), `licenseNoticeText`
   - `downloadURL`, `expectedByteSize`, `sha256`
   - `inputShape`, `outputShape`, `precision` (`FP16`)
2. **Cryptographic Verification:** After download, compute streaming SHA-256 (`CryptoKit.SHA256`) on disk before compiling (`MLModel.compileModel(at:)`). Reject and delete any file whose digest does not match.
3. **Sequential Execution & Memory Release:** Load at most one optional AI model at a time; dereference and release the `MLModel` immediately after inference finishes.
4. **Honest Benchmarking:** Never hardcode or fabricate quality scores or FPS numbers. Record only live on-device measurements (`inferenceMs`, `peakMemoryDeltaMB`, `thermalState`, `computeUnits`) when the user runs a comparison on the same original photo.
