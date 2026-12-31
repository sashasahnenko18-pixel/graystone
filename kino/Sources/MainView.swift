import SwiftUI
import UniformTypeIdentifiers

extension Color {
    static let back = Color(red: 0.035, green: 0.045, blue: 0.075)
    static let card = Color(red: 0.09, green: 0.11, blue: 0.17)
    static let blue2 = Color(red: 0.29, green: 0.53, blue: 1)
    static let rec = Color(red: 0.93, green: 0.2, blue: 0.18)
    static let dim = Color(white: 0.62)
}

struct PreviewView: UIViewRepresentable {
    let camera: Camera
    final class MetalView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
        var metal: CAMetalLayer { layer as! CAMetalLayer }
        override func layoutSubviews() {
            super.layoutSubviews()
            let scale = window?.screen.scale ?? 3
            metal.contentsScale = scale
            metal.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        }
    }
    func makeUIView(context: Context) -> MetalView {
        let view = MetalView()
        view.metal.device = camera.processor.device
        view.metal.pixelFormat = .bgra8Unorm
        view.metal.framebufferOnly = false
        view.metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.backgroundColor = .black
        camera.attach(view.metal)
        return view
    }
    func updateUIView(_ view: MetalView, context: Context) {}
}

enum Control: String, CaseIterable, Identifiable {
    case iso = "ISO", shutter = "ВИТРИМКА", focus = "ФОКУС", white = "БІЛИЙ", tint = "ВІДТІНОК", bias = "EV"
    case strength = "СИЛА", contrast = "КОНТРАСТ", saturation = "НАСИЧЕН."
    var id: String { rawValue }
}

