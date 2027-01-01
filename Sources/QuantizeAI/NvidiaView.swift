#if QAI_SERVER
import Foundation
import Observation
#else
import SwiftUI
#endif
import QuantizeCore

// MARK: - NVIDIA: run CUDA work on the user's own GPU machine

@MainActor @Observable
final class NvidiaStore {
    @ObservationIgnored unowned let app: AppModel
    var config: NvidiaKitConfig { didSet { if let d = try? JSONEncoder().encode(config) { UserDefaults.standard.set(d, forKey: "nvidiaKit") } } }
    var host: String { didSet { UserDefaults.standard.set(host, forKey: "nvidiaHost") } }
    var kit: URL?
    var busy = false
    var stage = ""
    var progress: Double?
    var lines: [String] = []
    var message: String?
    var error: String?
    var ready: Bool?
    var trained: (before: Double, after: Double)?
    var serving: String?
    var connected = false
    var prompt = ""
    var reply: String?
    let port = 8019
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var tunnel: ProcessHandle?

    init(app: AppModel) {
        self.app = app
        config = UserDefaults.standard.data(forKey: "nvidiaKit").flatMap { try? JSONDecoder().decode(NvidiaKitConfig.self, from: $0) } ?? NvidiaKitConfig()
        host = UserDefaults.standard.string(forKey: "nvidiaHost") ?? ""
    }

    var baseProblem: String? { NvidiaKit.problem(with: config.baseModel.trimmingCharacters(in: .whitespaces)) }

    /// The chosen lessons as train.jsonl and valid.jsonl, or nil when there are none (a serve-only kit).
    private func dataset() throws -> URL? {
        guard let d = app.train.dataset, d.trainCount >= 2 else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qai-kit-data-\(UUID().uuidString.prefix(8))", isDirectory: true)
        _ = try app.brain.exportTrainingFiles(d.id, to: dir)
        return dir
    }

    @discardableResult
    func writeKit() throws -> URL {
        config.baseModel = config.baseModel.trimmingCharacters(in: .whitespaces)
        let data = try dataset()
        defer { if let data { try? FileManager.default.removeItem(at: data) } }
        let u = try NvidiaKit.export(config, dataset: data, to: app.outputRoot.appendingPathComponent("NVIDIA Kits", isDirectory: true))
        kit = u
        return u
    }

    private func run(_ title: String, _ work: @escaping @MainActor (@escaping @Sendable (TrainEvent) -> Void) async throws -> String) {
        guard !busy else { return }
        busy = true; stage = title; progress = nil; error = nil; message = nil; lines = []
        let job = app.activity.begin(title)
        task = Task {
            let (stream, cont) = AsyncStream<TrainEvent>.makeStream()
            let reader = Task { @MainActor in
                for await e in stream {
                    switch e {
                    case .log(let s): self.lines.append(s); if self.lines.count > 400 { self.lines.removeFirst(200) }; self.app.log("[nvidia] " + s)
                    case .progress(let f, let n): self.progress = f; self.stage = n; self.app.activity.progress(job, f, n)
                    default: break
                    }
                }
            }
            do {
                let note = try await work { cont.yield($0) }
                cont.finish(); await reader.value
                message = note; app.activity.finish(job, ok: true, note: note)
            } catch {
                cont.finish(); await reader.value
                let m = error is CancellationError ? "Stopped following. Anything already running on the GPU machine carries on until you press Stop Everything There." : error.localizedDescription
                self.error = m; app.activity.finish(job, ok: false, note: m)
            }
            busy = false; progress = nil
        }
    }

    func cancel() { task?.cancel() }

    private func machine() throws -> NvidiaHost {
        let k = try kit ?? writeKit()
        return try NvidiaHost(host: host.trimmingCharacters(in: .whitespaces), kit: k)
    }

    func export() {
        error = nil
        do { let u = try writeKit(); message = "Kit written. It holds everything the GPU machine needs."; NSWorkspace.reveal(u.path) } catch { self.error = error.localizedDescription }
    }

