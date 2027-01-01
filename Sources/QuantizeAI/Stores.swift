#if QAI_SERVER
import Foundation   // Server/Shims.swift stands in for Theme and PDFKit
#else
import SwiftUI
import PDFKit
#endif
import Observation
import QuantizeCore

enum AppSection: String, CaseIterable, Identifiable {
    case quantize, library, discover, lab, train, brain, chat, compare, activity, nvidia
    var id: String { rawValue }
    var title: String {
        switch self {
        case .discover: return "Discover"
        case .lab: return "Weight Lab"
        case .train: return "Train"
        case .nvidia: return "NVIDIA"
        case .brain: return "Brain"
        case .quantize: return "Quantize"
        case .library: return "Library"
        case .chat: return "Chat"
        case .compare: return "Compare"
        case .activity: return "Activity"
        }
    }
    var symbol: String {
        switch self {
        case .discover: return "sparkle.magnifyingglass"
        case .lab: return "cube.transparent.fill"
        case .train: return "graduationcap.fill"
        case .nvidia: return "server.rack"
        case .brain: return "brain.head.profile"
        case .quantize: return "square.stack.3d.down.forward.fill"
        case .library: return "books.vertical.fill"
        case .chat: return "bubble.left.and.bubble.right.fill"
        case .compare: return "rectangle.split.2x1.fill"
        case .activity: return "waveform.path.ecg"
        }
    }
}

struct ConsoleLine: Identifiable, Codable {
    var id = UUID()
    var time = Date()
    let text: String
    let kind: Kind
    enum Kind: String, Codable, CaseIterable {
        case info, command, ai, error
        var title: String { ["info": "Notes", "command": "Commands", "ai": "AI", "error": "Errors"][rawValue]! }
    }

    /// The log survives a relaunch, so a run that ended overnight can still be read.
    nonisolated static var file: URL { Engines.appSupport.appendingPathComponent("activity.json") }
    static func load() -> [ConsoleLine] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([ConsoleLine].self, from: $0) } ?? []
    }
    static func store(_ lines: [ConsoleLine]) {
        if let d = try? JSONEncoder().encode(Array(lines.suffix(800))) { try? d.write(to: file, options: .atomic) }
    }
}

// MARK: - App model

@MainActor @Observable
final class AppModel {
    var section: AppSection = .quantize
    let hardware = Hardware.current

    // Settings
    var providers: [AIProviderConfig] { didSet { saveProviders() } }
    var activeProvider: String { didSet { UserDefaults.standard.set(activeProvider, forKey: "activeProvider") } }
    var outputRoot: URL { didSet { UserDefaults.standard.set(outputRoot.path, forKey: "outputRoot"); refreshLibrary() } }
    var customPython: String { didSet { UserDefaults.standard.set(customPython, forKey: "customPython") } }
    var keyRevision = 0
    /// Sign-in state per provider: true = verified, false = needs sign-in, absent = unknown.
    var providerHealth: [String: Bool] = [:]

    // Engines
    var llama: LlamaTools?
    var mlx: MLXRuntime?
    var enginesChecked = false
    var mlxInstalling = false
    var mlxLog: [String] = []
    var mlxError: String?

    // Library
    var library: [LibraryModel] = []
    var libraryLoading = false
    var extraPaths: [String] { didSet { UserDefaults.standard.set(extraPaths, forKey: "extraPaths") } }

    var console: [ConsoleLine] = ConsoleLine.load()
    @ObservationIgnored private var consoleSave: Task<Void, Never>?
    var toast: String?

    // Machine profile + studio preferences
    var profile: MachineProfile { didSet { if let d = try? JSONEncoder().encode(profile) { UserDefaults.standard.set(d, forKey: "machineProfile") }; refreshAIContext() } }
    var petEnabled: Bool { didSet { UserDefaults.standard.set(petEnabled, forKey: "petEnabled") } }
    var hudEnabled: Bool { didSet { UserDefaults.standard.set(hudEnabled, forKey: "hudEnabled") } }
    var celebrations: Bool { didSet { UserDefaults.standard.set(celebrations, forKey: "celebrations") } }
    var agentMaxSteps: Int { didSet { UserDefaults.standard.set(agentMaxSteps, forKey: "agentMaxSteps") } }
    var shareBrainNotes: Bool { didSet { UserDefaults.standard.set(shareBrainNotes, forKey: "shareBrainNotes"); refreshAIContext() } }
    var confettiTick = 0
    var theme: String { didSet { save("theme", theme); Theme.apply(theme) } }
    var appearance: String { didSet { save("appearance", appearance); applyAppearance() } }
    var backdrop: Bool { didSet { save("backdrop", backdrop) } }
    // 3D scene
    var scene: String { didSet { save("scene", scene); Theme.sceneOn = sceneOn } }
    var sceneStrength: Double { didSet { save("scene.strength", sceneStrength) } }
    var sceneBlur: Double { didSet { save("scene.blur", sceneBlur) } }
    var sceneSaturation: Double { didSet { save("scene.sat", sceneSaturation) } }
    var sceneSpeed: Double { didSet { save("scene.speed", sceneSpeed) } }
    var sceneThemed: Bool { didSet { save("scene.themed", sceneThemed) } }
    var sceneParallax: Bool { didSet { save("scene.parallax", sceneParallax) } }
    var sceneReacts: Bool { didSet { save("scene.reacts", sceneReacts) } }
    var sceneCycle: Int { didSet { save("scene.cycle", sceneCycle) } }
    var sceneQuality: String { didSet { save("scene.quality", sceneQuality) } }
    var sceneFPS: Int { didSet { save("scene.fps", sceneFPS) } }
    var sceneYields: Bool { didSet { save("scene.yields", sceneYields) } }
    var scenePauses: Bool { didSet { save("scene.pauses", scenePauses) } }
    var scenePulse = Date.distantPast
    var sceneKind: SceneKind { SceneKind(rawValue: scene) ?? .none }
    #if QAI_SERVER
    var sceneOn: Bool { sceneKind != .none }   // the web UI draws the scenes itself
    #else
    var sceneOn: Bool { sceneKind != .none && Engines.sceneLibrary != nil }
    #endif
    /// A model is computing right now, anywhere in the app.
    var isWorking: Bool { quantize.isRunning || quantize.isPlanning || train.busy || lab.busy || chat.isGenerating || chat.status == .loading || compare.isRunning || agent.running }

    func nextScene(_ step: Int = 1) {
        let all = SceneKind.allCases, i = all.firstIndex(of: sceneKind) ?? 0
        scene = all[(i + step + all.count) % all.count].rawValue
        flash(sceneKind == .none ? "Scene off" : sceneKind.title)
    }
    var textScale: Double { didSet { save("textScale", textScale) } }
    var petName: String { didSet { save("petName", petName) } }
    var petSize: Double { didSet { save("petSize", petSize) } }
    var petHue: Double { didSet { save("petHue", petHue) } }
    var petChatty: Bool { didSet { save("petChatty", petChatty) } }
    var notifyWhenDone: Bool { didSet { save("notify", notifyWhenDone) } }
    /// Long runs used to pause whenever the Mac went to sleep.
    var keepAwake: Bool { didSet { save("keepAwake", keepAwake); _activity?.keepAwake = keepAwake } }
    var aiTimeoutMinutes: Int { didSet { save("aiTimeout", aiTimeoutMinutes) } }
    /// Which AI does what. Empty = the main AI.
    var roles: [String: String] { didSet { save("roles", roles) } }
    var teacherKinds: [String] { didSet { save("teacherKinds", teacherKinds) } }

    private func save(_ k: String, _ v: Any) { UserDefaults.standard.set(v, forKey: k) }

