import SwiftUI
import QuantizeCore

struct SettingsView: View {
    @State private var tab = CommandLine.arguments.firstIndex(of: "--settings").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil } ?? "ai"
    var body: some View {
        TabView(selection: $tab) {
            ProvidersSettings().tabItem { Label("AI", systemImage: "sparkles") }.tag("ai")
            ToolServerSettings().tabItem { Label("Tools", systemImage: "wrench.and.screwdriver") }.tag("tools")
            RolesSettings().tabItem { Label("Roles", systemImage: "person.2.badge.gearshape") }.tag("roles")
            MachineSettings().tabItem { Label("My Machine", systemImage: "desktopcomputer") }.tag("machine")
            LookSettings().tabItem { Label("Appearance", systemImage: "paintpalette") }.tag("look")
            QuantizeSettings().tabItem { Label("Quantize", systemImage: "square.stack.3d.down.forward") }.tag("quantize")
            ChatSettings().frame(maxWidth: .infinity).tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }.tag("chat")
            EnginesSettings().tabItem { Label("Engines", systemImage: "gearshape.2") }.tag("engines")
            GeneralSettings().tabItem { Label("General", systemImage: "folder") }.tag("general")
        }
        .frame(width: 820, height: 640)
    }
}

// MARK: - AI providers

struct ProvidersSettings: View {
    @Environment(AppModel.self) private var app
    @State private var selected: AIProviderKind = .claudeCode

    var body: some View {
        HStack(spacing: 0) {
            List(selection: Binding<AIProviderKind?>(get: { selected }, set: { if let s = $0 { selected = s } })) {
                ForEach(AIProviderKind.allCases) { kind in
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbol).foregroundStyle(Theme.brand).frame(width: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(kind.title).font(.system(size: 12.5, weight: .medium))
                            if app.activeProvider == kind.rawValue { Text("In use").font(.system(size: 10.5)).foregroundStyle(Theme.fit(.comfortable)) }
                        }
                        Spacer()
                        Circle().fill(app.providerHealth[kind.rawValue] == true || (kind == .local && app.chat.status == .ready) ? Theme.fit(.comfortable) : (status(kind) ? Theme.blue : Color.secondary.opacity(0.35))).frame(width: 7, height: 7)
                            .help(app.providerHealth[kind.rawValue] == true ? "Verified" : (status(kind) ? "Found, not tested yet" : "Not set up"))
                    }
                    .padding(.vertical, 3)
                    .tag(kind)
                }
            }
            .frame(width: 230)
            Divider()
            ProviderDetail(kind: selected).id(selected)
        }
        .onAppear { if let k = app.activeKind { selected = k } }
    }

    private func status(_ kind: AIProviderKind) -> Bool {
        _ = app.keyRevision
        return AIClient(config: app.config(kind)).availability().ok && app.providerHealth[kind.rawValue] != false
    }
}

struct ProviderDetail: View {
    @Environment(AppModel.self) private var app
    let kind: AIProviderKind
    @State private var key = ""
    @State private var testing = false
    @State private var testResult: (ok: Bool, text: String)?
    @State private var models: [String] = []

    private var config: Binding<AIProviderConfig> {
        Binding(get: { app.config(kind) }, set: { app.setConfig($0) })
    }

