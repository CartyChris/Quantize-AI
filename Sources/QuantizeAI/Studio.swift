#if QAI_SERVER
import Foundation
import Observation
#else
import SwiftUI
import WebKit
#endif
import QuantizeCore

#if !QAI_SERVER
// MARK: - Floating AI activity box

/// Draggable, always on top. Collapsed it is a one-line status; expanded it shows every thought, tool call and result.
struct ActivityHUD: View {
    @Environment(AppModel.self) private var app
    @AppStorage("hud.x") private var savedX = 0.0
    @AppStorage("hud.y") private var savedY = -76.0
    @AppStorage("hud.w") private var width = 460.0
    @AppStorage("hud.h") private var height = 440.0
    @GestureState private var drag: CGSize = .zero
    @State private var resizeStart: CGSize?
    @State private var showJobs = false

    var body: some View {
        let c = app.activity
        GeometryReader { geo in
            if app.hudEnabled, !c.dismissed, let job = c.current {
                let w = c.expanded ? min(width, geo.size.width - 24) : 320
                let h = c.expanded ? min(height, geo.size.height - 24) : 66
                let x = clamp(savedX + drag.width, -(geo.size.width - w - 24), 0)
                let y = clamp(savedY + drag.height, -(geo.size.height - h - 24), 0)
                VStack(spacing: 0) {
                    header(job, c)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                            .updating($drag) { v, s, _ in s = v.translation }
                            .onEnded { v in
                                savedX = clamp(savedX + v.translation.width, -(geo.size.width - w - 24), 0)
                                savedY = clamp(savedY + v.translation.height, -(geo.size.height - h - 24), 0)
                            })
                        .onTapGesture(count: 2) { toggle(c) }
                    if c.expanded { Divider().opacity(0.5); details(job, c) }
                }
                .frame(width: w, height: h, alignment: .top)
                .floatingGlass(cornerRadius: c.expanded ? 20 : 24)
                .shadow(color: .black.opacity(0.22), radius: 20, y: 8)
                .overlay(alignment: .bottomTrailing) { if c.expanded { grip } }
                .offset(x: x, y: y)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(12)
                .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: c.expanded)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: c.dismissed)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: c.current?.id)
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, min(lo, hi)), max(lo, hi)) }
    private func toggle(_ c: ActivityCenter) { c.expanded.toggle() }

    private var grip: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary).padding(7).contentShape(Rectangle())
            .gesture(DragGesture(coordinateSpace: .global).onChanged { v in
                let s = resizeStart ?? CGSize(width: width, height: height); resizeStart = s
                width = max(340, s.width + v.translation.width); height = max(220, s.height + v.translation.height)
                savedX = min(0, savedX); savedY = min(0, savedY)
            }.onEnded { _ in resizeStart = nil })
            .help("Resize")
    }

    private func header(_ job: ActivityCenter.Job, _ c: ActivityCenter) -> some View {
        HStack(spacing: 11) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 3)
                if job.running {
                    if let p = job.progress {
                        Circle().trim(from: 0, to: max(0.03, p)).stroke(Theme.brand, style: StrokeStyle(lineWidth: 3, lineCap: .round)).rotationEffect(.degrees(-90)).animation(.easeOut(duration: 0.3), value: p)
                    } else { Spinner() }
                    Image(systemName: "sparkles").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.brand)
                } else {
                    Image(systemName: job.ok ? "checkmark" : "exclamationmark").font(.system(size: 13, weight: .bold)).foregroundStyle(job.ok ? Theme.fit(.comfortable) : Theme.fit(.tight))
                }
            }
            .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    if !job.provider.isEmpty { Text(job.provider).foregroundStyle(Theme.accent); Text("·") }
                    Text(job.note.isEmpty ? (job.running ? "Working…" : "Done") : job.note).lineLimit(1)
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            TimelineView(.periodic(from: .now, by: 1)) { t in
                Text(Fmt.duration((job.finishedAt ?? t.date).timeIntervalSince(job.startedAt))).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            Button { toggle(c) } label: { Image(systemName: c.expanded ? "chevron.down" : "chevron.up").font(.system(size: 11, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help(c.expanded ? "Collapse" : "Show every step")
            Button { c.dismissed = true } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.tertiary).help("Hide until the next task")
        }
        .padding(.horizontal, 14)
        .frame(height: 66)
    }

    private func details(_ job: ActivityCenter.Job, _ c: ActivityCenter) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(c.jobs.reversed()) { j in Button { c.focus = j.id } label: { Label(String(j.title.prefix(60)), systemImage: j.running ? "circle.dotted" : (j.ok ? "checkmark.circle" : "exclamationmark.circle")) } }
                } label: { Label("\(c.jobs.count) task\(c.jobs.count == 1 ? "" : "s")", systemImage: "list.bullet") }
                    .menuStyle(.borderlessButton).fixedSize().font(.system(size: 11.5))
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job.steps.map { "[\($0.kind.rawValue)] \($0.title)\n\($0.detail)" }.joined(separator: "\n\n"), forType: .string)
                    app.flash("Copied every step")
                } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Copy the full log")
                if job.running {
                    Button { stop() } label: { Label("Stop", systemImage: "stop.fill").font(.system(size: 11.5, weight: .semibold)) }.buttonStyle(SoftButtonStyle(tint: Theme.fit(.tooBig)))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if job.steps.isEmpty { Text("Waiting for the first step…").font(.system(size: 12)).foregroundStyle(.tertiary).padding(.top, 20).frame(maxWidth: .infinity) }
                        ForEach(job.steps) { StepRow(step: $0).id($0.id) }
                        if !job.running, !job.note.isEmpty, job.steps.last?.kind != .final {
                            Text(job.note).font(.system(size: 12.5, weight: .medium)).textSelection(.enabled).padding(.top, 4)
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 22)
                }
                .onChange(of: job.steps.count) { if let l = job.steps.last { withAnimation { proxy.scrollTo(l.id, anchor: .bottom) } } }
            }
        }
    }

    private func stop() {
        app.agent.stop(); app.quantize.cancel(); app.train.cancel(); app.compare.stop(); app.lab.cancel(); app.discover.cancelAll()
    }
}

