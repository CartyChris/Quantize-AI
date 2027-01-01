import SwiftUI
import Charts
import QuantizeCore

struct QuantizeView: View {
    @Environment(AppModel.self) private var app
    @State private var showOptions = false
    @State private var dropTargeted = false

    var body: some View {
        let q = app.quantize
        Group {
            if q.source == nil {
                HeroView(dropTargeted: dropTargeted)
            } else {
                SessionView()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first, !q.isRunning else { return false }
            q.attach(u)
            return true
        } isTargeted: { dropTargeted = $0 }
        .overlay {
            if dropTargeted, q.source != nil {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Theme.brand, style: StrokeStyle(lineWidth: 3, dash: [10, 8]))
                    .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.indigo.opacity(0.08)))
                    .padding(14)
                    .allowsHitTesting(false)
            }
        }
        .navigationTitle(q.source?.name ?? "Quantize AI")
        .navigationSubtitle(q.source.map { "\($0.format.title) · \(Fmt.params($0.paramCount)) parameters · \(Fmt.bytes($0.sizeBytes))" } ?? "")
        .toolbar {
            ToolbarItemGroup {
                if q.source != nil {
                    Button { if let u = app.pickModel() { q.attach(u) } } label: { Label("Attach Another", systemImage: "plus") }
                        .help("Attach a different model").disabled(q.isRunning)
                    Button { showOptions.toggle() } label: { Label("Options", systemImage: "slider.horizontal.3") }
                        .help("Quality, calibration and output options")
                }
            }
        }
        .inspector(isPresented: $showOptions) {
            OptionsInspector().inspectorColumnWidth(min: 280, ideal: 310, max: 380)
        }
    }
}

// MARK: - Hero

struct HeroView: View {
    @Environment(AppModel.self) private var app
    let dropTargeted: Bool
    @State private var phase: CGFloat = 0

    var body: some View {
        let q = app.quantize
        ScrollView {
            VStack(spacing: 26) {
                Spacer(minLength: 26)
                VStack(spacing: 12) {
                    Text("Make any model fit your Mac")
                        .font(.system(size: 38, weight: .bold, design: .rounded))
                        .multilineTextAlignment(.center)
                    Text("Attach a GGUF file or an MLX folder. Quantize AI walks it down a ladder of sizes, measures what each step keeps, and tells you which one to run.")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 560)
                }
                .padding(.horizontal, Theme.sceneOn ? 34 : 0).padding(.vertical, Theme.sceneOn ? 20 : 0)
                .readableSurface(24)

                if let u = q.unfinished { UnfinishedBanner(run: u) }

                dropZone(q)

                if let err = q.loadError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.fit(.tooBig))
                        .frame(maxWidth: 620)
                }

                HStack(spacing: 10) {
                    Chip(text: app.hardware.summary, symbol: "memorychip", tint: Theme.indigo)
                    Chip(text: app.aiStatus.text, symbol: "sparkles", tint: app.aiStatus.ok ? Theme.fit(.comfortable) : Theme.fit(.tight))
                    Chip(text: app.llama != nil ? "GGUF engine ready" : "GGUF engine missing", symbol: "shippingbox", tint: app.llama != nil ? Theme.fit(.comfortable) : Theme.fit(.tooBig))
                    Chip(text: app.mlx != nil ? "MLX \(app.mlx!.version) ready" : (app.enginesChecked ? "MLX not installed" : "Checking MLX…"), symbol: "cube.transparent", tint: app.mlx != nil ? Theme.fit(.comfortable) : .secondary)
                }

