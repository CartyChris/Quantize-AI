import SwiftUI
import QuantizeCore

// MARK: - Library

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var filter: ModelFormat?

    private var models: [LibraryModel] {
        app.library.filter { m in
            (filter == nil || m.format == filter) &&
                (search.isEmpty || m.name.localizedCaseInsensitiveContains(search) || m.group.localizedCaseInsensitiveContains(search) || m.quant.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !app.library.isEmpty {
                    ForEach(LibraryModel.Origin.allCases, id: \.self) { origin in
                        let group = models.filter { $0.origin == origin }
                        if !group.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Text(origin.rawValue).sectionTitle()
                                    Text("\(group.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                    Text("· \(Fmt.bytes(group.reduce(0) { $0 + $1.sizeBytes }))").font(.system(size: 11)).foregroundStyle(.tertiary)
                                }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 350, maximum: 480), spacing: 12)], spacing: 12) {
                                    ForEach(group) { ModelCard(model: $0) }
                                }
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .emptyState(app.library.isEmpty, app.libraryLoading ? "Looking for models…" : "No models yet", symbol: "books.vertical", "Models you quantize appear here, along with models found in LM Studio, Ollama and the Hugging Face cache.") {
            Button("Add a Model…") { add() }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
            Button("Find One in Discover") { app.section = .discover }.buttonStyle(SoftButtonStyle())
        }
        .emptyState(!app.library.isEmpty && models.isEmpty, "No matches", symbol: "magnifyingglass", "No model matches that search and format.") {
            Button("Clear") { search = ""; filter = nil }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
        }
        .navigationTitle("Library")
        .navigationSubtitle("\(app.library.count) models · \(Fmt.bytes(app.library.reduce(0) { $0 + $1.sizeBytes }))")
        .searchable(text: $search, prompt: "Search models")
        .toolbar {
            ToolbarItemGroup {
                Picker("Format", selection: $filter) {
                    Text("All").tag(ModelFormat?.none)
                    Text("GGUF").tag(ModelFormat?.some(.gguf))
                    Text("MLX").tag(ModelFormat?.some(.mlx))
                }
                .pickerStyle(.segmented)
                Button { add() } label: { Label("Add Model", systemImage: "plus") }.help("Add a model from disk")
                Button { app.refreshLibrary() } label: { Label("Refresh", systemImage: "arrow.clockwise") }.help("Rescan")
            }
        }
    }

    private func add() {
        guard let u = app.pickModel() else { return }
        if !app.extraPaths.contains(u.path) { app.extraPaths.append(u.path) }
        app.refreshLibrary()
    }
}

struct ModelCard: View {
    @Environment(AppModel.self) private var app
    let model: LibraryModel
    @State private var busy = false

    private var fit: FitLevel {
        let need = Double(model.sizeBytes) * 1.08 + 6e8
        let ram = app.profile.modelBudgetGB * 1_073_741_824
        return need <= ram * 0.70 ? .comfortable : (need <= ram * 0.86 ? .tight : .tooBig)
    }

    var body: some View {
        let inCompare = app.compare.selected.contains(model.id)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                FormatIcon(format: model.format, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(model.url.path)
                    Text(model.group).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(Fmt.bytes(model.sizeBytes)).font(.system(size: 14, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            HStack(spacing: 6) {
                Chip(text: model.format.title, tint: Theme.indigo)
                if !model.quant.isEmpty { Chip(text: model.quant, symbol: "dial.medium") }
                FitChip(fit: fit)
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                Button { app.quantize.attach(model.url) } label: { Label("Quantize", systemImage: "square.stack.3d.down.forward") }
                    .buttonStyle(SoftButtonStyle(tint: Theme.indigo)).disabled(app.quantize.isRunning)
                Button { app.lab.open(model.url) } label: { Label("Lab", systemImage: "cube.transparent") }.buttonStyle(SoftButtonStyle()).help("See and edit the weights")
                if model.format != .hf || app.mlx != nil {
                    Button { app.section = .chat; app.chat.load(model) } label: { Label("Chat", systemImage: "bubble.left.fill") }.buttonStyle(SoftButtonStyle())
                }
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small) }
                Menu {
                    Button(inCompare ? "Remove from Compare" : "Add to Compare") { app.compare.toggle(model) }
                    Button("Show in Finder") { NSWorkspace.reveal(model.url.path) }
                    Button("Copy Path") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.url.path, forType: .string) }
                    Divider()
                    if model.format == .gguf, model.origin != .ollama {
                        Button("Add to Ollama") {
                            busy = true
                            Task {
                                do { let tag = try await Exporter.addToOllama(model: model.url, name: model.name); app.flash("Added to Ollama as \(tag)") }
                                catch { app.flash(error.localizedDescription) }
                                busy = false
                            }
                        }
                    }
                    if model.origin != .lmStudio {
                        Button("Add to LM Studio") {
                            do { _ = try Exporter.linkIntoLMStudio(model: model.url, name: model.group.isEmpty ? model.name : model.group); app.flash("Linked into LM Studio"); app.refreshLibrary() }
                            catch { app.flash(error.localizedDescription) }
                        }
                    }
                    if model.origin == .quantizeAI || model.origin == .added {
                        Divider()
                        Button("Move to Trash", role: .destructive) {
                            if model.origin == .added { app.extraPaths.removeAll { $0 == model.url.path } }
                            else { try? FileManager.default.trashItem(at: model.url, resultingItemURL: nil) }
                            app.refreshLibrary()
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(inCompare ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Color.primary.opacity(0.07)), lineWidth: inCompare ? 1.5 : 1))
    }
}

// MARK: - Chat

struct ChatView: View {
    @Environment(AppModel.self) private var app
    @State private var showSettings = false
    @FocusState private var composerFocused: Bool