    func applyAppearance() {
        #if !QAI_SERVER
        NSApp?.appearance = appearance == "light" ? NSAppearance(named: .aqua) : (appearance == "dark" ? NSAppearance(named: .darkAqua) : nil)
        #endif
    }

    @ObservationIgnored private var _knowledge: Knowledge?
    var knowledge: Knowledge {
        let url = outputRoot.appendingPathComponent("Brain/knowledge", isDirectory: true)
        if let k = _knowledge, k.root == url { return k }
        let k = Knowledge(root: url); _knowledge = k; return k
    }

    var brain: Brain { Brain(root: outputRoot.appendingPathComponent("Brain", isDirectory: true)) }

    /// Rebuilds the standing context every AI request carries: the machine profile and Brain notes.
    func refreshAIContext() {
        var text = profile.promptText
        let notes = brain.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if shareBrainNotes, !notes.isEmpty { text += "\n\nBrain notes (lessons learned in this studio):\n" + String(notes.suffix(1800)) }
        AIContext.text = text
    }

    func celebrate() { if celebrations { confettiTick += 1 } }

    @ObservationIgnored private var _quantize: QuantizeStore?
    @ObservationIgnored private var _chat: ChatStore?
    @ObservationIgnored private var _compare: CompareStore?
    @ObservationIgnored private var _lab: LabStore?
    @ObservationIgnored private var _discover: DiscoverStore?
    var discover: DiscoverStore { _discover! }

    /// Native confirmation, used when an AI asks for something costly.
    func confirm(_ title: String, _ message: String, _ action: String) -> Bool {
        #if QAI_SERVER
        return Wire.confirm(title, message, action)
        #else
        let a = NSAlert(); a.messageText = title; a.informativeText = message
        a.addButton(withTitle: action); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
        #endif
    }
    @ObservationIgnored private var _train: TrainStore?
    @ObservationIgnored private var _agent: AgentStore?
    @ObservationIgnored private var _activity: ActivityCenter?
    var lab: LabStore { _lab! }
    @ObservationIgnored private var _nvidia: NvidiaStore?
    var nvidia: NvidiaStore { _nvidia! }
    var train: TrainStore { _train! }
    var agent: AgentStore { _agent! }
    var activity: ActivityCenter { _activity! }
    @ObservationIgnored private var _toolServers: ToolServerStore?
    var toolServers: ToolServerStore { _toolServers! }
    var quantize: QuantizeStore { _quantize! }
    var chat: ChatStore { _chat! }
    var compare: CompareStore { _compare! }

    init() {
        let d = UserDefaults.standard
        var saved: [AIProviderConfig] = []
        if let data = d.data(forKey: "providers"), let list = try? JSONDecoder().decode([AIProviderConfig].self, from: data) { saved = list }
        providers = AIProviderKind.allCases.map { kind in saved.first { $0.kind == kind } ?? AIProviderConfig(kind: kind) }
        activeProvider = d.string(forKey: "activeProvider") ?? "auto"
        if let p = d.string(forKey: "outputRoot") { outputRoot = URL(fileURLWithPath: p) }
        else { outputRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Quantize AI Models", isDirectory: true) }
        customPython = d.string(forKey: "customPython") ?? ""
        extraPaths = d.stringArray(forKey: "extraPaths") ?? []
        profile = (d.data(forKey: "machineProfile")).flatMap { try? JSONDecoder().decode(MachineProfile.self, from: $0) } ?? MachineProfile()
        petEnabled = d.bool(forKey: "petEnabled")
        hudEnabled = d.object(forKey: "hudEnabled") as? Bool ?? true
        celebrations = d.object(forKey: "celebrations") as? Bool ?? true
        agentMaxSteps = d.object(forKey: "agentMaxSteps") as? Int ?? 12
        shareBrainNotes = d.object(forKey: "shareBrainNotes") as? Bool ?? true
        theme = d.string(forKey: "theme") ?? "Indigo"
        appearance = d.string(forKey: "appearance") ?? "system"
        backdrop = d.object(forKey: "backdrop") as? Bool ?? true
        scene = d.string(forKey: "scene") ?? SceneKind.none.rawValue
        sceneStrength = d.object(forKey: "scene.strength") as? Double ?? 0.75
        sceneBlur = d.object(forKey: "scene.blur") as? Double ?? 0
        sceneSaturation = d.object(forKey: "scene.sat") as? Double ?? 1
        sceneSpeed = d.object(forKey: "scene.speed") as? Double ?? 1
        sceneThemed = d.bool(forKey: "scene.themed")
        sceneParallax = d.object(forKey: "scene.parallax") as? Bool ?? true
        sceneReacts = d.object(forKey: "scene.reacts") as? Bool ?? true
        sceneCycle = d.integer(forKey: "scene.cycle")
        sceneQuality = d.string(forKey: "scene.quality") ?? "balanced"
        sceneFPS = d.object(forKey: "scene.fps") as? Int ?? 30
        sceneYields = d.object(forKey: "scene.yields") as? Bool ?? true
        scenePauses = d.object(forKey: "scene.pauses") as? Bool ?? true
        textScale = d.object(forKey: "textScale") as? Double ?? 1
        petName = d.string(forKey: "petName") ?? "Pip"
        petSize = d.object(forKey: "petSize") as? Double ?? 92
        petHue = d.object(forKey: "petHue") as? Double ?? 0.1
        petChatty = d.object(forKey: "petChatty") as? Bool ?? true
        notifyWhenDone = d.bool(forKey: "notify")
        keepAwake = d.object(forKey: "keepAwake") as? Bool ?? true
        aiTimeoutMinutes = d.object(forKey: "aiTimeout") as? Int ?? 10
        roles = (d.dictionary(forKey: "roles") as? [String: String]) ?? [:]
        teacherKinds = d.stringArray(forKey: "teacherKinds") ?? []
        Theme.apply(theme)
        Theme.sceneOn = sceneOn
        _activity = ActivityCenter()
        _activity?.keepAwake = keepAwake
        _activity?.onFinish = { [weak self] job in
            if job.ok { self?.scenePulse = Date() }
            #if !QAI_SERVER
            guard let self, self.notifyWhenDone, !NSApp.isActive else { return }
            NSApp.requestUserAttention(.informationalRequest)
            NSSound(named: job.ok ? "Glass" : "Basso")?.play()
            #endif
        }
        _discover = DiscoverStore(app: self)
        _lab = LabStore(app: self)
        _nvidia = NvidiaStore(app: self)
        _train = TrainStore(app: self)
        _agent = AgentStore(app: self)
        _toolServers = ToolServerStore(app: self)
        _quantize = QuantizeStore(app: self)
        _chat = ChatStore(app: self)
        _compare = CompareStore(app: self)
        let auto = activeProvider == "auto"
        if auto {
            activeProvider = [AIProviderKind.claudeCode, .codex, .opencode, .gemini].first { ToolLocator.find($0.cliName ?? "") != nil }?.rawValue ?? ""
        }
        Task {
            await checkSignIns()
            // First launch: prefer a CLI that is actually signed in.
            if auto, providerHealth[activeProvider] == false,
               let good = [AIProviderKind.claudeCode, .codex].first(where: { providerHealth[$0.rawValue] == true }) {
                activeProvider = good.rawValue
            }
        }
        Task { await refreshEngines() }
        refreshLibrary()
        refreshAIContext()
    }

    private func saveProviders() {
        if let data = try? JSONEncoder().encode(providers) { UserDefaults.standard.set(data, forKey: "providers") }
    }

    func config(_ kind: AIProviderKind) -> AIProviderConfig { providers.first { $0.kind == kind } ?? AIProviderConfig(kind: kind) }

    func setConfig(_ c: AIProviderConfig) {
        if let i = providers.firstIndex(where: { $0.kind == c.kind }) { providers[i] = c }
    }

    var activeKind: AIProviderKind? { AIProviderKind(rawValue: activeProvider) }

    enum Role: String, CaseIterable, Identifiable {
        case planner, judge, teacher, agent
        var id: String { rawValue }
        var title: String { ["planner": "Planning ladders", "judge": "Reviewing steps and comparing answers", "teacher": "Teaching and grading", "agent": "Operating the app (Agent)"][rawValue]! }
    }

    func localClient() -> AIClient? {
        guard chat.status == .ready, let s = chat.server else { return nil }
        return AIClient(config: AIProviderConfig(kind: .local, model: s.modelField, baseURL: s.apiBase), apiKey: "local")
    }

    func client(kind: AIProviderKind) -> AIClient? {
        _ = keyRevision
        var c: AIClient
        if kind == .local {
            guard let l = localClient() else { return nil }
            c = l
        } else {
            c = AIClient(config: config(kind))
            guard c.availability().ok else { return nil }
        }
        c.timeout = Double(max(1, aiTimeoutMinutes)) * 60
        return c
    }

    /// The AI for a job: its own choice if set and usable, otherwise the main AI.
    func client(_ role: Role? = nil) -> AIClient? {
        if let role, let k = roles[role.rawValue].flatMap(AIProviderKind.init(rawValue:)), let c = client(kind: k) { return c }
        return activeKind.flatMap { client(kind: $0) }
    }

    /// One or more teachers. With several, they share the answering.
    func teachers() -> [AIClient] {
        let many = teacherKinds.compactMap(AIProviderKind.init(rawValue:)).filter { providerHealth[$0.rawValue] != false }.compactMap { client(kind: $0) }
        return many.isEmpty ? [client(.teacher)].compactMap { $0 } : many
    }

    /// Free sign-in checks for the subscription CLIs (no model request is made).
    func checkSignIns() async {
        for kind in [AIProviderKind.claudeCode, .codex] {
            if let ok = await AIClient(config: config(kind)).signedIn() { providerHealth[kind.rawValue] = ok }
        }
    }

    /// One-line AI status for the sidebar and hero.
    var aiStatus: (ok: Bool, text: String, detail: String) {
        guard let kind = activeKind else { return (false, "No AI connected", "Open Settings to connect") }
        _ = keyRevision
        if kind == .local { return chat.status == .ready ? (true, "Local model is driving", chat.model?.name ?? "Ready") : (false, "Load a model in Chat", "It becomes the app’s AI") }
        let avail = AIClient(config: config(kind)).availability()
        if !avail.ok { return (false, "\(kind.title) needs setup", avail.detail) }
        switch providerHealth[kind.rawValue] {
        case .some(true): return (true, "\(kind.title) connected", "Connected")
        case .some(false): return (false, "\(kind.title) needs sign-in", kind.cliName == nil ? "Check the API key" : "Click to sign in")
        case .none: return (true, "\(kind.title) found", "Found, not tested yet")
        }
    }

    func log(_ text: String, _ kind: ConsoleLine.Kind = .info) {
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            console.append(ConsoleLine(text: String(line), kind: kind))
        }
        if console.count > 3000 { console.removeFirst(console.count - 3000) }
        saveConsole()
    }

