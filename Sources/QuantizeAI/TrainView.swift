import SwiftUI
import Charts
import PDFKit
import QuantizeCore

// MARK: - Train

struct TrainView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var t = app.train
        ScrollView {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 16) {
                    studentCard(t)
                    if t.method == "code" { GymBankCard() } else { datasetCard(t) }
                }
                .fixedSize(horizontal: false, vertical: true)
                methodCard(t)
                if t.busy || !t.liveLoss.isEmpty || t.before != nil { LiveRunCard() }
                if t.method == "code", !t.gymRounds.isEmpty { Card { GymRoundsTable(rounds: t.gymRounds) } }
                if let e = t.error {
                    Card { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(Theme.fit(.tight)).textSelection(.enabled) }
                }
                RunHistory()
            }
            .padding(24)
            .frame(maxWidth: 1080)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Train")
        .navigationSubtitle(t.method == "code" ? "Verified coding practice: every answer is run before it is learned" : "A frontier model teaches your local model")
        .onAppear { t.refresh() }
    }

    private func studentCard(_ t: TrainStore) -> some View {
        Card(fill: true) {
            VStack(alignment: .leading, spacing: 10) {
                stepHeader(1, "Student", "The local model that learns")
                if let m = t.student {
                    HStack(spacing: 12) {
                        FormatIcon(format: m.format, size: 40)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(m.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 5) {
                                Chip(text: m.format.title, tint: Theme.indigo)
                                Chip(text: "\(Fmt.params(m.paramCount)) params")
                                Chip(text: m.precisionLabel)
                            }
                        }
                    }
                    if m.format == .gguf {
                        Label("A GGUF file can be coached (its system prompt), but training its weights needs the model's MLX or Safetensors version. Train that, then quantize the result back to GGUF.", systemImage: "info.circle")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button { findTrainable(m) } label: { Label("Find the MLX Version", systemImage: "sparkle.magnifyingglass") }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
                    }
                } else {
                    Text("Pick the model you want to improve. MLX and Safetensors models can be fine-tuned; any model can be coached.").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                ModelMenu(label: t.student == nil ? "Choose Student" : "Change", symbol: "graduationcap") { t.setStudent($0) }
                    .menuStyle(.borderlessButton).fixedSize().disabled(t.busy)
            }
        }
    }

    private func datasetCard(_ t: TrainStore) -> some View {
        @Bindable var t = t
        return Card(fill: true) {
            VStack(alignment: .leading, spacing: 10) {
                stepHeader(2, "Lessons", "Golden traces written by the teacher, plus your own data")
                if !t.datasets.isEmpty {
                    Picker("", selection: Binding(get: { t.selectedDataset ?? "" }, set: { t.selectedDataset = $0; t.refresh() })) {
                        ForEach(t.datasets) { d in Text("\(d.name) — \(d.trainCount) train / \(d.evalCount) held out").tag(d.id) }
                    }
                    .labelsHidden().disabled(t.busy)
                    if let d = t.dataset {
                        Text(d.goal).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                        HStack(spacing: 8) {
                            Button { t.extendDataset(by: 12) } label: { Label("12 More", systemImage: "plus") }.buttonStyle(SoftButtonStyle()).disabled(t.busy || app.client() == nil)
                            Button { pickFiles(t) } label: { Label("Add My Data", systemImage: "doc.badge.plus") }.buttonStyle(SoftButtonStyle()).disabled(t.busy)
                            Button { app.section = .brain } label: { Label("Review", systemImage: "eye") }.buttonStyle(SoftButtonStyle())
                        }
                    }
                    Divider().opacity(0.5)
                }
                TextField("New lessons: what should the model get better at?", text: $t.newGoal, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(2...4)
                    .padding(8).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.fill))
                HStack(spacing: 10) {
                    Stepper("\(t.trainCount) to learn from", value: $t.trainCount, in: 4...2000, step: t.trainCount >= 100 ? 50 : 4).font(.system(size: 12))
                    Stepper("\(t.evalCount) held out", value: $t.evalCount, in: 0...200, step: 2).font(.system(size: 12))
                }
                DisclosureGroup("More sources") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            TextField("Hugging Face dataset, e.g. openai/gsm8k", text: $t.hfDataset).textFieldStyle(.roundedBorder)
                            TextField("", value: $t.hfLimit, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 60)
                            Button("Import") { t.importHuggingFace() }.disabled(t.busy || !t.hfDataset.contains("/"))
                        }
                        Text("Teachers").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 4) {
                            ForEach(AIProviderKind.allCases.filter { AIClient(config: app.config($0)).availability().ok && app.providerHealth[$0.rawValue] != false }) { k in
                                Toggle(k.title, isOn: Binding(get: { app.teacherKinds.contains(k.rawValue) }, set: { on in app.teacherKinds.removeAll { $0 == k.rawValue }; if on { app.teacherKinds.append(k.rawValue) } })).font(.system(size: 11.5))
                            }
                        }
                        Text("Pick several and they share the work. Providers’ terms can limit training other models on their output; check yours before you publish a model trained this way.").font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }.padding(.top, 6)
                }.font(.system(size: 12))
                HStack {
                    Button { t.buildDataset() } label: { Label("Have \(teacherNames) Write Them", systemImage: "sparkles") }
                        .buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                        .disabled(t.busy || app.client() == nil || t.newGoal.trimmingCharacters(in: .whitespaces).isEmpty)
                    if t.datasets.isEmpty { Button { pickFiles(t) } label: { Label("Import My Data", systemImage: "doc.badge.plus") }.buttonStyle(SoftButtonStyle()).disabled(t.busy) }
                }
            }
        }
    }

    private var teacherNames: String {
        let n = app.teachers().map(\.config.kind.title)
        return n.isEmpty ? "AI" : (n.count > 2 ? "\(n.count) Teachers" : n.joined(separator: " & "))
    }

    /// Searches Discover for an MLX build of the same model: "Qwen2.5-Coder-7B-Instruct-Q4_K_M" → "Qwen2.5-Coder-7B-Instruct".
    private func findTrainable(_ m: SourceModel) {
        // Ollama stores files under hashes, so its library name is the better search.
        var name = app.library.first { $0.url.resolvingSymlinksInPath() == m.url.resolvingSymlinksInPath() }?.name.components(separatedBy: ":").first ?? m.url.deletingPathExtension().lastPathComponent
        if name.hasPrefix("sha256-") { name = m.name }
        name = name.replacingOccurrences(of: #"[-_.](i?q\d.*|f16|bf16|fp16|gguf|ud-.*)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        app.discover.format = "mlx"; app.discover.query = name; app.discover.search()
        app.section = .discover
    }

    private func pickFiles(_ t: TrainStore) {
        let p = NSOpenPanel()
        p.canChooseFiles = true; p.canChooseDirectories = false; p.allowsMultipleSelection = true
        p.message = "Choose JSONL training files, or documents and code for the teacher to turn into examples"
        if p.runModal() == .OK { t.addFiles(p.urls) }
    }

    private func methodCard(_ t: TrainStore) -> some View {
        @Bindable var t = t
        let canTune = t.student != nil && t.student?.format != .gguf
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    stepHeader(3, "Method", "How the lessons reach the model")
                    Spacer()
                    Picker("", selection: $t.method) {
                        Text("Code Gym").tag("code")
                        Text("Fine-tune").tag("finetune")
                        Text("Campaign").tag("campaign")
                        Text("Coach the prompt").tag("coach")
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 440).disabled(t.busy)
                }
                if t.method == "code" {
                    GymSettings()
                } else if t.method != "coach" {
                    if t.method == "campaign" {
                        Text("A self-improving loop: find the weakest skills, have the teachers write lessons for exactly those, train, grade, and keep only what really improved. Repeat. The held-out questions never reach the teachers.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 18) {
                            Stepper("\(t.campaignRounds) rounds", value: $t.campaignRounds, in: 1...20)
                            Stepper("\(t.tracesPerRound) new lessons each", value: $t.tracesPerRound, in: 4...400, step: 4)
                        }.font(.system(size: 12)).disabled(t.busy)
                    } else {
                    Text("Trains a LoRA adapter on the golden traces, checks held-out tasks before and after with the teacher grading, keeps the best checkpoint, and saves a new standalone model only if it actually improved. Code answers with a check are really run, in a locked-down sandbox.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 18) {
                        Toggle("Auto length", isOn: $t.config.autoIters).toggleStyle(.switch).controlSize(.small)
                        if !t.config.autoIters { field("Iterations", value: $t.config.iters, width: 70) }
                        field("Batch", value: $t.config.batchSize, width: 46)
                        field("Blocks trained", value: $t.config.numLayers, width: 46)
                        if let n = t.student?.layerCount, t.config.numLayers != n { Button("All \(n)") { t.config.numLayers = n }.buttonStyle(.link).font(.system(size: 11.5)) }
                        HStack(spacing: 6) {
                            Text("Learning rate").font(.system(size: 12))
                            TextField("", value: $t.config.learningRate, format: .number.notation(.scientific)).textFieldStyle(.roundedBorder).frame(width: 74)
                        }
                        Picker("", selection: $t.config.fineTuneType) { Text("LoRA").tag("lora"); Text("DoRA").tag("dora"); Text("Full").tag("full") }.labelsHidden().frame(width: 84)
                    }
                    .font(.system(size: 12)).disabled(t.busy)
                    if !canTune, t.student != nil {
                        Label("This student is a GGUF file — switch to “Coach the prompt”, or choose its MLX/Safetensors original.", systemImage: "exclamationmark.triangle").font(.system(size: 11.5)).foregroundStyle(Theme.fit(.tight))
                    }
                } else {
                    Text("No weights change. The teacher studies the student’s weakest answers and rewrites its system prompt, round after round, keeping the version that scores best. Works on every model, including heavily quantized GGUF files; the winning prompt is applied automatically in Chat.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Stepper("\(t.coachRounds) coaching round\(t.coachRounds == 1 ? "" : "s")", value: $t.coachRounds, in: 1...10).font(.system(size: 12)).frame(maxWidth: 240, alignment: .leading).disabled(t.busy)
                }
                HStack {
                    if t.busy {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(t.stage).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(t.note).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button { t.cancel() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(PrimaryButtonStyle(destructive: true))
                    } else {
                        Text(readiness(t)).font(.system(size: 12)).foregroundStyle(.secondary)
                        Spacer()
                        Button { t.start() } label: { Label(t.method == "code" ? "Start Code Gym" : (t.method == "coach" ? "Start Coaching" : (t.method == "campaign" ? "Start Campaign" : "Start Training")), systemImage: "play.fill") }
                            .buttonStyle(PrimaryButtonStyle())
                            .disabled(t.method == "code" ? (!canTune || (t.gymPlan.map { !$0.fits && !$0.needsQLoRA } ?? true)) : (t.student == nil || t.dataset == nil || (t.method != "coach" && !canTune) || (t.method != "finetune" && app.client(.teacher) == nil)))
                    }
                }
                if t.busy, let p = t.progress { ProgressView(value: p).tint(Theme.indigo) }
            }
        }
    }

    private func readiness(_ t: TrainStore) -> String {
        if t.student == nil { return "Choose a student model." }
        if t.method == "code" {
            let teachers = app.teachers().map(\.config.kind.title)
            return teachers.isEmpty ? "No teacher connected: the student learns only from its own correct attempts." : "Teacher: \(teachers.joined(separator: " + ")) · \(t.gym.rounds) rounds × \(t.gym.newTasksPerRound) exercises"
        }
        guard let d = t.dataset else { return "Create or choose lessons." }
        if d.evalCount == 0 { return "\(d.trainCount) lessons, no held-out tasks — results will not be scored." }
        return "\(d.trainCount) lessons · \(d.evalCount) held-out tasks graded by \(app.activeKind?.title ?? "no teacher")."
    }

    private func field(_ title: String, value: Binding<Int>, width: CGFloat) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12))
            TextField("", value: value, format: .number).textFieldStyle(.roundedBorder).frame(width: width).multilineTextAlignment(.trailing)
        }
    }

    private func stepHeader(_ n: Int, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 10) {
            Text("\(n)").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white)
                .frame(width: 22, height: 22).background(Circle().fill(Theme.brand))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

