# FinalCam: phases and feature list (inventoried from Build #55's models, settings and screens)

Still photos only. All code is written fresh.

## 1. Capture core: done, not compiled
Lenses 0.5/1/2/4/8/front, HEIF, ProRAW, Bayer RAW, tap focus, exposure bias.

## 2. HDR engines, first set: this build, not compiled
Apple, HDR+ Burst, Deep Stack, Max DR, Highlight Rescue, Night Stack; five looks.
These merge processed frames with global-translation alignment.

## 3. HDR engines, second set
Done, not compiled: tile alignment, merge from RAW (developed to linear RGB), three tone curves,
Water Smooth, Light Trails, Pixel Select, HDR gain map, Night metering, Auto (light level and heat).
Deferred until the app builds and runs on the phone: true Bayer-domain merge, MFSR super-resolution,
tiered and quad merges, ProRAW rescue, hybrid render.

## 4. Portrait
Done, not compiled: Depth Anything V2 Small (Apache-2.0), BiRefNet Lite (MIT, per model card) or Apple
Vision matte, eight bokeh shapes, blur strength, every lens. Saves the original and the portrait.
Still to build: tap to refocus, focal-length simulation, editing blur after capture.
BiSeNet face parsing moves to phase 5, where skin processing uses it.

## 5. Skin and texture
Done, not compiled: Vision face detection, BiSeNet 19-class parsing per face, three-band retouch with
smoothing and texture controls, works with Apple, merge engines and portrait.
Still to build: under-eye, skin tone, detail recovery; grain and halation move to phase 7.

## 6. Pro controls
Done, not compiled: ISO, shutter, focus, white balance and tint, EV, AE/AF lock, pinch zoom, histogram,
zebras, focus peaking, level, grid, self-timer, flash, torch, resolution, volume and Camera Control shutter.
Still to build: priority modes, aspect ratios, Camera Control sliders, burst frame picker.

## 7. Gallery and editor
Vault, non-destructive edits with undo, crop, perspective, LUTs, looks, presets.

## 8. Export and system
Photos export modes, Style/Texture metadata, GPS opt-in, settings, diagnostics, polish.