                if !app.library.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Already on this Mac").sectionTitle()
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 10)], spacing: 10) {
                            ForEach(app.library.prefix(6)) { m in
                                Button { q.attach(m.url) } label: { quickPick(m) }.buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: 780)
                    .padding(.top, 6)
                }
                Spacer(minLength: 30)
            }
            .padding(.horizontal, 36)
            .frame(maxWidth: .infinity)
        }
    }

    private func dropZone(_ q: QuantizeStore) -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return VStack(spacing: 16) {
            ZStack {
                Circle().fill(Theme.brand).frame(width: 72, height: 72)
                    .shadow(color: Theme.indigo.opacity(0.45), radius: 22, y: 10)
                if q.isInspecting {
                    ProgressView().controlSize(.regular).tint(.white)
                } else {
                    Image(systemName: dropTargeted ? "arrow.down" : "square.stack.3d.down.forward.fill")
                        .font(.system(size: 30, weight: .semibold)).foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            VStack(spacing: 4) {
                Text(q.isInspecting ? "Reading model…" : (dropTargeted ? "Release to attach" : "Drop a model here"))
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                Text(".gguf file  ·  MLX folder  ·  Hugging Face safetensors folder")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Button { if let u = app.pickModel() { q.attach(u) } } label: {
                Label("Choose Model…", systemImage: "folder")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(q.isInspecting)
        }
        .frame(maxWidth: 620)
        .padding(.vertical, 34)
        .background(shape.fill(Theme.indigo.opacity(dropTargeted ? 0.12 : 0.045)))
        .background(shape.fill(Theme.sceneOn ? Theme.surface : .clear))
        .overlay(shape.strokeBorder(Theme.brand, style: StrokeStyle(lineWidth: dropTargeted ? 2.5 : 1.5, dash: [9, 7], dashPhase: phase)).opacity(dropTargeted ? 1 : 0.55))
        .scaleEffect(dropTargeted ? 1.015 : 1)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: dropTargeted)
        // The dashes march only while a model is held over the zone. Running for ever, they cost a third of a CPU core on an idle screen.
        .onChange(of: dropTargeted) {
            if dropTargeted { withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) { phase = -32 } }
            else { withAnimation(.linear(duration: 0.1)) { phase = 0 } }
        }
    }

    private func quickPick(_ m: LibraryModel) -> some View {
        HStack(spacing: 10) {
            FormatIcon(format: m.format, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text("\(m.origin.rawValue) · \(Fmt.bytes(m.sizeBytes))\(m.quant.isEmpty ? "" : " · \(m.quant)")")
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.fill))
        .contentShape(Rectangle())
    }
}

/// Offers to pick up a run that was stopped or cut off.
struct UnfinishedBanner: View {
    @Environment(AppModel.self) private var app
    let run: UnfinishedRun

    var body: some View {
        let q = app.quantize
        HStack(spacing: 14) {
            Image(systemName: "arrow.clockwise.circle.fill").font(.system(size: 26)).foregroundStyle(Theme.brand)
            VStack(alignment: .leading, spacing: 2) {
                Text("Pick up where you left off").font(.system(size: 14, weight: .semibold))
                Text(run.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text("\(run.finished.count) of \(run.total) steps finished · \(run.startedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Dismiss") { q.unfinished = nil }.buttonStyle(SoftButtonStyle()).help("Forget this run. Finished files stay on disk.")
            Button { q.resumeUnfinished() } label: { Label("Continue", systemImage: "play.fill") }
                .buttonStyle(PrimaryButtonStyle()).disabled(q.isInspecting)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .frame(maxWidth: 620)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.indigo.opacity(0.10)))
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.sceneOn ? Theme.surface : .clear))
    }
}

// MARK: - Session

struct SessionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.paneWidth) private var pane
    @State private var own: CGFloat = .infinity   // smaller than the pane while the options are open

    var body: some View {
        let q = app.quantize
        let width = min(1040, pane, own)
        let spills = own > pane   // the options column can make this view wider than what shows; keep to the part that does
        let wide = width >= 860   // the two cards need about that much side by side; below it the right one was cut off
        ScrollView {
            VStack(spacing: 16) {
                if let m = q.source { ModelHeaderCard(model: m) }
                let row = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
                row {
                    TargetCard().frame(width: wide ? 392 : nil)
                    PlanCard()
                }
                .fixedSize(horizontal: false, vertical: true)
                if let r = q.report, r.recommended != nil { ResultCard(report: r) }
                if let e = q.runError {
                    Card { Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.fit(.tooBig)).font(.system(size: 13)).textSelection(.enabled) }
                }
                LadderCard()
                if !q.aiFeed.isEmpty { AIFeedCard(lines: q.aiFeed) }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 96)
            .frame(width: width)
            .frame(maxWidth: .infinity, alignment: spills ? .leading : .center)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { own = $0 }
        .overlay(alignment: spills ? .bottomLeading : .bottom) { ActionBar().padding(.horizontal, 24).padding(.bottom, 16).frame(width: width) }
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: q.report?.recommended)
    }
}