    /// Saves at most once every two seconds, however fast lines arrive.
    private func saveConsole() {
        guard consoleSave == nil else { return }
        consoleSave = Task { try? await Task.sleep(nanoseconds: 2_000_000_000); consoleSave = nil; ConsoleLine.store(console) }
    }

    func clearConsole() { console = []; ConsoleLine.store([]) }

    func flash(_ message: String) {
        toast = message
        Task { try? await Task.sleep(nanoseconds: 3_200_000_000); if toast == message { toast = nil } }
    }

    func refreshEngines() async {
        llama = Engines.llama()
        mlx = await Engines.detectMLX(customPython: customPython, refresh: true)
        enginesChecked = true
    }

    func installMLX(torch: Bool = false) {
        guard !mlxInstalling else { return }
        mlxInstalling = true; mlxLog = []; mlxError = nil
        Task {
            do {
                let rt = try await Engines.installMLX(torch: torch) { line in Task { @MainActor in self.mlxLog.append(line); self.log(line) } }
                mlx = rt
                flash("MLX runtime installed")
            } catch {
                mlxError = error.localizedDescription
            }
            mlxInstalling = false
        }
    }

    func refreshLibrary() {
        libraryLoading = true
        let root = outputRoot, extra = extraPaths.map { URL(fileURLWithPath: $0) }
        Task.detached(priority: .userInitiated) {
            let models = LibraryScanner.scan(outputRoot: root, extra: extra).sorted { $0.modified > $1.modified }
            await MainActor.run { self.library = models; self.libraryLoading = false }
        }
    }

    #if !QAI_SERVER   // the desktop app has its own file dialog and then calls quantize.attach
    func pickModel() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose a GGUF file, or a folder containing an MLX or Hugging Face model"
        panel.prompt = "Attach"
        return panel.runModal() == .OK ? panel.url : nil
    }
    #endif
}

// MARK: - Quantize session

/// A run that was stopped or cut off, remembered so it can be picked up after the app is opened again.
struct UnfinishedRun: Codable {
    var path: String
    var name: String
    var format: ModelFormat
    var budgetGB: Double
    var context: Int
    var ladder: [LadderStep]
    var goal: String
    var outputRoot: String
    var finished: [String]
    var startedAt = Date()
    var choices: Choices?
    var total: Int { ladder.filter(\.enabled).count }

    /// The options that change what a step is made from or how it is measured. With others, finished steps would be made again.
    struct Choices: Codable {
        var useImatrix: Bool, calibrationFile: String?, aiCalibration: Bool, measureQuality: Bool, runProbes: Bool, aiJudge: Bool
        var stopOnCliff: Bool, cliff: Double, evalChunks: Int
    }

