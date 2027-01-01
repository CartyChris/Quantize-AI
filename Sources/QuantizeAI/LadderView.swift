import SwiftUI
import QuantizeCore

struct LadderCard: View {
    @Environment(AppModel.self) private var app
    @State private var expanded: String?
    @State private var showAll = false

    var body: some View {
        let q = app.quantize
        let visible = q.ladder.filter { showAll || $0.enabled || q.rows[$0.label] != nil }
        let scale = scaleBytes(q)
        Card(padding: 0) {
            VStack(spacing: 0) {
                header(q)
                Divider().opacity(0.6)
                if let ref = q.reference, let label = q.referenceLabel, !q.ladder.contains(where: { $0.label == label }) {
                    ReferenceRow(metrics: ref, label: label, scale: scale)
                    Divider().opacity(0.4).padding(.leading, 18)
                }
                ForEach(visible) { step in
                    LadderRow(step: step, scale: scale, isExpanded: expanded == step.label) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { expanded = expanded == step.label ? nil : step.label }
                    }
                    if step.id != visible.last?.id { Divider().opacity(0.4).padding(.leading, 18) }
                }
                if q.ladder.count > visible.count || showAll {
                    Divider().opacity(0.4)
                    Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { showAll.toggle() } } label: {
                        Label(showAll ? "Hide unused steps" : "Show \(q.ladder.count - visible.count) more step\(q.ladder.count - visible.count == 1 ? "" : "s")", systemImage: showAll ? "chevron.up" : "chevron.down")
                            .font(.system(size: 12, weight: .medium)).frame(maxWidth: .infinity).padding(.vertical, 10).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func scaleBytes(_ q: QuantizeStore) -> Double {
        let budget = q.budgetGB * 1_073_741_824
        let largest = q.ladder.filter(\.enabled).compactMap { q.estimate($0)?.total }.max() ?? 0
        return max(budget * 1.15, Double(largest) * 1.05)
    }

    private func header(_ q: QuantizeStore) -> some View {
        HStack(spacing: 10) {
            Text("Ladder").font(.system(size: 15, weight: .semibold))
            Text("Each step is quantized from the original and saved as its own file.").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            HStack(spacing: 12) {
                legend("Fits", Theme.fit(.comfortable))
                legend("Tight", Theme.fit(.tight))
                legend("Too big", Theme.fit(.tooBig))
                HStack(spacing: 4) {
                    Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 1.5, height: 11)
                    Text("\(Int(q.budgetGB)) GB").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
    }

    private func legend(_ t: String, _ c: Color) -> some View {
        HStack(spacing: 4) { Circle().fill(c).frame(width: 7, height: 7); Text(t).font(.system(size: 11)).foregroundStyle(.secondary) }
    }
}

/// The memory bar: how much RAM a step needs, against the budget line.
struct MemoryBar: View {
    let needBytes: Double
    let scale: Double
    let budgetBytes: Double
    let color: Color
    var progress: Double? = nil

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let fill = max(6, min(w, w * needBytes / max(1, scale)))
            let line = min(w - 1, w * budgetBytes / max(1, scale))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(color.opacity(progress == nil ? 0.9 : 0.28)).frame(width: fill)
                if let progress {
                    Capsule().fill(Theme.brandHorizontal).frame(width: max(6, fill * progress))
                        .animation(.easeOut(duration: 0.3), value: progress)
                }
                Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 1.5, height: geo.size.height + 8).offset(x: line)
            }
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: needBytes)
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: scale)
        }
        .frame(height: 10)
    }
}

struct ReferenceRow: View {
    @Environment(AppModel.self) private var app
    let metrics: StepMetrics
    let label: String
    let scale: Double

    var body: some View {
        let q = app.quantize
        HStack(spacing: 14) {
            Image(systemName: "flag.checkered.circle.fill").font(.system(size: 19)).foregroundStyle(.secondary).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("Original").font(.system(size: 14, weight: .semibold, design: .rounded))
                Text("\(label) · reference").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .frame(width: 150, alignment: .leading)
            MemoryBar(needBytes: Double(metrics.memoryBytes ?? metrics.sizeBytes), scale: scale, budgetBytes: q.budgetGB * 1_073_741_824, color: .secondary)
            Text(Fmt.bytes(metrics.sizeBytes)).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit().frame(width: 74, alignment: .trailing)
            FitChip(fit: metrics.fit).frame(width: 78, alignment: .leading)
            HStack(spacing: 6) {
                if let p = metrics.perplexity { Text(String(format: "ppl %.2f", p)) }
                if let t = metrics.tokensPerSecond { Text(String(format: "%.0f tok/s", t)) }
            }
            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().frame(width: 110, alignment: .trailing)
            Color.clear.frame(width: 14)
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
    }
}

struct LadderRow: View {
    @Environment(AppModel.self) private var app
    let step: LadderStep
    let scale: Double
    let isExpanded: Bool
    let toggleExpand: () -> Void
    @State private var hover = false

