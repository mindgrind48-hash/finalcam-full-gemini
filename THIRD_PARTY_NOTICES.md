# Third-Party Notices & License Compliance — FinalCam v1.0.0

## FinalCam First-Party Source Code
FinalCam original source code is licensed under the **MIT License** (see `LICENSE`).

## Clean-Room Compliance Statement
- **Zero `MITNC-1.0` / "No Claude" / AI-assistant-restrictive code** is included in FinalCam.
- **Zero `CC-BY-NC` or research-only model weights** (including Depth Anything V2 Base/Large/Giant and Apple Depth Pro / Depth Pro 2) are included or distributed by FinalCam.
- **Zero third-party source code or binary model weights** are bundled inside the base FinalCam v1.0.0 IPA; the base app relies strictly on public Apple system frameworks (SwiftUI, AVFoundation, Metal, Core Image, Vision, PhotoKit, CryptoKit).

## Verified Upstream Licenses for Optional On-Demand Model Lab Downloads

When optional Core ML models are downloaded by the user in Model Lab, FinalCam enforces a permissive allowlist (`MIT`, `Apache-2.0`, `BSD-3-Clause`, `BSD-2-Clause`, `Apple System Framework`), verifies SHA-256 checksums, and displays/preserves the exact upstream license notices below:

1. **Depth Anything V2 Small (Core ML)**
   - Upstream: `https://huggingface.co/apple/coreml-depth-anything-v2-small` / `DepthAnything/Depth-Anything-V2` (Small variant only; Base/Large/Giant excluded)
   - License: Apache License 2.0 (`Apache-2.0`)
2. **BiRefNet / BiRefNet-V2**
   - Upstream: `https://github.com/ZhengPeng7/BiRefNet` / `https://github.com/ZhengPeng7/BiRefNet-V2`
   - Copyright (c) 2025 Peng Zheng
   - License: MIT License (`MIT`)
3. **MODNet**
   - Upstream: `https://github.com/ZHKKKe/MODNet`
   - License: Apache License 2.0 (`Apache-2.0`)
4. **U²-Net**
   - Upstream: `https://github.com/xuebinqin/U-2-Net`
   - License: Apache License 2.0 (`Apache-2.0`)
5. **BiSeNet Face Parsing (`face-parsing.PyTorch`)**
   - Upstream: `https://github.com/zllrunning/face-parsing.PyTorch`
   - License: MIT License (`MIT`)
6. **NAFNet**
   - Upstream: `https://github.com/megvii-research/NAFNet`
   - License: MIT License (`MIT`)
