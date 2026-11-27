import SwiftUI
import MetalKit
import QuantizeCore

// MARK: - Live scene

/// Draws the chosen scene behind the content. It only spends GPU time when someone can see it.
struct SceneBackdrop: NSViewRepresentable {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> Host { Host() }

    func makeNSView(context: Context) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        context.coordinator.attach(to: box)
        return box
    }

    func updateNSView(_ view: NSView, context: Context) {
        let h = context.coordinator
        var f = SceneFrame()
        f.light = scheme == .light
        f.dim = Float(1 - app.sceneStrength)
        f.blur = Float(app.sceneBlur)
        f.saturation = Float(app.sceneSaturation)
        if app.sceneThemed { f.theme = Theme.linear(app.theme) }
        h.settings = Host.Settings(scene: app.sceneKind, frame: f, fps: app.sceneFPS, quality: app.sceneQuality, speed: reduceMotion ? 0 : app.sceneSpeed,
                                   parallax: app.sceneParallax && !reduceMotion, react: app.sceneReacts, yield: app.sceneYields, pauseInBackground: app.scenePauses, busy: app.isWorking, pulse: app.scenePulse)
        h.apply()
    }

    static func dismantleNSView(_ view: NSView, coordinator: Host) { coordinator.stop() }

    @MainActor final class Host: NSObject, MTKViewDelegate {
        struct Settings: Equatable {
            var scene: SceneKind, frame: SceneFrame, fps: Int, quality: String, speed: Double, parallax: Bool, react: Bool, yield: Bool, pauseInBackground: Bool, busy: Bool, pulse: Date
        }
        var settings: Settings?
        private static var shared: SceneRenderer?        // shaders and pipelines are kept between windows
        private var renderer: SceneRenderer?
        private var queue: MTLCommandQueue?
        private var view: MTKView?
        private var shown: SceneKind = .none
        private var time = Double.random(in: 0...120), last = CACurrentMediaTime()
        private var energy: Float = 0, mouse = SIMD2<Float>()
        private let inflight = DispatchSemaphore(value: 2)
        private var governor = SceneGovernor()
        private var observers: [NSObjectProtocol] = []

        func attach(to box: NSView) {
            guard let device = MTLCreateSystemDefaultDevice() else { return }
            if Self.shared == nil { Self.shared = SceneRenderer(device: device, library: Engines.sceneLibrary) }
            guard let r = Self.shared else { return }
            renderer = r; queue = device.makeCommandQueue()
            let v = MTKView(frame: box.bounds, device: device)
            v.colorPixelFormat = .bgra8Unorm_srgb
            v.autoResizeDrawable = false
            v.autoresizingMask = [.width, .height]
            v.framebufferOnly = true
            v.delegate = self
            v.isPaused = true; v.enableSetNeedsDisplay = true
            v.setAccessibilityElement(false)
            (v.layer as? CAMetalLayer)?.maximumDrawableCount = 3
            box.addSubview(v); view = v
            let nc = NotificationCenter.default
            for n in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification, .NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] as [Notification.Name] {
                observers.append(nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.apply() } })
            }
            // The window is not known yet when the view is made.
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        func stop() {
            view?.isPaused = true; view?.delegate = nil
            observers.forEach(NotificationCenter.default.removeObserver); observers = []
        }

        /// Frames per second this moment deserves. 0 = hold the last picture.
        private func targetFPS(_ s: Settings) -> Int {
            guard let w = view?.window, w.occlusionState.contains(.visible), !NSApp.isHidden else { return 0 }
            if s.speed == 0 && !s.parallax { return 0 }
            if s.pauseInBackground && !NSApp.isActive { return 0 }
            let info = ProcessInfo.processInfo
            if info.thermalState == .critical { return 0 }
            if info.thermalState == .serious || info.isLowPowerModeEnabled { return min(15, s.fps) }
            return s.yield && s.busy ? min(12, s.fps) : s.fps
        }

        func apply() {
            guard let s = settings, let v = view else { return }
            let fps = targetFPS(s)
            let run = fps > 0
            if s.scene != shown {
                if shown != .none || s.scene != .none {
                    v.alphaValue = 0
                    NSAnimationContext.runAnimationGroup { $0.duration = 0.7; v.animator().alphaValue = 1 }
                }
                shown = s.scene; governor = SceneGovernor()
            }
            if run {
                v.preferredFramesPerSecond = fps
                if v.isPaused { last = CACurrentMediaTime() }
                v.enableSetNeedsDisplay = false; v.isPaused = false
            } else {
                v.isPaused = true; v.enableSetNeedsDisplay = true; v.needsDisplay = true
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        private func resize(_ v: MTKView, _ s: Settings) {
            let back = v.window?.backingScaleFactor ?? 2
            let k: CGFloat
            switch s.quality { case "eco": k = 1; case "high": k = back; case "ultra": k = back; default: k = min(back, 1.5) }
            let want = CGSize(width: max(16, (v.bounds.width * k).rounded()), height: max(16, (v.bounds.height * k).rounded()))
            if v.drawableSize != want { v.drawableSize = want }
        }

        func draw(in v: MTKView) {
            guard let s = settings, let renderer, let queue, s.scene != .none, v.bounds.width > 8, v.bounds.height > 8 else { return }
            guard inflight.wait(timeout: .now()) == .success else { return }        // the GPU is behind: skip, never queue up
            resize(v, s)
            guard let drawable = v.currentDrawable, let cmd = queue.makeCommandBuffer() else { inflight.signal(); return }
            let now = CACurrentMediaTime(), dt = min(0.1, now - last); last = now
            time += dt * s.speed
            let target: Float = s.react && s.busy ? 1 : 0
            energy += (target - energy) * Float(1 - exp(-dt * 1.2))
            if s.parallax, let w = v.window {
                let p = NSEvent.mouseLocation, r = w.frame
                let want = SIMD2<Float>(Float(max(-1, min(1, (p.x - r.midX) / max(1, r.width / 2)))), Float(max(-1, min(1, (p.y - r.midY) / max(1, r.height / 2)))))
                mouse += (want - mouse) * Float(1 - exp(-dt * 2.5))
            } else { mouse = .zero }
            var f = s.frame
            f.time = time; f.energy = energy; f.mouse = mouse
            f.sincePulse = s.react ? Float(min(100, Date().timeIntervalSince(s.pulse))) : 100
            f.scale = governor.scale
            f.scale = min(1.0, f.scale) * (s.quality == "ultra" ? 1.25 : 1)
            f.detail = s.quality == "eco" || (s.yield && s.busy) ? 0 : 1
            do { try renderer.encode(s.scene, frame: f, into: drawable.texture, commands: cmd) } catch { inflight.signal(); return }
            cmd.present(drawable)
            let sem = inflight
            let budget = 1000 / Double(max(15, v.preferredFramesPerSecond)) * (s.quality == "ultra" ? 0.5 : 0.22)
            cmd.addCompletedHandler { [weak self] c in
                sem.signal()
                let ms = (c.gpuEndTime - c.gpuStartTime) * 1000
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.governor.record(ms, budget: budget); SceneStats.shared.record(ms, scale: self?.governor.scale ?? 1, size: v.drawableSize, fps: v.isPaused ? 0 : v.preferredFramesPerSecond) } }
            }
            cmd.commit()
        }
    }
}