    var body: some View {
        let q = app.quantize
        let row = q.rows[step.label]
        let est = q.estimate(step)
        let fit = row?.metrics?.fit ?? q.fit(step)
        let recommended = q.recommendedLabel == step.label
        let running = row?.state == .running
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                leading(q, row).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(step.label).font(.system(size: 14, weight: .semibold, design: .rounded))
                        if recommended { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(Theme.brand).help("Recommended for this budget") }
                        if step.fromAI || step.hasCustomizations { Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(Theme.violet).help("Customised by AI") }
                    }
                    Text("\(row?.metrics?.reused == true && !running ? "Kept" : step.quality) · \(String(format: "%.2f", row?.metrics?.bpw ?? step.bpw)) bpw").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(width: 150, alignment: .leading)

                VStack(alignment: .leading, spacing: 5) {
                    MemoryBar(needBytes: Double(est?.total ?? 0), scale: scale, budgetBytes: q.budgetGB * 1_073_741_824, color: Theme.fit(fit), progress: running ? (row?.fraction ?? 0) : nil)
                    if running, let note = row?.note, !note.isEmpty {
                        Text(note).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).transition(.opacity)
                    } else if let note = row?.note, !note.isEmpty, row?.state == .failed || row?.state == .skipped {
                        Text(note).font(.system(size: 10.5)).foregroundStyle(row?.state == .failed ? Theme.fit(.tooBig) : .secondary).lineLimit(2)
                    }
                }

                Text(sizeText(row, est)).font(.system(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(row?.metrics != nil ? .primary : .secondary).frame(width: 74, alignment: .trailing)
                FitChip(fit: fit).frame(width: 78, alignment: .leading)
                trailing(row).frame(width: 110, alignment: .trailing)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0)).frame(width: 14)
            }
            .padding(.horizontal, 18).padding(.vertical, 11)
            .contentShape(Rectangle())
            .onTapGesture(perform: toggleExpand)

            if isExpanded { StepDetail(step: step, row: row, estimate: est).padding(.horizontal, 18).padding(.leading, 38).padding(.bottom, 14).transition(.opacity) }
        }
        .opacity(step.enabled || row != nil ? 1 : 0.5)
        .background(recommended ? Theme.indigo.opacity(0.06) : (hover ? Color.primary.opacity(0.025) : .clear))
        .onHover { hover = $0 }
    }

    private func sizeText(_ row: RowState?, _ est: MemoryEstimate?) -> String {
        if let m = row?.metrics, m.sizeBytes > 0 { return Fmt.bytes(m.sizeBytes) }
        return "~" + Fmt.bytes(est?.weights ?? 0)
    }

    @ViewBuilder private func leading(_ q: QuantizeStore, _ row: RowState?) -> some View {
        switch row?.state {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").font(.system(size: 19)).foregroundStyle(Theme.fit(.comfortable)).transition(.scale.combined(with: .opacity))
        case .failed: Image(systemName: "xmark.circle.fill").font(.system(size: 19)).foregroundStyle(Theme.fit(.tooBig))
        case .skipped: Image(systemName: "forward.end.circle").font(.system(size: 19)).foregroundStyle(.tertiary)
        case .pending where q.isRunning: Image(systemName: "circle.dotted").font(.system(size: 19)).foregroundStyle(.tertiary)
        default:
            Button {
                guard !q.isRunning, let i = q.ladder.firstIndex(where: { $0.label == step.label }) else { return }
                q.ladder[i].enabled.toggle()
            } label: {
                Image(systemName: step.enabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19)).foregroundStyle(step.enabled ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain).disabled(q.isRunning).help(step.enabled ? "Skip this step" : "Include this step")
        }
    }

    @ViewBuilder private func trailing(_ row: RowState?) -> some View {
        if let m = row?.metrics, let f = m.fidelity {
            HStack(spacing: 8) {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(m.aiScore != nil ? "AI score" : "retained").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.secondary)
                    if let t = m.tokensPerSecond { Text(String(format: "%.0f tok/s", t)).font(.system(size: 10.5)).foregroundStyle(.secondary).monospacedDigit() }
                }
                FidelityRing(value: f, size: 34)
            }
        } else if let m = row?.metrics, m.isReference {
            Chip(text: "Reference", symbol: "flag.checkered")
        } else if step.needsImatrix {
            Text("imatrix").font(.system(size: 10.5)).foregroundStyle(.tertiary)
        } else {
            Color.clear
        }
    }
}

struct StepDetail: View {
    @Environment(AppModel.self) private var app
    let step: LadderStep
    let row: RowState?
    let estimate: MemoryEstimate?
    @State private var busy = false

