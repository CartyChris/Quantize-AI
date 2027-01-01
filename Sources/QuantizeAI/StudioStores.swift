#if QAI_SERVER
import Foundation
#else
import SwiftUI
#endif
import Observation
import QuantizeCore

// MARK: - Activity center (feeds the floating AI activity box)

@MainActor @Observable
final class ActivityCenter {
    struct Job: Identifiable {
        let id = UUID()
        var title: String
        var provider: String
        let startedAt = Date()
        var finishedAt: Date?
        var ok = true
        var steps: [AgentStep] = []
        var progress: Double?
        var note = ""
        var running: Bool { finishedAt == nil }
    }

    var jobs: [Job] = []
    var expanded = false
    var dismissed = false
    var focus: UUID?
    @ObservationIgnored var keepAwake = true { didSet { if !keepAwake { awake.forEach { _ in KeepAwake.shared.end() }; awake = [] } } }
    @ObservationIgnored private var awake = Set<UUID>()

    var current: Job? { jobs.first { $0.id == focus } ?? jobs.last { $0.running } ?? jobs.last }
    var isBusy: Bool { jobs.contains { $0.running } }

    @discardableResult
    func begin(_ title: String, provider: String = "") -> UUID {
        let job = Job(title: title, provider: provider)
        jobs.append(job)
        if keepAwake { awake.insert(job.id); KeepAwake.shared.begin(title) }
        if jobs.count > 30 { jobs.removeFirst(jobs.count - 30) }
        focus = job.id
        dismissed = false
        return job.id
    }

    func step(_ id: UUID, _ step: AgentStep) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].steps.append(step)
        if jobs[i].steps.count > 400 { jobs[i].steps.removeFirst(100) }
        if step.kind != .result { jobs[i].note = step.title }
    }

    func progress(_ id: UUID, _ fraction: Double?, _ note: String) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].progress = fraction
        if !note.isEmpty { jobs[i].note = note }
    }

    func finish(_ id: UUID, ok: Bool, note: String? = nil) {
        if awake.remove(id) != nil { KeepAwake.shared.end() }
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].running else { return }
        jobs[i].finishedAt = Date()
        jobs[i].ok = ok
        jobs[i].progress = nil
        if let note, !note.isEmpty { jobs[i].note = note }
        onFinish?(jobs[i])
    }

    @ObservationIgnored var onFinish: ((Job) -> Void)?
}

// MARK: - Weight Lab

@MainActor @Observable
final class LabStore {
    enum Metric: String, CaseIterable, Identifiable {
        case bits = "Bits per weight", spread = "Spread (σ)", magnitude = "Magnitude", sparsity = "Sparsity", importance = "Block importance"
        var id: String { rawValue }
    }
    @ObservationIgnored unowned let app: AppModel

    var model: SourceModel?
    var error: String?
    var stats: [String: TensorStat] = [:]
    var statsLoading = false
    var metric: Metric = .spread
    var selected: String?
    var grid: WeightGrid?
    var gridFor: String?
    var gridLoading = false
    var importance: [Double] = []
    var scanning = false

    var ops: [WeightOp] = []
    var outputName = "edited"
    var busy = false
    var progress: Double = 0
    var note = ""
    var lastOutput: URL?
    var sparse: SparseResult?
    // Weight-space programming
    var programGoal = ""
    var programRounds = 3
    var programLog: [String] = []
    var program: WSPRun?
    // Questions about the weights
    var question = ""
    var asking = false
    var askNote = ""
    var answers: [WeightAnswer] = []
    /// Which AI answers and programs in the Lab. Empty = the one chosen for agent work in Settings.
    var labAI = ""
    // Search the weights
    var searching = false
    var searchMode = false
    var searchQuery = ""
    var searchKind: SearchKind = .auto
    var searchWithAI = false
    var searchNote = ""
    var searchError: String?
    var searchResult: SearchResult?
    var searchAnswer: SearchAnswer?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var askTask: Task<Void, Never>?

    init(app: AppModel) { self.app = app }

    var ai: AIClient? { AIProviderKind(rawValue: labAI).flatMap { app.client(kind: $0) } ?? app.client(.agent) ?? app.client() }

    /// Any connected AI answers a question about this model's weights by measuring them.
    func ask(_ text: String? = nil) {
        let q = (text ?? question).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !asking, !q.isEmpty, let model else { return }
        guard let ai else { error = "Connect an AI in Settings first."; return }
        asking = true; askNote = "Thinking"; error = nil; question = ""
        let job = app.activity.begin("Asking about \(model.name): \(q)", provider: ai.config.kind.title)
        let earlier = answers, tensor = selected, py = app.customPython.isEmpty ? nil : app.customPython
        askTask = Task {
            do {
                let a = try await WeightExplainer.ask(ai: ai, model: model, question: q, selected: tensor, earlier: earlier, customPython: py, onStep: { s in
                    Task { @MainActor in
                        self.app.activity.step(job, s)
                        if s.kind == .thought { self.askNote = s.title } else if s.kind == .tool { self.askNote = "Measuring (\(s.title))" }
                    }
                }, onProgress: { f, n in Task { @MainActor in self.app.activity.progress(job, f, n) } })
                if self.model?.url == model.url { answers.append(a) }
                app.activity.finish(job, ok: true, note: "\(a.evidence.count) measurements")
            } catch {
                let m = error is CancellationError ? "Stopped" : error.localizedDescription
                if !(error is CancellationError) { self.error = m; question = q }
                app.activity.finish(job, ok: false, note: m)
            }
            asking = false
        }
    }

    func stopAsking() { askTask?.cancel() }