extension SceneFrame: Equatable {
    public static func == (a: SceneFrame, b: SceneFrame) -> Bool {
        a.light == b.light && a.dim == b.dim && a.blur == b.blur && a.saturation == b.saturation && a.theme?.0 == b.theme?.0 && a.theme?.1 == b.theme?.1 && a.theme?.2 == b.theme?.2
    }
}

/// Live numbers for the settings screen.
@MainActor @Observable final class SceneStats {
    static let shared = SceneStats()
    private(set) var gpuMS = 0.0
    private(set) var scale = 1.0
    private(set) var fps = 0
    private(set) var size = CGSize.zero
    @ObservationIgnored private var acc: [Double] = []
    func record(_ ms: Double, scale s: Double, size z: CGSize, fps f: Int) {
        acc.append(ms)
        guard acc.count >= 12 else { return }        // refresh the text about twice a second
        gpuMS = acc.sorted()[acc.count / 2]; acc = []; scale = s; size = z; fps = f
    }
    var load: Double { Double(fps) * gpuMS / 10 }     // percent of one second
}

// MARK: - Readability over a scene

extension View {
    /// A calm panel behind loose text. Without a scene there is nothing to read against, so it draws nothing.
    @ViewBuilder func readableSurface(_ radius: CGFloat = 14) -> some View {
        if Theme.sceneOn && radius > 0 { background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.surface)) } else { self }
    }
}

// MARK: - Picker

struct SceneThumb: View {
    let scene: SceneKind
    @Environment(\.colorScheme) private var scheme
    @MainActor private static var cache: [String: NSImage] = [:]

    var body: some View {
        ZStack {
            if scene == .none {
                Color(nsColor: .windowBackgroundColor)
                RadialGradient(colors: [Theme.indigo.opacity(0.35), .clear], center: .topLeading, startRadius: 0, endRadius: 130)
                RadialGradient(colors: [Theme.violet.opacity(0.25), .clear], center: .topTrailing, startRadius: 0, endRadius: 110)
            } else if let img = image { Image(nsImage: img).resizable().scaledToFill() }
            else { Theme.brand.opacity(0.4) }
        }
    }
    private var image: NSImage? {
        let name = scene.rawValue + (scheme == .light ? "-light" : "")
        if let c = Self.cache[name] { return c }
        guard let u = Engines.resources?.appendingPathComponent("scenes/\(name).jpg"), let i = NSImage(contentsOf: u) else { return nil }
        Self.cache[name] = i; return i
    }
}

