import SwiftUI

struct CameraScreen: View {
    enum Panel: String, CaseIterable, Identifiable {
        case process = "Process", manual = "Manual", tools = "Tools"
        var id: String { rawValue }
    }

    @StateObject private var camera = CameraModel()
    @Environment(\.scenePhase) private var phase
    @State private var bias: Float = 0
    @State private var panel: Panel?
    @State private var grid = false
    @State private var level = false
    @State private var showHistogram = false
    @State private var zebras = false
    @State private var peaking = false
    @State private var torch = false

    var body: some View {
        VStack(spacing: 10) {
            Picker("Format", selection: $camera.format) {
                ForEach(camera.formats) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)

            viewfinder

            Text(camera.status).font(.caption).foregroundStyle(.secondary).lineLimit(2)

            HStack {
                ForEach(Panel.allCases) { item in
                    Button(item.rawValue) { panel = panel == item ? nil : item }
                        .buttonStyle(.bordered)
                        .tint(panel == item ? .yellow : .white)
                }
            }
            .font(.footnote)

            if let panel {
                ScrollView {
                    VStack(spacing: 8) {
                        switch panel {
                        case .process: processPanel
                        case .manual: manualPanel
                        case .tools: toolsPanel
                        }
                    }
                }
                .frame(maxHeight: 190)
                .disabled(camera.busy)
            }

            HStack(spacing: 6) {
                ForEach(camera.lenses) { lens in
                    Button(lens.rawValue) {
                        bias = 0
                        torch = false
                        camera.select(lens)
                    }
                    .font(.footnote.bold())
                    .buttonStyle(.bordered)
                    .tint(camera.lens == lens ? .yellow : .white)
                }
            }

            Button(action: camera.shutter) {
                Circle().fill(camera.busy ? Color.gray : Color.white).frame(width: 70, height: 70)
            }
            .disabled(camera.busy)
            .accessibilityLabel("Take photo")
        }
        .padding(.horizontal)
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { camera.start() }
        .onChange(of: phase) { _, value in
            if value == .active { camera.start() } else if value == .background { camera.stop() }
        }
    }