struct LiveRunCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let t = app.train
        Card(highlighted: t.busy) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Training loss").sectionTitle()
                    if t.liveLoss.isEmpty {
                        Text(t.method == "coach" ? "Coaching changes the prompt, not the weights." : "Waiting for the first iterations…").font(.system(size: 12)).foregroundStyle(.secondary).frame(height: 150, alignment: .center).frame(maxWidth: .infinity)
                    } else {
                        Chart {
                            ForEach(t.liveLoss) { p in LineMark(x: .value("Iteration", p.iter), y: .value("Loss", p.loss), series: .value("s", "Train")).foregroundStyle(Theme.indigo).interpolationMethod(.monotone) }
                            ForEach(t.liveVal) { p in
                                LineMark(x: .value("Iteration", p.iter), y: .value("Loss", p.loss), series: .value("s", "Held out")).foregroundStyle(Theme.fit(.tight)).lineStyle(StrokeStyle(lineWidth: 2, dash: [4, 3]))
                                PointMark(x: .value("Iteration", p.iter), y: .value("Loss", p.loss)).foregroundStyle(Theme.fit(.tight)).symbolSize(26)
                            }
                        }
                        .frame(height: 150)
                        HStack(spacing: 12) {
                            legend("Lessons", Theme.indigo); legend("Held out", Theme.fit(.tight))
                            Spacer()
                            if let p = t.peakGB { Text(String(format: "Peak memory %.1f GB", p)).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit() }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 10) {
                    Text(t.method == "code" ? "Exam pass rate" : "Teacher score").sectionTitle()
                    HStack(spacing: 18) {
                        score("Before", t.before?.score)
                        Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                        score("After", t.after?.score)
                    }
                    if let a = t.after ?? t.before, a.executed > 0 { Text(t.method == "code" ? "\(a.working) of \(a.executed) held-out problems solved" : "\(a.working) of \(a.executed) programs really worked").font(.system(size: 11)).foregroundStyle(.secondary) }
                    if let b = t.before?.score, let a = t.after?.score {
                        Chip(text: String(format: t.method == "code" ? "%+.0f%%" : "%+.0f points", a - b), symbol: a >= b ? "arrow.up.right" : "arrow.down.right", tint: a >= b ? Theme.fit(.comfortable) : Theme.fit(.tooBig))
                    }
                }
                .frame(width: 230)
            }
        }
    }

    private func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 7, height: 7); Text(t).font(.system(size: 11)).foregroundStyle(.secondary) }
    }

    private func score(_ title: String, _ v: Double?) -> some View {
        VStack(spacing: 4) {
            if let v { FidelityRing(value: v, size: 64) }
            else { Circle().stroke(Color.primary.opacity(0.1), lineWidth: 7).frame(width: 64, height: 64).overlay(Text("—").foregroundStyle(.tertiary)) }
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct RunHistory: View {
    @Environment(AppModel.self) private var app
    @State private var open: String?

    var body: some View {
        let runs = app.train.runs
        if !runs.isEmpty {
            Card(padding: 0) {
                VStack(spacing: 0) {
                    HStack { Text("History").font(.system(size: 15, weight: .semibold)); Spacer(); Text("\(runs.count) run\(runs.count == 1 ? "" : "s")").font(.system(size: 12)).foregroundStyle(.secondary) }
                        .padding(.horizontal, 18).padding(.vertical, 12)
                    ForEach(runs) { run in
                        Divider().opacity(0.4)
                        RunRow(run: run, isOpen: open == run.id) { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { open = open == run.id ? nil : run.id } }
                    }
                }
            }
        }
    }
}

struct RunRow: View {
    @Environment(AppModel.self) private var app
    let run: TrainRun
    let isOpen: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: run.kind == "coach" ? "text.bubble.fill" : (run.kind == "gym" ? "chevron.left.forwardslash.chevron.right" : "graduationcap.fill")).foregroundStyle(Theme.brand).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.modelName).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text("\(run.kind == "gym" ? "Code Gym, \(run.gym?.count ?? 0) round\(run.gym?.count == 1 ? "" : "s")" : (run.kind == "coach" ? "Coached" : (run.kind == "campaign" ? "Campaign" : "Fine-tuned")) + " on " + run.dataset) · \(run.startedAt.formatted(date: .abbreviated, time: .shortened))").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let b = run.baseline?.score, let a = run.after?.score {
                    Text(run.kind == "gym" ? "\(Int(b))% → \(Int(a))%" : "\(Int(b)) → \(Int(a))").font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    Chip(text: String(format: "%+.0f", a - b), tint: a >= b ? Theme.fit(.comfortable) : Theme.fit(.tooBig))
                }
                Chip(text: run.status.capitalized, tint: run.status == "done" ? Theme.fit(.comfortable) : (run.status == "running" ? Theme.indigo : Theme.fit(.tight)))
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .padding(.horizontal, 18).padding(.vertical, 10).contentShape(Rectangle()).onTapGesture(perform: toggle)
            if isOpen { detail.padding(.horizontal, 18).padding(.leading, 34).padding(.bottom, 14) }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let e = run.error { Text(e).font(.system(size: 12)).foregroundStyle(Theme.fit(.tooBig)).textSelection(.enabled) }
            HStack(spacing: 8) {
                if !run.loss.isEmpty { MetricTile(title: "Loss", value: String(format: "%.3f → %.3f", run.loss.first?.loss ?? 0, run.loss.last?.loss ?? 0), caption: run.bestIter.map { "best checkpoint at iteration \($0)" } ?? "\(run.loss.last?.iter ?? 0) iterations") }
                if let a = run.after ?? run.baseline, a.executed > 0 { MetricTile(title: run.kind == "gym" ? "Exam solved" : "Code that ran", value: "\(a.working) of \(a.executed)", caption: run.after != nil ? run.baseline.map { "was \($0.working) of \($0.executed)" } : nil, tint: Theme.fidelity(100 * Double(a.working) / Double(a.executed))) }
                if let p = run.peakMemoryGB { MetricTile(title: "Peak memory", value: String(format: "%.1f GB", p)) }
                if !run.teacher.isEmpty { MetricTile(title: "Teacher", value: run.teacher) }
            }
            if let g = run.gym, !g.isEmpty { GymRoundsTable(rounds: g) }
            if let p = run.tunedPrompt {
                Text("Winning system prompt").sectionTitle()
                Text(p).font(.system(size: 12)).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
                HStack(spacing: 6) { ForEach(run.promptHistory) { r in Chip(text: "Round \(r.round): \(Int(r.score))", tint: r.prompt == p ? Theme.fit(.comfortable) : .secondary) } }
            }
            if let after = run.after ?? run.baseline {
                Text("Held-out tasks").sectionTitle()
                ForEach(after.items) { item in
                    let before = run.baseline?.items.first { $0.traceID == item.traceID }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Chip(text: item.skill, tint: Theme.indigo)
                            Text(item.prompt).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Spacer()
                            if let b = before?.score, run.after != nil { Text("\(Int(b))/10 →").font(.system(size: 11)).foregroundStyle(.secondary) }
                            if let ok = item.passed { Chip(text: ok ? "Works" : "Fails", symbol: ok ? "checkmark" : "xmark", tint: ok ? Theme.fit(.comfortable) : Theme.fit(.tooBig)) }
                            Text("\(Int(item.score ?? 0))/10").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.fidelity((item.score ?? 0) * 10))
                        }
                        Text(String(item.answer.prefix(500))).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(5).textSelection(.enabled)
                        if let n = item.notes { Label(n, systemImage: "sparkles").font(.system(size: 11)).foregroundStyle(Theme.violet) }
                    }
                    .padding(9).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                }
            }
            HStack(spacing: 8) {
                if run.canContinue, let at = run.checkpointIter {
                    Button { app.train.resume(run) } label: { Label("Continue from Iteration \(at)", systemImage: "arrow.clockwise") }
                        .buttonStyle(SoftButtonStyle(tint: Theme.indigo)).disabled(app.train.busy)
                        .help("Loads the last saved checkpoint and does the iterations that are left")
                }
                if let f = run.fusedPath, FileManager.default.fileExists(atPath: f) {
                    Button { app.chat.load(path: f) } label: { Label("Chat with Trained Model", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                    Button { app.quantize.attach(URL(fileURLWithPath: f)) } label: { Label("Quantize It", systemImage: "square.stack.3d.down.forward") }.buttonStyle(SoftButtonStyle())
                    Button { NSWorkspace.reveal(f) } label: { Label("Show in Finder", systemImage: "folder") }.buttonStyle(SoftButtonStyle())
                }
                if let a = run.adapterPath, run.fusedPath == nil, run.kind != "coach" {
                    Button { NSWorkspace.reveal(a) } label: { Label("Show Adapter", systemImage: "folder") }.buttonStyle(SoftButtonStyle())
                }
                if let p = run.tunedPrompt {
                    Button { app.chat.systemPrompt = p; app.chat.load(path: run.modelPath) } label: { Label("Chat with This Prompt", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                }
                Spacer()
                Button(role: .destructive) { app.brain.deleteRun(run.id); app.train.refresh() } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Delete this record")
            }
        }
    }
}

// MARK: - Brain

struct BrainView: View {
    @Environment(AppModel.self) private var app
    @State private var tab = CommandLine.arguments.firstIndex(of: "--brain-tab").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil } ?? "traces"
    @State private var filter = "all"
    @State private var openTrace: String?

    var body: some View {
        @Bindable var t = app.train
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Golden traces").tag("traces")
                Text("Evaluations").tag("evals")
                Text("Knowledge").tag("knowledge")
                Text("Notes the AI reads").tag("notes")
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 560).padding(.vertical, 12).frame(maxWidth: .infinity).background(Theme.pane)
            Divider().opacity(0.5)
            switch tab {
            case "evals": ScrollView { RunHistory().padding(24).frame(maxWidth: 1080).frame(maxWidth: .infinity) }.emptyState(t.runs.isEmpty, "No evaluations yet", symbol: "chart.bar.doc.horizontal", "Every training and coaching run stores its held-out answers and the teacher’s grades here.") { Button("Open Train") { app.section = .train }.buttonStyle(SoftButtonStyle(tint: Theme.accent)) }
            case "knowledge": KnowledgePane()
            case "notes": notes(t)
            default: traces(t)
            }
        }
        .navigationTitle("Brain")
        .navigationSubtitle("\(t.datasets.count) dataset\(t.datasets.count == 1 ? "" : "s") · \(t.datasets.reduce(0) { $0 + $1.trainCount + $1.evalCount }) traces · \(t.runs.count) runs")
        .toolbar {
            ToolbarItemGroup {
                Button { NSWorkspace.shared.open(app.brain.root) } label: { Label("Open Brain Folder", systemImage: "folder") }.help("The Brain is plain files you can back up or share")
                Button { t.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            }
        }
        .onAppear { t.refresh() }
    }

    private func traces(_ t: TrainStore) -> some View {
        HSplitView {
            List(selection: Binding(get: { t.selectedDataset }, set: { t.selectedDataset = $0; t.refresh() })) {
                Section("Datasets") {
                    ForEach(t.datasets) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                            Text("\(d.trainCount) train · \(d.evalCount) held out\(d.teacher.isEmpty ? "" : " · \(d.teacher)")").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .tag(Optional(d.id))
                        .contextMenu { Button("Move to Trash", role: .destructive) { app.brain.deleteDataset(d.id); t.selectedDataset = nil; t.refresh() } }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .frame(minWidth: 210, idealWidth: 240, maxWidth: 320)
            .background(Theme.pane)
            let shown = t.traces.filter { filter == "all" || (filter == "user" ? $0.source.hasPrefix("user") : $0.split == filter) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if let d = t.dataset {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.goal).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 5) { ForEach(d.skills.prefix(8), id: \.self) { Chip(text: $0, tint: Theme.indigo) } }
                            }
                            Spacer()
                            Picker("", selection: $filter) { Text("All").tag("all"); Text("Train").tag("train"); Text("Held out").tag("eval"); Text("Mine").tag("user") }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 250)
                        }
                        .padding(.bottom, 6)
                    }
                    ForEach(shown) { trace in traceRow(trace, t) }
                }
                .padding(18)
            }
            .emptyState(shown.isEmpty, t.datasets.isEmpty ? "The Brain is empty" : "Nothing here yet", symbol: "brain.head.profile", "Golden traces are task-and-ideal-answer pairs. Create lessons in Train, or import your own JSONL, documents or code.") { if t.datasets.isEmpty { Button("Create Lessons in Train") { app.section = .train }.buttonStyle(SoftButtonStyle(tint: Theme.accent)) } }
            .frame(minWidth: 480, maxWidth: .infinity)
        }
    }

    private func traceRow(_ trace: Trace, _ t: TrainStore) -> some View {
        let isOpen = openTrace == trace.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Chip(text: trace.split == "train" ? "Train" : "Held out", tint: trace.split == "train" ? Theme.indigo : Theme.fit(.tight))
                Chip(text: trace.skill)
                if trace.test != nil { Chip(text: "Runnable check", symbol: "checkmark.shield", tint: Theme.fit(.comfortable)) }
                if trace.source.hasPrefix("user") { Chip(text: String(trace.source.dropFirst(5)), symbol: "person.fill", tint: Theme.fit(.comfortable)) }
                Spacer()
                Button { app.brain.remove(traceID: trace.id, from: t.selectedDataset ?? ""); t.refresh() } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.tertiary).help("Remove this trace")
            }
            Text(trace.prompt).font(.system(size: 12.5, weight: .medium)).lineLimit(isOpen ? nil : 2).textSelection(.enabled)
            if isOpen {
                MarkdownText(text: trace.answer)
                if let test = trace.test { Text(test).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 8).fill(Theme.fill)) }
                if !trace.rubric.isEmpty { Label(trace.rubric, systemImage: "checklist").font(.system(size: 11)).foregroundStyle(.secondary) }
            } else {
                Text(trace.answer).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { openTrace = isOpen ? nil : trace.id } }
    }

    private func notes(_ t: TrainStore) -> some View {
        @Bindable var t = t
        @Bindable var app = app
        return VStack(alignment: .leading, spacing: 10) {
            Text("Everything written here is sent along with every AI request in this app, next to your machine profile. Runs add their own lessons automatically; edit or add anything you want your AI to remember.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            TextEditor(text: $t.notes).font(.system(size: 12.5, design: .monospaced)).scrollContentBackground(.hidden).padding(10)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))
            HStack {
                Toggle("Share these notes with the AI", isOn: $app.shareBrainNotes)
                Spacer()
                Button { t.saveNotes(); app.flash("Notes saved") } label: { Label("Save", systemImage: "checkmark") }.buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(24).frame(maxWidth: 900).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top).background(Theme.pane)
    }
}

// MARK: - Knowledge

struct KnowledgePane: View {
    @Environment(AppModel.self) private var app
    @State private var files: [URL] = []
    @State private var query = ""
    @State private var hits: [Knowledge.Hit] = []

    var body: some View {
        @Bindable var chat = app.chat
        VStack(alignment: .leading, spacing: 14) {
            Text("Files here can be searched by every model. Turn on “Use My Knowledge Files” in Chat and the most relevant passages are added to your message — all on this Mac, with nothing uploaded unless you send it to a cloud AI yourself.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            HStack {
                Button { add() } label: { Label("Add Files…", systemImage: "plus") }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
                Toggle("Use in Chat", isOn: $chat.useKnowledge).toggleStyle(.switch).controlSize(.small)
                Spacer()
                TextField("Try a search", text: $query).textFieldStyle(.roundedBorder).frame(width: 240).onSubmit { hits = app.knowledge.search(query) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(hits) { h in
                        VStack(alignment: .leading, spacing: 4) { Chip(text: h.source, symbol: "doc.text", tint: Theme.accent); Text(h.text.prefix(420)).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.08)))
                    }
                    ForEach(files, id: \.self) { f in
                        HStack { Image(systemName: "doc.text").foregroundStyle(Theme.brand); Text(f.lastPathComponent).font(.system(size: 12.5)); Spacer(); Text(Fmt.bytes(Disk.size(of: f))).font(.system(size: 11)).foregroundStyle(.secondary)
                            Button { try? FileManager.default.trashItem(at: f, resultingItemURL: nil); refresh() } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.tertiary) }
                            .padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Theme.fill))
                    }
                }
            }
        }
        .padding(24).frame(maxWidth: 900).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top).background(Theme.pane)
        .emptyState(files.isEmpty && hits.isEmpty, "No knowledge files yet", symbol: "books.vertical", "Add notes, documentation, PDFs or source code. You can also drop files anywhere here.") { Button("Add Files…") { add() }.buttonStyle(SoftButtonStyle(tint: Theme.accent)) }
        .onAppear(perform: refresh)
        .dropDestination(for: URL.self) { u, _ in copy(u); return true }
    }

    private func refresh() { files = app.knowledge.files(); hits = [] }
    private func add() { let p = NSOpenPanel(); p.allowsMultipleSelection = true; if p.runModal() == .OK { copy(p.urls) } }
    private func copy(_ urls: [URL]) {
        for u in urls {
            var dst = app.knowledge.root.appendingPathComponent(u.lastPathComponent)
            if u.pathExtension.lowercased() == "pdf", let t = PDFDocument(url: u)?.string {
                dst = dst.deletingPathExtension().appendingPathExtension("txt")
                try? t.write(to: dst, atomically: true, encoding: .utf8)
            } else { try? FileManager.default.removeItem(at: dst); try? FileManager.default.copyItem(at: u, to: dst) }
        }
        refresh()
    }
}