struct Spinner: View {
    @State private var on = false
    var body: some View {
        Circle().trim(from: 0, to: 0.28).stroke(Theme.brand, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .rotationEffect(.degrees(on ? 360 : 0))
            .onAppear { withAnimation(.linear(duration: 1).repeatForever(autoreverses: false)) { on = true } }
    }
}

struct StepRow: View {
    let step: AgentStep
    @State private var open = false

    private var look: (String, Color) {
        switch step.kind {
        case .thought: return ("brain", Theme.violet)
        case .tool: return ("wrench.and.screwdriver.fill", Theme.blue)
        case .result: return ("arrow.turn.down.right", Theme.fit(.comfortable))
        case .final: return ("checkmark.seal.fill", Theme.fit(.comfortable))
        case .error: return ("exclamationmark.triangle.fill", Theme.fit(.tight))
        case .info: return ("circle.fill", .secondary)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: look.0).font(.system(size: step.kind == .info ? 6 : 11, weight: .semibold)).foregroundStyle(look.1).frame(width: 16, height: 16)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    if step.kind == .final { MarkdownText(text: step.title) }
                    else { Text(step.title).font(step.kind == .tool ? .system(size: 12, weight: .semibold, design: .monospaced) : .system(size: 12.5, weight: step.kind == .final ? .semibold : .regular))
                        .foregroundStyle(step.kind == .thought ? .secondary : .primary).italic(step.kind == .thought).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    Spacer(minLength: 6)
                    Text(step.time, format: .dateTime.hour().minute().second()).font(.system(size: 10)).foregroundStyle(.tertiary).monospacedDigit()
                }
                if !step.detail.isEmpty {
                    Text(step.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(open ? nil : 3).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.fill))
                    if step.detail.count > 160 { Button(open ? "Show less" : "Show all") { open.toggle() }.buttonStyle(.link).font(.system(size: 11)) }
                }
            }
        }
    }
}

// MARK: - Agent bar (⌘K)

struct AgentBar: View {
    @Environment(AppModel.self) private var app
    @FocusState private var focus: Bool