    var body: some View {
        let avail: (ok: Bool, detail: String) = { _ = app.keyRevision; return AIClient(config: app.config(kind)).availability() }()
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(systemName: kind.symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.brand))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title).font(.system(size: 16, weight: .semibold))
                        Text(kind.subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Status") {
                    let signedOut = app.providerHealth[kind.rawValue] == false
                    let localReady = kind == .local && app.chat.status == .ready
                    let good = localReady || (avail.ok && !signedOut)
                    Label(good ? (app.providerHealth[kind.rawValue] == true ? "Signed in and ready" : (localReady ? "Using \(app.chat.model?.name ?? "the loaded model")" : "Found — press Test to confirm it answers")) : (signedOut ? "Not signed in" : avail.detail), systemImage: good ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(good ? Theme.fit(.comfortable) : Theme.fit(.tight)).font(.system(size: 12))
                }
            }

            Section("Connection") {
                if kind.usesBaseURL {
                    TextField("Base URL", text: config.baseURL).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    if kind == .openAICompatible {
                        Menu("Presets") {
                            Button("OpenAI") { config.wrappedValue.baseURL = "https://api.openai.com/v1" }
                            Button("OpenRouter") { config.wrappedValue.baseURL = "https://openrouter.ai/api/v1" }
                            Button("Z.ai Coding Plan (OpenAI format)") { config.wrappedValue.baseURL = "https://api.z.ai/api/coding/paas/v4" }
                            Button("Ollama (local)") { config.wrappedValue.baseURL = "http://localhost:11434/v1" }
                            Button("LM Studio (local)") { config.wrappedValue.baseURL = "http://localhost:1234/v1" }
                        }
                        .fixedSize()
                    }
                    SecureField("API key", text: $key).textFieldStyle(.roundedBorder)
                        .onChange(of: key) { KeychainStore.set(key, for: app.config(kind).id); app.keyRevision += 1 }
                    Text("Stored in your macOS Keychain. Never written to disk in plain text.").font(.caption).foregroundStyle(.secondary)
                }
                if kind == .local {
                    Text("Open Chat, load any model, then come back. Bigger models follow multi-step instructions better; a 4B model handles simple requests.").font(.caption).foregroundStyle(.secondary)
                } else if kind == .customCLI {
                    TextField("Command", text: config.command, prompt: Text("my-cli --model best {prompt}")).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    Text("Use {prompt} or {prompt_file} in the command. Without a placeholder, the prompt is piped to standard input. The reply is read from standard output.").font(.caption).foregroundStyle(.secondary)
                } else {
                    HStack {
                        TextField(kind.cliName != nil ? "Model (blank = the CLI’s default)" : "Model", text: config.model).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                        if kind.usesBaseURL {
                            Menu {
                                if models.isEmpty { Text("Press Fetch first") }
                                ForEach(models, id: \.self) { m in Button(m) { config.wrappedValue.model = m } }
                            } label: { Text("Models") }.fixedSize()
                            Button("Fetch") {
                                Task {
                                    do { models = try await AIClient(config: app.config(kind)).listModels(); testResult = (true, "\(models.count) models available.") }
                                    catch { testResult = (false, error.localizedDescription) }
                                }
                            }
                        }
                    }
                }
                if let cli = kind.cliName {
                    Text("Quantize AI runs `\(cli)` in non-interactive mode, with no tools and no access to your files. Sign in once by running `\(cli)` in Terminal.").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    Button {
                        app.activeProvider = kind.rawValue
                    } label: { Label(app.activeProvider == kind.rawValue ? "In Use" : "Use This AI", systemImage: app.activeProvider == kind.rawValue ? "checkmark" : "bolt.fill") }
                        .disabled(app.activeProvider == kind.rawValue)
                    Button {
                        testing = true; testResult = nil
                        Task {
                            let started = Date()
                            do {
                                guard let c = kind == .local ? app.localClient() : AIClient(config: app.config(kind)) else { throw QAIError("Load a model in Chat first.") }
                                let reply = try await c.complete(system: AIPrompts.system, prompt: "Reply with JSON: {\"ok\": true, \"model\": \"<the model you are>\"}")
                                testResult = (true, String(format: "Answered in %.1fs: %@", Date().timeIntervalSince(started), String(reply.prefix(160))))
                                app.providerHealth[kind.rawValue] = true
                            } catch { testResult = (false, error.localizedDescription); app.providerHealth[kind.rawValue] = false }
                            testing = false
                        }
                    } label: { HStack(spacing: 6) { if testing { ProgressView().controlSize(.small) }; Text(testing ? "Testing…" : "Test Connection") } }
                        .disabled(testing)
                    if app.providerHealth[kind.rawValue] == false, [.claudeCode, .codex].contains(kind) {
                        Button("Sign In…") { SignIn.open(kind, app: app) }.help("Opens Terminal on the official sign-in. Come back here when it is done.")
                    }
                    Spacer()
                }
                if let r = testResult {
                    Label(r.text, systemImage: r.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.system(size: 12)).foregroundStyle(r.ok ? Theme.fit(.comfortable) : Theme.fit(.tooBig)).textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { key = KeychainStore.get(app.config(kind).id) ?? "" }
    }
}