    /// Searches this model's weights: directly, or by having the chosen AI turn the question into searches.
    func search() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !searching, !q.isEmpty, let model else { return }
        if searchWithAI, ai == nil { searchError = "Connect an AI in Settings first."; return }
        searching = true; searchError = nil; searchResult = nil; searchAnswer = nil; searchNote = "Searching"
        let kind = searchKind, ai = searchWithAI ? self.ai : nil, py = app.customPython.isEmpty ? nil : app.customPython
        let job = app.activity.begin("Searching \(model.name): \(q)", provider: ai?.config.kind.title ?? "")
        searchTask = Task {
            do {
                let progress: @Sendable (Double, String) -> Void = { f, n in Task { @MainActor in self.searchNote = n; self.app.activity.progress(job, f, n) } }
                if let ai {
                    let a = try await WeightSearch.ask(ai: ai, model: model, question: q, customPython: py, onStep: { s in
                        Task { @MainActor in self.searchNote = s; self.app.activity.step(job, AgentStep(.info, s)) }
                    }, onProgress: progress)
                    if self.model?.url == model.url { searchAnswer = a }
                } else {
                    let r = try await WeightSearch.search(model: model.url, query: q, kind: kind, customPython: py, onProgress: progress)
                    if self.model?.url == model.url { searchResult = r }
                }
                app.activity.finish(job, ok: true)
            } catch {
                let m = error is CancellationError || Task.isCancelled ? "Stopped" : error.localizedDescription
                if m != "Stopped" { searchError = m }
                app.activity.finish(job, ok: false, note: m)
            }
            searching = false
        }
    }

    func stopSearch() { searchTask?.cancel() }

    /// The connected AI edits the weights directly from a plain-English goal, measuring every change.
    func programWeights(goal: String? = nil) {
        guard !busy, let model, let ai else { error = "Open an MLX model and connect an AI first."; return }
        let g = (goal ?? programGoal).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.isEmpty else { error = "Describe the change you want."; return }
        busy = true; progress = 0; note = "Starting"; error = nil; program = nil; programLog = []
        let job = app.activity.begin("Programming the weights of \(model.name)", provider: ai.config.kind.title)
        app.activity.expanded = true
        let root = app.outputRoot, py = app.customPython.isEmpty ? nil : app.customPython, rounds = programRounds
        let findings = answers.suffix(3).map { "Q: \($0.question)\nA: \($0.answer.prefix(1500))" }.joined(separator: "\n\n")
        task = Task {
            let (stream, cont) = AsyncStream<TrainEvent>.makeStream()
            let consumer = Task { @MainActor in
                for await e in stream {
                    switch e {
                    case .stage(let s): self.note = s; self.programLog.append(s); self.app.activity.step(job, AgentStep(.info, s))
                    case .progress(let f, let n): if let f { self.progress = f }; self.app.activity.progress(job, f, n)
                    case .ai(let s): self.programLog.append(s); self.app.log(s, .ai); self.app.activity.step(job, AgentStep(.thought, s))
                    case .log(let s): self.app.log(s)
                    default: break
                    }
                }
            }
            do {
                let r = try await WeightProgrammer.run(ai: ai, model: model, goal: g, rounds: rounds, outputRoot: root, customPython: py, findings: findings) { cont.yield($0) }
                cont.finish(); await consumer.value
                program = r
                app.activity.finish(job, ok: true, note: String(format: "Goal tests %.0f%% → %.0f%%", r.baseline, r.best))
                if r.outputPath != nil { app.refreshLibrary(); app.celebrate() }
            } catch {
                cont.finish(); await consumer.value
                let m = error is CancellationError ? "Stopped" : error.localizedDescription
                self.error = m; app.activity.finish(job, ok: false, note: m)
            }
            busy = false
        }
    }

    func cancel() { task?.cancel() }

    private func run(_ title: String, _ work: @escaping (@escaping @Sendable (Double, String) -> Void) async throws -> SparseResult) {
        guard !busy else { return }
        busy = true; progress = 0; note = "Starting"; error = nil; sparse = nil
        let job = app.activity.begin(title)
        app.activity.step(job, AgentStep(.tool, "qai_arch", title))
        task = Task {
            do {
                let r = try await work { f, n in Task { @MainActor in self.progress = f; self.note = n; self.app.activity.progress(job, f, n) } }
                sparse = r
                app.activity.finish(job, ok: true, note: "\(Fmt.params(r.activeParams)) of \(Fmt.params(r.totalParams)) parameters active per token")
                app.refreshLibrary()
            } catch {
                let m = error is CancellationError ? "Stopped" : error.localizedDescription
                self.error = m
                app.activity.finish(job, ok: false, note: m)
            }
            busy = false
        }
    }

    func sparsify(experts: Int, active: Int, recover: Int) {
        guard let model else { return }
        let root = app.outputRoot, py = app.customPython
        // Recovery holds the dense and sparse models in memory together.
        let steps = Double(model.paramCount) * 2 + Double(model.sizeBytes) > Double(app.hardware.ramBytes) * 0.6 ? 0 : recover
        if steps != recover { app.flash("Recovery training skipped: not enough memory for both models") }
        run("Building a \(active)-of-\(experts) sparse \(model.name)") { p in
            try await ArchLab.sparsify(source: model, experts: experts, active: active, recoverSteps: steps, calibration: nil, outputRoot: root, customPython: py, onProgress: p)
        }
    }

    func mergeSpecialists(_ parts: [(model: SourceModel, prompts: [String])]) {
        let root = app.outputRoot, py = app.customPython
        run("Merging \(parts.count) specialists") { p in try await ArchLab.specialists(parts, outputRoot: root, customPython: py, onProgress: p) }
    }

    func open(_ url: URL) {
        error = nil
        Task.detached {
            let result = Result { try ModelInspector.inspect(url) }
            await MainActor.run {
                switch result {
                case .success(let m):
                    self.model = m; self.stats = [:]; self.selected = nil; self.grid = nil; self.gridFor = nil
                    self.importance = []; self.ops = []; self.lastOutput = nil; self.sparse = nil
                    self.stopAsking(); self.answers = []; self.program = nil
                    self.stopSearch(); self.searchResult = nil; self.searchAnswer = nil; self.searchError = nil
                    self.app.section = .lab
                    self.loadStats()
                case .failure(let e): self.error = e.localizedDescription
                }
            }
        }
    }

    func loadStats() {
        guard let model, !statsLoading else { return }
        statsLoading = true
        let python = app.customPython
        Task {
            do {
                let list = try await LabEngine.stats(model: model.url, customPython: python)
                if self.model?.url == model.url { stats = Dictionary(list.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }) }
            } catch { self.error = error.localizedDescription }
            statsLoading = false
        }
    }

    func select(_ name: String?) {
        selected = name
        guard let name, let model, gridFor != name else { return }
        grid = nil; gridFor = name; gridLoading = true
        let python = app.customPython
        Task {
            let g = try? await LabEngine.grid(model: model.url, tensor: name, size: 36, customPython: python)
            if gridFor == name { grid = g; gridLoading = false }
        }
    }

    func scanLayers() {
        guard let model, !scanning else { return }
        guard model.format != .gguf else { error = "The block scan runs on MLX and Safetensors models. For GGUF, scan the model’s MLX or Safetensors original."; return }
        scanning = true
        let job = app.activity.begin("Scanning block importance in \(model.name)")
        let python = app.customPython
        Task {
            do {
                importance = try await LabEngine.layerScan(model: model.url, customPython: python) { f, n in Task { @MainActor in self.app.activity.progress(job, f, n) } }
                metric = .importance
                app.activity.finish(job, ok: true, note: "Least important blocks: \(leastImportant(4).map(String.init).joined(separator: ", "))")
            } catch { self.error = error.localizedDescription; app.activity.finish(job, ok: false, note: error.localizedDescription) }
            scanning = false
        }
    }

    /// Indices of the blocks that change the residual stream least (never the first two or the last).
    func leastImportant(_ n: Int) -> [Int] {
        guard importance.count > 4 else { return [] }
        return importance.enumerated().filter { $0.offset >= 2 && $0.offset < importance.count - 1 }
            .sorted { $0.element < $1.element }.prefix(n).map(\.offset).sorted()
    }

    /// 0…1 colour value for a tensor under the current metric.
    func value(for t: SourceModel.TensorInfo, range: (Double, Double)) -> Double? {
        let raw: Double?
        switch metric {
        case .bits: raw = t.bits
        case .spread: raw = stats[t.name]?.std
        case .magnitude: raw = stats[t.name]?.absmean
        case .sparsity: raw = stats[t.name]?.sparsity
        case .importance: raw = t.layer.flatMap { $0 < importance.count ? importance[$0] : nil }
        }
        guard let raw else { return nil }
        return range.1 > range.0 ? (raw - range.0) / (range.1 - range.0) : 0.5
    }

    func raw(_ t: SourceModel.TensorInfo) -> Double? {
        switch metric {
        case .bits: return t.bits
        case .spread: return stats[t.name]?.std
        case .magnitude: return stats[t.name]?.absmean
        case .sparsity: return stats[t.name]?.sparsity
        case .importance: return t.layer.flatMap { $0 < importance.count ? importance[$0] : nil }
        }
    }

    func apply() {
        guard let model, !busy, !ops.isEmpty else { return }
        busy = true; progress = 0; note = "Starting"; error = nil
        let job = app.activity.begin("Editing \(model.name)")
        for op in ops { app.activity.step(job, AgentStep(.tool, op.summary)) }
        let ops = self.ops, name = outputName, root = app.outputRoot, python = app.customPython
        task = Task {
            do {
                let out = try await LabEngine.edit(source: model, ops: ops, name: name, outputRoot: root, customPython: python) { f, n in
                    Task { @MainActor in self.progress = f; self.note = n; self.app.activity.progress(job, f, n) }
                }
                lastOutput = out
                app.activity.finish(job, ok: true, note: "Saved \(out.lastPathComponent)")
                app.flash("Saved \(out.lastPathComponent)")
                app.refreshLibrary()
            } catch {
                self.error = error.localizedDescription
                app.activity.finish(job, ok: false, note: error.localizedDescription)
            }
            busy = false
        }
    }
}

