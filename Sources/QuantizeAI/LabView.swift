import SwiftUI
import SceneKit
import QuantizeCore

// MARK: - 3D weight map

/// Colour ramp shared by the 3D map and its legend: cool = low, hot = high.
enum Heat {
    static let stops: [(Double, (CGFloat, CGFloat, CGFloat))] = [
        (0.0, (0.20, 0.46, 1.00)), (0.35, (0.42, 0.36, 0.98)), (0.65, (0.78, 0.33, 0.92)), (0.85, (0.98, 0.42, 0.55)), (1.0, (1.00, 0.72, 0.25)),
    ]
    static func rgb(_ v: Double) -> (CGFloat, CGFloat, CGFloat) {
        let x = max(0, min(1, v))
        for i in 1..<stops.count where x <= stops[i].0 {
            let (a, b) = (stops[i - 1], stops[i])
            let t = CGFloat((x - a.0) / (b.0 - a.0))
            return (a.1.0 + (b.1.0 - a.1.0) * t, a.1.1 + (b.1.1 - a.1.1) * t, a.1.2 + (b.1.2 - a.1.2) * t)
        }
        return stops.last!.1
    }
    static func color(_ v: Double) -> Color { let c = rgb(v); return Color(red: c.0, green: c.1, blue: c.2) }
    static func ns(_ v: Double?) -> NSColor {
        guard let v else { return NSColor(white: 0.45, alpha: 1) }
        let c = rgb(v)
        return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
    }
    static var gradient: LinearGradient { LinearGradient(colors: stride(from: 0.0, through: 1.0, by: 0.1).map(color), startPoint: .leading, endPoint: .trailing) }
}