struct ModelHeaderCard: View {
    @Environment(AppModel.self) private var app
    let model: SourceModel
    @State private var showDetails = false

    var body: some View {
        Card {
            HStack(alignment: .center, spacing: 16) {
                FormatIcon(format: model.format, size: 54)
                VStack(alignment: .leading, spacing: 7) {
                    Text(model.name).font(.system(size: 21, weight: .bold, design: .rounded)).lineLimit(1).truncationMode(.middle)
                    Wrap(spacing: 6, line: 6) {
                        Chip(text: model.format.title, tint: Theme.indigo)
                        Chip(text: model.architecture, symbol: "cpu")
                        Chip(text: "\(Fmt.params(model.paramCount)) params", symbol: "number")
                        Chip(text: model.precisionLabel, symbol: "dial.medium")
                        Chip(text: String(format: "%.1f bpw", model.bitsPerWeight))
                        if model.layerCount > 0 { Chip(text: "\(model.layerCount) layers", symbol: "square.3.layers.3d") }
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(Fmt.bytes(model.sizeBytes)).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit().lineLimit(1).fixedSize()
                    Text("original size").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Button { showDetails = true } label: { Image(systemName: "info.circle").font(.system(size: 16)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Model details")
                    .popover(isPresented: $showDetails, arrowEdge: .bottom) { ModelDetailsView(model: model) }
            }
            if let p = model.problem {
                Label(p, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.fit(.tooBig)).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            }
            if model.isQuantized {
                Label("This model is already quantized (\(model.precisionLabel)). Re-quantizing works, but starting from the full-precision original gives better results at every step.", systemImage: "info.circle.fill")
                    .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 10)
            }
        }
    }
}

struct ModelDetailsView: View {
    let model: SourceModel
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Model details").font(.headline)
            Text(model.url.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
            if !model.tensorMix.isEmpty {
                Text("Tensor types").sectionTitle()
                ForEach(model.tensorMix.prefix(6)) { row in
                    HStack {
                        Text(row.type).font(.system(size: 12, weight: .semibold, design: .monospaced)).frame(width: 70, alignment: .leading)
                        ProgressView(value: Double(row.params), total: Double(max(1, model.paramCount))).tint(Theme.indigo)
                        Text("\(row.tensors) tensors · \(Fmt.params(row.params))").font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 150, alignment: .trailing)
                    }
                }
            }
            Text("Metadata").sectionTitle()
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(model.details, id: \.self) { d in
                        HStack(alignment: .top, spacing: 10) {
                            Text(d.key).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).frame(width: 230, alignment: .leading)
                            Text(d.value).font(.system(size: 11, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .frame(height: 260)
        }
        .padding(18)
        .frame(width: 600)
    }
}

struct TargetCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var q = app.quantize
        Card(fill: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Fit target").sectionTitle()
                    Spacer()
                    if abs(q.budgetGB - app.profile.effectiveRAM) < 1 { Chip(text: "This Mac", symbol: "laptopcomputer", tint: Theme.fit(.comfortable)) }
                }
                Picker("", selection: $q.budgetGB) {
                    ForEach(q.budgetChoices, id: \.self) { gb in Text("\(Int(gb))").tag(gb) }
                }
                .pickerStyle(.segmented).labelsHidden().disabled(q.isRunning)
                Text(abs(q.budgetGB - app.profile.effectiveRAM) < 1
                     ? "Sized for the \(Int(app.profile.effectiveRAM)) GB in this \(app.profile.effectiveChip) Mac."
                     : "Planning for a \(Int(q.budgetGB)) GB machine. This Mac has \(Int(app.hardware.ramGB.rounded())) GB.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Context").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        Picker("", selection: $q.context) {
                            ForEach(Array(Set([2048, 4096, 8192, 16384, 32768, 65536, 131072, q.context])).sorted(), id: \.self) { Text($0 % 1024 == 0 ? "\($0 / 1024)K tokens" : "\($0) tokens").tag($0) }
                        }
                        .labelsHidden().frame(width: 128).disabled(q.isRunning)
                    }
                    if q.source?.format == .hf {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Output format").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            Picker("", selection: $q.targetFormat) {
                                Text("MLX").tag(ModelFormat.mlx)
                                Text("GGUF").tag(ModelFormat.gguf)
                            }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 130).disabled(q.isRunning)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Custom GB and tokens").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        HStack(spacing: 5) {
                            TextField("GB", value: $q.budgetGB, format: .number.precision(.fractionLength(0...1))).textFieldStyle(.roundedBorder).frame(width: 52).help("Memory budget in GB")
                            TextField("ctx", value: $q.context, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 66).help("Context length in tokens")
                        }.disabled(q.isRunning)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .onChange(of: q.budgetGB) { if q.planProvider == nil && !q.hasResults { q.rebuildLadder() } }
        .onChange(of: q.context) { if q.planProvider == nil && !q.hasResults { q.rebuildLadder() } }
        .onChange(of: q.targetFormat) { q.resetRun(); q.rebuildLadder() }
    }
}