// MARK: - Train

@MainActor @Observable
final class TrainStore {
    @ObservationIgnored unowned let app: AppModel

    var datasets: [DatasetInfo] = []
    var selectedDataset: String?
    var traces: [Trace] = []
    var runs: [TrainRun] = []
    var student: SourceModel?
    var config = TrainConfig()
    var coachRounds = 3
    var method = "code"
    var gym = GymConfig()
    var gymRounds: [GymRound] = []
    var campaignRounds = 3
    var tracesPerRound = 24
    var hfDataset = ""
    var hfLimit = 200

    var newName = ""
    var newGoal = ""
    var trainCount = 24
    var evalCount = 6

    var busy = false
    var stage = ""
    var progress: Double?
    var note = ""
    var liveLoss: [LossPoint] = []
    var liveVal: [LossPoint] = []
    var before: EvalSummary?
    var after: EvalSummary?
    var peakGB: Double?
    var error: String?
    var notes = ""
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var job: UUID?

    init(app: AppModel) { self.app = app }

    var dataset: DatasetInfo? { datasets.first { $0.id == selectedDataset } }

    func refresh() {
        let brain = app.brain
        datasets = brain.datasets()
        if !busy { Trainer.markInterrupted(brain) }
        runs = brain.runs()
        notes = brain.notes
        if selectedDataset == nil || !datasets.contains(where: { $0.id == selectedDataset }) { selectedDataset = datasets.first?.id }
        traces = selectedDataset.map { brain.traces($0) } ?? []
    }

    func saveNotes() { app.brain.notes = notes; app.refreshAIContext() }

    func setStudent(_ url: URL) {
        Task.detached {
            let m = try? ModelInspector.inspect(url)
            await MainActor.run { if let m { self.student = m; self.app.section = .train } else { self.error = "That model could not be read." } }
        }
    }

    private func begin(_ title: String, provider: String) {
        busy = true; error = nil; stage = title; progress = nil; note = ""
        job = app.activity.begin(title, provider: provider)
    }

    private func handle(_ e: TrainEvent) {
        switch e {
        case .stage(let s): stage = s; progress = nil; if let job { app.activity.step(job, AgentStep(.info, s)) }
        case .progress(let f, let n): progress = f; note = n; if let job { app.activity.progress(job, f, n) }
        case .log(let l): app.log(l, l.hasPrefix("$") ? .command : .info); if let job, l.hasPrefix("$") { app.activity.step(job, AgentStep(.tool, "mlx_lm lora", l)) }
        case .trace(let t):
            traces.append(t)
            if let job { app.activity.step(job, AgentStep(.result, "Golden trace · \(t.skill)", String(t.prompt.prefix(160)))) }
        case .loss(let t, let v, let p):
            if let t { liveLoss.append(t) }
            if let v { liveVal.append(v) }
            if let p { peakGB = p }
        case .eval(let s, let phase):
            if phase == "Before" || phase == "Round 0" { before = s } else if method != "code" || s.score >= (after?.score ?? before?.score ?? 0) { after = s }
            if let job { app.activity.step(job, AgentStep(.result, method == "code" ? "\(phase): \(s.working) of \(s.items.count) exam problems solved" : "\(phase): teacher score \(Int(s.score))/100", s.items.map { "\(Int($0.score ?? 0))/10 — \($0.notes ?? "")" }.joined(separator: "\n"))) }
        case .ai(let s): app.log(s, .ai); if let job { app.activity.step(job, AgentStep(.thought, s)) }
        case .round(let r):
            gymRounds.append(r)
            if let job { app.activity.step(job, AgentStep(.result, "Round \(r.round): exam \(Int(r.examPrefs ?? r.examSFT ?? 0))%\(r.kept ? " · kept" : " · set aside")", "\(r.selfSolved) solved by the student, \(r.teacherSolved) by the teacher, \(r.unsolved) unsolved · \(r.examples) verified answers")) }
        }
    }

    private func end(_ error: Error?) {
        if let error, !(error is CancellationError) { self.error = error.localizedDescription }
        if let job { app.activity.finish(job, ok: error == nil, note: error == nil ? stage : (error is CancellationError ? "Stopped" : error!.localizedDescription)) }
        busy = false; progress = nil
        refresh()
        app.refreshLibrary()
        app.refreshAIContext()
    }

    private func pump(_ work: @escaping (@escaping @Sendable (TrainEvent) -> Void) async throws -> Void) {
        let (stream, cont) = AsyncStream<TrainEvent>.makeStream()
        let consumer = Task { for await e in stream { self.handle(e) } }
        task = Task {
            var failure: Error?
            do { try await work { cont.yield($0) } } catch { failure = error }
            cont.finish()
            await consumer.value
            self.end(failure)
        }
    }

    func buildDataset() {
        let teachers = app.teachers()
        guard !busy, let ai = teachers.first else { error = "Connect an AI in Settings to act as the teacher."; return }
        let goal = newGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { error = "Describe what the model should get better at."; return }
        let brain = app.brain
        let info = brain.createDataset(name: newName.isEmpty ? String(goal.prefix(40)) : newName, goal: goal, teacher: ai.name)
        selectedDataset = info.id; traces = []
        datasets = brain.datasets()
        begin("Building “\(info.name)” with \(ai.config.kind.title)", provider: ai.config.kind.title)
        let n = trainCount, m = evalCount
        pump { emit in try await Teacher.buildDataset(teachers: teachers, brain: brain, dataset: info, trainCount: n, evalCount: m, emit: emit) }
        newName = ""; newGoal = ""
    }

    func extendDataset(by count: Int) {
        let teachers = app.teachers()
        guard !busy, let ai = teachers.first, let info = dataset else { return }
        let brain = app.brain
        begin("Adding \(count) traces to “\(info.name)”", provider: ai.config.kind.title)
        pump { emit in try await Teacher.buildDataset(teachers: teachers, brain: brain, dataset: info, trainCount: count, evalCount: 0, emit: emit) }
    }

    func addFiles(_ urls: [URL]) {
        guard !busy, !urls.isEmpty else { return }
        let brain = app.brain
        let info = dataset ?? brain.createDataset(name: "My data", goal: "Learn from the user's own material.", teacher: "")
        selectedDataset = info.id
        let ai = app.client(.teacher)
        begin("Adding your data to “\(info.name)”", provider: ai?.config.kind.title ?? "Import")
        pump { emit in
            let n = try await Teacher.ingest(files: urls, ai: ai, brain: brain, dataset: info, emit: emit)
            emit(.stage("Added \(n) example\(n == 1 ? "" : "s") from your files"))
        }
    }