struct SceneTile: View {
    @Environment(AppModel.self) private var app
    let scene: SceneKind
    @State private var hover = false

    var body: some View {
        let on = app.sceneKind == scene
        Button { app.scene = scene.rawValue } label: {
            VStack(alignment: .leading, spacing: 6) {
                SceneThumb(scene: scene)
                    .frame(height: 96).frame(maxWidth: .infinity).clipped()
                    .scaleEffect(hover ? 1.05 : 1)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.primary.opacity(0.12)), lineWidth: on ? 3 : 1))
                    .overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white, Theme.accent).padding(6) } }
                VStack(alignment: .leading, spacing: 0) {
                    Text(scene.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(scene.blurb).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.18), value: hover)
        .accessibilityLabel("\(scene.title) scene. \(scene.blurb)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct SceneSettings: View {
    @Environment(AppModel.self) private var app
    private var stats: SceneStats { .shared }

    var body: some View {
        @Bindable var app = app
        Section("3D scene") {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 14) {
                ForEach(SceneKind.allCases) { SceneTile(scene: $0) }
            }
            .padding(.vertical, 4)
            if app.sceneOn {
                slider("Strength", $app.sceneStrength, 0.15...1, "How clearly the scene shows behind your work")
                slider("Blur", $app.sceneBlur, 0...1, "Softens the scene like a lens out of focus")
                slider("Colour", $app.sceneSaturation, 0...1.5, "From greyscale to vivid")
                slider("Speed", $app.sceneSpeed, 0...2, "0 holds a still picture and uses no GPU")
                Toggle("Use my theme’s colours", isOn: $app.sceneThemed)
                Toggle("Move gently with the pointer", isOn: $app.sceneParallax)
                Toggle("React to work: glow while a model runs, ripple when it finishes", isOn: $app.sceneReacts)
                Picker("Change scene", selection: $app.sceneCycle) { Text("Never").tag(0); Text("Every 5 minutes").tag(5); Text("Every 15 minutes").tag(15); Text("Every hour").tag(60) }
            }
        }
        if app.sceneOn {
            Section("Scene performance") {
                Picker("Quality", selection: $app.sceneQuality) { Text("Eco").tag("eco"); Text("Balanced").tag("balanced"); Text("High").tag("high"); Text("Ultra").tag("ultra") }.pickerStyle(.segmented)
                Picker("Frame rate", selection: $app.sceneFPS) { Text("15").tag(15); Text("30").tag(30); Text("60").tag(60) }.pickerStyle(.segmented)
                Toggle("Slow down while a model is working", isOn: $app.sceneYields)
                Toggle("Pause when Quantize AI is in the background", isOn: $app.scenePauses)
                LabeledContent("Right now") {
                    Text(stats.gpuMS == 0 ? "Waiting for the main window" : String(format: "%.1f ms of GPU per frame · %d fps · about %.0f%% of the GPU · %.0f × %.0f%@", stats.gpuMS, stats.fps, stats.load, stats.size.width, stats.size.height, stats.scale < 0.99 ? String(format: " at %.0f%%", stats.scale * 100) : ""))
                        .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        }
    }

    private func slider(_ title: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, _ help: String) -> some View {
        LabeledContent(title) { HStack { Slider(value: v, in: r).frame(width: 220).accessibilityLabel(title); Text("\(Int((v.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing) } }.help(help)
    }
}

/// One frame of the current scene as a picture. Used when the app captures its own window.
struct SceneStill: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        GeometryReader { g in
            if let img = render(g.size) { Image(nsImage: img).resizable() }
        }
    }
    private func render(_ size: CGSize) -> NSImage? {
        guard size.width > 8, size.height > 8, let r = SceneRenderer(library: Engines.sceneLibrary) else { return nil }
        var f = SceneFrame(); f.time = 40; f.light = scheme == .light; f.dim = Float(1 - app.sceneStrength); f.blur = Float(app.sceneBlur); f.saturation = Float(app.sceneSaturation)
        if app.sceneThemed { f.theme = Theme.linear(app.theme) }
        let w = Int(size.width * 1.5), h = Int(size.height * 1.5), tmp = FileManager.default.temporaryDirectory.appendingPathComponent("qai-still-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let (px, _) = try? r.snapshot(app.sceneKind, frame: f, width: w, height: h), (try? ScenePNG.write(px, w, h, to: tmp)) != nil else { return nil }
        return NSImage(contentsOf: tmp)
    }
}