    func rehearse() {
        run("Rehearsing the training script on this Mac") { [self] _ in
            guard let data = try dataset() else { throw QAIError("Choose lessons with at least two examples first.") }
            defer { try? FileManager.default.removeItem(at: data) }
            return try await NvidiaKit.rehearse(config, dataset: data, customPython: app.customPython.isEmpty ? nil : app.customPython)
        }
    }

    func check() {
        ready = nil
        run("Checking \(host)") { [self] emit in
            kit = try writeKit()
            let m = try machine()
            do {
                try await m.upload()
                try await m.sh("check") { emit(.log($0)) }
                ready = true
                return "\(host) is ready."
            } catch { if !(error is CancellationError) { ready = false }; throw error }
        }
    }

    func train(reconnect: Bool = false) {
        if !reconnect, !app.confirm("Train on \(host)?", "This copies your lessons to \(host), downloads several GB of container images and the base model there, and uses its GPU until it finishes. If you rent that machine, it keeps charging while it runs.", "Start Training") { return }
        if !reconnect { trained = nil }
        run(reconnect ? "Reconnecting to training" : "Training on \(host)") { [self] emit in
            if !reconnect { kit = try writeKit() }
            let m = try machine()
            if !reconnect { try await m.upload() }
            let r = try await (reconnect ? m.follow(emit: emit) : m.train(emit: emit))
            trained = r
            return String(format: "Held-out loss %.3f → %.3f. %@", r.before, r.after, r.after < r.before ? "The model fits your lessons better than before." : "It did not improve, so think twice before using it.")
        }
    }

    func fetch() {
        run("Copying the trained model to this Mac") { [self] _ in
            let u = try await machine().fetch(into: app.outputRoot)
            app.refreshLibrary()
            return "Saved \(u.lastPathComponent). You can quantize it here now."
        }
    }

    func serve(_ engine: String) {
        let name = engine == "vllm" ? "vLLM" : "TensorRT-LLM"
        if !app.confirm("Serve with \(name) on \(host)?", "This downloads \(name)’s container there (tens of GB) and uses its GPU until you stop it.", "Start Server") { return }
        disconnect(); reply = nil
        run("Starting \(name) on \(host)") { [self] emit in
            let m = try machine()
            if trained == nil { kit = try writeKit(); try await m.upload() }
            try await m.sh(engine) { emit(.log($0)) }
            emit(.progress(nil, "Waiting for \(name) to load the model"))
            try await m.sh("test") { emit(.log($0)) }
            serving = name
            connect(m)
            return "\(name) answered a test question."
        }
    }

    /// Keeps an SSH tunnel open, so the server on the GPU machine answers at an address on this Mac and nowhere else.
    private func connect(_ m: NvidiaHost) {
        let h = ProcessHandle(); tunnel = h; connected = true
        Task {
            do { try await m.tunnel(port: port, handle: h) } catch {
                guard tunnel === h else { return }
                connected = false; tunnel = nil
                if !(error is CancellationError) { self.error = "The connection to the server closed. " + error.localizedDescription }
            }
        }
    }

    func disconnect() { let t = tunnel; tunnel = nil; connected = false; t?.cancel() }

    func stopRemote() {
        disconnect()
        run("Stopping everything on \(host)") { [self] _ in try await machine().sh("stop"); serving = nil; return "Training and servers from this kit are stopped on \(host). A rented machine still charges until you shut it down." }
    }

    var address: String { "http://127.0.0.1:\(port)/v1" }

    func send() {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard connected, !q.isEmpty else { return }
        reply = "…"
        let ai = AIClient(config: AIProviderConfig(kind: .openAICompatible, model: config.runName, baseURL: address), apiKey: "none")
        Task { do { reply = try await ai.complete(system: "You are a helpful assistant.", prompt: q) } catch { reply = error.localizedDescription } }
    }
}

#if !QAI_SERVER
struct NvidiaView: View {
    @Environment(AppModel.self) private var app