    private var ideas: [String] {
        var out = ["Which of my models would run best on this Mac, and why?", "Find a strong coding model under 6 GB on Hugging Face and tell me what to download"]
        if let m = app.library.first { out.append("Quantize \(m.name) to the smallest size that keeps most of its quality") }
        out.append("Build a 24-example dataset that teaches small HTML games, then train my smallest MLX model on it")
        return out
    }

    var body: some View {
        @Bindable var agent = app.agent
        if agent.showBar {
            ZStack(alignment: .top) {
                Color.black.opacity(0.28).ignoresSafeArea().onTapGesture { agent.showBar = false }
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").font(.system(size: 19, weight: .semibold)).foregroundStyle(Theme.brand)
                        TextField("Ask \(app.client(.agent)?.config.kind.title ?? "your AI") to do anything in this app…", text: $agent.goal, axis: .vertical)
                            .textFieldStyle(.plain).font(.system(size: 17)).lineLimit(1...5).focused($focus).onSubmit { agent.run() }
                        Button { agent.run() } label: { Image(systemName: "arrow.up.circle.fill").font(.system(size: 26)).foregroundStyle(Theme.brand) }
                            .buttonStyle(.plain).disabled(agent.goal.trimmingCharacters(in: .whitespaces).isEmpty || agent.running)
                    }
                    .padding(18)
                    Divider().opacity(0.5)
                    VStack(alignment: .leading, spacing: 2) {
                        if app.client(.agent) == nil {
                            Label("No AI is connected. Add one in Settings, or load a model in Chat and pick “Model loaded in Chat”.", systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(Theme.fit(.tight)).padding(10)
                        }
                        ForEach(ideas, id: \.self) { i in
                            Button { agent.goal = i; focus = true } label: {
                                Label(i, systemImage: "arrow.up.left").font(.system(size: 13)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                    }
                    .padding(8)
                }
                .frame(width: 640)
                .floatingGlass(cornerRadius: 24)
                .shadow(color: .black.opacity(0.3), radius: 40, y: 18)
                .padding(.top, 90)
            }
            .onAppear { focus = true }
            .onExitCommand { agent.showBar = false }
            .transition(.opacity)
        }
    }
}

// MARK: - Pet (optional). Pip comes from the user's own distill-pets-ai-studio.

struct PetOverlay: View {
    @Environment(AppModel.self) private var app
    @AppStorage("pet.x") private var px = 250.0
    @AppStorage("pet.y") private var py = -76.0
    @GestureState private var drag: CGSize = .zero
    @State private var hop = false
    @State private var line: String?
    @State private var lineTask: Task<Void, Never>?

    private enum Mood { case idle, working, happy, worried }
    private var mood: Mood {
        if let j = app.activity.current, !j.running, let f = j.finishedAt, Date().timeIntervalSince(f) < 6 { return j.ok ? .happy : .worried }
        return app.activity.isBusy || app.chat.isGenerating ? .working : .idle
    }

    var body: some View {
        if app.petEnabled {
            GeometryReader { geo in
                VStack(spacing: 4) {
                    if let line {
                        Text(line).font(.system(size: 11.5, weight: .medium)).padding(.horizontal, 11).padding(.vertical, 7).floatingGlass(cornerRadius: 13).fixedSize().transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
                    }
                    TimelineView(.animation(minimumInterval: 1 / 30)) { t in
                        face(t.date.timeIntervalSinceReferenceDate).frame(width: app.petSize, height: app.petSize * 1.12)
                    }
                    .offset(y: hop ? -26 : 0)
                }
                .contentShape(Rectangle())
                .offset(x: px + drag.width, y: py + drag.height)
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).updating($drag) { v, s, _ in s = v.translation }.onEnded { v in
                    px = min(max(px + v.translation.width, 0), max(0, geo.size.width - app.petSize - 40)); py = max(min(py + v.translation.height, 0), -(geo.size.height - app.petSize - 60))
                })
                .onTapGesture { poke() }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .padding(20)
            }
            .onChange(of: app.activity.current?.id) { say(["Ooh, a new job!", "On it.", "Let’s go!"]) }
            .onChange(of: app.activity.isBusy) { _, busy in if !busy { say(app.activity.current?.ok == false ? ["Hmm, that one needs a look.", "We’ll get it next time."] : ["Done!", "Nice work.", "Ta-da!"]); jump() } }
            .onChange(of: app.confettiTick) { jump() }
            .help("\(app.petName) — drag me around, or click to say hi")
        }
    }