struct PlanCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var q = app.quantize
        @Bindable var app = app
        Card(highlighted: q.planProvider != nil, fill: true) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Theme.brand))
                    .symbolEffect(.pulse, isActive: q.isPlanning)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(q.planProvider.map { "Plan by \($0)" } ?? "AI plan").font(.system(size: 15, weight: .semibold))
                        Spacer()
                        Menu {
                            ForEach(AIProviderKind.allCases) { kind in
                                Button { app.activeProvider = kind.rawValue } label: {
                                    Label(kind.title, systemImage: app.activeProvider == kind.rawValue ? "checkmark" : kind.symbol)
                                }
                            }
                            Divider()
                            Button("No AI (built-in rules)") { app.activeProvider = "" }
                            SettingsLink { Text("Provider Settings…") }
                        } label: {
                            Label(app.activeKind?.title ?? "No AI", systemImage: app.activeKind?.symbol ?? "sparkles.slash")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .menuStyle(.borderlessButton).fixedSize()
                        if q.planProvider != nil {
                            Button("Reset") { q.rebuildLadder() }.buttonStyle(SoftButtonStyle()).disabled(q.isRunning)
                        }
                        Button { q.planWithAI() } label: {
                            HStack(spacing: 6) {
                                if q.isPlanning { ProgressView().controlSize(.small) }
                                Text(q.isPlanning ? "Thinking…" : (q.planProvider == nil ? "Plan with AI" : "Re-plan"))
                            }
                        }
                        .buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                        .disabled(q.isPlanning || q.isRunning || app.client() == nil)
                    }
                    Text(planText(q))
                        .font(.system(size: 13)).foregroundStyle(q.planSummary == nil ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if let e = q.planError {
                        Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.fit(.tight)).textSelection(.enabled)
                    }
                    TextField("What will you use this model for? e.g. coding assistant, long documents, roleplay (optional)", text: $q.goal)
                        .textFieldStyle(.plain).font(.system(size: 12.5))
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.fill))
                        .disabled(q.isRunning)
                }
            }
        }
    }

    private func planText(_ q: QuantizeStore) -> String {
        if let s = q.planSummary { return s }
        if app.client() == nil {
            return "Connect Claude Code, Codex, a Z.ai coding plan or any other AI to have a frontier model design the ladder, protect the weights that matter, and review every step. Until then, Quantize AI uses its built-in rules."
        }
        return "Let \(app.activeKind?.title ?? "your AI") design the ladder for this model and this Mac: which steps to produce, which tensors to protect, and where to stop."
    }
}

// MARK: - Result

struct ResultCard: View {
    @Environment(AppModel.self) private var app
    let report: RunReport

    private struct Point: Identifiable { let id: String; let gb: Double; let fidelity: Double; let recommended: Bool }

    private var points: [Point] {
        report.results.compactMap { r in
            guard let m = r.metrics, let f = m.fidelity else { return nil }
            return Point(id: r.step.label, gb: Double(m.sizeBytes) / 1e9, fidelity: f, recommended: r.step.label == report.recommended)
        }
    }