    private let starters = [
        ("lightbulb", "Explain how attention works in a transformer, simply."),
        ("chevron.left.forwardslash.chevron.right", "Write a Swift function that debounces an async closure."),
        ("function", "A bat and a ball cost $1.10 total. The bat costs $1 more than the ball. What does the ball cost?"),
        ("text.alignleft", "Summarise the trade-offs of 4-bit quantization in five bullet points."),
    ]

    var body: some View {
        @Bindable var chat = app.chat
        HStack(spacing: 0) {
        VStack(spacing: 0) {
            if chat.model == nil && chat.messages.isEmpty {
                picker
            } else if chat.messages.isEmpty {
                emptyState(chat)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(chat.messages) { m in MessageRow(item: m, isLast: m.id == chat.messages.last?.id) }
                    }
                    .padding(.horizontal, 28).padding(.vertical, 20)
                    .readableSurface(20)
                    .frame(maxWidth: 860).padding(.vertical, Theme.sceneOn ? 12 : 0).frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
            }
            if chat.model != nil { composer(chat) }
        }
        .frame(maxWidth: .infinity)
        if let html = chat.previewHTML {
            Divider()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Label("Preview", systemImage: "play.rectangle.fill").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(html, forType: .string); app.flash("HTML copied") } label: { Image(systemName: "doc.on.doc") }.help("Copy the HTML")
                    Button { saveHTML(html) } label: { Image(systemName: "square.and.arrow.down") }.help("Save as a file")
                    Button { chat.previewHTML = nil } label: { Image(systemName: "xmark") }.help("Close preview")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 12).padding(.vertical, 9)
                WebPreview(html: html)
            }
            .frame(minWidth: 320, idealWidth: 560, maxWidth: .infinity)
        }
        }
        .dropDestination(for: URL.self) { urls, _ in chat.attach(urls); return true }
        .navigationTitle(chat.model?.name ?? "Chat")
        .navigationSubtitle(subtitle(chat))
        .toolbar {
            ToolbarItemGroup {
                Menu {
                    if chat.history.isEmpty { Text("No saved chats yet") }
                    ForEach(chat.history.prefix(40)) { c in
                        Button { chat.open(c) } label: { Text("\(c.title)  ·  \(c.updated.formatted(.relative(presentation: .named)))") }
                    }
                    if !chat.messages.isEmpty, let c = chat.history.first(where: { $0.id == chat.conversationID }) { Divider(); Button("Delete This Chat", role: .destructive) { chat.delete(c) } }
                } label: { Label("History", systemImage: "clock.arrow.circlepath") }.help("Saved chats")
                Menu {
                    ForEach(LibraryModel.Origin.allCases, id: \.self) { origin in
                        let group = app.library.filter { $0.origin == origin && ($0.format != .hf || app.mlx != nil) }
                        if !group.isEmpty {
                            Section(origin.rawValue) {
                                ForEach(group) { m in
                                    Button { chat.load(m) } label: { Text("\(m.name)  ·  \(Fmt.bytes(m.sizeBytes))") }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Choose from Disk…") {
                        if let u = app.pickModel(), let m = LibraryScanner.model(at: u.resolvingSymlinksInPath(), origin: .added, group: "Added") ?? (try? ModelInspector.inspect(u)).flatMap({ LibraryScanner.model(at: $0.url, origin: .added, group: "Added") }) { chat.load(m) }
                    }
                } label: { Label(chat.model == nil ? "Load Model" : "Switch Model", systemImage: "shippingbox") }
                if chat.model != nil {
                    Button { chat.clear() } label: { Label("New Chat", systemImage: "square.and.pencil") }.help("Clear the conversation")
                    Button { showSettings.toggle() } label: { Label("Parameters", systemImage: "slider.horizontal.3") }
                        .popover(isPresented: $showSettings, arrowEdge: .bottom) { ChatSettings() }
                    Button { chat.unload(); chat.model = nil; chat.messages = [] } label: { Label("Eject", systemImage: "eject") }.help("Unload the model and free memory")
                }
            }
        }
    }

    private func saveHTML(_ html: String) {
        let p = NSSavePanel(); p.nameFieldStringValue = "app.html"
        if p.runModal() == .OK, let u = p.url { try? html.write(to: u, atomically: true, encoding: .utf8) }
    }

    private func subtitle(_ chat: ChatStore) -> String {
        switch chat.status {
        case .idle: return chat.model == nil ? "Run any GGUF or MLX model locally" : "Not loaded"
        case .loading: return "Loading into memory…"
        case .ready: return String(format: "Ready · loaded in %.1fs · %@", chat.loadSeconds, chat.apiBase ?? "")
        case .failed: return "Could not load"
        }
    }

    private var picker: some View {
        GeometryReader { geo in
        ScrollView {
            VStack(spacing: 18) {
                VStack(spacing: 18) {
                Image(systemName: "bubble.left.and.bubble.right.fill").font(.system(size: 40)).foregroundStyle(Theme.brand)
                Text("Chat with any local model").font(.system(size: 26, weight: .bold, design: .rounded))
                Text("Load a quantized step to feel the difference yourself. Every loaded model also gets a local OpenAI-compatible endpoint you can point other tools at.")
                    .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 520)
                }
                .padding(.horizontal, Theme.sceneOn ? 36 : 0).padding(.vertical, Theme.sceneOn ? 26 : 0)
                .readableSurface(24)
                let runnable = app.library.filter { $0.format != .hf || app.mlx != nil }
                if runnable.isEmpty {
                    Button("Choose a Model…") { if let u = app.pickModel() { app.extraPaths.append(u.path); app.refreshLibrary() } }.buttonStyle(PrimaryButtonStyle())
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 10)], spacing: 10) {
                        ForEach(runnable.prefix(12)) { m in
                            Button { app.chat.load(m) } label: {
                                HStack(spacing: 10) {
                                    FormatIcon(format: m.format, size: 30)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(m.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                                        Text("\(m.origin.rawValue) · \(Fmt.bytes(m.sizeBytes))\(m.quant.isEmpty ? "" : " · \(m.quant)")").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "play.circle.fill").font(.system(size: 18)).foregroundStyle(Theme.brand)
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
        }
        }
    }

    private func emptyState(_ chat: ChatStore) -> some View {
        VStack(spacing: 16) {
            Spacer()
            if case .failed(let e) = chat.status {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 32)).foregroundStyle(Theme.fit(.tight))
                Text("This model could not be loaded").font(.system(size: 18, weight: .semibold))
                Text(e).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 560).textSelection(.enabled)
                if let m = chat.model { Button("Try Again") { chat.load(m) }.buttonStyle(SoftButtonStyle(tint: Theme.indigo)) }
            } else {
                if let m = chat.model { FormatIcon(format: m.format, size: 56) }
                Text(chat.status == .loading ? "Loading \(chat.model?.name ?? "model")…" : (chat.model?.name ?? ""))
                    .font(.system(size: 20, weight: .semibold, design: .rounded)).lineLimit(1)
                if chat.status == .loading { ProgressView().controlSize(.small) }
                if chat.status == .ready {
                    if let api = chat.apiBase {
                        Button {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(api, forType: .string); app.flash("Endpoint copied")
                        } label: { Label(api, systemImage: "network").font(.system(size: 11.5, design: .monospaced)) }
                            .buttonStyle(SoftButtonStyle()).help("Local OpenAI-compatible endpoint — click to copy")
                    }
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(starters, id: \.1) { s in
                            Button { chat.send(s.1) } label: {
                                HStack(alignment: .top, spacing: 9) {
                                    Image(systemName: s.0).foregroundStyle(Theme.brand).frame(width: 18)
                                    Text(s.1).font(.system(size: 12.5)).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.fill))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .frame(maxWidth: 640).padding(.top, 10)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func composer(_ chat: ChatStore) -> some View {
        @Bindable var chat = chat
        return VStack(alignment: .leading, spacing: 8) {
            if !chat.attachments.isEmpty {
                HStack(spacing: 6) { ForEach(chat.attachments) { a in
                    Button { chat.attachments.removeAll { $0.id == a.id } } label: { Chip(text: "\(a.name)  ×", symbol: "paperclip", tint: Theme.accent) }.buttonStyle(.plain).help("Remove")
                } }.padding(.leading, 12)
            }
        HStack(alignment: .bottom, spacing: 10) {
            Menu {
                Button { let p = NSOpenPanel(); p.allowsMultipleSelection = true; if p.runModal() == .OK { chat.attach(p.urls) } } label: { Label("Attach Files…", systemImage: "paperclip") }
                Toggle(isOn: $chat.useKnowledge) { Label("Use My Knowledge Files", systemImage: "books.vertical") }
                Toggle(isOn: $chat.runCode) { Label("Run Python Code to Check It", systemImage: "play.circle") }
                Picker(selection: $chat.bestOf) { Text("Off").tag(1); Text("Best of 4").tag(4); Text("Best of 8").tag(8) } label: { Label("Pick Code by What It Does", systemImage: "checkmark.seal") }
                Picker("Thinking", selection: $chat.thinking) { ForEach(ChatStore.Thinking.allCases) { Text($0.rawValue).tag($0) } }
            } label: { Image(systemName: "plus.circle").font(.system(size: 20)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().padding(.bottom, 5)
            TextField(chat.status == .ready ? "Message \(chat.model?.name ?? "")" : "Waiting for the model…", text: $chat.input, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...8)
                .focused($composerFocused)
                .onSubmit { chat.send() }
                .padding(.vertical, 6)
            Button {
                if chat.isGenerating { chat.stop() } else { chat.send() }
            } label: {
                Image(systemName: chat.isGenerating ? "stop.circle.fill" : "arrow.up.circle.fill")
                    .font(.system(size: 28)).foregroundStyle(Theme.brand)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .disabled(chat.status != .ready || (!chat.isGenerating && chat.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            .keyboardShortcut(.return, modifiers: .command)
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 6)
        .floatingGlass(cornerRadius: 24)
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, 28).padding(.bottom, 16).padding(.top, 6)
        .onAppear { composerFocused = true }
    }
}

struct MessageRow: View {
    @Environment(AppModel.self) private var app
    let item: ChatItem
    var isLast = false
    @State private var showThinking = false

    var body: some View {
        if item.role == "user", item.automatic == true {
            Label { Text(item.content.components(separatedBy: "\n```").first ?? "Automatic check").font(.system(size: 11.5)) } icon: { Image(systemName: "wrench.and.screwdriver") }
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .center).help(item.content)
        } else if item.role == "user" {
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 5) {
                    Text(item.content).font(.system(size: 13.5 * app.textScale)).foregroundStyle(.white).textSelection(.enabled)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.brand))
                    if !item.attachments.isEmpty { HStack(spacing: 5) { ForEach(item.attachments, id: \.self) { Chip(text: $0, symbol: "paperclip") } } }
                }
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "sparkle").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 26, height: 26).background(Circle().fill(Theme.brand))
                VStack(alignment: .leading, spacing: 8) {
                    if !item.reasoning.isEmpty {
                        DisclosureGroup(isExpanded: $showThinking) {
                            Text(item.reasoning).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                        } label: {
                            Label(item.content.isEmpty && item.streaming ? "Thinking…" : "Thought process", systemImage: "brain").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                        }
                    }
                    if !item.content.isEmpty { MarkdownText(text: item.content) }
                    if item.streaming && item.content.isEmpty && item.reasoning.isEmpty { ProgressView().controlSize(.small) }
                    switch item.check {
                    case "ran": Chip(text: "Code runs without crashing", symbol: "checkmark", tint: Theme.fit(.comfortable))
                    case "fixed": Chip(text: "Runs now: fixed after an automatic check", symbol: "wrench.and.screwdriver", tint: Theme.fit(.comfortable))
                    case "failed": Chip(text: "Code still crashes when run", symbol: "xmark", tint: Theme.fit(.tight))
                    case "voted": Chip(text: "Replaced by the answer most samples agreed with when run", symbol: "checkmark.seal", tint: Theme.fit(.comfortable))
                    case "vote-kept": Chip(text: "Most samples agreed with this answer when run", symbol: "checkmark.seal", tint: Theme.fit(.comfortable))
                    default: EmptyView()
                    }
                    if let e = item.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(Theme.fit(.tooBig)) }
                    if !item.streaming, isLast, app.chat.status == .ready {
                        if item.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !item.reasoning.isEmpty {
                            VStack(alignment: .leading, spacing: 7) {
                                Label("The model spent its whole reply thinking and never answered.", systemImage: "hourglass").font(.system(size: 12.5)).foregroundStyle(.secondary)
                                Button { app.chat.regenerate(thinking: false) } label: { Label("Answer Without Thinking", systemImage: "bolt.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
                            }
                        } else if item.finish == "length" {
                            Button { app.chat.continueReply() } label: { Label("Continue — the reply hit its limit", systemImage: "arrow.forward.circle.fill") }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
                        }
                    }
                    if !item.streaming, let tps = item.tps {
                        HStack(spacing: 10) {
                            Text(String(format: "%.1f tok/s", tps)).monospacedDigit()
                            if let n = item.tokens { Text("\(n) tokens").monospacedDigit() }
                            Button {
                                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.content, forType: .string)
                            } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.plain).help("Copy reply")
                            if isLast { Button { app.chat.regenerate() } label: { Image(systemName: "arrow.counterclockwise") }.buttonStyle(.plain).help("Try again") }
                            if let html = ChatStore.html(in: item.content) { Button { app.chat.previewHTML = html } label: { Label("Preview", systemImage: "play.rectangle") }.buttonStyle(.plain).help("Run this page beside the chat") }
                        }
                        .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct ChatSettings: View {
    @Environment(AppModel.self) private var app
    @State private var info: SourceModel?

    var body: some View {
        @Bindable var chat = app.chat
        Form {
            Section("Reply length") {
                LimitField(title: "Max reply", value: $chat.maxTokens, unit: "tokens", zero: "Unlimited", presets: [0, 2048, 8192, 16384, 32768, 65536, 131072, 262144, 1048576])
                Toggle("Keep going when a reply is cut off", isOn: $chat.autoContinue)
                if chat.autoContinue { LimitField(title: "Continuations", value: $chat.maxContinues, unit: "at most", zero: "No limit", presets: [0, 4, 16, 64, 256]) }
                Picker("Thinking", selection: $chat.thinking) { ForEach(ChatStore.Thinking.allCases) { Text($0.rawValue).tag($0) } }
                note("If a model uses its whole allowance thinking, the app asks it to answer directly instead of returning nothing. “Off” only works for models whose template supports it.")
            }
            Section("Context window") {
                LimitField(title: "Context", value: $chat.contextSize, unit: "tokens", zero: nil, presets: [4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288, 1048576])
                if chat.trainedContext > 0 { LabeledContent("Trained for") { Text("\(chat.trainedContext.formatted()) tokens").foregroundStyle(.secondary) } }
                Toggle("Extend past the trained length (YaRN)", isOn: $chat.extendContext)
                Picker("Memory for context", selection: $chat.kvCacheType) { Text("Full precision").tag("f16"); Text("8-bit — half the memory").tag("q8_0"); Text("4-bit — a quarter").tag("q4_0") }
                Toggle("Slide the window when it fills up", isOn: $chat.contextShift)
                if let n = chat.memoryNeed(for: info) {
                    let over = Double(n) > app.profile.modelBudgetGB * 1_073_741_824 * 0.86
                    LabeledContent("Needs about") { Text(Fmt.bytes(n)).foregroundStyle(over ? Theme.fit(.tooBig) : Theme.fit(.comfortable)).monospacedDigit() }
                }
                note("YaRN, cache precision and sliding apply to GGUF models. MLX models grow their context as needed.")
            }
            Section("Sampling") {
                slider("Temperature", $chat.temperature, 0...2)
                slider("Top-p", $chat.topP, 0...1)
                slider("Min-p", $chat.minP, 0...0.5)
                slider("Repeat penalty", $chat.repeatPenalty, 0.8...1.6)
                Stepper("Top-k: \(chat.topK == 0 ? "off" : "\(chat.topK)")", value: $chat.topK, in: 0...200, step: 5)
            }
            Section("Speed") {
                LabeledContent("Draft model") {
                    HStack {
                        Text(chat.draftPath.isEmpty ? "None" : URL(fileURLWithPath: chat.draftPath).lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        ModelMenu(label: "Choose", symbol: "hare") { chat.draftPath = $0.path }.menuStyle(.borderlessButton).fixedSize()
                        if !chat.draftPath.isEmpty { Button("Clear") { chat.draftPath = "" } }
                    }
                }
                Stepper("Expert layers kept off the GPU: \(chat.cpuMoeLayers)", value: $chat.cpuMoeLayers, in: 0...200)
                note("A small model of the same family can draft for a big one without changing its answers. Keeping expert layers off the GPU helps very large mixture-of-experts GGUF files load.")
            }
            Section("System prompt") { TextEditor(text: $chat.systemPrompt).font(.system(size: 12.5)).frame(height: 110) }
            if chat.model != nil { Section { Button("Reload Model With These Settings") { chat.reload() } } footer: { note("Context, memory and speed options take effect when the model loads.") } }
        }
        .formStyle(.grouped)
        .frame(width: 430, height: 620)
        .task(id: chat.model?.id) { if let u = chat.model?.url { info = await Task.detached { try? ModelInspector.inspect(u) }.value } }
    }

    private func note(_ s: String) -> some View { Text(s).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func slider(_ t: String, _ v: Binding<Double>, _ r: ClosedRange<Double>) -> some View {
        LabeledContent(t) { HStack { Slider(value: v, in: r); TextField("", value: v, format: .number.precision(.fractionLength(0...2))).textFieldStyle(.roundedBorder).frame(width: 56).multilineTextAlignment(.trailing) }.frame(width: 240) }
    }
}

/// A number anyone can type freely, with quick presets beside it.
struct LimitField: View {
    let title: String
    @Binding var value: Int
    let unit: String
    let zero: String?
    let presets: [Int]

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField("", value: $value, format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 84).multilineTextAlignment(.trailing).onChange(of: value) { if value < 0 { value = 0 } }
                Text(value == 0 ? (zero ?? unit) : unit).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
                Menu { ForEach(presets, id: \.self) { p in Button(p == 0 ? (zero ?? "0") : (p >= 1024 ? "\(p / 1024)K" : "\(p)")) { value = p } } } label: { Image(systemName: "chevron.down.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
    }
}

// MARK: - Compare

struct CompareView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var c = app.compare
        HSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Models").sectionTitle()
                Text("Pick up to four. They run one after another so each gets the whole machine.").font(.system(size: 11.5)).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(app.library.filter { $0.format != .hf || app.mlx != nil }) { m in
                            let on = c.selected.contains(m.id)
                            Button { c.toggle(m) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: on ? "checkmark.circle.fill" : "circle").foregroundStyle(on ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.tertiary)).font(.system(size: 15))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(m.name).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                                        Text("\(m.format.title) · \(Fmt.bytes(m.sizeBytes))").font(.system(size: 10.5)).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? Theme.indigo.opacity(0.1) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(c.isRunning)
                        }
                    }
                }
                Text("Prompt").sectionTitle()
                TextEditor(text: $c.prompt).font(.system(size: 12.5)).scrollContentBackground(.hidden)
                    .padding(8).frame(height: 110)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.fill))
                HStack {
                    if c.isRunning {
                        Button { c.stop() } label: { Label("Stop", systemImage: "stop.fill") }.buttonStyle(PrimaryButtonStyle(destructive: true))
                    } else {
                        Button { c.run() } label: { Label("Run \(c.selected.count) Model\(c.selected.count == 1 ? "" : "s")", systemImage: "play.fill") }
                            .buttonStyle(PrimaryButtonStyle()).disabled(c.selected.isEmpty)
                    }
                    Spacer()
                }
            }
            .padding(18)
            .frame(minWidth: 270, idealWidth: 300, maxWidth: 380, maxHeight: .infinity, alignment: .top)
            .background(Theme.pane)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !c.results.isEmpty {
                        if c.results.filter({ $0.state == .done }).count > 1 {
                            Card(highlighted: c.verdict != nil) {
                                HStack(alignment: .top, spacing: 12) {
                                    Image(systemName: "sparkles").foregroundStyle(Theme.brand).font(.system(size: 16, weight: .semibold))
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(c.verdict ?? "Have your connected AI read every answer and tell you which variant held up.").font(.system(size: 13)).foregroundStyle(c.verdict == nil ? .secondary : .primary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                                        Button { c.judge() } label: {
                                            HStack(spacing: 6) { if c.isJudging { ProgressView().controlSize(.small) }; Text(c.isJudging ? "Judging…" : (c.verdict == nil ? "Judge with AI" : "Judge Again")) }
                                        }
                                        .buttonStyle(SoftButtonStyle(tint: Theme.indigo)).disabled(c.isJudging || c.isRunning || app.client() == nil)
                                    }
                                }
                            }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14, alignment: .top)], alignment: .leading, spacing: 14) {
                            ForEach(c.results) { r in CompareCard(result: r) }
                        }
                    }
                }
                .padding(20)
            }
            .emptyState(c.results.isEmpty, "Same prompt, side by side", symbol: "rectangle.split.2x1", "Choose the original and a few quantized steps to see exactly what each one loses — and how much faster it runs.")
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Compare")
        .navigationSubtitle("One prompt, several quantization levels")
    }
}