// MARK: - Engines

struct EnginesSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Form {
            Section("GGUF engine — llama.cpp") {
                if let l = app.llama {
                    LabeledContent("Source") { Text(l.origin).foregroundStyle(.secondary) }
                    tool("llama-quantize", true, "Quantizes GGUF files")
                    tool("llama-imatrix", l.imatrix != nil, "Importance matrices for low-bit steps")
                    tool("llama-perplexity", l.perplexity != nil, "Fidelity measurement (KL divergence)")
                    tool("llama-server", l.server != nil, "Chat, Compare and capability probes")
                } else {
                    Label("llama.cpp tools were not found.", systemImage: "xmark.octagon.fill").foregroundStyle(Theme.fit(.tooBig))
                }
            }
            Section("MLX engine — mlx-lm") {
                if let m = app.mlx {
                    LabeledContent("Runtime") { Text("mlx-lm \(m.version) · \(m.origin)").foregroundStyle(.secondary) }
                    LabeledContent("Python") { Text(m.python.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                    tool("Safetensors → GGUF converter", m.hasTorch && Engines.convertScript != nil, m.hasTorch ? "PyTorch found in this runtime" : "Needs PyTorch in this runtime")
                } else {
                    Label(app.enginesChecked ? "Not installed. Needed for MLX and Safetensors models." : "Checking…", systemImage: "cube.transparent").foregroundStyle(.secondary)
                }
                HStack {
                    Button { app.installMLX() } label: {
                        HStack(spacing: 6) { if app.mlxInstalling { ProgressView().controlSize(.small) }; Text(app.mlxInstalling ? "Installing…" : (app.mlx == nil ? "Install MLX Runtime" : "Install Private Copy")) }
                    }
                    .disabled(app.mlxInstalling)
                    if let m = app.mlx, !m.hasTorch, !app.mlxInstalling { Button("Add GGUF Converter (PyTorch)") { app.installMLX(torch: true) } }
                    Button("Check Again") { Task { await app.refreshEngines() } }
                }
                if let last = app.mlxLog.last, app.mlxInstalling { Text(last).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2) }
                if let e = app.mlxError { Text(e).font(.system(size: 11.5)).foregroundStyle(Theme.fit(.tooBig)).textSelection(.enabled) }
                TextField("Custom Python (optional)", text: $app.customPython, prompt: Text("/path/to/venv/bin/python")).textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    .onSubmit { Task { await app.refreshEngines() } }
                Text("The private copy lives in ~/Library/Application Support/QuantizeAI and is about 600 MB. An existing runtime (for example Unsloth Studio’s) is reused automatically.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func tool(_ name: String, _ ok: Bool, _ what: String) -> some View {
        LabeledContent {
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle").foregroundStyle(ok ? Theme.fit(.comfortable) : .secondary)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.system(size: 12.5, design: .monospaced))
                Text(what).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Environment(AppModel.self) private var app
    @State private var hf = ""

    var body: some View {
        Form {
            Section("Output") {
                LabeledContent("Save quantized models to") {
                    Text(app.outputRoot.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    Button("Change…") {
                        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url { app.outputRoot = u }
                    }
                    Button("Show in Finder") {
                        try? FileManager.default.createDirectory(at: app.outputRoot, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(app.outputRoot)
                    }
                }
                LabeledContent("Free space") { Text(Fmt.bytes(Disk.freeBytes(at: app.outputRoot))).foregroundStyle(.secondary).monospacedDigit() }
            }
            Section("Hugging Face") {
                SecureField("Access token (only for gated models)", text: $hf).textFieldStyle(.roundedBorder).onChange(of: hf) { KeychainStore.set(hf, for: "huggingface") }
                Text("Stored in your macOS Keychain.").font(.caption).foregroundStyle(.secondary)
            }
            .onAppear { hf = KeychainStore.get("huggingface") ?? "" }
            Section("This Mac") {
                LabeledContent("Chip") { Text(app.hardware.chip).foregroundStyle(.secondary) }
                LabeledContent("Memory") { Text("\(Int(app.hardware.ramGB.rounded())) GB").foregroundStyle(.secondary) }
                LabeledContent("CPU cores") { Text("\(app.hardware.cores) (\(app.hardware.performanceCores) performance)").foregroundStyle(.secondary) }
            }
            Section("About") {
                Text("Quantize AI 1.1 — built on llama.cpp (MIT) and Apple’s mlx-lm (MIT). Quantization engines run entirely on this Mac; only the planning and review prompts are sent to the AI you connect.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Roles

struct RolesSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Form {
            Section("Who does what") {
                ForEach(AppModel.Role.allCases) { r in
                    Picker(r.title, selection: Binding(get: { app.roles[r.rawValue] ?? "" }, set: { app.roles[r.rawValue] = $0 })) {
                        Text("Main AI (\(app.activeKind?.title ?? "none"))").tag("")
                        ForEach(AIProviderKind.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                }
                Text("If the chosen AI is unavailable, the main AI is used instead.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Agent") {
                Stepper("Up to \(app.agentMaxSteps) steps per request", value: $app.agentMaxSteps, in: 3...60)
                Stepper("Wait up to \(app.aiTimeoutMinutes) min for each reply", value: $app.aiTimeoutMinutes, in: 1...60)
                Toggle("Send Brain notes with every request", isOn: $app.shareBrainNotes)
                DisclosureGroup("Tools your AI can use (\(AgentTools.all(app).count))") {
                    ForEach(AgentTools.all(app), id: \.name) { t in LabeledContent { Text(t.summary).font(.caption).foregroundStyle(.secondary).frame(width: 440, alignment: .leading) } label: { Text(t.name).font(.system(size: 12, design: .monospaced)) } }
                }
            }
            Section("Activity box") {
                Toggle("Show the floating activity box", isOn: $app.hudEnabled)
                Toggle("Bounce the Dock icon and play a sound when a task finishes in the background", isOn: $app.notifyWhenDone)
                Toggle("Keep the Mac awake while a task is running (the display can still turn off)", isOn: $app.keepAwake)
            }
        }.formStyle(.grouped)
    }
}

// MARK: - Machine

struct MachineSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Form {
            Section("Plan for") {
                Toggle("Use this Mac’s own specs (\(app.hardware.summary))", isOn: $app.profile.useDetected)
                if !app.profile.useDetected {
                    TextField("Chip", text: $app.profile.chip, prompt: Text("Apple M2 Pro"))
                    LabeledContent("Memory") { HStack { TextField("", value: $app.profile.ramGB, format: .number).textFieldStyle(.roundedBorder).frame(width: 70); Text("GB") } }
                }
                LabeledContent("Keep free for other apps") { HStack { TextField("", value: $app.profile.reservedGB, format: .number).textFieldStyle(.roundedBorder).frame(width: 70); Text("GB") } }
                LabeledContent("Available for models") { Text("\(Int(app.profile.modelBudgetGB)) GB").monospacedDigit() }
            }
            Section("Tell your AI more") {
                TextEditor(text: $app.profile.notes).font(.system(size: 12.5)).frame(height: 90)
                Text("For example: “I usually have Xcode open”, “prefer speed over quality”, “also plan for my 8 GB MacBook Air”.").font(.caption).foregroundStyle(.secondary)
            }
            Section("What every AI request includes") { Text(app.profile.promptText).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
        }.formStyle(.grouped)
    }
}

// MARK: - Appearance

struct LookSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Form {
            Section("Theme") {
                HStack(spacing: 14) {
                    ForEach(Theme.presets, id: \.name) { p in
                        Button { app.theme = p.name } label: {
                            VStack(spacing: 6) {
                                Circle().fill(LinearGradient(colors: [p.a, p.b, p.c], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(width: 38, height: 38)
                                    .overlay(Circle().strokeBorder(.white.opacity(app.theme == p.name ? 0.95 : 0), lineWidth: 2.5))
                                Text(p.name).font(.system(size: 11, weight: app.theme == p.name ? .semibold : .regular))
                            }
                        }.buttonStyle(.plain).accessibilityLabel("\(p.name) theme")
                    }
                }
                Picker("Mode", selection: $app.appearance) { Text("Match system").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }.pickerStyle(.segmented)
                if !app.sceneOn { Toggle("Colour wash behind the content", isOn: $app.backdrop) }
                LabeledContent("Chat text size") { HStack { Slider(value: $app.textScale, in: 0.8...1.6, step: 0.05).frame(width: 200); Text("\(Int(app.textScale * 100))%").monospacedDigit() } }
            }
            SceneSettings()
            Section("Fun") {
                Toggle("Celebrate good results with confetti", isOn: $app.celebrations)
                Toggle("Show a desktop pet in the app", isOn: $app.petEnabled)
                if app.petEnabled {
                    TextField("Name", text: $app.petName)
                    LabeledContent("Size") { Slider(value: $app.petSize, in: 48...180).frame(width: 200) }
                    LabeledContent("Colour") { Slider(value: $app.petHue, in: 0...1).frame(width: 200).tint(Color(hue: app.petHue, saturation: 0.8, brightness: 0.95)) }
                    Toggle("Let \(app.petName) talk", isOn: $app.petChatty)
                }
            }
        }.formStyle(.grouped)
    }
}

// MARK: - Quantize defaults

struct QuantizeSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var q = app.quantize
        Form {
            Section("Every run") {
                Toggle("Measure fidelity against the original", isOn: $q.measureQuality)
                Toggle("Ask capability probes", isOn: $q.runProbes)
                Toggle("AI review of each step", isOn: $q.aiJudge)
                Toggle("Importance matrix (GGUF)", isOn: $q.useImatrix)
                Toggle("AI-written calibration text", isOn: $q.aiCalibration)
                Toggle("Stop at a quality collapse", isOn: $q.stopOnCliff)
                if q.stopOnCliff { LabeledContent("Collapse means below") { HStack { Slider(value: $q.cliff, in: 30...95, step: 1).frame(width: 180); Text("\(Int(q.cliff))%").monospacedDigit() } } }
                Stepper("CPU threads: \(q.threads)", value: $q.threads, in: 1...max(1, app.hardware.cores))
            }
            Section("Capability probes") {
                ForEach(q.probes.indices, id: \.self) { i in
                    HStack(alignment: .top) {
                        TextField("", text: Binding(get: { i < q.probes.count ? q.probes[i].category : "" }, set: { if i < q.probes.count { q.probes[i].category = $0 } })).textFieldStyle(.roundedBorder).frame(width: 110)
                        TextField("", text: Binding(get: { i < q.probes.count ? q.probes[i].prompt : "" }, set: { if i < q.probes.count { q.probes[i].prompt = $0 } }), axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                        Button { if i < q.probes.count { q.probes.remove(at: i) } } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                HStack { Button("Add Probe") { q.probes.append(Probe(category: "Custom", prompt: "New question \(q.probes.count + 1)")) }; Button("Restore Defaults") { q.probes = Probe.defaults } }
            }
        }.formStyle(.grouped)
    }
}