    var body: some View {
        let rec = report.results.first { $0.step.label == report.recommended }
        Card(highlighted: true) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "star.circle.fill").font(.system(size: 22)).foregroundStyle(Theme.brand)
                        Text("Recommended: \(report.recommended ?? "—")").font(.system(size: 19, weight: .bold, design: .rounded))
                    }
                    if let h = report.headline { Text(h).font(.system(size: 14, weight: .medium)).fixedSize(horizontal: false, vertical: true) }
                    if let r = report.reasoning { Text(r).font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
                    ForEach(report.tips, id: \.self) { tip in
                        Label(tip, systemImage: "lightbulb").font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 8) {
                        if let m = rec?.metrics {
                            Button { app.chat.load(path: m.outputPath) } label: { Label("Chat with \(report.recommended ?? "it")", systemImage: "bubble.left.and.bubble.right.fill") }
                                .buttonStyle(PrimaryButtonStyle())
                            Button { NSWorkspace.reveal(m.outputPath) } label: { Label("Show in Finder", systemImage: "folder") }.buttonStyle(SoftButtonStyle())
                        }
                        Button { NSWorkspace.shared.open(URL(fileURLWithPath: report.outputDir).appendingPathComponent("REPORT.md")) } label: { Label("Report", systemImage: "doc.text") }.buttonStyle(SoftButtonStyle())
                    }
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if points.count > 1 {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Size vs. fidelity").sectionTitle()
                        Chart(points) { p in
                            LineMark(x: .value("Size", p.gb), y: .value("Fidelity", p.fidelity))
                                .foregroundStyle(Theme.indigo.opacity(0.5)).interpolationMethod(.monotone)
                            PointMark(x: .value("Size", p.gb), y: .value("Fidelity", p.fidelity))
                                .foregroundStyle(p.recommended ? Theme.violet : Theme.indigo)
                                .symbolSize(p.recommended ? 150 : 60)
                                .annotation(position: .top, spacing: 4) {
                                    Text(p.id).font(.system(size: 9.5, weight: p.recommended ? .bold : .medium)).foregroundStyle(p.recommended ? Color.primary : Color.secondary)
                                }
                        }
                        .chartYScale(domain: max(0, (points.map(\.fidelity).min() ?? 0) - 8)...104)
                        .chartXAxisLabel("GB on disk", alignment: .trailing)
                        .chartYAxisLabel("% retained")
                        .frame(width: 330, height: 170)
                    }
                }
            }
        }
        .transition(.scale(scale: 0.97).combined(with: .opacity))
    }
}

struct AIFeedCard: View {
    let lines: [String]
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label("AI notes", systemImage: "sparkles").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.brand)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    Text(l).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
    }
}

// MARK: - Action bar