// MARK: - Code Gym

struct GymSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var t = app.train
        VStack(alignment: .leading, spacing: 10) {
            Text("Each round the teacher writes new programming exercises with hidden tests. The student tries every one several times, and every attempt is actually run. Answers that pass are learned as they are; where the student failed every time, the teacher writes the answer and it must pass the tests too. Then the student is fine-tuned on everything verified so far, optionally preference-trained to favour its correct attempts over its wrong ones, and a held-out exam it never trains on decides whether the round is kept.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 18) {
                Stepper("\(t.gym.rounds) round\(t.gym.rounds == 1 ? "" : "s")", value: $t.gym.rounds, in: 1...20)
                Stepper("\(t.gym.newTasksPerRound) exercises each", value: $t.gym.newTasksPerRound, in: 0...400, step: 8)
                Stepper("\(t.gym.samples) attempt\(t.gym.samples == 1 ? "" : "s") per exercise", value: $t.gym.samples, in: 1...16)
            }
            HStack(spacing: 18) {
                Picker("Preference training", selection: $t.gym.preference) { Text("Off").tag("off"); Text("ORPO").tag("orpo"); Text("DPO").tag("dpo") }.frame(width: 250)
                    .help("After fine-tuning, teach the model to prefer its correct attempts over its incorrect ones. Kept only if the exam improves.")
                Stepper("Exam: 36 built in + \(t.gym.teacherExam) by the teacher", value: $t.gym.teacherExam, in: 0...200, step: 12)
            }
            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Text("Learning rate")
                    TextField("", value: $t.gym.train.learningRate, format: .number.notation(.scientific)).textFieldStyle(.roundedBorder).frame(width: 74)
                }
                HStack(spacing: 6) { Text("Blocks trained"); TextField("", value: $t.gym.train.numLayers, format: .number).textFieldStyle(.roundedBorder).frame(width: 46) }
                HStack(spacing: 6) { Text("Batch"); TextField("", value: $t.gym.train.batchSize, format: .number).textFieldStyle(.roundedBorder).frame(width: 40) }
                HStack(spacing: 6) { Text("Max length"); TextField("", value: $t.gym.train.maxSeqLength, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 60) }
                Picker("Teacher share", selection: $t.gym.teacherShare) { Text("25%").tag(0.25); Text("50%").tag(0.5); Text("75%").tag(0.75); Text("All").tag(1.0) }.frame(width: 190)
                    .help("When the student has correct answers of its own, at most this share of the training set comes from the teacher or references. Its own answers change it least.")
                Toggle("4-bit copy when needed", isOn: $t.gym.autoQLoRA).toggleStyle(.switch).controlSize(.small).help("Large models train on a 4-bit copy (QLoRA) so they fit in memory.")
            }
            Label("Gains depend on the student. In our own tests a 0.5B model did not improve on the held-out exam in any of three set-ups (the exam gate kept the original each time). Start with a 1.5B model or larger, and keep the gate on.", systemImage: "chart.line.uptrend.xyaxis")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let plan = t.gymPlan {
                Label(plan.advice, systemImage: plan.fits || plan.needsQLoRA ? "memorychip" : "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5)).foregroundStyle(plan.fits || plan.needsQLoRA ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.fit(.tooBig)))
            }
            if app.teachers().isEmpty {
                Label("No teacher is connected, so only the student's own correct attempts are learned and no new exercises are written. Connect Claude Code, Codex or any API in Settings for the full loop.", systemImage: "info.circle")
                    .font(.system(size: 11.5)).foregroundStyle(Theme.fit(.tight)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12)).disabled(t.busy)
    }
}

