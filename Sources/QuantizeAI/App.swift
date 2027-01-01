import SwiftUI
import QuantizeCore

@main
struct QuantizeAIApp: App {
    // A CLI that exits early must not take the app down when we write to its pipe.
    init() {
        signal(SIGPIPE, SIG_IGN)
        ServerRegistry.reapOrphans()
        // A polite kill should clean up the same way quitting does.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { ServerRegistry.killAll(); NSApp.terminate(nil); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { exit(0) } }
        src.resume()
        Self.termSource = src
    }
    nonisolated(unsafe) private static var termSource: DispatchSourceSignal?
    @State private var app = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Quantize AI") {
            RootView()
                .environment(app)
                .frame(minWidth: 1000, minHeight: 660)
                .tint(Theme.accent)
                .onAppear { delegate.app = app; app.applyAppearance(); LaunchArguments.apply(to: app) }
        }
        .defaultSize(width: 1280, height: 840)
        .windowToolbarStyle(.unified)
        .commands {
            CommandMenu("AI") {
                Button("Ask AI to Do Something…") { app.agent.showBar.toggle() }.keyboardShortcut("k")
                Button("Show Activity Box") { app.hudEnabled = true; app.activity.dismissed = false; app.activity.expanded.toggle() }.keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Stop AI") { app.agent.stop() }.disabled(!app.agent.running)
                Divider()
                Toggle("Show \(app.petName)", isOn: Binding(get: { app.petEnabled }, set: { app.petEnabled = $0 }))
            }
            CommandGroup(after: .sidebar) {
                Divider()
                ForEach(Array(AppSection.allCases.enumerated()), id: \.element) { i, s in
                    Button(s.title) { app.section = s }.keyboardShortcut(KeyEquivalent(Character("\((i + 1) % 10)")))
                }
                Divider()
                Menu("3D Scene") {
                    Picker("3D Scene", selection: Binding(get: { app.sceneKind }, set: { app.scene = $0.rawValue })) { ForEach(SceneKind.allCases) { Text($0.title).tag($0) } }.pickerStyle(.inline).labelsHidden()
                }
                Button("Next Scene") { app.nextScene() }.keyboardShortcut("]", modifiers: [.command, .option])
                Button("Previous Scene") { app.nextScene(-1) }.keyboardShortcut("[", modifiers: [.command, .option])
            }
            CommandGroup(replacing: .newItem) {
                Button("Attach Model…") { if let u = app.pickModel() { app.quantize.attach(u) } }
                    .keyboardShortcut("o")
            }
            CommandMenu("Model") {
                Button("Plan with AI") { app.quantize.planWithAI() }.keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Start Quantizing") { app.quantize.start() }.keyboardShortcut(.return, modifiers: .command)
                Button("Stop") { app.quantize.cancel() }.keyboardShortcut(".", modifiers: .command)
                Divider()
                Button("Refresh Library") { app.refreshLibrary() }.keyboardShortcut("r")
            }
        }

        Settings {
            SettingsView().environment(app).tint(Theme.accent)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var app: AppModel?

    private var lastCheck = Date()
    /// Coming back from signing in somewhere else should be noticed.
    func applicationDidBecomeActive(_ notification: Notification) {
        guard Date().timeIntervalSince(lastCheck) > 20 else { return }
        lastCheck = Date()
        MainActor.assumeIsolated { if let app { Task { await app.checkSignIns() } } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            app?.chat.unload()
            ServerRegistry.killAll()
            app?.quantize.cancel(); app?.train.cancel(); app?.compare.stop(); app?.agent.stop(); app?.lab.cancel(); app?.lab.stopAsking(); app?.nvidia.disconnect(); app?.discover.cancelAll(); app?.toolServers.stopAll()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let u = urls.first else { return }
        MainActor.assumeIsolated { app?.quantize.attach(u) }
    }
}

/// Optional launch arguments, used for automation and screenshots:
<<<<<<< HEAD
/// --lab <path> --agent <goal> --student <path> --attach <path>  --section <name>  --plan  --start  --resume  --chat <path>
=======
/// --lab <path> --agent <goal> --student <path> --attach <path>  --section <name>  --plan  --start  --resume  --size <WxH>  --chat <path>
>>>>>>> claude/upgrade-1.7.0
enum LaunchArguments {
    /// The app draws its own window to a file, so screens can be checked while the display is locked. The live scene is replaced by a still of itself.
    static let capturing = CommandLine.arguments.contains("--capture")
    @MainActor static func capture(to path: String, title: String?) {
        let wins = NSApp.windows.filter { $0.contentView != nil && $0.frame.width > 300 && (title == nil || $0.title.contains(title!)) }
        guard let v = wins.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })?.contentView?.superview,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    @MainActor static func apply(to app: AppModel) {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        if let v = value("--max"), let n = Int(v) { app.chat.maxTokens = n }
        if let v = value("--appearance") { app.appearance = v }
        if let v = value("--out") { app.outputRoot = URL(fileURLWithPath: v) }
        if let v = value("--ai") { app.activeProvider = v }
        if let v = value("--theme") { app.theme = v }
        if let v = value("--scene") { app.scene = v }
        if let v = value("--strength"), let d = Double(v) { app.sceneStrength = d }
        if let v = value("--quality") { app.sceneQuality = v }
        if let v = value("--fps"), let n = Int(v) { app.sceneFPS = n }
        if args.contains("--no-pause") { app.scenePauses = false }
        if args.contains("--themed") { app.sceneThemed = true }
        if args.contains("--no-yield") { app.sceneYields = false }
        if let v = value("--pet") { app.petEnabled = v == "on" }
        if let b = value("--budget"), let v = Double(b) { app.quantize.budgetGB = v }
        if let p = value("--attach") { app.quantize.attach(URL(fileURLWithPath: p)) }
        if let s = value("--section"), let sec = AppSection(rawValue: s) {
            Task { try? await Task.sleep(nanoseconds: 600_000_000); app.section = sec }
        }
        if let p = value("--chat") {
            Task { try? await Task.sleep(nanoseconds: 800_000_000); app.chat.load(path: p)
                if let q = value("--ask") {
                    while app.chat.status == .loading { try? await Task.sleep(nanoseconds: 300_000_000) }
                    app.chat.send(q)
                }
            }
        }
        if let p = value("--lab") { Task { try? await Task.sleep(nanoseconds: 900_000_000); app.lab.open(URL(fileURLWithPath: p)); try? await Task.sleep(nanoseconds: 3_500_000_000); if let t = value("--tensor") { app.lab.select(t) }
                if let q = value("--search") { app.lab.searchMode = true; app.lab.searchQuery = q; app.lab.search() } } }
        if let p = value("--student") { Task { try? await Task.sleep(nanoseconds: 900_000_000); app.train.setStudent(URL(fileURLWithPath: p)) } }
        if args.contains("--train") { Task { try? await Task.sleep(nanoseconds: 5_000_000_000); app.train.refresh(); app.train.config.numLayers = app.train.student?.layerCount ?? 8; app.train.config.autoIters = false; app.train.config.iters = 120; app.train.start() } }
        if let p = value("--capture") { Task { try? await Task.sleep(nanoseconds: UInt64((Double(value("--after") ?? "") ?? 5) * 1e9)); capture(to: p, title: value("--window")); NSApp.terminate(nil) } }
        if args.contains("--expand-hud") { app.activity.expanded = true }
        if args.contains("--bar") { Task { try? await Task.sleep(nanoseconds: 1_200_000_000); app.agent.showBar = true } }
        if let g = value("--agent") { Task { try? await Task.sleep(nanoseconds: 3_000_000_000); while app.chat.status == .loading { try? await Task.sleep(nanoseconds: 300_000_000) }; app.agent.run(g) } }
        if let s = value("--sparse"), let k = Int(s) { Task { try? await Task.sleep(nanoseconds: 4_500_000_000); app.lab.sparsify(experts: 8, active: k, recover: 0) } }
        if let steps = value("--steps") {
            Task {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                let wanted = steps.split(separator: ",").map(String.init)
                for i in app.quantize.ladder.indices { app.quantize.ladder[i].enabled = wanted.contains(app.quantize.ladder[i].label) }
            }
        }
        if args.contains("--plan") {
            Task { try? await Task.sleep(nanoseconds: 1_500_000_000); app.quantize.planWithAI() }
        }
<<<<<<< HEAD
=======
        if let size = value("--size")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            Task { try? await Task.sleep(nanoseconds: 600_000_000); NSApp.windows.first { $0.canBecomeMain }?.setContentSize(NSSize(width: size[0], height: size[1])) }
        }
>>>>>>> claude/upgrade-1.7.0
        if args.contains("--resume") { Task { try? await Task.sleep(nanoseconds: 1_500_000_000); app.quantize.resumeUnfinished() } }
        if args.contains("--start") {
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                while app.quantize.isPlanning { try? await Task.sleep(nanoseconds: 500_000_000) }
                app.quantize.start()
            }
        }
    }
}