    private func poke() {
        jump()
        let m = app.library.count
        say(["Hi, I’m \(app.petName).", "You have \(m) model\(m == 1 ? "" : "s").", "\(Int(app.profile.effectiveRAM)) GB to play with!", "Smaller is cuter.", "Bits are delicious.", "Try ⌘K!"], force: true)
    }

    private func jump() {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.5)) { hop = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { withAnimation(.spring(response: 0.35, dampingFraction: 0.5)) { hop = false } }
    }

    private func say(_ options: [String], force: Bool = false) {
        guard app.petChatty || force else { return }
        lineTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.75)) { line = options.randomElement() }
        lineTask = Task { try? await Task.sleep(nanoseconds: 2_600_000_000); if !Task.isCancelled { withAnimation { line = nil } } }
    }

    private func face(_ t: Double) -> some View {
        let mood = mood
        return Canvas { ctx, size in
            let w = size.width
            let breathe = sin(t * (mood == .working ? 5 : 2)) * 0.02
            let sway = mood == .working ? sin(t * 5) * 2.5 : sin(t * 1.1) * 1.2
            let body = Color(hue: app.petHue, saturation: 0.83, brightness: 0.97)
            let dark = Color(red: 0.13, green: 0.13, blue: 0.12)
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.2, y: w * 0.98, width: w * 0.6, height: w * 0.1)), with: .color(.black.opacity(0.18)))
            ctx.translateBy(x: w / 2, y: w * 0.97); ctx.rotate(by: .degrees(sway)); ctx.scaleBy(x: 1 + breathe, y: 1 - breathe); ctx.translateBy(x: -w / 2, y: -w * 0.97)
            ctx.fill(Path(roundedRect: CGRect(x: w * 0.06, y: w * 0.07, width: w * 0.88, height: w * 0.9), cornerRadius: w * 0.27, style: .continuous), with: .linearGradient(Gradient(colors: [Color(hue: app.petHue, saturation: 0.72, brightness: 1), body]), startPoint: .zero, endPoint: CGPoint(x: 0, y: w)))
            let phase = t.truncatingRemainder(dividingBy: 4.3)
            let blink = phase < 0.13 ? 0.08 : 1.0
            let look = mood == .working ? CGPoint(x: sin(t * 2.2) * w * 0.022, y: w * 0.015) : CGPoint(x: sin(t * 0.7) * w * 0.018, y: cos(t * 0.5) * w * 0.012)
            for cx in [0.335, 0.665] {
                let c = CGPoint(x: w * cx, y: w * 0.44)
                if mood == .happy {
                    var p = Path(); p.addArc(center: CGPoint(x: c.x, y: c.y + w * 0.05), radius: w * 0.09, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                    ctx.stroke(p, with: .color(dark), style: StrokeStyle(lineWidth: w * 0.04, lineCap: .round))
                } else {
                    let eh = w * 0.26 * blink
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - w * 0.085, y: c.y - eh / 2, width: w * 0.17, height: eh)), with: .color(.white))
                    if blink > 0.5 {
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - w * 0.038 + look.x, y: c.y - w * 0.075 + look.y, width: w * 0.076, height: w * 0.15)), with: .color(dark))
                        ctx.fill(Path(ellipseIn: CGRect(x: c.x - w * 0.018 + look.x, y: c.y - w * 0.06 + look.y, width: w * 0.028, height: w * 0.036)), with: .color(.white))
                    }
                }
                ctx.fill(Path(ellipseIn: CGRect(x: w * (cx < 0.5 ? 0.16 : 0.72), y: w * 0.56, width: w * 0.12, height: w * 0.07)), with: .color(Color(red: 0.92, green: 0.4, blue: 0.36).opacity(0.6)))
            }
            var mouth = Path()
            if mood == .worried { mouth.addArc(center: CGPoint(x: w / 2, y: w * 0.78), radius: w * 0.11, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false) }
            else if mood == .working { mouth.addEllipse(in: CGRect(x: w * 0.455, y: w * 0.64 + sin(t * 5) * w * 0.006, width: w * 0.09, height: w * 0.08)) }
            else { mouth.addArc(center: CGPoint(x: w / 2, y: w * 0.6), radius: w * (mood == .happy ? 0.17 : 0.14), startAngle: .degrees(10), endAngle: .degrees(170), clockwise: false) }
            ctx.stroke(mouth, with: .color(dark), style: StrokeStyle(lineWidth: w * 0.042, lineCap: .round))
        }
    }
}