    private static let key = "unfinishedRun"
    static func load() -> UnfinishedRun? {
        guard let d = UserDefaults.standard.data(forKey: key), let r = try? JSONDecoder().decode(UnfinishedRun.self, from: d),
              FileManager.default.fileExists(atPath: r.path) else { return nil }
        return r
    }
    static func store(_ r: UnfinishedRun?) {
        if let r, let d = try? JSONEncoder().encode(r) { UserDefaults.standard.set(d, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
    }
}

struct RowState {
    var state: StepState = .pending
    var fraction: Double = 0
    var note: String = ""
    var metrics: StepMetrics?
}

@MainActor @Observable
final class QuantizeStore {
    @ObservationIgnored unowned let app: AppModel

    var source: SourceModel?
    var isInspecting = false
    var loadError: String?

    var targetFormat: ModelFormat = .gguf
    var budgetGB: Double
    var context = 8192
    var ladder: [LadderStep] = []
    var goal = ""

    var planSummary: String?
    var planRecommended: String?
    var planProvider: String?
    var isPlanning = false
    var planError: String?

    // Options
    var useImatrix = true
    var aiCalibration = false
    var measureQuality = true
    var runProbes = true
    var aiJudge = true
    var stopOnCliff = true
    var cliff: Double = 60
    var calibrationFile: URL?
    var threads = Hardware.current.performanceCores
    /// Keep steps that an earlier run finished and that would come out the same.
    var reuse = UserDefaults.standard.object(forKey: "reuseSteps") as? Bool ?? true { didSet { UserDefaults.standard.set(reuse, forKey: "reuseSteps") } }
    var evalChunks = UserDefaults.standard.object(forKey: "evalChunks") as? Int ?? 6 { didSet { UserDefaults.standard.set(evalChunks, forKey: "evalChunks") } }
    var unfinished: UnfinishedRun? = UnfinishedRun.load() { didSet { UnfinishedRun.store(unfinished) } }
    var probes: [Probe] = (UserDefaults.standard.data(forKey: "probes")).flatMap { try? JSONDecoder().decode([Probe].self, from: $0) } ?? Probe.defaults {
        didSet { if let d = try? JSONEncoder().encode(probes) { UserDefaults.standard.set(d, forKey: "probes") } }
    }

    // Run state
    var isRunning = false
    var phase = ""
    var prepTitle: String?
    var prepFraction: Double?
    var rows: [String: RowState] = [:]
    var reference: StepMetrics?
    var referenceLabel: String?
    var aiFeed: [String] = []
    var report: RunReport?
    var runError: String?
    var startedAt: Date?
    var finishedAt: Date?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runJob: UUID?
    /// Seconds and bytes of the steps this run has really produced, for the time estimate.
    @ObservationIgnored private var paceSeconds = 0.0
    @ObservationIgnored private var paceBytes = 0.0
    @ObservationIgnored private var stepBegan: Date?

    init(app: AppModel) {
        self.app = app
        let ram = app.profile.modelBudgetGB
        budgetGB = app.profile.reservedGB > 0 || !app.profile.useDetected ? ram : ([8, 16, 24, 32, 48, 64, 96, 128].min(by: { abs($0 - ram) < abs($1 - ram) }) ?? 24)
    }

    var budgetChoices: [Double] {
        var set: Set<Double> = [8, 16, 24, 32, 48, 64]
        set.insert(budgetGB)
        return set.sorted()
    }

    var enabledCount: Int { ladder.filter(\.enabled).count }
    var hasResults: Bool { rows.values.contains { $0.metrics != nil } }
    var failedSteps: [LadderStep] { ladder.filter { rows[$0.label]?.state == .failed } }
    var keptCount: Int { rows.values.filter { $0.metrics?.reused == true }.count }

    /// How much of the whole ladder is done, 0 to 1.
    var overall: Double {
        let on = ladder.filter(\.enabled)
        guard !on.isEmpty else { return 0 }
        return on.reduce(0.0) { sum, s in
            guard let r = rows[s.label] else { return sum }
            return sum + (r.state == .running ? r.fraction : (r.state == .pending ? 0 : 1))
        } / Double(on.count)
    }

    /// "Step 2 of 5 · 1m 4s · about 3m left"
    func clock(since start: Date, at now: Date) -> String {
        let over = rows.values.filter { $0.state != .pending && $0.state != .running }.count
        var s = "Step \(min(enabledCount, over + 1)) of \(enabledCount) · " + Fmt.duration(now.timeIntervalSince(start))
        if let r = remaining(at: now) { s += " · about \(Fmt.roughly(r)) left" }
        return s
    }

    var finishedLine: String {
        guard let d = finishedAt, let s = startedAt else { return phase }
        let time = Fmt.duration(d.timeIntervalSince(s))
        var line = report == nil ? "\(phase) after \(time)" : "Finished in \(time)"
        if !failedSteps.isEmpty, report != nil { line += " · \(failedSteps.count) failed" }
        if keptCount > 0 { line += " · \(keptCount) kept from the last run" }
        return line
    }

    var startTitle: String {
        if !failedSteps.isEmpty, reuse { return report == nil ? "Continue" : "Retry \(failedSteps.count) Failed" }
        return hasResults ? "Run Again" : "Quantize \(enabledCount) Step\(enabledCount == 1 ? "" : "s")"
    }

    /// Time left, from the pace of the steps this run has finished. Nil until one has.
    func remaining(at now: Date) -> Double? {
        guard let source, paceBytes > 0, paceSeconds > 0 else { return nil }
        let left = ladder.filter { $0.enabled && rows[$0.label]?.state == .pending }.reduce(0.0) { $0 + Double($1.estimatedBytes(for: source)) }
        let current = ladder.first { rows[$0.label]?.state == .running }.map { Double($0.estimatedBytes(for: source)) } ?? 0
        let spent = stepBegan.map { now.timeIntervalSince($0) } ?? 0
        return max(1, left * paceSeconds / paceBytes + max(0, current * paceSeconds / paceBytes - spent))
    }

    func estimate(_ step: LadderStep) -> MemoryEstimate? {
        guard let source else { return nil }
        let bytes = rows[step.label]?.metrics?.sizeBytes ?? step.estimatedBytes(for: source)
        return MemoryEstimate.estimate(weightBytes: bytes, model: source, context: context)
    }

    func fit(_ step: LadderStep) -> FitLevel? { estimate(step)?.fit(budgetGB: budgetGB) }

    var recommendedLabel: String? {
        if let r = report?.recommended { return r }
        if let p = planRecommended, ladder.contains(where: { $0.label == p && $0.enabled }) { return p }
        guard let source else { return nil }
        return Planner.recommended(in: ladder, model: source, budgetGB: budgetGB, context: context)?.label
    }

    // MARK: Attach

    /// Opens the model of a run that was cut off, with the same ladder, and carries on. Steps it finished are kept.
    func resumeUnfinished() {
        guard let u = unfinished, !isRunning else { return }
        if u.outputRoot != app.outputRoot.path, FileManager.default.fileExists(atPath: u.outputRoot) { app.outputRoot = URL(fileURLWithPath: u.outputRoot) }
        attach(URL(fileURLWithPath: u.path)) {
            self.budgetGB = u.budgetGB; self.context = u.context; self.targetFormat = u.format; self.goal = u.goal
            if let c = u.choices {
                self.useImatrix = c.useImatrix; self.aiCalibration = c.aiCalibration; self.measureQuality = c.measureQuality; self.runProbes = c.runProbes
                self.aiJudge = c.aiJudge; self.stopOnCliff = c.stopOnCliff; self.cliff = c.cliff; self.evalChunks = c.evalChunks
                self.calibrationFile = c.calibrationFile.map { URL(fileURLWithPath: $0) }
            }
            // The pickers rebuild the ladder when these change, so the saved ladder goes in after that.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !self.isRunning, self.source?.url.path == URL(fileURLWithPath: u.path).resolvingSymlinksInPath().path else { return }
                self.ladder = u.ladder; self.reuse = true
                self.start()
            }
        }
    }

    func attach(_ url: URL, then next: (@MainActor () -> Void)? = nil) {
        guard !isRunning else { return }
        isInspecting = true; loadError = nil
        Task.detached(priority: .userInitiated) {
            let result = Result { try ModelInspector.inspect(url) }
            await MainActor.run {
                self.isInspecting = false
                switch result {
                case .success(let m):
                    self.source = m
                    self.targetFormat = m.format == .gguf ? .gguf : .mlx
                    self.resetRun()
                    self.planSummary = nil; self.planRecommended = nil; self.planError = nil
                    self.rebuildLadder()
                    self.app.section = .quantize
                    self.app.log("Attached \(m.name) — \(m.format.title), \(Fmt.params(m.paramCount)) params, \(Fmt.bytes(m.sizeBytes)), \(m.precisionLabel)")
                    if let p = m.problem { self.app.log(p, .error) }
                    next?()
                case .failure(let e):
                    self.loadError = e.localizedDescription
                }
            }
        }
    }

    func detach() {
        guard !isRunning else { return }
        source = nil; ladder = []; resetRun(); planSummary = nil; planRecommended = nil
    }

    func rebuildLadder() {
        guard let source else { return }
        ladder = Planner.defaultLadder(for: source, target: targetFormat, budgetGB: budgetGB, context: context)
        planSummary = nil; planRecommended = nil; planProvider = nil
    }

    func resetRun() {
        rows = [:]; reference = nil; referenceLabel = nil; aiFeed = []; report = nil; runError = nil
        phase = ""; prepTitle = nil; prepFraction = nil; startedAt = nil; finishedAt = nil
    }

    // MARK: AI plan

    func planWithAI() {
        guard let source, !isPlanning, !isRunning else { return }
        guard let ai = app.client(.planner) else { planError = "Connect an AI in Settings first."; return }
        isPlanning = true; planError = nil
        let base = Planner.defaultLadder(for: source, target: targetFormat, budgetGB: budgetGB, context: context)
        let prompt = AIPrompts.plan(model: source, target: targetFormat, hardware: app.hardware, budgetGB: budgetGB, context: context, goal: goal, current: base)
        let target = targetFormat
        app.log("Asking \(ai.name) for a quantization plan…", .ai)
        let job = app.activity.begin("Planning the ladder for \(source.name)", provider: ai.config.kind.title)
        Task {
            defer { app.activity.finish(job, ok: planError == nil, note: planError ?? planSummary) }
            do {
                let reply = try await ai.complete(system: AIPrompts.system, prompt: prompt)
                let plan = try JSONExtract.decode(AIPlan.self, from: reply)
                ladder = AIPlanner.ladder(from: plan, model: source, target: target, fallback: base)
                planSummary = plan.summary
                planRecommended = plan.recommended.flatMap { r in ladder.first { $0.label.caseInsensitiveCompare(r) == .orderedSame }?.label }
                planProvider = ai.config.kind.title
                app.providerHealth[ai.config.kind.rawValue] = true
                if let im = plan.useImatrix, target == .gguf { useImatrix = im }
                resetRun()
                app.log("Plan from \(ai.name): \(plan.summary ?? "")", .ai)
            } catch {
                planError = error.localizedDescription
                app.log("AI plan failed: \(error.localizedDescription)", .error)
            }
            isPlanning = false
        }
    }

    // MARK: Run

    /// - Parameter fresh: makes every step again, even those an earlier run finished.
    func start(fresh: Bool = false) {
        guard let source, !isRunning, enabledCount > 0 else { return }
        resetRun()
        paceSeconds = 0; paceBytes = 0; stepBegan = nil
        var opts = RunOptions(outputRoot: app.outputRoot, budgetGB: budgetGB)
        opts.context = context
        opts.targetFormat = targetFormat
        opts.useImatrix = useImatrix
        opts.calibrationFile = calibrationFile
        opts.aiCalibration = aiCalibration
        opts.measureQuality = measureQuality
        opts.runProbes = runProbes
        opts.aiJudge = aiJudge
        opts.stopOnCliff = stopOnCliff
        opts.cliffTop1 = cliff
        opts.threads = threads
        opts.goal = goal
        opts.probes = probes
        opts.evalChunks = evalChunks
        opts.reuse = reuse && !fresh
        opts.customPython = app.customPython.isEmpty ? nil : app.customPython
        let ai = app.client(.judge)
        for s in ladder where s.enabled { rows[s.label] = RowState() }
        isRunning = true
        unfinished = UnfinishedRun(path: source.url.path, name: source.name, format: targetFormat, budgetGB: budgetGB, context: context, ladder: ladder, goal: goal, outputRoot: app.outputRoot.path, finished: [],
            choices: .init(useImatrix: useImatrix, calibrationFile: calibrationFile?.path, aiCalibration: aiCalibration, measureQuality: measureQuality, runProbes: runProbes,
                           aiJudge: aiJudge, stopOnCliff: stopOnCliff, cliff: cliff, evalChunks: evalChunks))
        startedAt = Date()
        phase = "Getting ready"
        app.log("Starting ladder for \(source.name): \(ladder.filter(\.enabled).map(\.label).joined(separator: " → "))", .command)

        runJob = app.activity.begin("Quantizing \(source.name)", provider: ai?.config.kind.title ?? "Built-in rules")
        let (stream, continuation) = AsyncStream<PipelineEvent>.makeStream()
        let pipeline = Pipeline(source: source, steps: ladder, options: opts, ai: ai) { continuation.yield($0) }
        let consumer = Task { for await e in stream { self.handle(e) } }
        task = Task {
            do {
                let report = try await pipeline.run()
                continuation.finish()
                await consumer.value
                self.report = report
                let failed = report.results.filter { $0.state == .failed }.count
                self.phase = failed == 0 ? "Finished" : "Finished, \(failed) step\(failed == 1 ? "" : "s") failed"
                self.unfinished = nil
                self.app.log("Finished. Recommended: \(report.recommended ?? "—")", .info)
            } catch is CancellationError {
                continuation.finish()
                await consumer.value
                self.phase = "Stopped"
                self.app.log("Run stopped.", .error)
            } catch {
                continuation.finish()
                await consumer.value
                self.runError = Explain.failure(error.localizedDescription)
                self.phase = "Could not finish"
                self.app.log("Run failed: \(error.localizedDescription)", .error)
            }
            for (k, v) in self.rows where v.state == .running { self.rows[k]?.state = .failed; self.rows[k]?.note = "Stopped" }
            self.prepTitle = nil; self.prepFraction = nil
            if let j = self.runJob { self.app.activity.finish(j, ok: self.report != nil, note: self.report?.headline ?? self.runError ?? self.phase) }
            if self.report?.recommended != nil { self.app.celebrate() }
            self.isRunning = false
            self.finishedAt = Date()
            self.app.refreshLibrary()
        }
    }

    func cancel() { task?.cancel() }

    private func handle(_ e: PipelineEvent) {
        if let j = runJob {
            switch e {
            case .phase(let p): app.activity.step(j, AgentStep(.info, p))
            case .ai(let t): app.activity.step(j, AgentStep(.thought, t))
            case .log(let l) where l.hasPrefix("$"): app.activity.step(j, AgentStep(.tool, String(l.dropFirst(2).prefix(60)), l))
            case .stepState(let l, .done, _): app.activity.step(j, AgentStep(.result, "\(l) finished", rows[l]?.metrics.map { "\(Fmt.bytes($0.sizeBytes))" + ($0.top1.map { String(format: ", %.1f%% same top token", $0) } ?? "") } ?? ""))
            case .stepProgress(let l, let f, let n): app.activity.progress(j, f, "\(l): \(n)")
            case .prep(let t, let f): app.activity.progress(j, f, t)
            default: break
            }
        }
        switch e {
        case .phase(let p): phase = p; prepTitle = nil; prepFraction = nil
        case .log(let l): app.log(l, l.hasPrefix("$") ? .command : .info)
        case .prep(let title, let f): prepTitle = title; prepFraction = f
        case .reference(let m, let label): reference = m; referenceLabel = label
        case .stepState(let l, let s, let note):
            var r = rows[l] ?? RowState()
            r.state = s
            if let note { r.note = note }
            if s == .done { r.fraction = 1; r.note = "" }
            rows[l] = r
            if s == .running { stepBegan = Date() }
            if s == .done {
                if r.metrics?.reused != true, let b = stepBegan, let source, let st = ladder.first(where: { $0.label == l }) {
                    paceSeconds += Date().timeIntervalSince(b); paceBytes += Double(st.estimatedBytes(for: source))
                }
                stepBegan = nil
                unfinished?.finished.append(l)
                unfinished?.ladder = ladder
            }
            if s == .running { prepTitle = nil; prepFraction = nil }
        case .stepProgress(let l, let f, let note):
            var r = rows[l] ?? RowState()
            r.fraction = max(0, min(1, f)); r.note = note
            rows[l] = r
        case .stepMetrics(let l, let m):
            var r = rows[l] ?? RowState()
            r.metrics = m
            rows[l] = r
        case .stepUpdated(let s):
            if let i = ladder.firstIndex(where: { $0.label == s.label }) { ladder[i] = s }
        case .ai(let s): aiFeed.append(s); app.log(s, .ai)
        }
    }
}

// MARK: - Chat

struct ChatItem: Identifiable, Codable {
    var id = UUID()
    var role: String
    var content: String
    var reasoning = ""
    var tokens: Int?
    var tps: Double?
    var streaming = false
    var error: String?
    var finish: String?
    var attachments: [String] = []
    /// What is actually sent to the model (prompt plus attached text), when it differs from `content`.
    var sent: String?
    /// Result of running the reply's Python code: "ran", "fixed", "failed".
    var check: String?
    /// A message the app wrote (an automatic code check), not the person.
    var automatic: Bool?
    enum CodingKeys: String, CodingKey { case id, role, content, reasoning, tokens, tps, error, finish, attachments, sent, check, automatic }
}

struct Conversation: Identifiable, Codable {
    var id = UUID()
    var title = "New chat"
    var updated = Date()
    var modelName = ""
    var messages: [ChatItem] = []
}

struct Attachment: Identifiable { let id = UUID(); let name: String; let text: String }

@MainActor @Observable
final class ChatStore {
    enum Status: Equatable { case idle, loading, ready, failed(String) }
    enum Thinking: String, CaseIterable, Identifiable { case auto = "Model default", on = "On", off = "Off"; var id: String { rawValue } }
    @ObservationIgnored unowned let app: AppModel