    // The frame is 3:4, the shape of the photo, so overlays line up with the picture.
    private var viewfinder: some View {
        ZStack {
            PreviewView(session: camera.session,
                        onTap: { camera.focus(at: $0) },
                        onLongPress: { camera.lock(at: $0) },
                        onPinch: { camera.pinch(scale: $0, began: $1) },
                        onShutter: { camera.shutter() })
            if let overlay = camera.overlay, zebras || peaking {
                Image(decorative: overlay, scale: 1).resizable().allowsHitTesting(false)
            }
            if grid { Grid3().stroke(Color.white.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false) }
            if level {
                Rectangle()
                    .fill(abs(camera.roll) < 1 ? Color.green : Color.white)
                    .frame(width: 120, height: 1.5)
                    .rotationEffect(.degrees(-camera.roll))
                    .allowsHitTesting(false)
            }
            if showHistogram {
                Histogram(values: camera.histogram)
                    .fill(Color.white.opacity(0.8))
                    .frame(width: 100, height: 50)
                    .background(Color.black.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(6)
                    .allowsHitTesting(false)
            }
            if camera.countdown > 0 {
                Text("\(camera.countdown)").font(.system(size: 96, weight: .bold))
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
    }

    @ViewBuilder private var processPanel: some View {
        if camera.format != .heif {
            Text("RAW formats are saved exactly as captured.").font(.caption)
        } else {
            Toggle("Portrait (AI depth)", isOn: $camera.portrait)
            if camera.portrait {
                HStack {
                    Picker("Bokeh", selection: $camera.portraitSettings.style) {
                        ForEach(BokehStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Matte", selection: $camera.portraitSettings.matte) {
                        ForEach(MatteModel.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                labelled("Blur", Slider(value: $camera.portraitSettings.strength, in: 0.1...1))
            }
            Toggle("Skin retouch", isOn: $camera.retouch)
            if camera.retouch {
                labelled("Smooth", Slider(value: $camera.skin.smoothing, in: 0...1))
                labelled("Texture", Slider(value: $camera.skin.texture, in: -1...1))
            }
            if !camera.portrait {
                HStack {
                    Picker("Engine", selection: $camera.engine) {
                        ForEach(HDREngine.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if camera.engine != .apple {
                        Picker("Look", selection: $camera.look) {
                            ForEach(Look.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
                if camera.engine != .apple {
                    Picker("Curve", selection: $camera.toneMapper) {
                        ForEach(ToneMapper.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if camera.formats.contains(.bayer) { Toggle("Merge from RAW", isOn: $camera.mergeFromRAW) }
                    Toggle("HDR gain map", isOn: $camera.gainMap)
                }
            }
        }
    }

    @ViewBuilder private var manualPanel: some View {
        labelled("EV \(String(format: "%+.1f", bias))", Slider(value: $bias, in: -3...3)
            .onChange(of: bias) { _, value in camera.setExposureBias(value) })

        Toggle("Manual exposure (single shot)", isOn: manualBinding(\.exposure))
        if camera.manual.exposure {
            labelled("ISO \(Int(camera.manual.iso))",
                     Slider(value: manualBinding(\.iso), in: camera.limits.minISO...camera.limits.maxISO))
            // The slider is logarithmic, so that fast shutter speeds are usable.
            labelled("1/\(Int((1 / camera.manual.shutter).rounded()))", Slider(
                value: Binding(get: { log2(camera.manual.shutter) },
                               set: { camera.manual.shutter = pow(2, $0); camera.applyManual() }),
                in: log2(camera.limits.minShutter)...log2(camera.limits.maxShutter)))
        }
        Toggle("Manual focus", isOn: manualBinding(\.focus))
        if camera.manual.focus {
            labelled("Focus", Slider(value: manualBinding(\.lensPosition), in: 0...1))
        }
        Toggle("Manual white balance", isOn: manualBinding(\.whiteBalance))
        if camera.manual.whiteBalance {
            labelled("\(Int(camera.manual.kelvin)) K", Slider(value: manualBinding(\.kelvin), in: 2500...8000))
            labelled("Tint", Slider(value: manualBinding(\.tint), in: -50...50))
        }
    }

    @ViewBuilder private var toolsPanel: some View {
        Picker("Resolution", selection: $camera.megapixels) {
            ForEach(camera.resolutions, id: \.self) { Text("\($0) MP").tag($0) }
        }
        .pickerStyle(.segmented)
        .onChange(of: camera.megapixels) { _, value in camera.setResolution(value) }
        Picker("Self-timer", selection: $camera.timer) {
            Text("Timer off").tag(0)
            Text("3 s").tag(3)
            Text("10 s").tag(10)
        }
        .pickerStyle(.segmented)
        Toggle("Flash (single shots)", isOn: $camera.flash)
        Toggle("Torch", isOn: $torch).onChange(of: torch) { _, value in camera.setTorch(value) }
        Toggle("Grid", isOn: $grid)
        Toggle("Level", isOn: $level)
        Toggle("Histogram", isOn: $showHistogram)
        Toggle("Highlight zebras", isOn: $zebras)
            .onChange(of: zebras) { _, value in camera.setAids(zebras: value, peaking: peaking) }
        Toggle("Focus peaking", isOn: $peaking)
            .onChange(of: peaking) { _, value in camera.setAids(zebras: zebras, peaking: value) }
    }

    private func labelled(_ title: String, _ control: some View) -> some View {
        HStack {
            Text(title).font(.caption.monospacedDigit()).frame(width: 72, alignment: .leading)
            control
        }
    }

    private func manualBinding<T>(_ key: WritableKeyPath<ManualSettings, T>) -> Binding<T> {
        Binding(get: { camera.manual[keyPath: key] },
                set: {
                    camera.manual[keyPath: key] = $0
                    camera.applyManual()
                })
    }
}

private struct Grid3: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 1...2 {
            let x = rect.width * CGFloat(i) / 3, y = rect.height * CGFloat(i) / 3
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: rect.height))
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: rect.width, y: y))
        }
        return path
    }
}

private struct Histogram: Shape {
    let values: [Float]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard !values.isEmpty else { return path }
        let width = rect.width / CGFloat(values.count)
        for (i, value) in values.enumerated() {
            let height = rect.height * CGFloat(value)
            path.addRect(CGRect(x: CGFloat(i) * width, y: rect.height - height, width: width, height: height))
        }
        return path
    }
}