// MARK: - Confetti

struct ConfettiView: View {
    @Environment(AppModel.self) private var app
    @State private var start: Date?
    private struct Bit { let x, v, spin, size, hue, drift: Double }
    @State private var bits: [Bit] = []

    var body: some View {
        ZStack {
            if let start {
                TimelineView(.animation) { t in
                    Canvas { ctx, size in
                        let e = t.date.timeIntervalSince(start)
                        for b in bits {
                            let y = -20 + b.v * e + 220 * e * e
                            guard y < size.height + 20 else { continue }
                            var c = ctx
                            c.translateBy(x: size.width * b.x + sin(e * 3 + b.drift) * 26, y: y)
                            c.rotate(by: .radians(b.spin * e))
                            c.opacity = max(0, 1 - max(0, e - 1.8))
                            c.fill(Path(roundedRect: CGRect(x: -b.size / 2, y: -b.size / 4, width: b.size, height: b.size / 2), cornerRadius: 2), with: .color(Color(hue: b.hue, saturation: 0.75, brightness: 1)))
                        }
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: app.confettiTick) {
            bits = (0..<130).map { _ in Bit(x: .random(in: 0...1), v: .random(in: 20...260), spin: .random(in: -7...7), size: .random(in: 7...13), hue: [0.58, 0.66, 0.74, 0.88, 0.12].randomElement()!, drift: .random(in: 0...6)) }
            start = Date()
            Task { try? await Task.sleep(nanoseconds: 3_200_000_000); start = nil }
        }
    }
}

// MARK: - Artifact preview

struct WebPreview: NSViewRepresentable {
    let html: String
    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: cfg)
    }
    func updateNSView(_ v: WKWebView, context: Context) {
        guard context.coordinator.last != html else { return }
        context.coordinator.last = html
        v.loadHTMLString(html, baseURL: nil)
    }
    func makeCoordinator() -> C { C() }
    final class C { var last = "" }
}

#endif

// MARK: - Discover

@MainActor @Observable
final class DiscoverStore {
    struct Job: Identifiable { let id = UUID(); let repo: String; let label: String; var done: Int64 = 0; var total: Int64 = 1; var error: String?; var finished = false; var dir: URL }
    @ObservationIgnored unowned let app: AppModel
    var query = ""
    var format = "gguf"
    var results: [HubModel] = []
    var loading = false
    var error: String?
    var selected: HubModel?
    var files: [HubFile] = []
    var filesLoading = false
    var jobs: [Job] = []
    @ObservationIgnored private var tasks: [UUID: Task<URL, Error>] = [:]
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    init(app: AppModel) { self.app = app }

