#if QAI_SERVER
import Foundation
import Observation
#else
import SwiftUI
#endif
import QuantizeCore

// MARK: - MCP servers

@MainActor @Observable
final class ToolServerStore {
    @ObservationIgnored unowned let app: AppModel
    var servers: [MCPServerConfig] { didSet { if let d = try? JSONEncoder().encode(servers) { UserDefaults.standard.set(d, forKey: "mcpServers") } } }
    var status: [UUID: (ok: Bool, text: String, tools: [MCPTool])] = [:]
    var testing: Set<UUID> = []
    @ObservationIgnored private var clients: [UUID: MCPClient] = [:]

    init(app: AppModel) {
        self.app = app
        servers = UserDefaults.standard.data(forKey: "mcpServers").flatMap { try? JSONDecoder().decode([MCPServerConfig].self, from: $0) } ?? []
    }

    /// Environment variables often hold keys, so they live in the Keychain, not in preferences.
    func env(_ id: UUID) -> [String: String] { KeychainStore.get("mcp.\(id.uuidString)").flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:] }
    func setEnv(_ id: UUID, _ e: [String: String]) { KeychainStore.set(e.isEmpty ? "" : String(decoding: (try? JSONEncoder().encode(e)) ?? Data(), as: UTF8.self), for: "mcp.\(id.uuidString)") }

    func connect(_ c: MCPServerConfig) async throws -> MCPClient {
        if let live = clients[c.id], live.config == c { return live }
        clients[c.id]?.stop()
        let client = MCPClient(c)
        try await client.start(env: env(c.id))
        clients[c.id] = client
        return client
    }

    func test(_ c: MCPServerConfig) async {
        testing.insert(c.id); defer { testing.remove(c.id) }
        clients[c.id]?.stop(); clients[c.id] = nil
        do {
            let client = try await connect(c), t = try await client.tools()
            status[c.id] = (true, "\(client.serverName) · \(t.count) tool\(t.count == 1 ? "" : "s")", t)
        } catch { status[c.id] = (false, error.localizedDescription, []) }
    }

    func remove(_ c: MCPServerConfig) { clients[c.id]?.stop(); clients[c.id] = nil; setEnv(c.id, [:]); servers.removeAll { $0.id == c.id } }
    func stopAll() { clients.values.forEach { $0.stop() }; clients = [:] }

    /// Every enabled server's tools, ready for the agent. A server that fails to start is reported and skipped.
    func agentTools(report: (String) -> Void) async -> [AgentTool] {
        var out: [AgentTool] = []
        for c in servers where c.enabled {
            do {
                let client = try await connect(c)
                for t in try await client.tools() {
                    out.append(AgentTool(name: "\(c.name).\(t.name)", summary: t.summary, args: t.schema) { [weak self] a in
                        let box = UncheckedArgs(a)
                        if c.askFirst {
                            let pretty = (try? JSONSerialization.data(withJSONObject: a, options: [.prettyPrinted, .sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
                            let ok = await MainActor.run { self?.app.confirm("Let the AI use \(c.name) → \(t.name)?", String(pretty.prefix(1200)), "Allow") ?? false }
                            if !ok { throw QAIError("The user declined this tool call.") }
                        }
                        return try await client.run(t.name, box.value)
                    })
                }
            } catch { report("Tool server \(c.name): \(error.localizedDescription)") }
        }
        return Array(out.prefix(48))      // more than this and small models stop choosing well
    }

    @discardableResult func importJSON(_ data: Data) -> Int {
        var n = 0
        for (c, e) in MCPServerConfig.parse(json: data) where !servers.contains(where: { $0.name == c.name }) {
            var c = c; c.enabled = false        // imported servers stay off until the person turns them on
            servers.append(c); setEnv(c.id, e); n += 1
        }
        return n
    }
}

#if !QAI_SERVER
struct ToolServerSettings: View {
    @Environment(AppModel.self) private var app
    @State private var name = ""
    @State private var command = ""
    @State private var open: UUID?

    var body: some View {
        @Bindable var store = app.toolServers
        Form {
            Section {
                Text("Give your AI tools from outside this app: files, GitHub, databases, web search, anything that speaks the Model Context Protocol. The agent (⌘K) can call them next to Quantize AI’s own tools.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if !store.servers.isEmpty {
                Section("Servers") {
                    ForEach($store.servers) { $s in row($s, store) }
                }
            }
            Section("Add a server") {
                TextField("Name", text: $name, prompt: Text("files"))
                TextField("Command or URL", text: $command, prompt: Text("npx -y @modelcontextprotocol/server-filesystem ~/Documents   or   https://…/mcp")).font(.system(size: 12, design: .monospaced))
                HStack {
                    Button("Add") {
                        let trimmed = command.trimmingCharacters(in: .whitespaces)
                        let parts = trimmed.lowercased().hasPrefix("http") ? [trimmed] : MCPServerConfig.split(command).map { ($0 as NSString).expandingTildeInPath }
                        guard let exe = parts.first else { return }
                        let c = MCPServerConfig(name: clean(name.isEmpty ? (exe as NSString).lastPathComponent : name), command: exe, args: Array(parts.dropFirst()))
                        store.servers.append(c); name = ""; command = ""
                        Task { await store.test(c) }
                    }
                    .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Import from a JSON File…") {
                        let p = NSOpenPanel(); p.allowedContentTypes = [.json]; p.message = "Choose a file with an “mcpServers” section, such as Claude Desktop’s configuration."
                        if p.runModal() == .OK, let u = p.url, let d = try? Data(contentsOf: u) { let n = store.importJSON(d); app.flash(n == 0 ? "No new local servers in that file" : "Imported \(n). Turn on the ones you want.") }
                    }
                }
                Text("A server is a program that runs on this Mac with your permissions. Add only ones you trust. Its environment variables are kept in your Keychain.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func clean(_ s: String) -> String { String(s.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }) }

    @ViewBuilder private func row(_ s: Binding<MCPServerConfig>, _ store: ToolServerStore) -> some View {
        let c = s.wrappedValue, st = store.status[c.id]
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "wrench.and.screwdriver.fill").foregroundStyle(Theme.brand).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(c.name).font(.system(size: 13, weight: .medium))
                    Text(([c.command] + c.args).joined(separator: " ")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if store.testing.contains(c.id) { ProgressView().controlSize(.small) }
                Button("Test") { Task { await store.test(c) } }.disabled(store.testing.contains(c.id))
                Toggle("", isOn: s.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small).accessibilityLabel("Use \(c.name)")
                Button { store.remove(c) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(.secondary).help("Remove")
            }
            Toggle("Ask me before each call", isOn: s.askFirst).font(.system(size: 11.5)).controlSize(.small)
            if let st {
                Label(st.text, systemImage: st.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: 11.5)).foregroundStyle(st.ok ? Theme.fit(.comfortable) : Theme.fit(.tooBig)).textSelection(.enabled)
                if !st.tools.isEmpty {
                    DisclosureGroup("Tools", isExpanded: Binding(get: { open == c.id }, set: { open = $0 ? c.id : nil })) {
                        ForEach(st.tools) { t in VStack(alignment: .leading, spacing: 1) { Text(t.name).font(.system(size: 11.5, weight: .medium, design: .monospaced)); Text(t.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2) }.frame(maxWidth: .infinity, alignment: .leading) }
                    }.font(.system(size: 11.5))
                }
            }
        }
    }
}

// MARK: - Sign in

enum SignIn {
    /// Opens Terminal on the CLI's own sign-in. The person signs in there; the app never sees the password.
    @MainActor static func open(_ kind: AIProviderKind, app: AppModel) {
        guard let cli = kind.cliName, let exe = ToolLocator.find(cli) else { app.flash("\(kind.title) is not installed"); return }
        let args = kind == .claudeCode ? "auth login" : (kind == .codex ? "login" : "")
        let script = "#!/bin/zsh\nclear\necho 'Signing in to \(kind.title). Close this window when it says you are done.'\n'\(exe.path.replacingOccurrences(of: "'", with: "'\\''"))' \(args)\n"
        let url = Engines.appSupport.appendingPathComponent("sign-in-\(cli).command")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch { app.flash("Could not open Terminal") }
    }
}
#endif