    var model: LibraryModel?
    var status: Status = .idle
    var messages: [ChatItem] = []
    var input = ""
    var attachments: [Attachment] = []
    var isGenerating = false
    var loadSeconds: Double = 0
    var history: [Conversation] = []
    var conversationID = UUID()
    var previewHTML: String?
    var trainedContext = 0

    // Every one of these is free-form and persisted.
    var systemPrompt: String { didSet { save("chat.system", systemPrompt) } }
    var temperature: Double { didSet { save("chat.temp", temperature) } }
    var topP: Double { didSet { save("chat.topP", topP) } }
    var topK: Int { didSet { save("chat.topK", topK) } }
    var minP: Double { didSet { save("chat.minP", minP) } }
    var repeatPenalty: Double { didSet { save("chat.rep", repeatPenalty) } }
    /// 0 = unlimited.
    var maxTokens: Int { didSet { save("chat.max", maxTokens) } }
    var contextSize: Int { didSet { save("chat.ctx", contextSize) } }
    var kvCacheType: String { didSet { save("chat.kv", kvCacheType) } }
    var contextShift: Bool { didSet { save("chat.slide", contextShift) } }
    var extendContext: Bool { didSet { save("chat.yarn", extendContext) } }
    var thinking: Thinking { didSet { save("chat.think", thinking.rawValue) } }
    var autoContinue: Bool { didSet { save("chat.auto", autoContinue) } }
    /// 0 = no limit: keep continuing until the model finishes on its own.
    var maxContinues: Int { didSet { save("chat.continues", maxContinues) } }
    var useKnowledge: Bool { didSet { save("chat.know", useKnowledge) } }
    /// Run the Python in each reply (sandboxed) and have the model fix it when it crashes.
    var runCode: Bool { didSet { save("chat.runCode", runCode) } }
    /// 1 = off. Otherwise a reply with a Python function is re-sampled this many times and the answer whose behaviour most samples share wins.
    var bestOf: Int { didSet { save("chat.bestOf", bestOf) } }
    @ObservationIgnored private var repairs = 0
    var draftPath: String { didSet { save("chat.draft", draftPath) } }
    var cpuMoeLayers: Int { didSet { save("chat.ncmoe", cpuMoeLayers) } }