struct GymBankCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let brain = app.brain
        let id = "code-gym"
        let bank = CodeGym.tasks(brain, id)
        let traces = app.train.traces.isEmpty || app.train.selectedDataset != id ? brain.traces(id) : app.train.traces
        let verified = traces.filter { $0.source.hasSuffix(":verified") }
        let own = verified.filter { $0.source.hasPrefix("self") }.count
        let exam = CodeExam.builtIn().count + CodeGym.teacherExam(brain, id).count
        Card(fill: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Text("2").font(.system(size: 12, weight: .bold, design: .rounded)).foregroundStyle(.white).frame(width: 22, height: 22).background(Circle().fill(Theme.brand))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Practice").font(.system(size: 15, weight: .semibold))
                        Text("Exercises with hidden tests, kept in the Brain").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 8) {
                    MetricTile(title: "Exercises", value: "\(bank.count)", caption: "\(bank.filter { $0.selfSolved == true }.count) solved alone")
                    MetricTile(title: "Verified answers", value: "\(verified.count)", caption: "\(own) its own · \(verified.count - own) teacher's")
                    MetricTile(title: "Exam", value: "\(exam)", caption: "never trained on")
                }
                Spacer(minLength: 0)
                ImportCodingRow()
                HStack(spacing: 8) {
                    Button { app.train.selectedDataset = id; app.train.refresh(); app.section = .brain } label: { Label("Review in Brain", systemImage: "eye") }.buttonStyle(SoftButtonStyle())
                    Text("Teachers’ terms can limit training on their output. Check yours before publishing a model.").font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(2)
                }
            }
        }
    }
}