struct CompareCard: View {
    let result: CompareResult
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    FormatIcon(format: result.model.format, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(result.model.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Text("\(Fmt.bytes(result.model.sizeBytes))\(result.model.quant.isEmpty ? "" : " · \(result.model.quant)")").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    switch result.state {
                    case .running: ProgressView().controlSize(.small)
                    case .done: if let t = result.tps { Chip(text: String(format: "%.0f tok/s", t), symbol: "speedometer", tint: Theme.fit(.comfortable)) }
                    case .failed: Chip(text: "Failed", symbol: "xmark", tint: Theme.fit(.tooBig))
                    default: Chip(text: "Waiting")
                    }
                }
                Divider().opacity(0.5)
                if let e = result.error {
                    Text(e).font(.system(size: 12)).foregroundStyle(Theme.fit(.tooBig)).textSelection(.enabled)
                } else if result.text.isEmpty {
                    Text(result.state == .running ? (result.loadSeconds == nil ? "Loading…" : "Thinking…") : "—").font(.system(size: 12.5)).foregroundStyle(.tertiary)
                } else {
                    MarkdownText(text: result.text)
                }
                if let l = result.loadSeconds { Text(String(format: "Loaded in %.1fs", l)).font(.system(size: 10.5)).foregroundStyle(.tertiary) }
            }
        }
    }
}