struct WeightSceneView: NSViewRepresentable {
    struct Block: Hashable { let name: String; let layer: Int?; let params: Int64; let value: Double? }
    let blocks: [Block]
    let selected: String?
    let grid: WeightGrid?
    let showSurface: Bool
    let onSelect: (String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelect: onSelect) }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 30       // a slow turntable does not need 60
        view.scene = SCNScene()
        view.addGestureRecognizer(NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked(_:))))
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let c = context.coordinator
        c.onSelect = onSelect
        var hasher = Hasher()
        hasher.combine(blocks); hasher.combine(showSurface); hasher.combine(grid?.values.first?.first); hasher.combine(grid?.rows)
        let signature = hasher.finalize()
        if signature != c.signature {
            c.signature = signature
            c.rebuild(blocks: blocks, grid: showSurface ? grid : nil)
        }
        c.highlight(selected)
    }

    final class Coordinator: NSObject {
        weak var view: SCNView?
        var onSelect: (String?) -> Void
        var signature = 0
        private var highlighted: SCNNode?

        init(onSelect: @escaping (String?) -> Void) { self.onSelect = onSelect }

        @objc func clicked(_ g: NSClickGestureRecognizer) {
            guard let view else { return }
            let hit = view.hitTest(g.location(in: view), options: [.searchMode: SCNHitTestSearchMode.closest.rawValue]).first
            onSelect(hit?.node.name)
        }

        func highlight(_ name: String?) {
            highlighted?.geometry?.firstMaterial?.emission.contents = NSColor.black
            highlighted = nil
            guard let name, let node = view?.scene?.rootNode.childNode(withName: name, recursively: true) else { return }
            node.geometry?.firstMaterial?.emission.contents = NSColor(white: 0.42, alpha: 1)
            highlighted = node
        }

        func rebuild(blocks: [Block], grid: WeightGrid?) {
            guard let scene = view?.scene else { return }
            scene.rootNode.childNodes.forEach { $0.removeFromParentNode() }
            highlighted = nil
            let pivot = SCNNode()
            scene.rootNode.addChildNode(pivot)
            var extent: CGFloat = 10
            if let grid, grid.rows > 1, grid.cols > 1 {
                pivot.addChildNode(surface(grid))
                extent = 12
            } else {
                extent = tower(blocks, into: pivot)
            }
            pivot.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 90)))

            let cam = SCNNode()
            cam.camera = SCNCamera()
            cam.camera?.fieldOfView = 38
            cam.camera?.zFar = 2000
            let dist = extent / 2 / tan(19 * .pi / 180) * 1.12
            cam.position = SCNVector3(dist * 0.52, dist * 0.24, dist * 0.82)
            cam.look(at: SCNVector3(0, extent * 0.03, 0))
            scene.rootNode.addChildNode(cam)
            view?.pointOfView = cam
        }

        /// One slab per tensor: floors are transformer blocks, width follows parameter count.
        private func tower(_ blocks: [Block], into root: SCNNode) -> CGFloat {
            let layered = Dictionary(grouping: blocks.filter { $0.layer != nil }, by: { $0.layer! })
            let loose = blocks.filter { $0.layer == nil && $0.params > 4096 }
            let floors = layered.keys.sorted()
            let maxParams = Double(blocks.map(\.params).max() ?? 1)
            let floorH: CGFloat = 0.42, gap: CGFloat = 0.16
            let height = CGFloat(floors.count) * (floorH + gap)
            func width(_ p: Int64) -> CGFloat { 0.35 + 2.6 * CGFloat(pow(Double(p) / maxParams, 0.42)) }
            func box(_ b: Block, w: CGFloat, h: CGFloat, d: CGFloat) -> SCNNode {
                let g = SCNBox(width: w, height: h, length: d, chamferRadius: min(w, h, d) * 0.18)
                let m = SCNMaterial()
                m.diffuse.contents = Heat.ns(b.value)
                m.lightingModel = .physicallyBased
                m.roughness.contents = 0.38
                m.metalness.contents = 0.15
                g.materials = [m]
                let n = SCNNode(geometry: g)
                n.name = b.name
                return n
            }
            var widest: CGFloat = 4
            for (row, f) in floors.enumerated() {
                let items = (layered[f] ?? []).filter { $0.params > 4096 }.sorted { $0.name < $1.name }
                let total = items.reduce(CGFloat(0)) { $0 + width($1.params) + 0.12 }
                widest = max(widest, total)
                var x = -total / 2
                for b in items {
                    let w = width(b.params)
                    let n = box(b, w: w, h: floorH, d: 2.4)
                    n.position = SCNVector3(x + w / 2, CGFloat(row) * (floorH + gap) - height / 2, 0)
                    root.addChildNode(n)
                    x += w + 0.12
                }
            }
            // Embeddings, output head and other loose tensors form the plinth.
            var x = -CGFloat(loose.count) * 1.7
            for b in loose.sorted(by: { $0.params > $1.params }).prefix(6) {
                let w = max(1.2, width(b.params) * 1.15)
                let n = box(b, w: w, h: 0.5, d: 3.4)
                n.position = SCNVector3(x + w / 2, -height / 2 - 0.9, 0)
                root.addChildNode(n)
                x += w + 0.25
            }
            return max(widest * 1.15, height + 3, 8)
        }

        /// A height-field of |weight| for one tensor.
        private func surface(_ g: WeightGrid) -> SCNNode {
            let (rows, cols) = (g.rows, g.cols)
            let size: CGFloat = 12
            var verts: [SCNVector3] = [], colors: [SCNVector3] = [], idx: [Int32] = []
            for r in 0..<rows {
                for c in 0..<cols {
                    let v = g.values[r][min(c, g.values[r].count - 1)]
                    verts.append(SCNVector3(CGFloat(c) / CGFloat(cols - 1) * size - size / 2, CGFloat(v) * 3.2 - 1.2, CGFloat(r) / CGFloat(rows - 1) * size - size / 2))
                    let col = Heat.rgb(v)
                    colors.append(SCNVector3(col.0, col.1, col.2))
                }
            }
            for r in 0..<(rows - 1) {
                for c in 0..<(cols - 1) {
                    let a = Int32(r * cols + c), b = a + 1, d = a + Int32(cols), e = d + 1
                    idx += [a, d, b, b, d, e]
                }
            }
            let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
            let stride = MemoryLayout<SCNVector3>.stride
            let colorSource = SCNGeometrySource(data: colorData, semantic: .color, vectorCount: colors.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: stride / 3, dataOffset: 0, dataStride: stride)
            let geo = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), colorSource], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
            let m = SCNMaterial()
            m.isDoubleSided = true
            m.lightingModel = .lambert
            geo.materials = [m]
            return SCNNode(geometry: geo)
        }
    }
}

// MARK: - Weight Lab screen

struct LabView: View {
    @Environment(AppModel.self) private var app
    @State private var showSurface = false