    @ObservationIgnored private(set) var server: ModelServer?
    @ObservationIgnored private var genTask: Task<Void, Never>?
    /// Shows text that has arrived but is still waiting for the next redraw.
    @ObservationIgnored private var showPending: (@MainActor () -> Void)?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        let d = UserDefaults.standard
        systemPrompt = d.string(forKey: "chat.system") ?? ""
        temperature = d.object(forKey: "chat.temp") as? Double ?? 0.7
        topP = d.object(forKey: "chat.topP") as? Double ?? 0.95
        topK = d.object(forKey: "chat.topK") as? Int ?? 40
        minP = d.object(forKey: "chat.minP") as? Double ?? 0.05
        repeatPenalty = d.object(forKey: "chat.rep") as? Double ?? 1.0
        maxTokens = d.object(forKey: "chat.max") as? Int ?? 0
        contextSize = d.object(forKey: "chat.ctx") as? Int ?? 16384
        kvCacheType = d.string(forKey: "chat.kv") ?? "f16"
        contextShift = d.object(forKey: "chat.slide") as? Bool ?? true   // when the context fills, slide the window instead of stopping
        extendContext = d.bool(forKey: "chat.yarn")
        thinking = Thinking(rawValue: d.string(forKey: "chat.think") ?? "") ?? .auto
        autoContinue = d.object(forKey: "chat.auto") as? Bool ?? true
        runCode = d.bool(forKey: "chat.runCode")
        bestOf = d.object(forKey: "chat.bestOf") as? Int ?? 1
        maxContinues = d.object(forKey: "chat.continues") as? Int ?? 0
        useKnowledge = d.bool(forKey: "chat.know")
        draftPath = d.string(forKey: "chat.draft") ?? ""
        cpuMoeLayers = d.integer(forKey: "chat.ncmoe")
        loadHistory()
    }

    private func save(_ k: String, _ v: Any) { UserDefaults.standard.set(v, forKey: k) }

    var apiBase: String? { status == .ready ? server?.apiBase : nil }

    /// Memory the current settings would need, for the live estimate in the parameters panel.
    func memoryNeed(for info: SourceModel?) -> Int64? {
        guard let info else { return nil }
        let kv = Double(info.kvBytesPerToken) * Double(contextSize) * (kvCacheType == "q8_0" ? 0.53 : (kvCacheType == "q4_0" ? 0.28 : 1))
        return Int64(Double(info.sizeBytes) * 1.03 + kv + 4e8)
    }

    func load(_ m: LibraryModel) {
        unload()
        model = m
        status = .loading
        trainedContext = 0
        let info = try? ModelInspector.inspect(m.url)
        trainedContext = info?.contextLength ?? 0
        var o = ModelServer.Options(contextSize: max(512, contextSize))
        o.kvCacheType = kvCacheType
        o.contextShift = contextShift
        if extendContext, trainedContext > 0, contextSize > trainedContext { o.ropeScale = Double(contextSize) / Double(trainedContext) }
        if !draftPath.isEmpty, FileManager.default.fileExists(atPath: draftPath), draftPath != m.url.path { o.draftPath = draftPath }
        o.cpuMoeLayers = cpuMoeLayers
        if let p = app.brain.tunedPrompt(for: m.url.path), systemPrompt.isEmpty { systemPrompt = p; app.flash("Using this model’s coached system prompt") }
        let s = ModelServer(modelURL: m.url, format: m.format, options: o)
        server = s
        app.log("Loading \(m.name) for chat (context \(contextSize), KV \(kvCacheType))…", .command)
        loadTask = Task {
            do {
                try await s.start { line in
                    if line.contains(" E ") || line.lowercased().contains("error") { Task { @MainActor in self.app.log(line, .error) } }
                }
                guard self.server === s else { s.stop(); return }
                loadSeconds = s.loadSeconds
                status = .ready
                app.log("\(m.name) is ready at \(s.apiBase)", .info)
            } catch is CancellationError {
            } catch {
                guard self.server === s else { return }
                status = .failed(error.localizedDescription)
                app.log("Could not load \(m.name): \(error.localizedDescription)", .error)
            }
        }
    }