// MARK: - Activity

struct ActivityView: View {
    @AppStorage("activity.tab") private var tab = "log"
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) { Text("Log").tag("log"); Text("Traces").tag("traces") }
                .pickerStyle(.segmented).labelsHidden().frame(width: 220).padding(.vertical, 8)
            if tab == "traces" { TracesView() } else { ActivityLogView() }
        }
    }
}

/// Every AI, local-model and tool call as a tree per run, with warnings worked out locally (no extra model calls).
struct TracesView: View {
    @State private var open: Set<Int> = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let roots = Array(Tracer.tree(Tracer.shared.snapshot()).prefix(40))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(roots) { root in
                        VStack(alignment: .leading, spacing: 4) {
                            // Warnings go above the tree, where they cannot be missed.
                            ForEach(Tracer.flags(root), id: \.self) { f in
                                Label(f.message, systemImage: f.severity == .high ? "exclamationmark.triangle.fill" : "exclamationmark.circle")
                                    .font(.system(size: 11.5)).foregroundStyle(f.severity == .high ? Theme.fit(.tooBig) : Theme.fit(.tight))
                            }
                            rows(root, depth: 0)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.fill))
                    }
                }
                .padding(18)
            }
            .emptyState(roots.isEmpty, "No traces yet", symbol: "point.3.connected.trianglepath.dotted", "Every AI request, local-model call and tool call made while the app runs appears here as a tree.")
        }
        .toolbar {
            ToolbarItemGroup {
                Button { save() } label: { Label("Export Traces", systemImage: "square.and.arrow.down") }.help("Save all spans as JSON")
                Button { Tracer.shared.clear() } label: { Label("Clear Traces", systemImage: "trash") }
            }
        }
    }

    private func rows(_ n: Tracer.Node, depth: Int) -> AnyView {
        let s = n.span
        return AnyView(VStack(alignment: .leading, spacing: 3) {
            Button { if open.contains(s.id) { open.remove(s.id) } else { open.insert(s.id) } } label: {
                HStack(spacing: 6) {
                    Image(systemName: s.kind == .run ? "flag.fill" : (s.kind == .tool ? "wrench.and.screwdriver" : "sparkles"))
                        .font(.system(size: 10)).foregroundStyle(s.error != nil ? Theme.fit(.tooBig) : Theme.accent).frame(width: 14)
                    Text(s.name).font(.system(size: 12, weight: depth == 0 ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 8)
                    if let e = s.error { Text(e).font(.system(size: 10.5)).foregroundStyle(Theme.fit(.tooBig)).lineLimit(1) }
                    Text(s.ms.map { $0 >= 1000 ? String(format: "%.1fs", Double($0) / 1000) : "\($0) ms" } ?? "running…").foregroundStyle(.secondary)
                    Text("\(s.inChars.formatted()) → \(s.outChars.formatted()) chars").foregroundStyle(.tertiary)
                }
                .font(.system(size: 11)).monospacedDigit().padding(.leading, CGFloat(depth) * 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open.contains(s.id) {
                VStack(alignment: .leading, spacing: 4) {
                    if !s.input.isEmpty { Text("IN  " + String(s.input.suffix(1200))).foregroundStyle(.secondary) }
                    if !s.output.isEmpty { Text("OUT " + String(s.output.prefix(1500))) }
                }
                .font(.system(size: 10.5, design: .monospaced)).textSelection(.enabled).padding(.leading, CGFloat(depth) * 16 + 20).padding(.vertical, 2)
            }
            ForEach(n.children) { rows($0, depth: depth + 1) }
        })
    }

    private func save() {
        let p = NSSavePanel(); p.nameFieldStringValue = "quantize-ai-traces.json"
        if p.runModal() == .OK, let u = p.url { try? Tracer.shared.export(to: u) }
    }
}

struct ActivityLogView: View {
    @Environment(AppModel.self) private var app
    @State private var search = ""
    @State private var kind: ConsoleLine.Kind?
    @AppStorage("activity.follow") private var follow = true

    private var lines: [ConsoleLine] {
        app.console.filter { (kind == nil || $0.kind == kind) && (search.isEmpty || $0.text.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        let lines = lines
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(lines) { line in
                        HStack(alignment: .top, spacing: 10) {
                            Text(Calendar.current.isDateInToday(line.time) ? line.time.formatted(.dateTime.hour().minute().second()) : line.time.formatted(.dateTime.month().day().hour().minute()))
                                .foregroundStyle(.tertiary).frame(width: 96, alignment: .leading)
                            Text(line.text).foregroundStyle(color(line.kind)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .id(line.id)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .readableSurface(lines.isEmpty ? 0 : 14)
                .padding(app.sceneOn ? 14 : 0)
            }
            .onAppear { if follow, let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
            .onChange(of: app.console.count) { if follow, let last = lines.last { proxy.scrollTo(last.id, anchor: .bottom) } }
        }
        .emptyState(app.console.isEmpty, "Nothing yet", symbol: "waveform.path.ecg", "Every command Quantize AI runs, and every note from your AI, is logged here.") {
            Button("Quantize a Model") { app.section = .quantize }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
            Button("Ask AI…") { app.agent.showBar = true }.buttonStyle(SoftButtonStyle())
        }
        .emptyState(!app.console.isEmpty && lines.isEmpty, "No matches", symbol: "magnifyingglass", "No logged line matches that search and filter.") {
            Button("Show Everything") { search = ""; kind = nil }.buttonStyle(SoftButtonStyle(tint: Theme.accent))
        }
        .navigationTitle("Activity")
        .navigationSubtitle(lines.count == app.console.count ? "\(lines.count) line\(lines.count == 1 ? "" : "s")" : "\(lines.count) of \(app.console.count) lines")
        .searchable(text: $search, prompt: "Search the log")
        .toolbar {
            ToolbarItemGroup {
                Picker("Show", selection: $kind) {
                    Text("Everything").tag(ConsoleLine.Kind?.none)
                    ForEach(ConsoleLine.Kind.allCases, id: \.self) { Text($0.title).tag(ConsoleLine.Kind?.some($0)) }
                }
                Toggle(isOn: $follow) { Label("Follow", systemImage: "arrow.down.to.line") }.help("Keep the newest line in view")
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text(lines), forType: .string); app.flash("Log copied") } label: { Label("Copy", systemImage: "doc.on.doc") }.help("Copy the lines shown").disabled(lines.isEmpty)
                Button { save(lines) } label: { Label("Save", systemImage: "square.and.arrow.down") }.help("Save the lines shown as a text file").disabled(lines.isEmpty)
                Button { app.clearConsole() } label: { Label("Clear", systemImage: "trash") }.help("Clear the log").disabled(app.console.isEmpty)
            }
        }
    }

    private func text(_ lines: [ConsoleLine]) -> String {
        lines.map { "\($0.time.formatted(.iso8601)) [\($0.kind.rawValue)] \($0.text)" }.joined(separator: "\n")
    }

    private func save(_ lines: [ConsoleLine]) {
        let p = NSSavePanel(); p.nameFieldStringValue = "quantize-ai-log.txt"
        if p.runModal() == .OK, let u = p.url { try? text(lines).write(to: u, atomically: true, encoding: .utf8) }
    }

    private func color(_ k: ConsoleLine.Kind) -> Color {
        switch k {
        case .info: return .primary.opacity(0.85)
        case .command: return Theme.blue
        case .ai: return Theme.violet
        case .error: return Theme.fit(.tooBig)
        }
    }
}