    var body: some View {
        @Bindable var lab = app.lab
        Group {
            if let model = lab.model {
                HSplitView {
                    VStack(spacing: 0) {
                        Picker("", selection: $lab.searchMode) {
                            Text("Map").tag(false)
                            Text("Search").tag(true)
                        }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 180).padding(.top, 10).padding(.bottom, 6)
                        if lab.searchMode { WeightSearchPane(model: model) } else { mapPane(model, lab) }
                    }
                    .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity).background(Theme.pane)
                    ScrollView { LabInspector(model: model).padding(16) }
                        .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)
                        .background(Theme.pane)
                }
            } else {
                ModelPickerEmpty(symbol: "cube.transparent.fill", title: "Open a model in the Weight Lab",
                                 message: "See every tensor as a 3D tower, inspect the weights themselves, then edit them: rescale, prune, add or remove blocks, change metadata — by hand or by asking your AI.",
                                 error: lab.error) { lab.open($0) }
            }
        }
        .navigationTitle(lab.model?.name ?? "Weight Lab")
        .navigationSubtitle(lab.model.map { "\($0.tensors.count) tensors · \($0.layerCount) blocks · \(Fmt.params($0.paramCount)) parameters" } ?? "See and edit the weights")
        .toolbar {
            ToolbarItemGroup {
                if lab.model != nil {
                    ModelMenu(label: "Open Model", symbol: "folder") { lab.open($0) }
                    Button { lab.loadStats() } label: { Label("Refresh Statistics", systemImage: "arrow.clockwise") }.disabled(lab.statsLoading)
                }
            }
        }
    }

    private func mapPane(_ model: SourceModel, _ lab: LabStore) -> some View {
        @Bindable var lab = lab
        let raws = model.tensors.compactMap { lab.raw($0) }
        let range = (raws.min() ?? 0, raws.max() ?? 1)
        let blocks = model.tensors.map { WeightSceneView.Block(name: $0.name, layer: $0.layer, params: $0.params, value: lab.value(for: $0, range: range)) }
        return ZStack(alignment: .topLeading) {
            WeightSceneView(blocks: blocks, selected: lab.selected, grid: lab.grid, showSurface: showSurface && lab.grid != nil) { lab.select($0) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Picker("", selection: $lab.metric) { ForEach(LabStore.Metric.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 180)
                    Picker("", selection: $showSurface) {
                        Text("Tower").tag(false)
                        Text("Surface").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 150).disabled(lab.grid == nil)
                    if lab.statsLoading || lab.gridLoading { ProgressView().controlSize(.small) }
                }
                HStack(spacing: 8) {
                    Text(format(range.0)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                    Capsule().fill(Heat.gradient).frame(width: 150, height: 7)
                    Text(format(range.1)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                }
                if lab.metric != .bits, lab.metric != .importance, lab.stats.isEmpty, !lab.statsLoading {
                    Text("Statistics need the Python runtime (Settings → Engines).").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if lab.metric == .importance, lab.importance.isEmpty {
                    Button { lab.scanLayers() } label: { Label(lab.scanning ? "Scanning…" : "Scan block importance", systemImage: "waveform.badge.magnifyingglass") }
                        .buttonStyle(SoftButtonStyle(tint: Theme.indigo)).disabled(lab.scanning)
                }
            }
            .padding(12)
            .floatingGlass(cornerRadius: 16)
            .padding(14)
            VStack {
                Spacer()
                Text(showSurface && lab.grid != nil ? "Height and colour show the size of the weights across this tensor. Drag to orbit, scroll to zoom." : "Each floor is a transformer block; each slab is a tensor, sized by parameter count. Click a slab to inspect it. Drag to orbit, scroll to zoom.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 7)
                    .floatingGlass(cornerRadius: 12).padding(12)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func format(_ v: Double) -> String { abs(v) >= 10 ? String(format: "%.0f", v) : String(format: "%.3f", v) }
}

struct LabInspector: View {
    @Environment(AppModel.self) private var app
    let model: SourceModel
    @State private var opKind = "scale"
    @State private var pattern = ""
    @State private var amount = 1.05
    @State private var layerText = ""
    @State private var contextText = ""
    @State private var slimCount = 2
    @State private var growCount = 2

    var body: some View {
        @Bindable var lab = app.lab
        VStack(alignment: .leading, spacing: 14) {
            if let name = lab.selected, let t = model.tensors.first(where: { $0.name == name }) { tensorCard(t, lab) }
            AskWeightsCard(model: model)
            if model.format != .gguf { WeightProgramCard() }

            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Structure", systemImage: "square.3.layers.3d").font(.system(size: 14, weight: .semibold))
                    Text("Change how many blocks the model has. Fewer blocks means fewer parameters active on every token; extra blocks add capacity that training can then fill.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Stepper("Slim by \(slimCount) block\(slimCount == 1 ? "" : "s")", value: $slimCount, in: 1...max(1, model.layerCount / 2))
                        Spacer()
                        Button("Add") {
                            let pick = lab.importance.isEmpty ? Array((model.layerCount / 2)..<(model.layerCount / 2 + slimCount)) : lab.leastImportant(slimCount)
                            lab.ops.append(WeightOp(op: "drop_layers", layers: pick)); lab.outputName = "slim\(model.layerCount - pick.count)L"
                        }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                    }
                    if lab.importance.isEmpty && model.format != .gguf {
                        Button { lab.scanLayers() } label: { Label(lab.scanning ? "Scanning…" : "Scan first, so the least useful blocks are removed", systemImage: "waveform.badge.magnifyingglass").font(.system(size: 11.5)) }
                            .buttonStyle(.link).disabled(lab.scanning)
                    } else if !lab.importance.isEmpty {
                        Text("Least important blocks: \(lab.leastImportant(6).map(String.init).joined(separator: ", "))").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    HStack {
                        Stepper("Grow by \(growCount) block\(growCount == 1 ? "" : "s")", value: $growCount, in: 1...max(1, model.layerCount))
                        Spacer()
                        Button("Add") {
                            let mid = model.layerCount / 2
                            let lo = max(0, mid - growCount / 2)
                            lab.ops.append(WeightOp(op: "grow_layers", layers: Array(lo..<min(model.layerCount, lo + growCount)))); lab.outputName = "grown\(model.layerCount + growCount)L"
                        }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                    }
                    Text("New blocks start neutral: output is identical to the original until you teach them in Train (set “Blocks trained” to all).").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }

            ArchCards(model: model)

            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Weights", systemImage: "slider.horizontal.below.square.and.square.filled").font(.system(size: 14, weight: .semibold))
                    Picker("", selection: $opKind) {
                        Text("Scale").tag("scale"); Text("Prune").tag("prune"); Text("Noise").tag("noise"); Text("Clip").tag("clip")
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .onChange(of: opKind) { amount = ["scale": 1.05, "prune": 0.1, "noise": 0.01, "clip": 4.0][opKind] ?? 1 }
                    TextField("Tensor name contains… (blank = every weight matrix)", text: $pattern).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    HStack {
                        Text(["scale": "Multiply by", "prune": "Zero the smallest", "noise": "Noise, as a share of σ", "clip": "Clip beyond (σ)"][opKind] ?? "").font(.system(size: 12))
                        Spacer()
                        TextField("", value: $amount, format: .number.precision(.fractionLength(0...4))).textFieldStyle(.roundedBorder).frame(width: 80).multilineTextAlignment(.trailing)
                        if opKind == "prune" { Text("(\(Int(amount * 100))%)").font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                    HStack {
                        if let s = lab.selected { Button("Use selected tensor") { pattern = s }.buttonStyle(.link).font(.system(size: 11.5)) }
                        Spacer()
                        Button("Add") { lab.ops.append(WeightOp(op: opKind, pattern: pattern, amount: amount)) }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                    }
                }
            }

            if model.format == .gguf {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Context window", systemImage: "arrow.left.and.right.text.vertical").font(.system(size: 14, weight: .semibold))
                        Text("This model was trained for \(model.contextLength.formatted()) tokens. You can raise the limit stored in the file; pair it with “Extend context (YaRN)” in Chat so quality holds up beyond the trained length.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            TextField("New limit, e.g. \(max(8192, model.contextLength * 2))", text: $contextText).textFieldStyle(.roundedBorder).frame(maxWidth: 190)
                            Button("Add") {
                                guard let n = Int(contextText.replacingOccurrences(of: ",", with: "")), n >= 256 else { return }
                                lab.ops.append(WeightOp(op: "set_meta", key: "\(model.architecture).context_length", value: "\(n)")); lab.outputName = "ctx\(n / 1024)k"
                            }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                        }
                    }
                }
            }

            Card(highlighted: !lab.ops.isEmpty) {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Changes to apply", systemImage: "list.bullet.rectangle").font(.system(size: 14, weight: .semibold))
                    if lab.ops.isEmpty {
                        Text("Nothing queued. Add a structure or weight change above, or ask your AI: “remove the two least important blocks from this model”.").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(lab.ops) { op in
                        HStack {
                            Text(op.summary).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button { lab.ops.removeAll { $0.id == op.id } } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.tertiary)
                        }
                    }
                    if !lab.ops.isEmpty {
                        HStack {
                            Text("Save as").font(.system(size: 12))
                            TextField("name", text: $lab.outputName).textFieldStyle(.roundedBorder)
                        }
                        Text("The original is never changed; a new model is written beside your other outputs.").font(.system(size: 11)).foregroundStyle(.secondary)
                        if lab.busy {
                            ProgressView(value: lab.progress).tint(Theme.indigo)
                            Text(lab.note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Button { lab.apply() } label: { Label(lab.busy ? "Working…" : "Apply and Save", systemImage: "wand.and.stars") }
                            .buttonStyle(PrimaryButtonStyle()).disabled(lab.busy)
                    }
                    if let out = lab.lastOutput {
                        Divider()
                        Text("Saved \(out.lastPathComponent)").font(.system(size: 12, weight: .medium))
                        HStack {
                            Button { lab.open(out) } label: { Label("Open in Lab", systemImage: "cube.transparent") }.buttonStyle(SoftButtonStyle())
                            Button { app.chat.load(path: out.path) } label: { Label("Chat", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle())
                            Button { app.train.setStudent(out) } label: { Label("Train", systemImage: "graduationcap.fill") }.buttonStyle(SoftButtonStyle())
                        }
                    }
                    if let e = lab.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(Theme.fit(.tight)).textSelection(.enabled) }
                }
            }
        }
    }

    private func tensorCard(_ t: SourceModel.TensorInfo, _ lab: LabStore) -> some View {
        let s = lab.stats[t.name]
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.role).font(.system(size: 14, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Text(t.layer.map { "Block \($0)" } ?? "Shared tensor").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { lab.select(nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(.tertiary)
                }
                HStack(spacing: 6) {
                    Chip(text: t.shape.map(String.init).joined(separator: " × "), symbol: "square.grid.3x3")
                    Chip(text: t.type, symbol: "dial.medium", tint: Theme.indigo)
                    Chip(text: "\(Fmt.params(t.params)) params")
                }
                if let s {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        MetricTile(title: "Spread", value: s.std.map { String(format: "%.4f", $0) } ?? "—")
                        MetricTile(title: "Typical size", value: s.absmean.map { String(format: "%.4f", $0) } ?? "—")
                        MetricTile(title: "Largest", value: s.absmax.map { String(format: "%.3f", $0) } ?? "—")
                        MetricTile(title: "Zeros", value: s.sparsity.map { String(format: "%.1f%%", $0 * 100) } ?? "—")
                    }
                }
                if let g = lab.grid, lab.gridFor == t.name { HeatmapView(grid: g).frame(height: 130).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)) }
                else if lab.gridLoading { HStack { ProgressView().controlSize(.small); Text("Sampling weights…").font(.system(size: 11)).foregroundStyle(.secondary) } }
            }
        }
    }
}

/// Flat heat-map of a sampled tensor.
struct HeatmapView: View {
    let grid: WeightGrid
    var body: some View {
        Canvas { ctx, size in
            let (rows, cols) = (grid.rows, grid.cols)
            guard rows > 0, cols > 0 else { return }
            let (w, h) = (size.width / CGFloat(cols), size.height / CGFloat(rows))
            for r in 0..<rows {
                for c in 0..<min(cols, grid.values[r].count) {
                    ctx.fill(Path(CGRect(x: CGFloat(c) * w, y: CGFloat(r) * h, width: w + 0.5, height: h + 0.5)), with: .color(Heat.color(grid.values[r][c])))
                }
            }
        }
    }
}

// MARK: - Shared model pickers

struct ModelMenu: View {
    @Environment(AppModel.self) private var app
    let label: String
    let symbol: String
    var filter: (LibraryModel) -> Bool = { _ in true }
    let onPick: (URL) -> Void

    var body: some View {
        Menu {
            ForEach(LibraryModel.Origin.allCases, id: \.self) { origin in
                let group = app.library.filter { $0.origin == origin && filter($0) }
                if !group.isEmpty {
                    Section(origin.rawValue) {
                        ForEach(group) { m in Button("\(m.name)  ·  \(m.format.title)  ·  \(Fmt.bytes(m.sizeBytes))") { onPick(m.url) } }
                    }
                }
            }
            Divider()
            Button("Choose from Disk…") { if let u = app.pickModel() { onPick(u) } }
        } label: { Label(label, systemImage: symbol) }
    }
}

struct ModelPickerEmpty: View {
    @Environment(AppModel.self) private var app
    let symbol: String
    let title: String
    let message: String
    var error: String? = nil
    var filter: (LibraryModel) -> Bool = { _ in true }
    let onPick: (URL) -> Void

    var body: some View {
        GeometryReader { geo in ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 16) {
                Image(systemName: symbol).font(.system(size: 42)).foregroundStyle(Theme.brand)
                Text(title).font(.system(size: 26, weight: .bold, design: .rounded))
                Text(message).font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560)
                if let error { Label(error, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.fit(.tight)).frame(maxWidth: 560) }
                Button { if let u = app.pickModel() { onPick(u) } } label: { Label("Choose Model…", systemImage: "folder") }.buttonStyle(PrimaryButtonStyle())
                }
                .padding(.horizontal, Theme.sceneOn ? 36 : 0).padding(.vertical, Theme.sceneOn ? 26 : 0)
                .readableSurface(24)
                let models = app.library.filter(filter)
                if !models.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 10)], spacing: 10) {
                        ForEach(models.prefix(9)) { m in
                            Button { onPick(m.url) } label: {
                                HStack(spacing: 10) {
                                    FormatIcon(format: m.format, size: 30)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(m.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                        Text("\(m.format.title) · \(Fmt.bytes(m.sizeBytes))\(m.quant.isEmpty ? "" : " · \(m.quant)")").font(.system(size: 11)).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.fill))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: 780).padding(.top, 8)
                }
            }
            .padding(.horizontal, 36).padding(.vertical, 24).frame(maxWidth: .infinity, minHeight: geo.size.height)
        } }
    }
}