// MARK: - Root

private struct PaneWidthKey: EnvironmentKey { static let defaultValue: CGFloat = .infinity }
extension EnvironmentValues {
    /// The width of the area beside the sidebar, for screens that arrange themselves by it.
    var paneWidth: CGFloat { get { self[PaneWidthKey.self] } set { self[PaneWidthKey.self] = newValue } }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } detail: {
            // Without this, a screen wider than the window pushed the whole window's content sideways: the sidebar slid off one edge and the right side was cut off.
            GeometryReader { space in
            Group {
                switch app.section {
                case .quantize: QuantizeView()
                case .library: LibraryView()
                case .discover: DiscoverView()
                case .lab: LabView()
                case .train: TrainView()
                case .nvidia: NvidiaView()
                case .brain: BrainView()
                case .chat: ChatView()
                case .compare: CompareView()
                case .activity: ActivityView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(width: space.size.width)
            .environment(\.paneWidth, space.size.width)
            }
            .background(BackdropView())
            .overlay(alignment: .top) {
                if let toast = app.toast {
                    Label(toast, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .floatingGlass(cornerRadius: 20)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: app.toast)
        }
        .overlay { PetOverlay() }
        .overlay { ActivityHUD() }
        .overlay { AgentBar().animation(.easeOut(duration: 0.15), value: app.agent.showBar) }
        .overlay { ConfettiView() }
        .id(app.theme + (app.sceneOn ? "+" : ""))
        .task(id: app.sceneCycle) {
            while app.sceneCycle > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(app.sceneCycle) * 60_000_000_000)
                if !Task.isCancelled, app.sceneOn { let all = SceneKind.real; app.scene = all[((all.firstIndex(of: app.sceneKind) ?? 0) + 1) % all.count].rawValue }
            }
        }
        .onAppear { if CommandLine.arguments.contains("--settings") { openSettings() } }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { app.agent.showBar.toggle() } label: { Label("Ask AI", systemImage: "sparkles") }.help("Ask your AI to do anything here (⌘K)")
            }
        }
    }
}

