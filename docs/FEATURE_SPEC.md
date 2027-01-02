# Feature spec, taken from Build #55 (P = phase in PHASES.md)

Sources read: screen controls, code doc comments, test names, display names. NOT every line of logic.
`Vendor/StylePortCore` was not opened. Nothing listed here is verified as working in Build #55.

## Capture (P1, P6)
- Modes, default mode and lens, resolution presets, aspect ratios (front and back), 18 MP Smart Framing (Center Stage)
- HEIF, ProRAW, Bayer RAW, zero-processing RAW; flash, torch with level (rear), self-timer 3/10 s, front mirroring
- Tap focus, long-press AE/AF lock, pinch zoom, EV, shutter, ISO, manual focus, white balance and tint
- Shutter-priority and ISO-priority metering
- Remote shutter: volume, Action button, Camera Control (zoom, exposure, focus sliders), AirPods click
- Aids: histogram, zebras (>97%), focus peaking, grids (3x3, golden, square), horizon level, rotating icons, live FX preview
- Capability probe per lens, diagnostics log, privacy-stripped report, GPS opt-in

## HDR and night (P2, P3)
- 12 engines: Apple Smart HDR, ProRAW pure, ProRAW + -2.5 EV rescue, HDR+ same-EV, HDR+ multi-EV,
  16-frame ultra stack, 5-frame max-stops bracket, MFSR 1.5x, tiered two-stage fusion, quad merge,
  Poisson selector, hybrid render
- AI auto-route (motion, faces, clipping, heat), AI subject-priority metering, face and sky masks
- 4 enhanced-HDR methods, 5 tone mappers, local tone strength, HDR strength, XDR gain-map export
- Night: adaptive burst planner, exposure caps, thermal limits, Night in portrait (AI depth)
- Burst frame count, exposure strategy, manual per-frame EV with pinned reference, burst frame picker,
  auto or deferred merge, thermal-safe limits
- 48 to 24 MP supersample, deconvolution, zero-sharpening option
- Handheld long exposure: water/crowd averaging, light trails

## Portrait (P4)
- Depth from hardware, otherwise Depth Anything V2 Small; Apple mattes, otherwise Vision masks
- 8 bokeh styles: round, creamy, swirly, hexagonal, triangular, oval cine, oval with flare, mirror ring
  (use neutral names in the new app; the old UI used a lens maker's trademarks)
- Controls: background and foreground blur, falloff, depth strength, edge refinement, virtual focal
  length 24-200 mm, focus range, tap to refocus, highlight boost, rim, swirl, cat-eye, fringe, flare
- Remember or reset bokeh defaults

## Skin and texture (P5)
- Smoothing, texture -soft/+crisp, detail preservation, detail recovery, natural tone, grain, halation
- Exclusions for eyes, brows, lashes, lips, teeth, hair, glasses; estimated masks are flagged
- Identical look in preview and full-size export

## Gallery and editor (P7)
- Vault holding RAW, depth and mattes; undo/redo; hold to compare; zoom and pan; reset; delete
- Exposure, temperature, tint, HDR balance, highlights, shadows, contrast, vibrance, RAW source toggle
- Film looks, .cube LUT import and delete, look intensity
- Crop, straighten, auto vertical perspective; copy and paste recipes; merge later

## Export (P8)
- Export modes, auto-save to Photos, optional auto-delete after export, edited or original
- Import native iPhone HEIC from Photos and export Style/Texture copies (originals untouched),
  keeping date, location, favourite and albums

## Reuse candidates
Pure-math files in `FinalCamCore/Computational` have checks in `FinalCamCoreVerify`, which your
workflow runs: motion metering, frame alignment, exposure fusion, Wiener merge, skin texture,
optical bokeh, HDR radiance math. A passing check is not proof of good photos. Each will be
reviewed when its phase needs it; nothing has been copied yet.