// MARK: - Searching the weights

struct WeightSearchPane: View {
    @Environment(AppModel.self) private var app
    let model: SourceModel

    private let examples = ["Paris France capital", "cooking food recipes", "attention layer:2", "max>5", "zeros>1%", "value:0.25"]

    var body: some View {
        @Bindable var lab = app.lab
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundStyle(.secondary)
                    TextField(lab.searchWithAI ? "Ask anything about this model" : "Search these weights", text: $lab.searchQuery)
                        .textFieldStyle(.plain).font(.system(size: 17)).onSubmit { lab.search() }
                    if lab.searching {
                        Button("Stop") { lab.stopSearch() }.buttonStyle(SoftButtonStyle())
                    } else {
                        Button("Search") { lab.search() }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                            .disabled(lab.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 11)
                .background(Capsule().fill(Theme.fill))
                .overlay(Capsule().strokeBorder(Theme.brandHorizontal, lineWidth: 1.2))

                HStack(spacing: 6) {
                    ForEach(SearchKind.allCases) { k in
                        Button { lab.searchKind = k } label: { Chip(text: k.title, tint: Theme.indigo, filled: lab.searchKind == k) }
                            .buttonStyle(.plain).disabled(lab.searchWithAI)
                    }
                }
                .opacity(lab.searchWithAI ? 0.4 : 1)
                HStack(spacing: 10) {
                    Toggle("Ask my AI", isOn: $lab.searchWithAI).toggleStyle(.switch).controlSize(.small).disabled(lab.searching)
                    if lab.searchWithAI { LabAIPicker() }
                }
                if lab.searchWithAI { Text(WeightSearch.privacy).font(.system(size: 11)).foregroundStyle(.secondary) }

                if lab.searching {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(lab.searchNote).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2) }
                }
                if let e = lab.searchError { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.fit(.tight)).textSelection(.enabled) }

                if let a = lab.searchAnswer {
                    Card {
                        VStack(alignment: .leading, spacing: 8) {
                            MarkdownText(text: a.answer)
                            ForEach(a.warnings, id: \.self) { w in Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.fit(.tight)) }
                            Text("Answered by \(a.by)" + (a.searches.isEmpty ? "" : " · searched: " + a.searches.joined(separator: ", "))).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    if !a.cited.isEmpty { Text("Cited results").sectionTitle() }
                    ForEach(a.cited) { row($0, showID: true) }
                } else if let r = lab.searchResult {
                    ForEach(r.notes, id: \.self) { Text($0).font(.system(size: 12.5, weight: .medium)) }
                    ForEach(r.sections, id: \.kind) { s in
                        HStack(spacing: 8) {
                            Text(s.title).sectionTitle()
                            if s.weak { Chip(text: "Weak", symbol: "exclamationmark", tint: Theme.fit(.tight)) }
                        }
                        if !s.note.isEmpty { Text(s.note).font(.system(size: 11)).foregroundStyle(.secondary) }
                        ForEach(s.hits) { row($0) }
                        if s.total > s.hits.count { Text("Showing \(s.hits.count) of \(s.total.formatted()).").font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                } else if !lab.searching, lab.searchError == nil {
                    Text("Find tensors, numbers, words and neurons. A match is a statistical association in the weights, not a stored fact.")
                        .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach(examples, id: \.self) { e in
                            Button(e) { lab.searchQuery = e; lab.search() }.buttonStyle(SoftButtonStyle())
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    private func row(_ h: SearchHit, showID: Bool = false) -> some View {
        Button { if let t = h.tensor { app.lab.select(t) } } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text((showID ? "[\(h.id)] " : "") + h.title).font(.system(size: 12.5, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.readable(Theme.indigo)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if h.weak == true { Text("weak").font(.system(size: 10.5)).foregroundStyle(Theme.fit(.tight)) }
                    if h.kind != "number" { Text(String(format: "%.3g", h.score)).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary) }
                }
                Text([h.snippet, h.detail].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(3)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(app.lab.selected == h.tensor && h.tensor != nil ? Theme.indigo.opacity(0.14) : Theme.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Asking about the weights

struct AskWeightsCard: View {
    @Environment(AppModel.self) private var app
    let model: SourceModel

    private var ideas: [String] {
        if app.lab.selected != nil { return ["What does this tensor do?", "What stands out in it?"] }
        return model.format == .gguf ? ["Which neurons in block \(model.layerCount * 3 / 4) push toward “Paris”?", "Which tensors look unusual?"]
            : ["Which blocks matter most for “What is the capital of France?”", "Which neurons push toward “Paris”, and do they matter?"]
    }

    var body: some View {
        @Bindable var lab = app.lab
        Card(highlighted: lab.asking) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Ask About These Weights", systemImage: "questionmark.bubble").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    LabAIPicker()
                }
                Text(model.format == .gguf
                     ? "Your AI reads this model’s real weights to answer. GGUF parts can be read but not switched off here, so what they do while running stays untested; open the MLX or Safetensors version for that."
                     : "Your AI answers by measuring: reading neurons as words, seeing which text excites them, and switching parts off to see what changes. It can’t edit anything from here.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(lab.answers) { a in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(a.question).font(.system(size: 12.5, weight: .semibold)).textSelection(.enabled)
                        MarkdownText(text: a.answer).font(.system(size: 12.5))
                        ForEach(a.warnings, id: \.self) { w in
                            Label(w, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.fit(.tight)).fixedSize(horizontal: false, vertical: true)
                        }
                        if !a.evidence.isEmpty {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(a.evidence) { e in
                                        Text("E\(e.id)  \(e.tool) \(e.args)").font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        Text(e.result).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary).lineLimit(14)
                                    }
                                }
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            } label: { Text("\(a.evidence.count) measurement\(a.evidence.count == 1 ? "" : "s") · answered by \(a.by)").font(.system(size: 11)).foregroundStyle(.secondary) }
                        }
                    }
                    Divider()
                }
                TextField(lab.answers.isEmpty ? "e.g. What does neuron 120 in block 5 do?" : "Ask a follow-up", text: $lab.question, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(1...4).onSubmit { lab.ask() }
                    .padding(8).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.fill))
                if lab.asking {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(lab.askNote).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        Spacer()
                        Button("Stop") { lab.stopAsking() }.buttonStyle(SoftButtonStyle())
                    }
                } else {
                    HStack(alignment: .top) {
                        if lab.answers.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(ideas, id: \.self) { i in Button(i) { lab.question = i }.buttonStyle(.link).font(.system(size: 11)).lineLimit(1).truncationMode(.middle) }
                            }
                        } else { Button("Clear") { lab.answers = [] }.buttonStyle(.link).font(.system(size: 11)) }
                        Spacer()
                        Button { lab.ask() } label: { Label("Ask", systemImage: "arrow.up.circle.fill") }
                            .buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                            .disabled(lab.question.trimmingCharacters(in: .whitespaces).isEmpty || lab.ai == nil)
                    }
                }
                if lab.ai == nil { Text("Connect an AI in Settings to ask.").font(.system(size: 11)).foregroundStyle(.secondary) }
                if let e = lab.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(Theme.fit(.tight)).textSelection(.enabled) }
            }
        }
    }
}