/// A quiet wash of brand colour behind the content.
struct BackdropView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if app.sceneOn { if LaunchArguments.capturing { SceneStill() } else { SceneBackdrop() } }
            else if app.backdrop {
            RadialGradient(colors: [Theme.indigo.opacity(scheme == .dark ? 0.20 : 0.10), .clear], center: .init(x: 0.12, y: -0.05), startRadius: 0, endRadius: 620)
            RadialGradient(colors: [Theme.violet.opacity(scheme == .dark ? 0.13 : 0.07), .clear], center: .init(x: 1.0, y: 0.0), startRadius: 0, endRadius: 520)
            }
        }
        .ignoresSafeArea()
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.controlActiveState) private var activity

    var body: some View {
        @Bindable var app = app
        List(selection: Binding<AppSection?>(get: { app.section }, set: { if let s = $0 { app.section = s } })) {
            Section {
                ForEach([AppSection.quantize, .library, .discover]) { row($0) }
            } header: { Text("Models") }
            Section {
                ForEach([AppSection.lab, .train, .nvidia, .brain]) { row($0) }
            } header: { Text("Improve") }
            Section {
                ForEach([AppSection.chat, .compare]) { row($0) }
            } header: { Text("Use") }
            Section {
                row(.activity)
            } header: { Text("Inspect") }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
    }

    // Not a Label: the sidebar sizes a Label's symbol to the row, and the wide ones ran into their titles.
    private func row(_ s: AppSection) -> some View {
        HStack(spacing: 9) {
            Image(systemName: s.symbol)
                .font(.system(size: 13, weight: .medium)).imageScale(.medium)
                .foregroundStyle(app.section == s && activity != .inactive ? AnyShapeStyle(.white) : AnyShapeStyle(Theme.accent))
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
            Text(s.title)
            Spacer(minLength: 0)
            if s == .quantize, app.quantize.isRunning { ProgressView().controlSize(.small) }
            if (s == .train && app.train.busy) || (s == .lab && (app.lab.busy || app.lab.asking)) || (s == .nvidia && app.nvidia.busy) { ProgressView().controlSize(.small) }
            if s == .library, !app.library.isEmpty { Text("\(app.library.count)").font(.caption).foregroundStyle(.tertiary).monospacedDigit() }
            if s == .chat, app.chat.status == .ready { Circle().fill(Theme.fit(.comfortable)).frame(width: 7, height: 7) }
        }
        .frame(height: 26)
        .tag(s)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            statusRow(symbol: "memorychip", title: app.profile.effectiveChip, detail: "\(Int(app.profile.effectiveRAM)) GB\(app.profile.reservedGB > 0 ? " · \(Int(app.profile.modelBudgetGB)) for models" : " unified memory")", ok: true)
            SettingsLink {
                let st = app.aiStatus
                statusRow(symbol: app.activeKind?.symbol ?? "sparkles", title: app.activeKind?.title ?? "No AI connected", detail: st.detail, ok: st.ok)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
    }

    private func statusRow(symbol: String, title: String, detail: String, ok: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.brand)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.indigo.opacity(0.13)))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                HStack(spacing: 4) {
                    Circle().fill(ok ? Theme.fit(.comfortable) : Theme.fit(.tight)).frame(width: 6, height: 6)
                    Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .contentShape(Rectangle())
    }
}