struct MainView: View {
    @ObservedObject var camera: Camera
    @State private var control: Control?
    @State private var importing = false
    @State private var focusPoint: CGPoint?
    @State private var pinchStart: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
            layout {
                VStack(spacing: 6) {
                    header
                    controls
                    stage
                    looks
                }
                side(wide)
            }
            .padding(.horizontal, wide ? 0 : 8)
            #if targetEnvironment(simulator)
            .onChange(of: wide, initial: true) { camera.setPreviewAngle(wide ? 0 : 90) }
            #endif
        }
        .background(Color.back.ignoresSafeArea())
        .foregroundStyle(.white)
        .overlay { if camera.denied { deniedView } }
        .overlay(alignment: .center) { toast }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { if case .success(let url) = $0 { camera.importLUT(url) } }
    }

    // MARK: Верх

    private var header: some View {
        HStack(spacing: 10) {
            Text("\(camera.settings.resolution.rawValue) \(camera.settings.fps)").fontWeight(.semibold)
            Text(camera.settings.codec.rawValue).foregroundStyle(Color.dim)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if camera.recording { Circle().fill(Color.rec).frame(width: 9, height: 9) }
                Text(timecode).font(.system(size: 20, weight: .medium, design: .monospaced))
                    .foregroundStyle(camera.recording ? Color.rec : .white)
                    .accessibilityIdentifier("timecode")
            }
            Spacer(minLength: 0)
            if camera.hot { Image(systemName: "thermometer.high").foregroundStyle(Color.rec).accessibilityLabel("Телефон перегрівається") }
            Text(camera.sourceName).foregroundStyle(Color.dim)
        }
        .font(.system(size: 13)).lineLimit(1).minimumScaleFactor(0.7)
        .frame(height: 30)
    }

    private var timecode: String {
        let total = Int(camera.seconds * Double(camera.settings.fps) + 0.5), fps = camera.settings.fps
        let s = total / fps
        return String(format: "%02d:%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60, total % fps)
    }

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Control.allCases.filter { $0 != .focus || camera.hasFocus }) { item in
                    Button { control = control == item ? nil : item } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.rawValue).font(.system(size: 10, weight: .semibold)).foregroundStyle(control == item ? .white : Color.dim)
                            Text(value(item)).font(.system(size: 15, weight: .medium)).monospacedDigit()
                                .foregroundStyle(control != item && isManual(item) ? Color.blue2 : .white)
                        }
                        .padding(.horizontal, 10).frame(minWidth: 58, minHeight: 44, alignment: .leading)
                        .background(control == item ? Color.blue2 : Color.card, in: .rect(cornerRadius: 7))
                    }
                }
            }
        }
        .frame(height: 44)
    }

    private func isManual(_ c: Control) -> Bool {
        switch c {
        case .iso, .shutter: camera.manualExposure
        case .focus: camera.manualFocus
        case .white, .tint: camera.manualWhite
        case .bias: camera.bias != 0
        case .strength: camera.settings.strength != 1
        case .contrast: camera.settings.contrast != 0
        case .saturation: camera.settings.saturation != 0
        }
    }

    private func value(_ c: Control) -> String {
        func signed(_ v: Float) -> String { v == 0 ? "0" : String(format: "%+.0f", v * 100) }
        switch c {
        case .iso: return "\(Int(camera.manualExposure ? camera.iso : camera.live.iso))"
        case .shutter:
            let t = camera.manualExposure ? camera.shutter : camera.live.shutter
            return t > 0 ? "1/\(Int((1 / t).rounded()))" : "–"
        case .focus: return String(format: "%.2f", camera.manualFocus ? camera.focus : camera.live.focus)
        case .white: return "\(Int((camera.manualWhite ? camera.temperature : camera.live.temperature) / 50) * 50)K"
        case .tint: return "\(Int(camera.manualWhite ? camera.tint : camera.live.tint))"
        case .bias: return String(format: "%+.1f", camera.bias)
        case .strength: return "\(Int(camera.settings.strength * 100))%"
        case .contrast: return signed(camera.settings.contrast)
        case .saturation: return signed(camera.settings.saturation)
        }
    }

    // MARK: Кадр

    private var stage: some View {
        GeometryReader { geo in
            let frame = pictureRect(geo.size)
            ZStack(alignment: .topLeading) {
                PreviewView(camera: camera)
                if camera.settings.grid { GridLines().stroke(.white.opacity(0.35), lineWidth: 0.7).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY) }
                if let p = focusPoint { Rectangle().stroke(Color.blue2, lineWidth: 1.5).frame(width: 70, height: 70).position(p) }
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { point in
                        guard frame.contains(point) else { return }
                        camera.focusAt(CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height))
                        focusPoint = point
                        Task { try? await Task.sleep(for: .seconds(1)); if focusPoint == point { focusPoint = nil } }
                    }
                    .gesture(MagnifyGesture()
                        .onChanged { g in
                            if pinchStart == nil { pinchStart = camera.zoom }
                            camera.zoom = min(max(pinchStart! * g.magnification, 1), 10)
                        }
                        .onEnded { _ in pinchStart = nil })
                VStack(spacing: 6) {
                    Spacer()
                    if let control { slider(control) } else { meters }
                }.padding(6)
            }
        }
        .clipShape(.rect(cornerRadius: 6))
    }

    private func pictureRect(_ size: CGSize) -> CGRect {
        let ratio: CGFloat = size.width > size.height ? 16.0 / 9 : 9.0 / 16
        let w = min(size.width, size.height * ratio), h = w / ratio
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private var meters: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HistogramView(histogram: camera.histogram).frame(width: 92, height: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(camera.hasMic ? "МІКРОФОН" : "БЕЗ ЗВУКУ").font(.system(size: 10, weight: .semibold)).foregroundStyle(camera.hasMic ? .white : Color.rec)
                GeometryReader { g in
                    let level = CGFloat((camera.audioLevel + 60) / 60)
                    ZStack(alignment: .leading) {
                        Rectangle().fill(.white.opacity(0.18))
                        Rectangle().fill(camera.audioLevel > -6 ? Color.rec : camera.audioLevel > -18 ? .yellow : .green).frame(width: g.size.width * level)
                    }
                }.frame(height: 7)
            }.frame(maxWidth: 130)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                if camera.dropped > 0 { Text("втрачено кадрів: \(camera.dropped)").foregroundStyle(Color.rec) }
                Text("\(camera.freeBytes / 1_000_000_000) ГБ").fontWeight(.semibold)
                Text("≈ \(camera.minutesLeft) хв").foregroundStyle(Color.dim)
            }.font(.system(size: 12)).monospacedDigit()
        }
        .padding(8).background(.black.opacity(0.5), in: .rect(cornerRadius: 7))
        .allowsHitTesting(false)
    }

    private func slider(_ c: Control) -> some View {
        HStack(spacing: 10) {
            Group {
                switch c {
                case .iso: Slider(value: Binding(get: { log2(camera.manualExposure ? camera.iso : max(camera.live.iso, 1)) }, set: { goManualExposure(); camera.iso = pow(2, $0) }),
                                  in: log2(camera.isoRange.lowerBound)...log2(camera.isoRange.upperBound))
                case .shutter: Slider(value: Binding(get: { log2(1 / max(camera.manualExposure ? camera.shutter : camera.live.shutter, 1e-5)) }, set: { goManualExposure(); camera.shutter = 1 / pow(2, $0) }),
                                      in: log2(Double(camera.settings.fps))...13)
                case .focus: Slider(value: Binding(get: { camera.manualFocus ? camera.focus : camera.live.focus }, set: { camera.focus = $0; camera.manualFocus = true }), in: 0...1)
                case .white: Slider(value: Binding(get: { camera.manualWhite ? camera.temperature : camera.live.temperature }, set: { goManualWhite(); camera.temperature = $0 }), in: 2500...10000)
                case .tint: Slider(value: Binding(get: { camera.manualWhite ? camera.tint : camera.live.tint }, set: { goManualWhite(); camera.tint = $0 }), in: -100...100)
                case .bias: Slider(value: $camera.bias, in: -3...3)
                case .strength: Slider(value: $camera.settings.strength, in: 0...1)
                case .contrast: Slider(value: $camera.settings.contrast, in: -0.5...0.5)
                case .saturation: Slider(value: $camera.settings.saturation, in: -1...1)
                }
            }.tint(.blue2).accessibilityLabel(c.rawValue)
            if c == .shutter {
                Button("180°") { goManualExposure(); camera.shutter = 1 / Double(camera.settings.fps * 2) }.frame(minWidth: 44, minHeight: 44)
            }
            Button(c.isColor || c == .bias ? "Скинути" : "Авто") { reset(c) }
                .frame(minHeight: 44).foregroundStyle(isManual(c) ? Color.blue2 : Color.dim)
        }
        .font(.system(size: 15, weight: .medium))
        .padding(.horizontal, 12).padding(.vertical, 4).background(.black.opacity(0.7), in: .rect(cornerRadius: 9))
    }

    private func goManualExposure() {
        guard !camera.manualExposure else { return }
        camera.iso = camera.live.iso; camera.shutter = camera.live.shutter; camera.manualExposure = true
    }
    private func goManualWhite() {
        guard !camera.manualWhite else { return }
        camera.temperature = camera.live.temperature; camera.tint = camera.live.tint; camera.manualWhite = true
    }
    private func reset(_ c: Control) {
        switch c {
        case .iso, .shutter: camera.manualExposure = false
        case .focus: camera.manualFocus = false
        case .white, .tint: camera.manualWhite = false
        case .bias: camera.bias = 0
        case .strength: camera.settings.strength = 1
        case .contrast: camera.settings.contrast = 0
        case .saturation: camera.settings.saturation = 0
        }
    }

    // MARK: Фільтри та LUT

    private var looks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("+ LUT", on: false) { importing = true }.accessibilityIdentifier("addLUT")
                ForEach(camera.luts) { lut in
                    chip(lut.name + (lut.isLog ? " · Log" : ""), on: camera.settings.lutID == lut.id) { camera.settings.lutID = lut.id }
                        .contextMenu {
                            Button(lut.isLog ? "Це LUT для Rec.709" : "Це LUT для Apple Log") { camera.setLUT(lut.id, isLog: !lut.isLog) }
                            Button("Видалити", role: .destructive) { camera.removeLUT(lut.id) }
                        }
                }
                ForEach(Look.allCases, id: \.self) { look in
                    chip(look.rawValue, on: camera.settings.lutID == nil && camera.settings.look == look) {
                        var s = camera.settings; s.lutID = nil; s.look = look; camera.settings = s
                    }
                }
            }
        }.frame(height: 40)
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1).frame(maxWidth: 180).fixedSize()
                .padding(.horizontal, 12).frame(height: 40).background(on ? Color.blue2 : Color.card, in: .rect(cornerRadius: 7))
        }
    }

    // MARK: Кнопки

    @ViewBuilder private func side(_ wide: Bool) -> some View {
        let main = wide ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        main {
            menu
            lensMenu
            Spacer(minLength: 0)
            recordButton
            Spacer(minLength: 0)
            tool("LUT", "wand.and.stars", on: camera.settings.bake, label: "Записувати з фільтром") {
                camera.settings.bake.toggle()
                camera.message = camera.settings.bake ? "Фільтр буде у відео" : "Фільтр лише на екрані, у файл піде оригінал"
            }.disabled(camera.recording)
            tool("Світло", "bolt.fill", on: camera.torch, label: "Ліхтарик") { camera.torch.toggle() }.disabled(!camera.hasTorch)
        }
        .frame(width: wide ? 72 : nil, height: wide ? nil : 84)
        .padding(.vertical, wide ? 6 : 0)
    }

    private var recordButton: some View {
        Button { camera.toggleRecording() } label: {
            ZStack {
                Circle().stroke(.white, lineWidth: 3)
                if camera.saving { ProgressView() } else {
                    RoundedRectangle(cornerRadius: camera.recording ? 7 : 32).fill(Color.rec).frame(width: camera.recording ? 30 : 58, height: camera.recording ? 30 : 58)
                }
            }.frame(width: 70, height: 70)
        }
        .disabled(camera.saving)
        .animation(.easeOut(duration: 0.15), value: camera.recording)
        .accessibilityLabel(camera.recording ? "Зупинити запис" : "Почати запис").accessibilityIdentifier("record")
    }

    private func icon(_ title: String, _ symbol: String, on: Bool = false) -> some View {
        VStack(spacing: 3) { Image(systemName: symbol).font(.system(size: 19)); Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1) }
            .foregroundStyle(on ? Color.blue2 : .white).frame(width: 56, height: 52)
    }

    private func tool(_ title: String, _ symbol: String, on: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(title, symbol, on: on) }.accessibilityLabel(label).accessibilityValue(on ? "увімкнено" : "вимкнено")
    }

    private var lensMenu: some View {
        Menu {
            Picker("Об'єктив", selection: $camera.settings.lens) { ForEach(camera.lenses, id: \.self) { Text($0.rawValue) } }
        } label: { icon(camera.zoom > 1.02 ? String(format: "%.1f×", camera.zoom * factor) : camera.settings.lens.rawValue, "camera.aperture") }
        .disabled(camera.recording)
    }
    private var factor: CGFloat { switch camera.settings.lens { case .ultra: 0.5; case .tele: 3; default: 1 } }

    private var menu: some View {
        Menu {
            let s = camera.settings
            Picker("Кодек", selection: $camera.settings.codec) {
                ForEach(Codec.allCases, id: \.self) { c in Text(c == .proRes ? "ProRes HQ – найкраща якість, великі файли" : "HEVC – малі файли").tag(c) }
            }
            Picker("Розмір", selection: $camera.settings.resolution) { ForEach(Resolution.allCases, id: \.self) { Text($0.rawValue) } }
            Picker("Кадрів за секунду", selection: $camera.settings.fps) {
                ForEach([24, 25, 30, 60].filter { camera.modes.contains(Camera.key(s.resolution, $0, s.codec)) }, id: \.self) { Text("\($0) к/с") }
            }.pickerStyle(.menu)
            Toggle("Стабілізація", isOn: $camera.settings.stabilize)
            Toggle("Сітка", isOn: $camera.settings.grid)
            Toggle("Позначати пересвіт", isOn: $camera.settings.clipping)
        } label: { icon("Формат", "slider.horizontal.3") }
        .disabled(camera.recording)
    }

    // MARK: Повідомлення

    @ViewBuilder private var toast: some View {
        if let text = camera.message {
            Text(text).font(.system(size: 15, weight: .medium)).multilineTextAlignment(.center)
                .padding(.horizontal, 18).padding(.vertical, 12).background(.black.opacity(0.85), in: .rect(cornerRadius: 12)).padding(30)
                .allowsHitTesting(false)
                .task(id: text) { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { camera.message = nil } }
        }
    }

    private var deniedView: some View {
        VStack(spacing: 18) {
            Text("Щоб знімати, дозвольте доступ до камери в налаштуваннях.").multilineTextAlignment(.center)
            Button("Відкрити налаштування") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                .buttonStyle(.borderedProminent)
        }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.back)
    }
}

extension Control { var isColor: Bool { [.strength, .contrast, .saturation].contains(self) } }

struct GridLines: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            for i in 1...2 {
                let x = r.width * CGFloat(i) / 3, y = r.height * CGFloat(i) / 3
                p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: r.height))
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: r.width, y: y))
            }
        }
    }
}

struct HistogramView: View {
    let histogram: Histogram
    var body: some View {
        Canvas { context, size in
            context.blendMode = .plusLighter
            // Корінь, щоб один високий стовпчик не сплющив решту
            let top = max(histogram.bins.flatMap { $0 }.max() ?? 1, 1).squareRoot()
            for (bins, color) in zip(histogram.bins, [Color.red, .green, .blue]) {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: size.height))
                for (i, v) in bins.enumerated() { p.addLine(to: CGPoint(x: size.width * CGFloat(i) / 63, y: size.height * (1 - CGFloat(v.squareRoot() / top)))) }
                p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                context.fill(p, with: .color(color.opacity(0.75)))
            }
        }.accessibilityHidden(true)
    }
}