    func search() {
        searchTask?.cancel()
        loading = true; error = nil
        let q = query, f = format
        searchTask = Task {
            do { let r = try await HuggingFaceHub.search(q, format: f); if !Task.isCancelled { results = r } }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
    }

    func open(_ m: HubModel) {
        selected = m; files = []; filesLoading = true
        Task {
            do { let f = try await HuggingFaceHub.files(m.id); if selected == m { files = f } } catch { self.error = error.localizedDescription }
            filesLoading = false
        }
    }

    /// Downloads and waits; used by both the buttons and the agent.
    @discardableResult
    func fetch(repo: String, files: [HubFile]) async throws -> URL {
        let dir = app.outputRoot.appendingPathComponent("Downloads/" + Fmt.safeName(repo.split(separator: "/").last.map(String.init) ?? repo), isDirectory: true)
        var job = Job(repo: repo, label: files.count == 1 ? files[0].path : repo, dir: dir)
        job.total = max(1, files.reduce(0) { $0 + $1.size })
        jobs.insert(job, at: 0)
        let id = job.id
        let act = app.activity.begin("Downloading \(job.label)", provider: "Hugging Face")
        let t = Task { () -> URL in
            try await HuggingFaceHub.download(repo: repo, files: files, to: dir) { d, total in
                Task { @MainActor in
                    if let i = self.jobs.firstIndex(where: { $0.id == id }) { self.jobs[i].done = d; self.jobs[i].total = max(1, total) }
                    self.app.activity.progress(act, Double(d) / Double(max(1, total)), "\(Fmt.bytes(d)) of \(Fmt.bytes(total))")
                }
            }
            return dir
        }
        tasks[id] = t
        defer { tasks[id] = nil }
        do {
            let url = try await withTaskCancellationHandler { try await t.value } onCancel: { t.cancel() }
            if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].finished = true; jobs[i].done = jobs[i].total }
            app.activity.finish(act, ok: true, note: "Saved to the library")
            app.refreshLibrary()
            return url
        } catch {
            if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].error = error is CancellationError ? "Stopped" : error.localizedDescription }
            app.activity.finish(act, ok: false, note: error is CancellationError ? "Stopped" : error.localizedDescription)
            throw error
        }
    }

    func start(_ repo: String, _ f: [HubFile]) { Task { _ = try? await fetch(repo: repo, files: f) } }
    func cancel(_ id: UUID) { tasks[id]?.cancel() }
    func cancelAll() { tasks.values.forEach { $0.cancel() } }
}