    /// Coding datasets with tests (MBPP, HumanEval and similar) become Code Gym exercises.
    func importCodingTasks(_ id: String, limit: Int) {
        guard !busy, id.contains("/") else { error = "Enter a dataset id such as owner/name."; return }
        let brain = app.brain, info = gymDataset
        begin("Importing exercises from \(id)", provider: "Hugging Face")
        pump { emit in
            emit(.progress(nil, "Reading rows"))
            let rows = try await HuggingFaceHub.datasetRows(id, limit: limit)
            let n = await CodeGym.importTasks(rows: rows, source: "hf:\(id)", brain: brain, dataset: info.id, emit: emit)
            if n == 0 { throw QAIError("No rows in \(id) had tests that could be checked.") }
            emit(.stage("Imported \(n) exercises with tests"))
        }
    }

    func importHuggingFace() {
        let id = hfDataset.trimmingCharacters(in: .whitespaces)
        guard !busy, id.contains("/") else { error = "Enter a dataset id such as owner/name."; return }
        let brain = app.brain, limit = hfLimit
        let info = dataset ?? brain.createDataset(name: id, goal: "Learn from \(id).", teacher: "")
        selectedDataset = info.id
        begin("Importing \(id)", provider: "Hugging Face")
        pump { emit in
            emit(.progress(nil, "Reading rows"))
            let rows = try await HuggingFaceHub.datasetTraces(id, limit: limit)
            for t in rows { brain.append(t, to: info.id); emit(.trace(t)) }
            emit(.stage("Imported \(rows.count) examples"))
        }
    }

    /// The Code Gym keeps its exercises, verified answers and held-out exam in one Brain dataset.
    var gymDataset: DatasetInfo {
        let brain = app.brain
        return brain.datasets().first { $0.id == "code-gym" } ?? brain.createDataset(name: "Code Gym", goal: "Write correct, working Python code.", teacher: "")
    }

    var gymPlan: TrainPlan.Estimate? {
        student.map { TrainPlan.fitted(model: $0, config: gym.train, budgetGB: app.profile.modelBudgetGB).1 }
    }

    func startGym() {
        guard !busy, let student else { error = "Choose a student model."; return }
        guard student.format != .gguf else { error = "Training changes weights, so it needs the model's MLX or Safetensors version. Find it in Discover, train it, then quantize the result."; return }
        let teachers = app.teachers(), brain = app.brain, root = app.outputRoot, python = app.customPython.isEmpty ? nil : app.customPython
        let info = gymDataset, cfg = gym, budget = app.profile.modelBudgetGB
        selectedDataset = info.id
        liveLoss = []; liveVal = []; before = nil; after = nil; peakGB = nil; gymRounds = []
        begin("Code Gym: \(student.name)", provider: teachers.isEmpty ? "Self-training" : teachers.map(\.config.kind.title).joined(separator: " + "))
        pump { emit in
            let run = try await CodeGym.run(student: student, teachers: teachers, brain: brain, dataset: info, config: cfg, outputRoot: root, budgetGB: budget, customPython: python, emit: emit)
            if (run.after?.score ?? 0) > (run.baseline?.score ?? 0) { await MainActor.run { self.app.celebrate() } }
        }
    }