    var body: some View {
        let q = app.quantize
        VStack(alignment: .leading, spacing: 12) {
            Text(step.rationale).font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if step.hasCustomizations {
                HStack(spacing: 6) {
                    if let t = step.tokenEmbeddingType { Chip(text: "embeddings → \(t)", symbol: "shield.lefthalf.filled", tint: Theme.violet) }
                    if let t = step.outputTensorType { Chip(text: "output → \(t)", symbol: "shield.lefthalf.filled", tint: Theme.violet) }
                    if let g = step.groupSize { Chip(text: "group size \(g)", tint: Theme.violet) }
                    ForEach(step.overrides, id: \.self) { o in
                        Chip(text: "\(o.pattern.replacingOccurrences(of: "\\", with: "")) → \(step.format == .gguf ? o.type : o.type + "-bit")", symbol: "shield.lefthalf.filled", tint: Theme.violet)
                    }
                }
            }

            if let m = row?.metrics {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 8)], spacing: 8) {
                    MetricTile(title: "On disk", value: Fmt.bytes(m.sizeBytes), caption: String(format: "%.2f bits per weight", m.bpw))
                    MetricTile(title: "In memory", value: Fmt.bytes(m.memoryBytes ?? m.sizeBytes), caption: "with \(q.context / 1024)K context", tint: Theme.fit(m.fit))
                    if let t = m.top1 { MetricTile(title: "Same top token", value: String(format: "%.1f%%", t), caption: m.top1Margin.map { String(format: "± %.1f, vs. reference", $0) } ?? "vs. reference", tint: Theme.fidelity(t)) }
                    if let k = m.kld { MetricTile(title: "KL divergence", value: String(format: "%.4f", k), caption: m.kldMargin.map { String(format: "± %.4f, lower is better", $0) } ?? "lower is better") }
                    if let p = m.perplexity {
                        MetricTile(title: "Perplexity", value: String(format: "%.2f", p), caption: q.reference?.perplexity.map { String(format: "reference %.2f", $0) })
                    }
                    if let s = m.tokensPerSecond { MetricTile(title: "Speed", value: String(format: "%.0f tok/s", s), caption: "on this Mac") }
                    if let a = m.aiScore { MetricTile(title: "AI score", value: String(format: "%.0f / 100", a), caption: m.aiVerdict, tint: Theme.fidelity(a)) }
                    MetricTile(title: "Quantized in", value: Fmt.duration(m.quantSeconds), caption: m.reused == true ? "kept from the last run" : (m.retried ? "after one AI retry" : nil))
                }
                if let s = m.aiSummary {
                    Label(s, systemImage: "sparkles").font(.system(size: 12.5)).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if !m.probes.isEmpty { ProbeList(answers: m.probes, reference: q.reference?.probes ?? []) }
                actions(m)
            } else if let e = estimate {
                HStack(spacing: 8) {
                    MetricTile(title: "Estimated size", value: Fmt.bytes(e.weights))
                    MetricTile(title: "Estimated memory", value: Fmt.bytes(e.total), caption: "weights + \(q.context / 1024)K context")
                    MetricTile(title: "Saves", value: q.source.map { String(format: "%.0f%%", max(0, 1 - Double(e.weights) / Double(max(1, $0.sizeBytes))) * 100) } ?? "—", caption: "vs. original")
                }
            }
        }
    }

    private func actions(_ m: StepMetrics) -> some View {
        HStack(spacing: 8) {
            Button { app.chat.load(path: m.outputPath) } label: { Label("Chat", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
            Button { NSWorkspace.reveal(m.outputPath) } label: { Label("Show in Finder", systemImage: "folder") }.buttonStyle(SoftButtonStyle())
            if step.format == .gguf {
                Button {
                    busy = true
                    Task {
                        do { let tag = try await Exporter.addToOllama(model: URL(fileURLWithPath: m.outputPath), name: URL(fileURLWithPath: m.outputPath).deletingPathExtension().lastPathComponent); app.flash("Added to Ollama as \(tag)") }
                        catch { app.flash(error.localizedDescription) }
                        busy = false
                    }
                } label: { Label("Add to Ollama", systemImage: "plus.circle") }.buttonStyle(SoftButtonStyle()).disabled(busy)
            }
            Button {
                do { _ = try Exporter.linkIntoLMStudio(model: URL(fileURLWithPath: m.outputPath), name: app.quantize.source?.name ?? "model"); app.flash("Linked into LM Studio") }
                catch { app.flash(error.localizedDescription) }
            } label: { Label("Add to LM Studio", systemImage: "plus.circle") }.buttonStyle(SoftButtonStyle())
            if busy { ProgressView().controlSize(.small) }
        }
    }
}

struct ProbeList: View {
    let answers: [ProbeAnswer]
    let reference: [ProbeAnswer]
    @State private var open = false

    var body: some View {
        DisclosureGroup(isExpanded: $open) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(answers, id: \.self) { a in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Chip(text: a.category, tint: Theme.indigo)
                            Text(a.prompt).font(.system(size: 12, weight: .medium)).lineLimit(2)
                        }
                        HStack(alignment: .top, spacing: 10) {
                            answerBox("This step", a.answer)
                            if let r = reference.first(where: { $0.prompt == a.prompt }) { answerBox("Reference", r.answer) }
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text("Capability probes (\(answers.count))").font(.system(size: 12.5, weight: .medium))
        }
    }

    private func answerBox(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase)
            Text(text.isEmpty ? "(no answer)" : String(text.prefix(900))).font(.system(size: 11.5)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).lineLimit(12)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.fill))
    }
}