/// Chooses which connected AI answers and programs in the Lab.
struct LabAIPicker: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var lab = app.lab
        Menu {
            Picker("AI", selection: $lab.labAI) {
                Text("Agent AI from Settings").tag("")
                ForEach(AIProviderKind.allCases.filter { app.client(kind: $0) != nil }) { Label($0.title, systemImage: $0.symbol).tag($0.rawValue) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: { Text(lab.ai?.config.kind.title ?? "No AI").font(.system(size: 11)) }
            .menuStyle(.borderlessButton).fixedSize().disabled(lab.asking || lab.busy)
            .help("Which AI answers here. To use a model on this Mac, load it in Chat first.")
    }
}

// MARK: - Weight-space programming

struct WeightProgramCard: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var lab = app.lab
        Card(highlighted: lab.program != nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Program the Weights", systemImage: "wand.and.sparkles").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    LabAIPicker()
                }
                if !lab.answers.isEmpty { Text("The answers above are passed along as findings.").font(.system(size: 11)).foregroundStyle(.secondary) }
                Text("Describe a change. Your AI writes tests for it, reads the model's weights and which neurons and heads respond to it, then edits those weights directly: no training, no data. Every edit is measured, and kept only if the tests improve while ordinary behaviour holds.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                TextField("e.g. Stop starting replies with “Certainly!”", text: $lab.programGoal, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(2...4)
                    .padding(8).background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.fill))
                HStack {
                    Stepper("\(lab.programRounds) round\(lab.programRounds == 1 ? "" : "s")", value: $lab.programRounds, in: 1...10).font(.system(size: 12))
                    Spacer()
                    Button { lab.programWeights() } label: { Label("Program", systemImage: "wand.and.sparkles") }
                        .buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                        .disabled(lab.busy || lab.programGoal.trimmingCharacters(in: .whitespaces).isEmpty || lab.ai == nil)
                }
                if !lab.programLog.isEmpty, lab.busy || lab.program != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(lab.programLog.suffix(6).enumerated()), id: \.offset) { _, l in Text(l).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(3) }
                    }
                }
                if let r = lab.program {
                    HStack(spacing: 8) {
                        MetricTile(title: "Goal tests", value: String(format: "%.0f%% → %.0f%%", r.baseline, r.best), tint: r.best > r.baseline ? Theme.fit(.comfortable) : .primary)
                        MetricTile(title: "Control", value: String(format: "%.0f%% → %.0f%%", r.baselineControl, r.bestControl))
                    }
                    ForEach(r.rounds) { round in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text("Round \(round.round)").font(.system(size: 11.5, weight: .semibold)); Chip(text: round.kept ? "Kept" : "Rejected", tint: round.kept ? Theme.fit(.comfortable) : .secondary); Spacer(); Text("\(Int(round.score))% · control \(Int(round.control))%").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
                            Text(round.ops.joined(separator: "\n")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    if let p = r.outputPath {
                        HStack {
                            Button { app.chat.load(path: p) } label: { Label("Chat with It", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                            Button { NSWorkspace.reveal(p) } label: { Label("Show", systemImage: "folder") }.buttonStyle(SoftButtonStyle())
                        }
                    } else { Text("No edit beat the original, so nothing was saved.").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
        }
    }
}