struct ActionBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let q = app.quantize
        HStack(spacing: 14) {
            if q.isRunning {
                Gauge(value: q.overall) {}.gaugeStyle(.accessoryCircularCapacity).tint(Theme.indigo).scaleEffect(0.52).frame(width: 30, height: 30)
                    .accessibilityLabel("Ladder progress").accessibilityValue("\(Int(q.overall * 100)) percent")
                VStack(alignment: .leading, spacing: 2) {
                    Text(q.phase).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        if let t = q.prepTitle {
                            Text(t).lineLimit(1)
                            if let f = q.prepFraction { Text("\(Int(f * 100))%").monospacedDigit() }
                            Text("·")
                        }
                        if let s = q.startedAt { TimelineView(.periodic(from: s, by: 1)) { ctx in
                            Text(q.clock(since: s, at: ctx.date)).monospacedDigit()
                        } }
                    }
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer()
                Button { q.cancel() } label: { Label("Stop", systemImage: "stop.fill") }
                    .buttonStyle(PrimaryButtonStyle(destructive: true))
            } else {
                summary(q)
                Spacer()
                if q.report != nil {
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: q.report!.outputDir)) } label: { Label("Open Folder", systemImage: "folder") }.buttonStyle(SoftButtonStyle())
                }
                if q.hasResults || !q.failedSteps.isEmpty {
                    Button { q.start(fresh: true) } label: { Label("Start Over", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(SoftButtonStyle()).help("Make every step again, including the finished ones").disabled(q.enabledCount == 0 || q.isPlanning || !engineReady(q))
                }
                Button { q.start() } label: {
                    Label(q.startTitle, systemImage: "play.fill")
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(q.enabledCount == 0 || q.isPlanning || !engineReady(q))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .floatingGlass(cornerRadius: 26)
    }

    private func engineReady(_ q: QuantizeStore) -> Bool {
        q.targetFormat == .gguf && q.source?.format == .gguf ? app.llama != nil : app.mlx != nil
    }

    @ViewBuilder private func summary(_ q: QuantizeStore) -> some View {
        let total = q.source.map { s in q.ladder.filter(\.enabled).reduce(Int64(0)) { $0 + $1.estimatedBytes(for: s) } } ?? 0
        let free = Disk.freeBytes(at: app.outputRoot)
        VStack(alignment: .leading, spacing: 2) {
            if !engineReady(q) {
                Label("This model needs the MLX runtime", systemImage: "exclamationmark.triangle.fill").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fit(.tight))
                SettingsLink { Text("Install it in Settings → Engines").font(.system(size: 11.5)) }.buttonStyle(.link)
            } else if q.finishedAt != nil, q.startedAt != nil, q.hasResults {
                Text(q.finishedLine).font(.system(size: 13, weight: .semibold))
                Text("Saved to \(app.outputRoot.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            } else {
                Text("\(q.enabledCount) step\(q.enabledCount == 1 ? "" : "s") · about \(Fmt.bytes(total)) on disk").font(.system(size: 13, weight: .semibold))
                if total > free {
                    Label("Only \(Fmt.bytes(free)) free — steps that do not fit will be skipped", systemImage: "externaldrive.badge.exclamationmark").font(.system(size: 11.5)).foregroundStyle(Theme.fit(.tight))
                } else {
                    Text("Each step is saved separately in \(app.outputRoot.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))").font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
        }
    }
}

// MARK: - Options

struct OptionsInspector: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var q = app.quantize
        Form {
            Section("Quality checks") {
                Toggle("Measure fidelity", isOn: $q.measureQuality)
                Text("Compares each step’s next-token predictions with the original (KL divergence and top-token agreement).").font(.caption).foregroundStyle(.secondary)
                if q.measureQuality {
                    Picker("Detail", selection: $q.evalChunks) {
                        Text("Quick").tag(6)
                        Text("Careful").tag(16)
                        Text("Thorough").tag(40)
                    }
                    Text("More text narrows the ± shown beside each result. Thorough takes about seven times as long to measure as Quick.").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Capability probes", isOn: $q.runProbes)
                Text("Asks every step the same reasoning, math, code and instruction questions.").font(.caption).foregroundStyle(.secondary)
                Toggle("AI review of each step", isOn: $q.aiJudge).disabled(app.client() == nil)
                Text("Your connected AI scores what each step retained and can retry a step with protective overrides.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Quality cliff") {
                Toggle("Stop when quality collapses", isOn: $q.stopOnCliff)
                if q.stopOnCliff {
                    LabeledContent("Stop below") { Text("\(Int(q.cliff))% agreement").monospacedDigit() }
                    Slider(value: $q.cliff, in: 30...95, step: 5)
                }
            }
            if q.targetFormat == .gguf {
                Section("Importance matrix") {
                    Toggle("Use importance matrix", isOn: $q.useImatrix)
                    Text("Learns which weights matter most before quantizing. Required for IQ steps, and improves every step at 4 bits and below.").font(.caption).foregroundStyle(.secondary)
                    Toggle("AI-written calibration text", isOn: $q.aiCalibration).disabled(app.client() == nil)
                    LabeledContent("Calibration file") {
                        HStack {
                            Text(q.calibrationFile?.lastPathComponent ?? "Built-in").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Button("Choose…") {
                                let p = NSOpenPanel(); p.canChooseFiles = true; p.canChooseDirectories = false
                                if p.runModal() == .OK { q.calibrationFile = p.url }
                            }
                            if q.calibrationFile != nil { Button("Reset") { q.calibrationFile = nil } }
                        }
                    }
                }
            }
            Section("Performance") {
                Stepper("CPU threads: \(q.threads)", value: $q.threads, in: 1...max(1, app.hardware.cores))
            }
            Section("Repeat runs") {
                Toggle("Keep finished steps", isOn: $q.reuse)
                Text("Steps an earlier run finished are kept when the model, recipe and calibration text are the same. Only the rest is made.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Output") {
                LabeledContent("Folder") {
                    Text(app.outputRoot.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Button("Change Folder…") {
                    let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
                    if p.runModal() == .OK, let u = p.url { app.outputRoot = u }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(q.isRunning)
    }
}