    func start() {
        if method == "code" { startGym(); return }
        guard !busy, let student, let info = dataset else { error = "Choose a student model and a dataset."; return }
        guard method == "coach" || student.format != .gguf else { error = "Weights can be trained on MLX or Safetensors models. Use Coach for GGUF."; return }
        liveLoss = []; liveVal = []; before = nil; after = nil; peakGB = nil
        let ai = app.client(.teacher), teachers = app.teachers(), brain = app.brain, root = app.outputRoot, python = app.customPython.isEmpty ? nil : app.customPython
        if method == "coach" {
            guard let ai else { error = "Coaching needs a connected AI."; return }
            begin("Coaching \(student.name)", provider: ai.config.kind.title)
            let rounds = coachRounds
            pump { emit in _ = try await Trainer.coach(ai: ai, brain: brain, model: student, dataset: info, rounds: rounds, emit: emit) }
        } else if method == "campaign" {
            guard let ai, !teachers.isEmpty else { error = "A campaign needs a connected AI."; return }
            begin("Campaign: improving \(student.name)", provider: teachers.map(\.config.kind.title).joined(separator: " + "))
            let cfg = config, rounds = campaignRounds, per = tracesPerRound
            pump { emit in
                let run = try await Trainer.campaign(judge: ai, teachers: teachers, brain: brain, model: student, dataset: info, config: cfg, rounds: rounds, tracesPerRound: per, outputRoot: root, customPython: python, emit: emit)
                if (run.gain ?? 0) > 0 { await MainActor.run { self.app.celebrate() } }
            }
        } else {
            begin("Fine-tuning \(student.name)", provider: ai?.config.kind.title ?? "No teacher")
            let cfg = config
            pump { emit in
                let run = try await Trainer.fineTune(ai: ai, brain: brain, model: student, dataset: info, config: cfg, outputRoot: root, customPython: python, emit: emit)
                if (run.gain ?? 0) > 0 { await MainActor.run { self.app.celebrate() } }
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Carries on a fine-tune that was stopped, failed or cut off, from its last saved checkpoint.
    func resume(_ run: TrainRun) {
        guard !busy, let at = run.checkpointIter else { return }
        guard let info = app.brain.datasets().first(where: { $0.id == run.dataset }) else { error = "The dataset “\(run.dataset)” no longer exists, so this run can't continue."; return }
        let ai = app.client(.teacher), brain = app.brain, root = app.outputRoot, python = app.customPython.isEmpty ? nil : app.customPython
        liveLoss = run.loss; liveVal = run.valLoss; before = run.baseline; after = nil; peakGB = run.peakMemoryGB
        begin("Continuing \(run.modelName) from iteration \(at)", provider: ai?.config.kind.title ?? "No teacher")
        pump { emit in
            let model = try ModelInspector.inspect(URL(fileURLWithPath: run.modelPath))
            let done = try await Trainer.fineTune(ai: ai, brain: brain, model: model, dataset: info, config: run.config, outputRoot: root, customPython: python, continuing: run, emit: emit)
            if (done.gain ?? 0) > 0 { await MainActor.run { self.app.celebrate() } }
        }
    }
}

// MARK: - Agent

@MainActor @Observable
final class AgentStore {
    @ObservationIgnored unowned let app: AppModel
    var goal = ""
    var running = false
    var lastAnswer: String?
    var showBar = false
    @ObservationIgnored private var task: Task<Void, Never>?

    init(app: AppModel) { self.app = app }

    func run(_ text: String? = nil) {
        let g = (text ?? goal).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !g.isEmpty, !running else { return }
        guard let ai = app.client(.agent) else { app.flash("Connect an AI in Settings first"); return }
        running = true; lastAnswer = nil; goal = ""; showBar = false
        let job = app.activity.begin(g, provider: ai.config.kind.title)
        app.activity.expanded = true
        let own = AgentTools.all(app)
        let context = AgentTools.state(app)
        let maxSteps = app.agentMaxSteps
        task = Task {
            do {
                let outside = await app.toolServers.agentTools { why in app.log(why, .error); app.activity.step(job, AgentStep(.info, why)) }
                let tools = own + outside
                let answer = try await AgentRunner.run(ai: ai, goal: g, tools: tools, context: context, maxSteps: maxSteps) { step in
                    Task { @MainActor in self.app.activity.step(job, step); self.app.log("[agent] \(step.kind.rawValue): \(step.title)", .ai) }
                }
                lastAnswer = answer
                app.activity.finish(job, ok: true, note: answer)
            } catch is CancellationError {
                app.activity.finish(job, ok: false, note: "Stopped")
            } catch {
                lastAnswer = error.localizedDescription
                app.activity.step(job, AgentStep(.error, error.localizedDescription))
                app.activity.finish(job, ok: false, note: error.localizedDescription)
            }
            running = false
        }
    }

    func stop() { task?.cancel() }
}

/// Every app capability, exposed to the connected AI as a tool.
@MainActor
enum AgentTools {
    static func state(_ app: AppModel) -> String {
        var lines = [app.profile.promptText, "Output folder: \(app.outputRoot.path)", "Free disk: \(Fmt.bytes(Disk.freeBytes(at: app.outputRoot)))"]
        lines.append("Engines: GGUF \(app.llama != nil ? "ready" : "missing"), MLX \(app.mlx.map { "ready (mlx-lm \($0.version))" } ?? "not installed")")
        if let m = app.quantize.source { lines.append("Model attached in Quantize: \(m.name) (\(m.url.path))") }
        if let m = app.chat.model { lines.append("Model loaded in Chat: \(m.name)") }
        lines.append("Library: \(app.library.count) models. Datasets: \(app.brain.datasets().map { "\($0.id) (\($0.trainCount) train/\($0.evalCount) eval)" }.joined(separator: ", "))")
        return lines.joined(separator: "\n")
    }

    private static func str(_ a: [String: Any], _ k: String) -> String { (a[k] as? String) ?? (a[k] as? NSNumber)?.stringValue ?? "" }
    private static func num(_ a: [String: Any], _ k: String) -> Double? { (a[k] as? NSNumber)?.doubleValue ?? Double((a[k] as? String) ?? "") }

    /// Finds a model by path or by (partial) name.
    private static func resolve(_ app: AppModel, _ ref: String) throws -> URL {
        if FileManager.default.fileExists(atPath: (ref as NSString).expandingTildeInPath) { return URL(fileURLWithPath: (ref as NSString).expandingTildeInPath) }
        if let m = app.library.first(where: { $0.name.caseInsensitiveCompare(ref) == .orderedSame }) ?? app.library.first(where: { $0.name.localizedCaseInsensitiveContains(ref) }) { return m.url }
        throw QAIError("No model matches “\(ref)”. Call list_models first.")
    }

    private static func wait(until done: @escaping @MainActor () -> Bool) async throws {
        while !done() { try Task.checkCancellation(); try await Task.sleep(nanoseconds: 400_000_000) }
    }

    static func all(_ app: AppModel) -> [AgentTool] {
        func tool(_ name: String, _ summary: String, _ args: String, _ run: @escaping @MainActor ([String: Any]) async throws -> String) -> AgentTool {
            AgentTool(name: name, summary: summary, args: args) { a in
                let box = UncheckedArgs(a)
                return try await run(box.value)
            }
        }
        return [
            tool("list_models", "List every model in the library with format, size, quantization and path.", "{}") { _ in
                app.library.isEmpty ? "The library is empty." : app.library.map { "\($0.name) | \($0.format.rawValue) | \(Fmt.bytes($0.sizeBytes)) | \($0.quant) | \($0.origin.rawValue) | \($0.url.path)" }.joined(separator: "\n")
            },
            tool("inspect_model", "Read a model's architecture, parameter count, precision and layer count.", #"{"model": "<name or path>"}"#) { a in
                try ModelInspector.inspect(try resolve(app, str(a, "model"))).plannerCard
            },
            tool("attach_model", "Attach a model in the Quantize screen and build the default ladder.", #"{"model": "<name or path>"}"#) { a in
                let url = try resolve(app, str(a, "model"))
                app.quantize.attach(url)
                try await wait { !app.quantize.isInspecting }
                guard let m = app.quantize.source else { throw QAIError(app.quantize.loadError ?? "Could not attach.") }
                return "Attached \(m.name). Ladder: " + app.quantize.ladder.map { "\($0.label)\($0.enabled ? "" : "(off)") ~\(Fmt.bytes($0.estimatedBytes(for: m))) \(app.quantize.fit($0)?.rawValue ?? "")" }.joined(separator: ", ")
            },
            tool("set_fit_target", "Set the memory budget (GB) and context length (tokens) the ladder is planned for.", #"{"gb": number, "context": number}"#) { a in
                if let g = num(a, "gb"), g >= 2 { app.quantize.budgetGB = g }
                if let c = num(a, "context"), c >= 512 { app.quantize.context = Int(c) }
                app.quantize.rebuildLadder()
                return "Budget \(Int(app.quantize.budgetGB)) GB, context \(app.quantize.context). Recommended step: \(app.quantize.recommendedLabel ?? "none")."
            },
            tool("set_ladder", "Choose exactly which quantization steps to produce for the attached model.", #"{"steps": ["Q5_K_M", "Q4_K_M"]}"#) { a in
                let wanted = (a["steps"] as? [String]) ?? []
                guard !app.quantize.ladder.isEmpty else { throw QAIError("Attach a model first.") }
                for i in app.quantize.ladder.indices { app.quantize.ladder[i].enabled = wanted.contains { $0.caseInsensitiveCompare(app.quantize.ladder[i].label) == .orderedSame } }
                return "Enabled: " + app.quantize.ladder.filter(\.enabled).map(\.label).joined(separator: ", ") + ". Available: " + app.quantize.ladder.map(\.label).joined(separator: ", ")
            },
            tool("set_quantize_options", "Toggle quality measurement, capability probes, the importance matrix and the quality-cliff stop.", #"{"measure_quality": bool, "probes": bool, "imatrix": bool, "stop_on_cliff": bool}"#) { a in
                if let v = a["measure_quality"] as? Bool { app.quantize.measureQuality = v }
                if let v = a["probes"] as? Bool { app.quantize.runProbes = v }
                if let v = a["imatrix"] as? Bool { app.quantize.useImatrix = v }
                if let v = a["stop_on_cliff"] as? Bool { app.quantize.stopOnCliff = v }
                return "Options updated."
            },
            tool("run_quantize", "Run the ladder for the attached model. Blocks until done and returns the measured results.", "{}") { _ in
                guard app.quantize.source != nil else { throw QAIError("Attach a model first.") }
                app.section = .quantize
                app.quantize.start()
                try await wait { !app.quantize.isRunning }
                if let e = app.quantize.runError { throw QAIError(e) }
                guard let r = app.quantize.report else { throw QAIError("The run did not finish.") }
                let rows = r.results.compactMap { res -> String? in
                    guard let m = res.metrics else { return res.note.map { "\(res.step.label): \(res.state.rawValue) — \($0)" } }
                    return "\(res.step.label): \(Fmt.bytes(m.sizeBytes)), fit \(m.fit?.rawValue ?? "?")" + (m.top1.map { String(format: ", %.1f%% same top token", $0) } ?? "") + (m.tokensPerSecond.map { String(format: ", %.0f tok/s", $0) } ?? "") + ", file \(m.outputPath)"
                }
                return "Recommended: \(r.recommended ?? "-"). \(r.headline ?? "")\n" + rows.joined(separator: "\n")
            },
            tool("chat", "Load a model (if not already loaded) and get its reply to a prompt.", #"{"model": "<name or path>", "prompt": string, "system": "<optional system prompt>"}"#) { a in
                let url = try resolve(app, str(a, "model"))
                if app.client(.agent)?.config.baseURL == app.chat.apiBase, app.chat.apiBase != nil, app.chat.model?.url != url {
                    // The agent is itself the loaded model: run the other one beside it instead of unloading its own mind.
                    let info = try ModelInspector.inspect(url)
                    let server = ModelServer(modelURL: url, format: info.format, options: .init(contextSize: 16384))
                    try await server.start(); defer { server.stop() }
                    return try await ChatClient.complete(server: server, messages: [ChatMessage(role: "user", content: str(a, "prompt"))], params: ChatParams(temperature: 0.2, maxTokens: 0)).text
                }
                if app.chat.model?.url != url || app.chat.status != .ready {
                    guard let m = LibraryScanner.model(at: url, origin: .added, group: "") else { throw QAIError("That model cannot be run.") }
                    app.chat.load(m)
                    try await wait { app.chat.status != .loading }
                    if case .failed(let e) = app.chat.status { throw QAIError(e) }
                }
                if !str(a, "system").isEmpty { app.chat.systemPrompt = str(a, "system") }
                app.section = .chat
                app.chat.send(str(a, "prompt"))
                try await wait { !app.chat.isGenerating }
                let last = app.chat.messages.last
                return (last?.content.isEmpty == false ? last!.content : last?.reasoning ?? "") + (last?.tps.map { String(format: "\n[%.0f tok/s]", $0) } ?? "")
            },
            tool("compare", "Ask several models the same prompt, one after another, and return each answer with its speed.", #"{"models": ["<name or path>"], "prompt": string}"#) { a in
                let urls = try ((a["models"] as? [String]) ?? []).map { try resolve(app, $0) }
                app.compare.selected = urls.compactMap { u in app.library.first { $0.url == u }?.id }
                guard !app.compare.selected.isEmpty else { throw QAIError("None of those models are in the library.") }
                app.compare.prompt = str(a, "prompt")
                app.section = .compare
                app.compare.run()
                try await wait { !app.compare.isRunning }
                return app.compare.results.map { "\($0.model.name) (\(Fmt.bytes($0.model.sizeBytes))\($0.tps.map { String(format: ", %.0f tok/s", $0) } ?? "")): \($0.error ?? String($0.text.prefix(700)))" }.joined(separator: "\n\n")
            },
            tool("weight_stats", "Summarise a model's weights: per-block spread, magnitude and sparsity, and the widest tensors.", #"{"model": "<name or path>"}"#) { a in
                let url = try resolve(app, str(a, "model"))
                let stats = try await LabEngine.stats(model: url, customPython: app.customPython)
                let big = stats.sorted { $0.params > $1.params }.prefix(8).map { "\($0.name) \($0.shape) \($0.type) σ=\($0.std.map { String(format: "%.4f", $0) } ?? "?") sparsity=\($0.sparsity.map { String(format: "%.3f", $0) } ?? "?")" }
                let spreads = stats.compactMap(\.std)
                return "\(stats.count) tensors. Mean σ \(String(format: "%.4f", spreads.reduce(0, +) / Double(max(1, spreads.count)))).\nLargest tensors:\n" + big.joined(separator: "\n")
            },
            tool("scan_blocks", "Measure how much each transformer block matters (MLX/Safetensors only). Low values are the safest to remove.", #"{"model": "<name or path>"}"#) { a in
                let imp = try await LabEngine.layerScan(model: try resolve(app, str(a, "model")), customPython: app.customPython)
                return "Importance per block (0 = does nothing): " + imp.enumerated().map { "\($0.offset):\(String(format: "%.3f", $0.element))" }.joined(separator: " ")
            },
            tool("edit_weights", "Write a new model with weight or structure edits. Ops: scale{pattern,amount}, noise{pattern,amount}, prune{pattern,amount=sparsity 0-1}, clip{pattern,amount=sigma}, drop_layers{layers}, dup_layers{layers}, grow_layers{layers} (adds neutral blocks that change nothing until trained), set_meta{key,value}.", #"{"model": "<name or path>", "name": "<suffix for the new model>", "ops": [{"op": "drop_layers", "layers": [12, 13]}]}"#) { a in
                let src = try ModelInspector.inspect(try resolve(app, str(a, "model")))
                let raw = (a["ops"] as? [[String: Any]]) ?? []
                let ops = raw.map { o in WeightOp(op: str(o, "op"), pattern: str(o, "pattern"), amount: num(o, "amount") ?? num(o, "factor") ?? num(o, "sparsity") ?? num(o, "std") ?? num(o, "sigma") ?? 1, layers: ((o["layers"] as? [NSNumber]) ?? []).map(\.intValue), key: str(o, "key"), value: str(o, "value")) }
                let out = try await LabEngine.edit(source: src, ops: ops, name: str(a, "name").isEmpty ? "agent-edit" : str(a, "name"), outputRoot: app.outputRoot, customPython: app.customPython)
                app.refreshLibrary()
                return "Wrote \(out.path): " + (try ModelInspector.inspect(out)).plannerCard.split(separator: "\n").prefix(8).joined(separator: "; ")
            },
            tool("sparsify", "Turn a dense Llama/Mistral/Qwen3 MLX or Safetensors model into a mixture-of-experts that activates only `active` of `experts` neuron groups per token, then let the dense model re-teach it (recover steps). Returns measured quality before and after.", #"{"model": "<name or path>", "experts": number, "active": number, "recover": number}"#) { a in
                let src = try ModelInspector.inspect(try resolve(app, str(a, "model")))
                let r = try await ArchLab.sparsify(source: src, experts: Int(num(a, "experts") ?? 8), active: Int(num(a, "active") ?? 6), recoverSteps: Int(num(a, "recover") ?? 300), calibration: nil, outputRoot: app.outputRoot, customPython: app.customPython)
                app.refreshLibrary()
                return "Wrote \(r.output.path): \(Fmt.params(r.totalParams)) total, \(Fmt.params(r.activeParams)) active per token. Perplexity \(r.pplBefore.map { String(format: "%.1f", $0) } ?? "?") → \(r.pplAfter.map { String(format: "%.1f", $0) } ?? "?"), same top token \(r.top1.map { String(format: "%.0f%%", $0) } ?? "?")."
            },
            tool("merge_specialists", "Combine several fine-tunes of the same model into one mixture-of-experts whose router picks the right specialist per token.", #"{"parts": [{"model": "<name or path>", "prompts": ["<example request this one is best at>"]}]}"#) { a in
                let parts = try ((a["parts"] as? [[String: Any]]) ?? []).map { p in (model: try ModelInspector.inspect(try resolve(app, str(p, "model"))), prompts: (p["prompts"] as? [String]) ?? []) }
                let r = try await ArchLab.specialists(parts, outputRoot: app.outputRoot, customPython: app.customPython)
                app.refreshLibrary()
                return "Wrote \(r.output.path): \(Fmt.params(r.totalParams)) total, \(Fmt.params(r.activeParams)) active per token."
            },
            tool("search_hub", "Search Hugging Face for models. format is gguf, mlx or safetensors.", #"{"query": string, "format": "gguf|mlx|safetensors"}"#) { a in
                try await HuggingFaceHub.search(str(a, "query"), format: str(a, "format").isEmpty ? "gguf" : str(a, "format"), limit: 12).map { "\($0.id) — \($0.downloads) downloads\($0.gated ? " (gated)" : "")" }.joined(separator: "\n")
            },
            tool("hub_files", "List the files and sizes in a Hugging Face model repository.", #"{"repo": "owner/name"}"#) { a in
                try await HuggingFaceHub.files(str(a, "repo")).filter { $0.size > 1_000_000 }.map { "\($0.path) \(Fmt.bytes($0.size))" }.joined(separator: "\n")
            },
            tool("download_model", "Ask the user to approve a Hugging Face download, then fetch it into the library. `file` is one GGUF file; omit it for MLX/Safetensors repositories.", #"{"repo": "owner/name", "file": "<optional .gguf path>"}"#) { a in
                let all = try await HuggingFaceHub.files(str(a, "repo"))
                let want = str(a, "file").isEmpty ? HuggingFaceHub.weightFiles(all) : all.filter { $0.path == str(a, "file") }
                guard !want.isEmpty else { throw QAIError("No matching files.") }
                let size = want.reduce(Int64(0)) { $0 + $1.size }
                guard app.confirm("Download \(str(a, "repo"))?", "Your AI wants to download \(Fmt.bytes(size)) from Hugging Face.", "Download") else { throw QAIError("The user declined this download.") }
                let dir = try await app.discover.fetch(repo: str(a, "repo"), files: want)
                return "Downloaded to \(dir.path)"
            },
            tool("search_knowledge", "Search the user's own knowledge files (Brain → Knowledge).", #"{"query": string}"#) { a in
                let h = app.knowledge.search(str(a, "query"), limit: 5)
                return h.isEmpty ? "Nothing found." : h.map { "[\($0.source)] \($0.text.prefix(600))" }.joined(separator: "\n\n")
            },
            tool("set_chat", "Change chat settings: max_tokens (0 = unlimited), context, temperature, thinking (auto|on|off), kv_cache (f16|q8_0|q4_0), extend_context, system.", #"{"max_tokens": number, "context": number, "temperature": number, "thinking": string, "kv_cache": string, "extend_context": bool, "system": string}"#) { a in
                let c = app.chat
                if let v = num(a, "max_tokens") { c.maxTokens = max(0, Int(v)) }
                if let v = num(a, "context") { c.contextSize = max(512, Int(v)) }
                if let v = num(a, "temperature") { c.temperature = min(2, max(0, v)) }
                if let t = ["auto": ChatStore.Thinking.auto, "on": .on, "off": .off][str(a, "thinking")] { c.thinking = t }
                if ["f16", "q8_0", "q4_0"].contains(str(a, "kv_cache")) { c.kvCacheType = str(a, "kv_cache") }
                if let v = a["extend_context"] as? Bool { c.extendContext = v }
                if let s = a["system"] as? String { c.systemPrompt = s }
                return "Chat settings saved. Context and cache changes apply when a model is next loaded."
            },
            tool("set_machine_profile", "Update the machine profile every AI request carries.", #"{"chip": string, "ram_gb": number, "reserve_gb": number, "notes": string}"#) { a in
                if !str(a, "chip").isEmpty { app.profile.chip = str(a, "chip"); app.profile.useDetected = false }
                if let g = num(a, "ram_gb") { app.profile.ramGB = g; app.profile.useDetected = false }
                if let g = num(a, "reserve_gb") { app.profile.reservedGB = g }
                if !str(a, "notes").isEmpty { app.profile.notes = str(a, "notes") }
                return app.profile.promptText
            },
            tool("import_dataset", "Import rows from a public Hugging Face dataset as training traces.", #"{"dataset": "owner/name", "limit": number}"#) { a in
                app.train.hfDataset = str(a, "dataset"); app.train.hfLimit = Int(num(a, "limit") ?? 200)
                app.train.importHuggingFace()
                try await wait { !app.train.busy }
                if let e = app.train.error { throw QAIError(e) }
                return "Dataset \(app.train.selectedDataset ?? "?") now has \(app.train.traces.count) traces."
            },
            tool("read_run_history", "Read past training, campaign and coaching runs with their scores.", "{}") { _ in
                let r = app.brain.runs()
                return r.isEmpty ? "No runs yet." : r.prefix(15).map { "\($0.id) \($0.kind) \($0.modelName) on \($0.dataset): \($0.status), \($0.baseline.map { "\(Int($0.score))" } ?? "?") → \($0.after.map { "\(Int($0.score))" } ?? "?")" }.joined(separator: "\n")
            },
            tool("list_datasets", "List training datasets in the Brain with their goals and sizes.", "{}") { _ in
                let d = app.brain.datasets()
                return d.isEmpty ? "No datasets yet." : d.map { "\($0.id): “\($0.goal)” — \($0.trainCount) train / \($0.evalCount) eval" }.joined(separator: "\n")
            },
            tool("build_dataset", "Have the teacher (you) design tasks and write golden answers into a new dataset. Blocks until done.", #"{"name": string, "goal": "<what the local model should get better at>", "train": number, "eval": number}"#) { a in
                app.train.newName = str(a, "name"); app.train.newGoal = str(a, "goal")
                app.train.trainCount = Int(num(a, "train") ?? 12); app.train.evalCount = Int(num(a, "eval") ?? 4)
                app.section = .train
                app.train.buildDataset()
                try await wait { !app.train.busy }
                if let e = app.train.error { throw QAIError(e) }
                return "Dataset \(app.train.selectedDataset ?? "?") now has \(app.train.traces.count) traces."
            },
            tool("train", "Fine-tune (method \"finetune\", MLX/Safetensors) or prompt-coach (method \"coach\", any model) a student on a dataset, or run a self-improving \"campaign\". Blocks and returns before/after teacher scores.", #"{"model": "<name or path>", "dataset": "<dataset id>", "method": "finetune|coach|campaign", "iters": number, "rounds": number}"#) { a in
                let url = try resolve(app, str(a, "model"))
                app.train.setStudent(url)
                app.train.error = nil
                try await wait { app.train.student?.url.path == url.resolvingSymlinksInPath().path || app.train.error != nil }
                app.train.refresh()
                app.train.selectedDataset = str(a, "dataset").isEmpty ? app.train.selectedDataset : str(a, "dataset")
                app.train.method = ["coach", "campaign"].contains(str(a, "method")) ? str(a, "method") : "finetune"
                if let i = num(a, "iters") { app.train.config.iters = Int(i); app.train.config.autoIters = false }
                if let r = num(a, "rounds") { app.train.coachRounds = Int(r); app.train.campaignRounds = Int(r) }
                app.train.start()
                try await wait { !app.train.busy }
                if let e = app.train.error { throw QAIError(e) }
                guard let run = app.brain.runs().first else { return "Finished." }
                return "Run \(run.id) \(run.status): teacher score \(run.baseline.map { "\(Int($0.score))" } ?? "?") → \(run.after.map { "\(Int($0.score))" } ?? "?")." + (run.fusedPath.map { " Trained model: \($0)" } ?? "") + (run.tunedPrompt.map { " Tuned system prompt: \($0.prefix(300))" } ?? "")
            },
            tool("train_coding", "Code Gym: make a local MLX/Safetensors model better at coding. Each round the teacher (you) writes exercises with hidden tests, the student attempts them, every attempt is executed, verified answers are trained on, and the held-out exam decides what is kept. Blocks; returns exam pass rates.", #"{"model": "<name or path>", "rounds": number, "exercises": number, "attempts": number, "preference": "orpo|dpo|off"}"#) { a in
                let url = try resolve(app, str(a, "model"))
                app.train.setStudent(url)
                app.train.error = nil
                try await wait { app.train.student?.url.path == url.resolvingSymlinksInPath().path || app.train.error != nil }
                app.train.method = "code"
                if let r = num(a, "rounds") { app.train.gym.rounds = max(1, min(20, Int(r))) }
                if let n = num(a, "exercises") { app.train.gym.newTasksPerRound = max(0, min(400, Int(n))) }
                if let n = num(a, "attempts") { app.train.gym.samples = max(1, min(16, Int(n))) }
                if ["orpo", "dpo", "off"].contains(str(a, "preference")) { app.train.gym.preference = str(a, "preference") }
                app.section = .train
                app.train.startGym()
                try await wait { !app.train.busy }
                if let e = app.train.error { throw QAIError(e) }
                guard let run = app.brain.runs().first(where: { $0.kind == "gym" }) else { return "Finished." }
                let rounds = (run.gym ?? []).map { "round \($0.round): exam \(Int($0.examPrefs ?? $0.examSFT ?? 0))%, \($0.kept ? "kept" : "set aside")" }.joined(separator: "; ")
                return String(format: "Exam pass rate %.0f%% → %.0f%%. ", run.baseline?.score ?? 0, run.after?.score ?? 0) + rounds + (run.fusedPath.map { ". Improved model: \($0)" } ?? "")
            },
            tool("ask_weights", "Answer a question about what a model's weights do (a neuron, attention head, block, tensor or word), by measuring the model. Read-only. Returns the answer, its evidence and the app's own check of the citations.", #"{"model": "<name or path>", "question": string}"#) { a in
                guard let ai = app.client(.agent) ?? app.client() else { throw QAIError("Connect an AI in Settings first.") }
                let r = try await WeightExplainer.ask(ai: ai, model: try ModelInspector.inspect(try resolve(app, str(a, "model"))), question: str(a, "question"), customPython: app.customPython)
                return r.answer + "\n\nAPP'S CHECK: " + (r.warnings.isEmpty ? "every citation matches a measurement." : r.warnings.joined(separator: " "))
            },
            tool("program_weights", "Weight-space programming: change an MLX model by editing its weights directly (no training). You turn the goal into tests, read a dossier of its weights and activations, write edit programs; each is measured and kept only if it helps. Blocks; returns before/after test scores and the new model's path.", #"{"model": "<name or path>", "goal": "<the change, in plain English>", "rounds": number}"#) { a in
                let url = try resolve(app, str(a, "model"))
                app.lab.open(url)
                try await wait { app.lab.model?.url.path == url.resolvingSymlinksInPath().path || app.lab.error != nil }
                if let r = num(a, "rounds") { app.lab.programRounds = max(1, min(10, Int(r))) }
                app.section = .lab
                app.lab.programWeights(goal: str(a, "goal"))
                try await wait { !app.lab.busy }
                if let e = app.lab.error { throw QAIError(e) }
                guard let r = app.lab.program else { return "Finished." }
                return String(format: "Goal tests %.0f%% → %.0f%%, control %.0f%% → %.0f%%. ", r.baseline, r.best, r.baselineControl, r.bestControl) + r.rounds.map { "Round \($0.round) (\($0.kept ? "kept" : "rejected")): \($0.ops.joined(separator: "; "))" }.joined(separator: " ") + (r.outputPath.map { " New model: \($0)" } ?? " Nothing was kept.")
            },
            tool("nvidia_kit", "Write a folder that fine-tunes and serves a model on a Linux machine with an NVIDIA GPU (CUDA PyTorch + bitsandbytes QLoRA, vLLM, TensorRT-LLM, Docker). It only writes files; the user starts it from the NVIDIA screen.", #"{"base": "<Hugging Face id of the original model>", "name": "<short-name>", "dataset": "<dataset id>"}"#) { a in
                app.nvidia.config.baseModel = str(a, "base"); app.nvidia.config.runName = str(a, "name")
                if !str(a, "dataset").isEmpty { app.train.selectedDataset = str(a, "dataset") }
                app.section = .nvidia
                return "Wrote \(try app.nvidia.writeKit().path). Nothing has been run."
            },
            tool("export_model", "Register a model with another app: target \"ollama\" (GGUF) or \"lmstudio\".", #"{"model": "<name or path>", "target": "ollama|lmstudio"}"#) { a in
                let url = try resolve(app, str(a, "model"))
                if str(a, "target") == "ollama" { return "Added to Ollama as " + (try await Exporter.addToOllama(model: url, name: url.deletingPathExtension().lastPathComponent)) }
                return "Linked into LM Studio at " + (try Exporter.linkIntoLMStudio(model: url, name: url.deletingPathExtension().lastPathComponent)).path
            },
            tool("remember", "Save a lesson to the Brain notes so future AI runs see it.", #"{"note": string}"#) { a in
                app.brain.remember(str(a, "note")); app.refreshAIContext(); app.train.refresh()
                return "Saved."
            },
            tool("set_look", "Change how the app looks. scene: none, quantum, galaxy, horizon, fjord, abyss, city, glass or clouds (a live 3D background). theme: Indigo, Ocean, Aurora, Sunset, Forest or Graphite. appearance: system, light or dark. strength 0.15-1, blur 0-1, speed 0-2, quality eco|balanced|high|ultra, fps 15|30|60, theme_colors true tints the scene with the theme. Every argument is optional.", #"{"scene": string, "theme": string, "appearance": string, "strength": number, "blur": number, "speed": number, "quality": string, "fps": number, "theme_colors": bool}"#) { a in
                if a["scene"] != nil { guard let k = SceneKind(rawValue: str(a, "scene")) else { throw QAIError("Unknown scene. Use one of: " + SceneKind.allCases.map(\.rawValue).joined(separator: ", ")) }; app.scene = k.rawValue }
                if a["theme"] != nil { guard let t = Theme.presets.first(where: { $0.name.caseInsensitiveCompare(str(a, "theme")) == .orderedSame }) else { throw QAIError("Unknown theme. Use one of: " + Theme.presets.map(\.name).joined(separator: ", ")) }; app.theme = t.name }
                if a["appearance"] != nil { guard ["system", "light", "dark"].contains(str(a, "appearance")) else { throw QAIError("appearance must be system, light or dark.") }; app.appearance = str(a, "appearance") }
                if let v = num(a, "strength") { app.sceneStrength = min(1, max(0.15, v)) }
                if let v = num(a, "blur") { app.sceneBlur = min(1, max(0, v)) }
                if let v = num(a, "speed") { app.sceneSpeed = min(2, max(0, v)) }
                if let v = num(a, "fps") { app.sceneFPS = [15, 30, 60].min { abs($0 - Int(v)) < abs($1 - Int(v)) }! }
                if a["quality"] != nil, ["eco", "balanced", "high", "ultra"].contains(str(a, "quality")) { app.sceneQuality = str(a, "quality") }
                if let v = a["theme_colors"] as? Bool { app.sceneThemed = v }
                return "Scene \(app.sceneKind.title), theme \(app.theme), \(app.appearance) appearance, strength \(Int(app.sceneStrength * 100))%."
            },
            tool("open_screen", "Show a screen to the user: quantize, library, discover, lab, train, brain, chat, compare, activity or nvidia.", #"{"screen": string}"#) { a in
                guard let s = AppSection(rawValue: str(a, "screen")) else { throw QAIError("Unknown screen.") }
                app.section = s
                return "Showing \(s.title)."
            },
        ]
    }
}

/// JSON argument dictionaries are plain values; this carries one across an isolation boundary.
struct UncheckedArgs: @unchecked Sendable {
    let value: [String: Any]
    init(_ v: [String: Any]) { value = v }
}