struct GymRoundsTable: View {
    let rounds: [GymRound]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Rounds").sectionTitle()
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    ForEach(["Round", "Attempts right", "Solved itself", "Teacher or reference", "Unsolved", "Verified set", "Exam (fine-tune)", "Exam (+ preference)", "Hidden tests", ""], id: \.self) {
                        Text($0).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
                    }
                }
                ForEach(rounds) { r in
                    GridRow {
                        Text("\(r.round)").fontWeight(.semibold)
                        Text(String(format: "%.0f%% of %d", r.attemptPassRate, r.attempts))
                        Text("\(r.selfSolved) of \(r.tasks)")
                        Text("\(r.teacherSolved)")
                        Text("\(r.unsolved)")
                        Text("\(r.examples) · \(r.pairs) pairs")
                        Text(r.examSFT.map { String(format: "%.0f%%", $0) } ?? "—")
                        Text(r.examPrefs.map { String(format: "%.0f%%", $0) } ?? "—")
                        Text(r.examTests.map { String(format: "%.0f%%", $0) } ?? "—")
                        Chip(text: r.kept ? "Kept" : "Set aside", symbol: r.kept ? "checkmark" : "arrow.uturn.left", tint: r.kept ? Theme.fit(.comfortable) : .secondary)
                    }
                    .font(.system(size: 12)).monospacedDigit()
                }
            }
            ForEach(rounds.filter { !$0.note.isEmpty }) { r in Text("Round \(r.round): \(r.note)").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }
}

struct ImportCodingRow: View {
    @Environment(AppModel.self) private var app
    @State private var id = "google-research-datasets/mbpp"
    @State private var limit = 200

    var body: some View {
        HStack(spacing: 6) {
            TextField("Coding dataset with tests", text: $id).textFieldStyle(.roundedBorder).font(.system(size: 11.5))
            TextField("", value: $limit, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 52).font(.system(size: 11.5))
            Button("Import") { app.train.importCodingTasks(id.trimmingCharacters(in: .whitespaces), limit: limit) }
                .disabled(app.train.busy || !id.contains("/"))
                .help("Rows with tests (MBPP, HumanEval and similar) become exercises. Each one is checked first: its solution must pass and an empty stub must fail. No teacher needed.")
        }
    }
}