    private static let lanes: [(String, String, String)] = [
        ("LoRA and QLoRA training", "Yes, with MLX (Train)", "CUDA PyTorch with bitsandbytes"),
        ("FlashAttention", "No, Metal kernels instead", "Built into PyTorch; flash-attn optional"),
        ("Serving", "llama.cpp and MLX (Chat)", "vLLM or TensorRT-LLM"),
        ("GPU containers", "No, macOS can’t pass the GPU through", "Docker with NVIDIA’s toolkit"),
        ("Asking about and editing weights", "Yes (Weight Lab)", "Not needed"),
    ]

    var body: some View {
        @Bindable var n = app.nvidia
        ScrollView {
            VStack(spacing: 16) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("What runs where", systemImage: "arrow.left.arrow.right").font(.system(size: 14, weight: .semibold))
                        Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 7) {
                            GridRow { Text(""); Text("This Mac"); Text("An NVIDIA machine") }.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            ForEach(Self.lanes, id: \.0) { l in GridRow { Text(l.0).fontWeight(.medium); Text(l.1).foregroundStyle(.secondary); Text(l.2).foregroundStyle(.secondary) }.font(.system(size: 12)) }
                        }
                        Text("CUDA software needs an NVIDIA GPU, so this screen prepares the work here and runs it on a Linux machine you own or rent. The kit has not been run on a real GPU by its author; Check and the rehearsal are there to catch problems before you pay for time.")
                            .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(alignment: .top, spacing: 16) { recipe(n); machine(n) }
                if n.busy || n.message != nil || n.error != nil || !n.lines.isEmpty { status(n) }
                if n.connected { server(n) }
            }
            .padding(24).frame(maxWidth: 1080).frame(maxWidth: .infinity)
        }
        .navigationTitle("NVIDIA")
        .navigationSubtitle("CUDA training, vLLM and TensorRT-LLM on your own GPU machine")
        .onAppear { app.train.refresh() }
    }

    private func recipe(_ n: NvidiaStore) -> some View {
        @Bindable var n = n
        @Bindable var t = app.train
        return Card(fill: true) {
            VStack(alignment: .leading, spacing: 10) {
                Label("1 · Recipe", systemImage: "list.clipboard").font(.system(size: 14, weight: .semibold))
                TextField("Original model, e.g. Qwen/Qwen2.5-7B-Instruct", text: $n.config.baseModel).textFieldStyle(.roundedBorder)
                if !n.config.baseModel.isEmpty, let p = n.baseProblem { Text(p).font(.system(size: 11)).foregroundStyle(Theme.fit(.tight)).fixedSize(horizontal: false, vertical: true) }
                Picker("Lessons", selection: Binding(get: { t.selectedDataset ?? "" }, set: { t.selectedDataset = $0.isEmpty ? nil : $0 })) {
                    Text("None (serve only)").tag("")
                    ForEach(t.datasets) { Text("\($0.name) — \($0.trainCount) train / \($0.evalCount) held out").tag($0.id) }
                }.font(.system(size: 12))
                TextField("Short name", text: $n.config.runName).textFieldStyle(.roundedBorder)
                DisclosureGroup("Training settings") {
                    VStack(alignment: .leading, spacing: 7) {
                        Toggle("4-bit QLoRA (bitsandbytes), fits larger models", isOn: $n.config.fourBit)
                        Toggle("Also compile the flash-attn package (slow build, rarely needed)", isOn: $n.config.flashAttention)
                        Stepper("\(n.config.epochs, specifier: "%.0f") passes over the lessons", value: $n.config.epochs, in: 1...20)
                        Stepper("LoRA rank \(n.config.rank)", value: $n.config.rank, in: 4...128, step: 4)
                        Stepper("Batch size \(n.config.batch)", value: $n.config.batch, in: 1...64)
                        Stepper("Up to \(n.config.maxSeq) tokens per example", value: $n.config.maxSeq, in: 256...32768, step: 256)
                        Stepper("Serve with \(n.config.serveContext) tokens of context", value: $n.config.serveContext, in: 2048...131072, step: 2048)
                    }.padding(.top, 6)
                }.font(.system(size: 12))
                HStack {
                    Button { n.rehearse() } label: { Label("Rehearse Here", systemImage: "checklist") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo)).disabled(n.busy || n.baseProblem != nil || app.train.dataset == nil)
                        .help("Runs the real training script on this Mac with your lessons and a tiny stand-in model. Downloads only the tokenizer.")
                    Button { n.export() } label: { Label("Save Kit", systemImage: "square.and.arrow.down") }.buttonStyle(SoftButtonStyle()).disabled(n.busy || n.baseProblem != nil)
                        .help("Writes the folder, to copy to any machine yourself")
                }
            }
        }
        .disabled(n.busy)
    }

    private func machine(_ n: NvidiaStore) -> some View {
        @Bindable var n = n
        let off = n.busy || n.baseProblem != nil || n.host.trimmingCharacters(in: .whitespaces).isEmpty
        return Card(fill: true, content: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("2 · GPU machine", systemImage: "server.rack").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if let r = n.ready { Chip(text: r ? "Ready" : "Not ready", tint: r ? Theme.fit(.comfortable) : Theme.fit(.tight)) }
                }
                TextField("What you type after “ssh”, e.g. gpubox or me@10.0.0.2", text: $n.host).textFieldStyle(.roundedBorder).disabled(n.busy).onChange(of: n.host) { n.ready = nil }
                Text("Uses the SSH keys already on this Mac. The app never asks for a password or key.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button { n.check() } label: { Label("Check", systemImage: "stethoscope") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo))
                    Button { n.train() } label: { Label("Train", systemImage: "graduationcap.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.indigo)).disabled(app.train.dataset == nil)
                    Button { n.train(reconnect: true) } label: { Text("Reconnect") }.buttonStyle(SoftButtonStyle()).help("Follow a training run that is already going")
                }.disabled(off)
                HStack {
                    Button { n.serve("vllm") } label: { Label("vLLM", systemImage: "bolt.fill") }.buttonStyle(SoftButtonStyle())
                    Button { n.serve("trtllm") } label: { Label("TensorRT-LLM", systemImage: "bolt.horizontal.fill") }.buttonStyle(SoftButtonStyle())
                }.disabled(off)
                HStack {
                    Button { n.fetch() } label: { Label("Bring Model Back", systemImage: "arrow.down.circle") }.buttonStyle(SoftButtonStyle())
                    Button { n.stopRemote() } label: { Label("Stop Everything There", systemImage: "stop.circle") }.buttonStyle(SoftButtonStyle())
                }.disabled(off)
            }
        })
    }

    private func status(_ n: NvidiaStore) -> some View {
        Card(highlighted: n.busy) {
            VStack(alignment: .leading, spacing: 8) {
                if n.busy {
                    HStack { ProgressView().controlSize(.small); Text(n.stage).font(.system(size: 12.5, weight: .medium)); Spacer(); Button("Stop Following") { n.cancel() }.buttonStyle(SoftButtonStyle()) }
                    if let p = n.progress { ProgressView(value: p).tint(Theme.indigo) }
                }
                if let m = n.message { Label(m, systemImage: "checkmark.circle.fill").font(.system(size: 12.5)).foregroundStyle(Theme.fit(.comfortable)) }
                if let e = n.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Theme.fit(.tight)).textSelection(.enabled) }
                if !n.lines.isEmpty { Text(n.lines.suffix(12).joined(separator: "\n")).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func server(_ n: NvidiaStore) -> some View {
        @Bindable var n = n
        return Card(highlighted: true) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("\(n.serving ?? "Server") is answering", systemImage: "bolt.circle.fill").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button("Copy Address") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(n.address, forType: .string); app.flash("Address copied") }.buttonStyle(SoftButtonStyle())
                }
                Text("\(n.address) · model “\(n.config.runName)”. To use it as an AI in this app, enter both under Settings → OpenAI-compatible API, with any key.").font(.system(size: 11.5)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                HStack { TextField("Ask it something", text: $n.prompt).textFieldStyle(.roundedBorder).onSubmit { n.send() }; Button("Send") { n.send() }.buttonStyle(SoftButtonStyle(tint: Theme.indigo)) }
                if let r = n.reply { MarkdownText(text: r).font(.system(size: 12.5)) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
#endif