#if !QAI_SERVER
struct DiscoverView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var d = app.discover
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Hugging Face models", text: $d.query).textFieldStyle(.plain).font(.system(size: 14)).onSubmit { d.search() }
                    if d.loading { ProgressView().controlSize(.small) }
                    Picker("", selection: $d.format) { Text("GGUF").tag("gguf"); Text("MLX").tag("mlx"); Text("Safetensors").tag("safetensors") }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
                .padding(16)
                if let e = d.error { Label(e, systemImage: "wifi.exclamationmark").font(.system(size: 12)).foregroundStyle(Theme.fit(.tight)).padding(.horizontal, 16) }
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(d.jobs) { j in jobRow(j, d) }
                        ForEach(d.results) { m in row(m, d) }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 16)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.pane)
            detail(d).frame(minWidth: 340, idealWidth: 400, maxWidth: 520, maxHeight: .infinity).background(d.selected == nil ? .clear : Theme.pane)
        }
        .navigationTitle("Discover")
        .navigationSubtitle("Open models on Hugging Face")
        .onAppear { if d.results.isEmpty { d.search() } }
        .onChange(of: d.format) { d.selected = nil; d.search() }
    }

    private func row(_ m: HubModel, _ d: DiscoverStore) -> some View {
        let on = d.selected == m
        return Button { d.open(m) } label: {
            HStack(spacing: 12) {
                FormatIcon(format: d.format == "gguf" ? .gguf : (d.format == "mlx" ? .mlx : .hf), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(m.author).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                if m.gated { Chip(text: "Gated", symbol: "lock.fill", tint: Theme.fit(.tight)) }
                Label(m.downloads.formatted(.number.notation(.compactName)), systemImage: "arrow.down.circle").font(.system(size: 11)).foregroundStyle(.secondary)
                Label(m.likes.formatted(.number.notation(.compactName)), systemImage: "heart").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(10).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? Theme.accent.opacity(0.14) : Color.primary.opacity(0.04)))
        }.buttonStyle(.plain)
    }

    private func jobRow(_ j: DiscoverStore.Job, _ d: DiscoverStore) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(j.label).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if let e = j.error { Text(e).font(.system(size: 11)).foregroundStyle(Theme.fit(.tight)) }
                else if j.finished { Text("In your library").font(.system(size: 11)).foregroundStyle(Theme.fit(.comfortable)) }
                else { ProgressView(value: Double(j.done), total: Double(j.total)).tint(Theme.accent); Text("\(Fmt.bytes(j.done)) of \(Fmt.bytes(j.total))").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
            }
            if j.finished { Button("Show") { NSWorkspace.reveal(j.dir.path) }.buttonStyle(SoftButtonStyle()) }
            else if j.error == nil { Button { d.cancel(j.id) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.secondary) }
            else { Button { d.jobs.removeAll { $0.id == j.id } } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary) }
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.1)))
    }

    @ViewBuilder private func detail(_ d: DiscoverStore) -> some View {
        if let m = d.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(m.name).font(.system(size: 19, weight: .bold, design: .rounded)).textSelection(.enabled)
                    HStack { Chip(text: m.author, symbol: "person.fill"); if m.gated { Chip(text: "Gated", symbol: "lock.fill", tint: Theme.fit(.tight)) } }
                    Link("View on Hugging Face", destination: URL(string: "https://huggingface.co/\(m.id)")!).font(.system(size: 12))
                    Text("Free on this Mac: \(Fmt.bytes(Disk.freeBytes(at: app.outputRoot)))").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Divider()
                    if d.filesLoading { ProgressView().controlSize(.small) }
                    else if d.format == "gguf" {
                        ForEach(groups(d.files), id: \.0) { g in fileRow(g.0, g.1, m, d) }
                    } else {
                        let w = HuggingFaceHub.weightFiles(d.files)
                        fileRow("Whole model (\(w.count) files)", w, m, d)
                    }
                }
                .padding(18)
            }
        } else {
            EmptyPane(title: "Pick a model", symbol: "sparkle.magnifyingglass", text: "See its files, how each one fits your machine, and download it into your library.") {}
        }
    }

    /// Split GGUF files are one choice.
    private func groups(_ f: [HubFile]) -> [(String, [HubFile])] {
        let g = Dictionary(grouping: f.filter { $0.path.lowercased().hasSuffix(".gguf") && !$0.path.lowercased().contains("mmproj") }) { $0.path.replacingOccurrences(of: #"-\d{5}-of-\d{5}\.gguf$"#, with: ".gguf", options: .regularExpression) }
        return g.map { ($0.key, $0.value) }.sorted { $0.1.reduce(0) { $0 + $1.size } < $1.1.reduce(0) { $0 + $1.size } }
    }

    private func fileRow(_ name: String, _ f: [HubFile], _ m: HubModel, _ d: DiscoverStore) -> some View {
        let size = f.reduce(Int64(0)) { $0 + $1.size }
        let need = Double(size) * 1.08 + 6e8, ram = app.profile.modelBudgetGB * 1_073_741_824
        let fit: FitLevel = need <= ram * 0.70 ? .comfortable : (need <= ram * 0.86 ? .tight : .tooBig)
        let busy = d.jobs.contains { $0.repo == m.id && !$0.finished && $0.error == nil }
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text((name as NSString).lastPathComponent).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle).help(name)
                HStack(spacing: 6) { Text(Fmt.bytes(size)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit(); FitChip(fit: fit) }
            }
            Spacer()
            Button { d.start(m.id, f) } label: { Label("Get", systemImage: "arrow.down.circle.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.accent)).disabled(busy || f.isEmpty)
        }
        .padding(10).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

// MARK: - Architecture lab (sparse + specialists)

struct ArchCards: View {
    @Environment(AppModel.self) private var app
    let model: SourceModel
    @State private var experts = 8
    @State private var active = 6
    @State private var recover = 300
    @State private var parts: [Part] = []
    private struct Part: Identifiable { let id = UUID(); let model: SourceModel; var prompts: String }

    var body: some View {
        let lab = app.lab
        let ok = model.format != .gguf && ArchLab.supported.contains(model.architecture)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Label("Sparse-active model", systemImage: "circle.hexagongrid.fill").font(.system(size: 14, weight: .semibold)); Chip(text: "Experimental", tint: Theme.fit(.tight)) }
                Text("Splits each block’s MLP into groups of neurons that fire together, and switches on only some of them per token. The dense model then re-teaches its sparse copy.").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if ok {
                    Picker("Groups", selection: $experts) { ForEach([4, 8, 16], id: \.self) { Text("\($0)").tag($0) } }.onChange(of: experts) { active = min(active, experts - 1) }
                    Stepper("\(active) of \(experts) active", value: $active, in: 1...experts)
                    Stepper(recover == 0 ? "No recovery training" : "\(recover) recovery steps", value: $recover, in: 0...3000, step: 100)
                    let p = ArchLab.projectedActive(model, experts: experts, active: active)
                    HStack { MetricTile(title: "Total", value: Fmt.params(model.paramCount)); MetricTile(title: "Active per token", value: Fmt.params(p), caption: String(format: "%.0f%% of the model", 100 * Double(p) / Double(max(1, model.paramCount)))) }
                    Text("Attention always stays on, so about a third of the model is the floor. Expect a real quality cost, more so on small models: this shows you measured before-and-after numbers, and Train can win more back.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button { lab.sparsify(experts: experts, active: active, recover: recover) } label: { Label("Build Sparse Model", systemImage: "circle.hexagongrid") }.buttonStyle(SoftButtonStyle(tint: Theme.accent)).disabled(lab.busy)
                } else {
                    Label(model.format == .gguf ? "Open the MLX or Safetensors version of this model to use this." : "Works on Llama, Mistral and Qwen3 models; this one is \(model.architecture).", systemImage: "info.circle").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                if let r = lab.sparse { result(r) }
            }
        }
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Label("Team of specialists", systemImage: "person.3.fill").font(.system(size: 14, weight: .semibold)); Chip(text: "Experimental", tint: Theme.fit(.tight)) }
                Text("Combines this model with your fine-tunes of it. Every specialist’s knowledge is kept; a router picks one per token, so total size grows while active size stays the same.").font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if ok {
                    ForEach($parts) { $p in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(p.model.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle); Spacer(); Button { parts.removeAll { $0.id == p.id } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.tertiary) }
                            TextField("Example requests it should handle, one per line", text: $p.prompts, axis: .vertical).textFieldStyle(.roundedBorder).font(.system(size: 11.5)).lineLimit(2...5)
                        }
                    }
                    HStack {
                        ModelMenu(label: "Add Specialist", symbol: "plus", filter: { $0.format != .gguf }) { u in
                            if parts.isEmpty { parts.append(Part(model: model, prompts: "Tell me about the history of Rome.\nWhat should I cook tonight?")) }
                            if let m = try? ModelInspector.inspect(u), !parts.contains(where: { $0.model.url == m.url }) { parts.append(Part(model: m, prompts: "")) }
                        }.menuStyle(.borderlessButton).fixedSize()
                        Spacer()
                        Button { lab.mergeSpecialists(parts.map { ($0.model, $0.prompts.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) }) } label: { Label("Merge", systemImage: "arrow.triangle.merge") }
                            .buttonStyle(SoftButtonStyle(tint: Theme.accent)).disabled(lab.busy || parts.count < 2 || parts.contains { $0.prompts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    }
                } else { Text("Needs an MLX or Safetensors Llama, Mistral or Qwen3 model.").font(.system(size: 11.5)).foregroundStyle(.secondary) }
            }
        }
    }

    private func result(_ r: SparseResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                MetricTile(title: "Active params", value: Fmt.params(r.activeParams), caption: "of \(Fmt.params(r.totalParams))")
                if let t = r.top1 { MetricTile(title: "Same top token", value: String(format: "%.0f%%", t), caption: "held-out text", tint: Theme.fidelity(t)) }
                if let a = r.pplBefore, let b = r.pplAfter { MetricTile(title: "Perplexity", value: String(format: "%.1f → %.1f", a, b), caption: "lower is better") }
                if let a = r.tpsBefore, let b = r.tpsAfter, a > 0 { MetricTile(title: "Speed", value: String(format: "%.0f → %.0f", a, b), caption: "tokens per second") }
            }
            if let t = r.top1, t < 80 { Label("This is a large quality drop. Activate more groups, or train the result before using it.", systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.fit(.tight)) }
            HStack {
                Button { app.chat.load(path: r.output.path) } label: { Label("Chat", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle())
                Button { app.train.setStudent(r.output) } label: { Label("Train", systemImage: "graduationcap.fill") }.buttonStyle(SoftButtonStyle())
                Button { app.quantize.attach(r.output) } label: { Label("Quantize", systemImage: "square.stack.3d.down.forward") }.buttonStyle(SoftButtonStyle())
            }
        }
    }
}
#endif