    func reload() { if let m = model { load(m) } }

    func load(path: String) {
        guard let m = app.library.first(where: { $0.url.path == path }) ?? LibraryScanner.model(at: URL(fileURLWithPath: path), origin: .quantizeAI, group: "") else { app.flash("That model could not be found"); return }
        app.section = .chat
        load(m)
    }

    func unload() {
        stop()
        loadTask?.cancel()
        server?.stop()
        server = nil
        status = .idle
    }

    func clear() { stop(); persist(); messages = []; conversationID = UUID(); previewHTML = nil; attachments = [] }

    func stop() {
        showPending?()   // before a chat is saved or replaced, so its last words are not lost
        showPending = nil
        genTask?.cancel()
        genTask = nil
        guard isGenerating else { return }
        if let i = messages.indices.last { messages[i].streaming = false }
        isGenerating = false
        persist()
    }

    // MARK: History

    private var dir: URL { let u = Engines.appSupport.appendingPathComponent("chats", isDirectory: true); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }

    func loadHistory() {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        history = files.compactMap { try? JSONDecoder().decode(Conversation.self, from: Data(contentsOf: $0)) }.sorted { $0.updated > $1.updated }
    }

    private func persist() {
        guard !messages.isEmpty else { return }
        var c = Conversation(id: conversationID)
        c.title = String((messages.first { $0.role == "user" }?.content ?? "Chat").prefix(60))
        c.modelName = model?.name ?? ""
        c.messages = messages
        // Update this one chat in memory; re-reading every saved chat from disk after each reply stalled the window.
        guard let d = try? JSONEncoder().encode(c), (try? d.write(to: dir.appendingPathComponent("\(c.id).json"), options: .atomic)) != nil,
              let saved = try? JSONDecoder().decode(Conversation.self, from: d) else { loadHistory(); return }
        history.removeAll { $0.id == saved.id }
        history.insert(saved, at: 0)
    }

    func open(_ c: Conversation) { stop(); persist(); conversationID = c.id; messages = c.messages; previewHTML = nil }

    func delete(_ c: Conversation) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(c.id).json"))
        if c.id == conversationID { messages = []; conversationID = UUID() }
        history.removeAll { $0.id == c.id }
    }

    // MARK: Attachments

    func attach(_ urls: [URL]) {
        for u in urls {
            var text: String?
            if u.pathExtension.lowercased() == "pdf" { text = PDFDocument(url: u)?.string }
            else if Disk.size(of: u) < 4_000_000 { text = try? String(contentsOf: u, encoding: .utf8) }
            if let text, !text.isEmpty { attachments.append(Attachment(name: u.lastPathComponent, text: text)) }
            else { app.flash("\(u.lastPathComponent) has no readable text") }
        }
    }

    // MARK: Generation

    private func wire() -> [ChatMessage] {
        var h: [ChatMessage] = []
        let sys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sys.isEmpty { h.append(ChatMessage(role: "system", content: sys)) }
        h += messages.filter { !$0.streaming && $0.error == nil && !($0.sent ?? $0.content).isEmpty }.map { ChatMessage(role: $0.role, content: $0.sent ?? $0.content) }
        return h
    }

    private func params(thinking t: Bool?) -> ChatParams {
        var p = ChatParams(temperature: temperature, topP: topP, maxTokens: maxTokens)
        p.topK = topK > 0 ? topK : nil
        p.minP = minP > 0 ? minP : nil
        p.repeatPenalty = abs(repeatPenalty - 1) > 0.001 ? repeatPenalty : nil
        p.thinking = t ?? (thinking == .auto ? nil : thinking == .on)
        return p
    }

    func send(_ text: String? = nil) {
        let prompt = (text ?? input).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, status == .ready, server != nil, !isGenerating else { return }
        if text == nil { input = "" }
        var item = ChatItem(role: "user", content: prompt)
        var full = prompt
        if !attachments.isEmpty {
            item.attachments = attachments.map(\.name)
            full += attachments.map { "\n\n--- \($0.name) ---\n\($0.text)" }.joined()
            attachments = []
        }
        if useKnowledge {
            let hits = app.knowledge.search(prompt)
            if !hits.isEmpty {
                full = "Use these notes from the user's own files if they help:\n" + hits.map { "[\($0.source)]\n\($0.text)" }.joined(separator: "\n\n") + "\n\nRequest: " + full
                item.attachments += Array(Set(hits.map(\.source))).sorted()
            }
        }
        if full != prompt { item.sent = full }
        messages.append(item)
        repairs = 0
        generate(thinking: nil)
    }

    /// Throws away the last reply and asks again (optionally without thinking).
    func regenerate(thinking t: Bool? = nil) {
        guard !isGenerating, status == .ready else { return }
        while let l = messages.last, l.role == "assistant" { messages.removeLast() }
        guard messages.last?.role == "user" else { return }
        generate(thinking: t)
    }

    func continueReply() {
        guard !isGenerating, status == .ready, let l = messages.last, l.role == "assistant", !l.content.isEmpty else { return }
        generate(thinking: nil, resume: true)
    }

    private func generate(thinking t: Bool?, resume: Bool = false) {
        guard let server else { return }
        let base = wire()
        if resume { messages[messages.count - 1].streaming = true; messages[messages.count - 1].finish = nil }
        else { messages.append(ChatItem(role: "assistant", content: "", streaming: true)) }
        let id = messages[messages.count - 1].id
        isGenerating = true
        let rounds = autoContinue ? (maxContinues <= 0 ? Int.max : maxContinues) : 0
        genTask = Task {
            @MainActor func at() -> Int? { messages.firstIndex { $0.id == id } }
            // Tokens are shown about 25 times a second, not one by one: every change re-parses and redraws the whole reply.
            var newContent = "", newReasoning = "", waiting = false
            @MainActor func show() {
                guard !(newContent.isEmpty && newReasoning.isEmpty), let i = at() else { return }
                var m = messages[i]
                m.content += newContent; m.reasoning += newReasoning
                messages[i] = m
                newContent = ""; newReasoning = ""
            }
            showPending = show
            var think = t
            var history = base
            var resuming = resume
            var round = 0
            do {
                while true {
                    if resuming {
                        guard let i = at() else { break }
                        if history.last?.role != "assistant" { history.append(ChatMessage(role: "assistant", content: messages[i].content)) }
                        else { history[history.count - 1].content = messages[i].content }
                        history.append(ChatMessage(role: "user", content: "Continue exactly where you stopped. Do not repeat anything, do not restart, and do not add commentary."))
                        think = false
                    }
                    var finish = ""
                    let before = at().map { messages[$0].content.count } ?? 0
                    do {
                        for try await d in ChatClient.stream(server: server, messages: history, params: params(thinking: think)) {
                            guard let i = at(), !Task.isCancelled else { break }   // after Stop, nothing more is shown: it would not be saved
                            switch d {
                            case .content(let c): newContent += c
                            case .reasoning(let r): newReasoning += r
                            case .stats(let n, let tps): messages[i].tokens = (messages[i].tokens ?? 0) + n; messages[i].tps = tps
                            case .finish(let f): finish = f
                            }
                            if !waiting {
                                waiting = true
                                Task { @MainActor in try? await Task.sleep(for: .milliseconds(40)); waiting = false; show() }
                            }
                        }
                    } catch where contextShift && "\(error.localizedDescription)".contains("exceed_context_size") {
                        // The conversation outgrew the window: forget the oldest turn and ask again.
                        let first = history.first?.role == "system" ? 1 : 0
                        if resuming { history.removeLast() }   // the "continue" turn is added again above
                        guard history.count - first > 1 else { throw error }
                        history.remove(at: first)
                        while history.count - first > 1, history[first].role == "assistant" { history.remove(at: first) }
                        app.log("The chat no longer fits the context window; leaving out the oldest turn.", .info)
                        continue
                    }
                    show()
                    guard let i = at(), !Task.isCancelled else { break }
                    if resuming { history.removeLast() }   // drop the synthetic "continue" turn
                    messages[i].finish = finish
                    guard finish == "length", round < rounds else { break }
                    round += 1
                    if messages[i].content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // The whole allowance went on thinking: answer directly instead of returning nothing.
                        if think == false { break }
                        think = false
                        app.log("Reply budget was used up by thinking; answering without it.", .info)
                    } else {
                        if messages[i].content.count == before { break }
                        resuming = true
                        app.log("Reply reached its limit; continuing (\(round)/\(rounds)).", .info)
                    }
                }
            } catch is CancellationError {
            } catch {
                if let i = at() { messages[i].error = Task.isCancelled ? nil : error.localizedDescription }
            }
            show()   // whatever arrived before a stop or an error is kept
            if let i = at() {
                messages[i].streaming = false
                if let html = Self.html(in: messages[i].content) { previewHTML = html }
            }
            // Best of N: re-sample and keep the answer whose behaviour most samples agree on.
            if bestOf > 1, !Task.isCancelled, let i = at(), messages[i].error == nil, let entry = CodeGym.entryPoint(in: messages[i].content),
               let question = messages.last(where: { $0.role == "user" && $0.automatic != true }) {
                app.log("Best of \(bestOf): sampling more answers and comparing what they do.", .info)
                let task = CodeTask(skill: "chat", entry: entry, prompt: question.sent ?? question.content, tests: "")
                let sys = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if let voted = try? await CodeGym.votedAnswer(server: server, task: task, samples: bestOf, maxTokens: maxTokens > 0 ? maxTokens : 2048,
                                                             first: messages[i].content, system: sys.isEmpty ? CodeGym.system : sys, entryFromAnswer: true),
                   let j = at() {
                    if voted != messages[j].content { messages[j].content = voted; messages[j].check = "voted" }
                    else if messages[j].check == nil { messages[j].check = "vote-kept" }
                }
            }
            // Run the reply's Python. A crash goes back to the model, up to twice; problems the model cannot fix (input, files, network, time) do not.
            if runCode, !Task.isCancelled, let i = at(), messages[i].error == nil, CodeCheck.extractCode(messages[i].content, languages: ["python", "py", "python3"]) != nil,
               messages[i].content.contains("```"), let o = await CodeCheck.run(answer: messages[i].content, test: "", language: "python") {
                if o.passed { messages[i].check = repairs > 0 ? "fixed" : "ran" }
                else {
                    messages[i].check = "failed"
                    let fixable = !["EOFError", "PermissionError", "Timed out", "ModuleNotFoundError", "Operation not permitted"].contains { o.output.contains($0) }
                    if fixable, repairs < 2, !Task.isCancelled {
                        repairs += 1
                        app.log("Code check: the reply's code failed (\(o.output.suffix(120))); asking the model to fix it (\(repairs)/2).", .info)
                        var fix = ChatItem(role: "user", content: "Automatic check: running your code failed:\n```\n\(String(o.output.suffix(800)))\n```\nFix it and give the complete corrected code.")
                        fix.automatic = true
                        messages.append(fix)
                        isGenerating = false
                        generate(thinking: nil)
                        return
                    }
                }
            }
            guard !Task.isCancelled else { return }   // stop() already tidied up, and another reply may be running by now
            isGenerating = false
            persist()
        }
    }

    /// The largest complete HTML document in a reply, if there is one.
    static func html(in text: String) -> String? {
        var best: String?
        for part in text.components(separatedBy: "```").enumerated() where part.offset % 2 == 1 {
            var body = part.element
            if let nl = body.firstIndex(of: "\n") { body = String(body[body.index(after: nl)...]) }
            let l = body.lowercased()
            if l.contains("<html") || l.contains("<!doctype html") || l.contains("<svg"), body.count > (best?.count ?? 0) { best = body }
        }
        if best == nil, let r = text.range(of: "<!doctype html", options: .caseInsensitive) { best = String(text[r.lowerBound...]) }
        return best
    }
}

// MARK: - Compare

struct CompareResult: Identifiable {
    var id: String { model.id }
    let model: LibraryModel
    var state: StepState = .pending
    var text = ""
    var tps: Double?
    var loadSeconds: Double?
    var error: String?
}

@MainActor @Observable
final class CompareStore {
    @ObservationIgnored unowned let app: AppModel
    var selected: [String] = []
    var prompt = "Explain what quantization does to a neural network, in three sentences."
    var results: [CompareResult] = []
    var isRunning = false
    var verdict: String?
    var isJudging = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(app: AppModel) { self.app = app }

    func toggle(_ m: LibraryModel) {
        if let i = selected.firstIndex(of: m.id) { selected.remove(at: i) }
        else if selected.count < 4 { selected.append(m.id) }
    }

    func run() {
        let models = selected.compactMap { id in app.library.first { $0.id == id } }
        guard !models.isEmpty, !isRunning, !prompt.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        app.chat.unload()
        results = models.map { CompareResult(model: $0) }
        verdict = nil
        isRunning = true
        let question = prompt
        task = Task {
            for i in results.indices {
                if Task.isCancelled { break }
                results[i].state = .running
                let m = results[i].model
                let server = ModelServer(modelURL: m.url, format: m.format, options: .init(contextSize: 4096))
                do {
                    try await server.start()
                    results[i].loadSeconds = server.loadSeconds
                    for try await d in ChatClient.stream(server: server, messages: [ChatMessage(role: "user", content: question)], params: ChatParams(temperature: 0, topP: 1, maxTokens: 700, seed: 7)) {
                        switch d {
                        case .content(let c): results[i].text += c
                        case .reasoning, .finish: break
                        case .stats(_, let tps): results[i].tps = tps
                        }
                    }
                    results[i].state = .done
                } catch is CancellationError {
                    results[i].state = .failed; results[i].error = "Stopped"
                } catch {
                    results[i].state = .failed; results[i].error = error.localizedDescription
                }
                server.stop()
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            isRunning = false
        }
    }

    func stop() { task?.cancel() }

    func judge() {
        guard let ai = app.client(.judge), !isJudging else { return }
        let done = results.filter { $0.state == .done }
        guard done.count > 1 else { return }
        isJudging = true
        let body = done.enumerated().map { "ANSWER \($0.offset + 1) — \($0.element.model.name) (\(Fmt.bytes($0.element.model.sizeBytes))):\n\(String($0.element.text.prefix(1800)))" }.joined(separator: "\n\n")
        let prompt = "The same prompt was given to several quantized variants of a model.\n\nPROMPT: \(self.prompt)\n\n\(body)\n\nCompare the answers for correctness, completeness and instruction-following. For this one request reply in plain prose (no JSON): two or three sentences naming the best answer, any variant that has visibly degraded, and the smallest variant that is still as good as the best."
        Task {
            do { verdict = try await ai.complete(system: "You are a careful evaluator of language-model outputs.", prompt: prompt) }
            catch { verdict = "The AI could not judge these answers: \(error.localizedDescription)" }
            isJudging = false
        }
    }
}
