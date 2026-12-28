import Foundation
import QuantizeCore

// Every method and settable property the SwiftUI views use.

extension AppSection: Codable {}
extension ChatStore.Thinking: Codable {}
extension LabStore.Metric: Codable {}

private struct Params {
    let d: [String: Any]
    func str(_ k: String) throws -> String { guard let v = d[k] as? String else { throw QAIError("Missing “\(k)”.") }; return v }
    func opt(_ k: String) -> String? { d[k] as? String }
    func int(_ k: String) throws -> Int { guard let v = (d[k] as? NSNumber)?.intValue else { throw QAIError("Missing “\(k)”.") }; return v }
    func bool(_ k: String) -> Bool? { d[k] as? Bool }
    func url(_ k: String = "url") throws -> URL { URL(fileURLWithPath: try str(k)) }
    func urls() -> [URL] { (d["urls"] as? [String] ?? []).map { URL(fileURLWithPath: $0) } }
    func uuid(_ k: String = "id") throws -> UUID { guard let u = UUID(uuidString: try str(k)) else { throw QAIError("Bad id.") }; return u }
}

/// One settable property: read it as JSON, write it from JSON.
private struct Property {
    let get: () throws -> Any
    let set: (Any) throws -> Void
}

private func property<S: AnyObject, T: Codable>(_ object: S, _ path: ReferenceWritableKeyPath<S, T>) -> Property {
    Property(
        get: { try JSONSerialization.jsonObject(with: JSONEncoder().encode(object[keyPath: path]), options: .fragmentsAllowed) },
        set: { object[keyPath: path] = try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: $0, options: .fragmentsAllowed)) })
}

private func fileProperty<S: AnyObject>(_ object: S, _ path: ReferenceWritableKeyPath<S, URL>) -> Property {
    Property(get: { object[keyPath: path].path }, set: {
        guard let p = $0 as? String, !p.isEmpty else { throw QAIError("Expected a path.") }
        object[keyPath: path] = URL(fileURLWithPath: p)
    })
}

/// `value` put at `keys` inside a JSON object or array.
private func replacing(_ root: Any, _ keys: ArraySlice<String>, _ value: Any) throws -> Any {
    guard let key = keys.first else { return value }
    if var d = root as? [String: Any] {
        d[key] = try replacing(d[key] ?? [String: Any](), keys.dropFirst(), value)
        return d
    }
    if var a = root as? [Any], let i = Int(key), a.indices.contains(i) {
        a[i] = try replacing(a[i], keys.dropFirst(), value)
        return a
    }
    throw QAIError("There is no “\(key)” there.")
}

extension Server {
    private func properties(_ store: String) -> [String: Property] {
        switch store {
        case "app":
            let a = app
            return [
                "section": property(a, \.section), "providers": property(a, \.providers), "activeProvider": property(a, \.activeProvider),
                "outputRoot": fileProperty(a, \.outputRoot), "customPython": property(a, \.customPython), "extraPaths": property(a, \.extraPaths),
                "profile": property(a, \.profile), "petEnabled": property(a, \.petEnabled), "hudEnabled": property(a, \.hudEnabled),
                "celebrations": property(a, \.celebrations), "agentMaxSteps": property(a, \.agentMaxSteps), "shareBrainNotes": property(a, \.shareBrainNotes),
                "theme": property(a, \.theme), "appearance": property(a, \.appearance), "backdrop": property(a, \.backdrop), "scene": property(a, \.scene),
                "sceneStrength": property(a, \.sceneStrength), "sceneBlur": property(a, \.sceneBlur), "sceneSaturation": property(a, \.sceneSaturation),
                "sceneSpeed": property(a, \.sceneSpeed), "sceneThemed": property(a, \.sceneThemed), "sceneParallax": property(a, \.sceneParallax),
                "sceneReacts": property(a, \.sceneReacts), "sceneCycle": property(a, \.sceneCycle), "sceneQuality": property(a, \.sceneQuality),
                "sceneFPS": property(a, \.sceneFPS), "sceneYields": property(a, \.sceneYields), "scenePauses": property(a, \.scenePauses),
                "textScale": property(a, \.textScale), "petName": property(a, \.petName), "petSize": property(a, \.petSize), "petHue": property(a, \.petHue),
                "petChatty": property(a, \.petChatty), "notifyWhenDone": property(a, \.notifyWhenDone), "aiTimeoutMinutes": property(a, \.aiTimeoutMinutes),
                "roles": property(a, \.roles), "teacherKinds": property(a, \.teacherKinds), "toast": property(a, \.toast),
            ]
        case "quantize":
            let q = app.quantize
            return [
                "targetFormat": property(q, \.targetFormat), "budgetGB": property(q, \.budgetGB), "context": property(q, \.context),
                "ladder": property(q, \.ladder), "goal": property(q, \.goal), "useImatrix": property(q, \.useImatrix),
                "aiCalibration": property(q, \.aiCalibration), "measureQuality": property(q, \.measureQuality), "runProbes": property(q, \.runProbes),
                "aiJudge": property(q, \.aiJudge), "stopOnCliff": property(q, \.stopOnCliff), "cliff": property(q, \.cliff),
                "threads": property(q, \.threads), "probes": property(q, \.probes),
                "calibrationFile": Property(get: { q.calibrationFile?.path ?? NSNull() as Any }, set: { q.calibrationFile = ($0 as? String).map { URL(fileURLWithPath: $0) } }),
            ]
        case "chat":
            let c = app.chat
            return [
                "input": property(c, \.input), "previewHTML": property(c, \.previewHTML), "systemPrompt": property(c, \.systemPrompt),
                "temperature": property(c, \.temperature), "topP": property(c, \.topP), "topK": property(c, \.topK), "minP": property(c, \.minP),
                "repeatPenalty": property(c, \.repeatPenalty), "maxTokens": property(c, \.maxTokens), "contextSize": property(c, \.contextSize),
                "kvCacheType": property(c, \.kvCacheType), "contextShift": property(c, \.contextShift), "extendContext": property(c, \.extendContext),
                "thinking": property(c, \.thinking), "autoContinue": property(c, \.autoContinue), "maxContinues": property(c, \.maxContinues),
                "useKnowledge": property(c, \.useKnowledge), "runCode": property(c, \.runCode), "bestOf": property(c, \.bestOf),
                "draftPath": property(c, \.draftPath), "cpuMoeLayers": property(c, \.cpuMoeLayers),
            ]
        case "compare": return ["prompt": property(app.compare, \.prompt), "selected": property(app.compare, \.selected)]
        case "activity":
            let a = app.activity
            return ["expanded": property(a, \.expanded), "dismissed": property(a, \.dismissed), "focus": property(a, \.focus)]
        case "lab":
            let l = app.lab
            return ["metric": property(l, \.metric), "outputName": property(l, \.outputName), "programGoal": property(l, \.programGoal),
                    "programRounds": property(l, \.programRounds), "question": property(l, \.question), "answers": property(l, \.answers), "labAI": property(l, \.labAI),
                    "searchMode": property(l, \.searchMode), "searchQuery": property(l, \.searchQuery), "searchKind": property(l, \.searchKind), "searchWithAI": property(l, \.searchWithAI)]
        case "train":
            let t = app.train
            return [
                "selectedDataset": property(t, \.selectedDataset), "config": property(t, \.config), "coachRounds": property(t, \.coachRounds),
                "method": property(t, \.method), "gym": property(t, \.gym), "campaignRounds": property(t, \.campaignRounds),
                "tracesPerRound": property(t, \.tracesPerRound), "hfDataset": property(t, \.hfDataset), "hfLimit": property(t, \.hfLimit),
                "newName": property(t, \.newName), "newGoal": property(t, \.newGoal), "trainCount": property(t, \.trainCount),
                "evalCount": property(t, \.evalCount), "notes": property(t, \.notes),
            ]
        case "agent": return ["goal": property(app.agent, \.goal), "showBar": property(app.agent, \.showBar)]
        case "discover": return ["query": property(app.discover, \.query), "format": property(app.discover, \.format)]
        case "nvidia": return ["config": property(app.nvidia, \.config), "host": property(app.nvidia, \.host), "prompt": property(app.nvidia, \.prompt)]
        case "toolServers": return ["servers": property(app.toolServers, \.servers)]
        default: return [:]
        }
    }

    private func set(_ path: String, _ value: Any) throws {
        let keys = path.split(separator: ".").map(String.init)
        guard keys.count >= 2, let p = properties(keys[0])[keys[1]] else { throw QAIError("“\(path)” cannot be set.") }
        if path == "chat.runCode", value as? Bool == true, let why = CodeCheck.unavailable { throw QAIError(why) }
        try p.set(keys.count == 2 ? value : try replacing(p.get(), keys.dropFirst(2), value))
        // What the Mac views do in onChange.
        switch keys[0] + "." + keys[1] {
        case "quantize.budgetGB", "quantize.context":
            if app.quantize.planProvider == nil, !app.quantize.hasResults { app.quantize.rebuildLadder() }
        case "quantize.targetFormat": app.quantize.resetRun(); app.quantize.rebuildLadder()
        case "discover.format": app.discover.selected = nil; app.discover.search()
        case "train.selectedDataset": app.train.refresh()
        case "nvidia.host": app.nvidia.ready = nil
        default: break
        }
    }

    private func libraryModel(_ p: Params) throws -> LibraryModel {
        if let id = p.opt("id") ?? p.opt("path"), let m = app.library.first(where: { $0.id == id }) { return m }
        throw QAIError("That model is not in the library.")
    }

    private func kind(_ p: Params) throws -> AIProviderKind {
        guard let k = AIProviderKind(rawValue: try p.str("kind")) else { throw QAIError("Unknown provider.") }
        return k
    }

    func dispatch(_ method: String, _ raw: [String: Any]) async throws -> Any? {
        let p = Params(d: raw)
        let a = app, q = app.quantize, c = app.chat, l = app.lab, t = app.train, n = app.nvidia, d = app.discover, s = app.toolServers
        switch method {
        case "ready": break
        case "set": try set(try p.str("path"), raw["value"] ?? NSNull())

        case "app.flash": a.flash(try p.str("message"))
        case "app.log": a.log(try p.str("text"))
        case "app.clearConsole": a.clearConsole()
        case "app.celebrate": a.celebrate()
        case "app.nextScene": a.nextScene((raw["step"] as? NSNumber)?.intValue ?? 1)
        case "app.checkSignIns": await a.checkSignIns()
        case "app.refreshEngines": await a.refreshEngines()
        case "app.installMLX": a.installMLX(torch: p.bool("torch") ?? false)
        case "app.refreshLibrary": a.refreshLibrary()
        case "app.setConfig":
            var config = a.config(try kind(p))
            if let v = p.opt("model") { config.model = v }
            if let v = p.opt("baseURL") { config.baseURL = v }
            if let v = p.opt("command") { config.command = v }
            a.setConfig(config)
        case "app.setKey":
            let account = try p.str("account")
            guard account == "huggingface" || AIProviderKind(rawValue: account) != nil else { throw QAIError("Unknown account.") }
            KeychainStore.set(try p.str("value"), for: account)
            hasKey = [:]
            a.keyRevision += 1
        case "app.listModels": return try await AIClient(config: a.config(try kind(p))).listModels()
        case "app.testProvider":
            let k = try kind(p), started = Date()
            do {
                guard let client = k == .local ? a.localClient() : AIClient(config: a.config(k)) else { throw QAIError("Load a model in Chat first.") }
                let reply = try await client.complete(system: AIPrompts.system, prompt: "Reply with JSON: {\"ok\": true, \"model\": \"<the model you are>\"}")
                a.providerHealth[k.rawValue] = true
                return ["ok": true, "text": "Answered in \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(reply.prefix(160))"] as [String: Any]
            } catch {
                a.providerHealth[k.rawValue] = false
                return ["ok": false, "text": error.localizedDescription] as [String: Any]
            }
        case "app.signIn": SignIn.open(try kind(p), app: a)
        case "app.addExtraPath": let path = try p.str("path"); if !a.extraPaths.contains(path) { a.extraPaths.append(path) }; a.refreshLibrary()
        case "app.removeExtraPath": let path = try p.str("path"); a.extraPaths.removeAll { $0 == path }; a.refreshLibrary()
        case "app.trashModel":
            let m = try libraryModel(p)
            if m.origin == .added { a.extraPaths.removeAll { $0 == m.url.path } } else { Platform.trash(m.url) }
            a.refreshLibrary()
        case "app.addToOllama":
            let tag = try await Exporter.addToOllama(model: try p.url(), name: try p.str("name"))
            a.flash("Added to Ollama as \(tag)")
            return tag
        case "app.linkIntoLMStudio":
            _ = try Exporter.linkIntoLMStudio(model: try p.url(), name: try p.str("name"))
            a.flash("Linked into LM Studio"); a.refreshLibrary()
        case "app.openURL":
            let url = try p.str("url")
            guard url.hasPrefix("https://") || url.hasPrefix("http://") else { throw QAIError("Only web links can be opened.") }
            Wire.event("openURL", ["url": url])
        case "app.reveal":
            let url = try p.url("path")
            try? FileManager.default.createDirectory(at: a.outputRoot, withIntermediateDirectories: true)
            Wire.event("reveal", ["path": url.path])
        case "app.deleteRun": a.brain.deleteRun(try p.str("id")); t.refresh()
        case "app.deleteDataset": a.brain.deleteDataset(try p.str("id")); t.selectedDataset = nil; t.refresh()
        case "app.removeTrace": a.brain.remove(traceID: try p.str("traceID"), from: t.selectedDataset ?? ""); t.refresh()
        case "app.knowledgeFiles": return a.knowledge.files().map(\.path)
        case "app.knowledgeAdd":
            for u in p.urls() {
                var dst = a.knowledge.root.appendingPathComponent(u.lastPathComponent)
                if u.pathExtension.lowercased() == "pdf", let text = PDFDocument(url: u)?.string {
                    dst = dst.deletingPathExtension().appendingPathExtension("txt")
                    try? text.write(to: dst, atomically: true, encoding: .utf8)
                } else if u.standardizedFileURL != dst.standardizedFileURL {
                    try? FileManager.default.removeItem(at: dst); try FileManager.default.copyItem(at: u, to: dst)
                }
            }
        case "app.knowledgeRemove":
            let path = try p.str("path")
            guard let file = a.knowledge.files().first(where: { $0.path == path }) else { throw QAIError("That is not a knowledge file.") }
            Platform.trash(file)
        case "app.knowledgeSearch": return a.knowledge.search(try p.str("query")).compactMap { json($0) }
        case "app.traces":
            func node(_ x: Tracer.Node) -> [String: Any] {
                var out: [String: Any] = ["children": x.children.map(node), "id": x.id, "flags": Tracer.flags(x).compactMap { json($0) }]
                out["span"] = json(x.span)
                return out
            }
            return Tracer.tree(Tracer.shared.snapshot()).prefix(40).map(node)
        case "app.clearTraces": Tracer.shared.clear()
        case "app.exportTraces": try Tracer.shared.export(to: try p.url())
        case "app.saveConsole":
            let ids = (raw["ids"] as? [String]).map(Set.init)
            let lines = a.console.filter { ids?.contains($0.id.uuidString) ?? true }
            try lines.map { "\($0.time.ISO8601Format())  \($0.text)" }.joined(separator: "\n").write(to: try p.url(), atomically: true, encoding: .utf8)

        case "quantize.attach": q.attach(try p.url())
        case "quantize.detach": q.detach()
        case "quantize.rebuildLadder": q.rebuildLadder()
        case "quantize.resetRun": q.resetRun()
        case "quantize.planWithAI": q.planWithAI()
        case "quantize.start": q.start()
        case "quantize.cancel": q.cancel()
        case "quantize.addProbe": q.probes.append(Probe(category: "Custom", prompt: "New question \(q.probes.count + 1)"))
        case "quantize.removeProbe": let i = try p.int("index"); if q.probes.indices.contains(i) { q.probes.remove(at: i) }
        case "quantize.restoreProbes": q.probes = Probe.defaults

        case "chat.load":
            if let m = try? libraryModel(p) { a.section = .chat; c.load(m) } else { c.load(path: try p.str(p.opt("path") == nil ? "id" : "path")) }
        case "chat.reload": c.reload()
        case "chat.unload": c.unload()
        case "chat.eject": c.unload(); c.model = nil; c.messages = []
        case "chat.clear": c.clear()
        case "chat.stop": c.stop()
        case "chat.send": c.send(p.opt("text"))
        case "chat.regenerate": c.regenerate(thinking: p.bool("thinking"))
        case "chat.continueReply": c.continueReply()
        case "chat.open", "chat.delete":
            let id = try p.uuid()
            guard let talk = c.history.first(where: { $0.id == id }) else { throw QAIError("That chat no longer exists.") }
            if method == "chat.open" { c.open(talk) } else { c.delete(talk) }
        case "chat.attach": c.attach(p.urls())
        case "chat.removeAttachment": let id = try p.uuid(); c.attachments.removeAll { $0.id == id }
        case "chat.loadHistory": c.loadHistory()
        case "chat.savePreview": try (c.previewHTML ?? "").write(to: try p.url(), atomically: true, encoding: .utf8)

        case "compare.toggle": app.compare.toggle(try libraryModel(p))
        case "compare.run": app.compare.run()
        case "compare.stop": app.compare.stop()
        case "compare.judge": app.compare.judge()

        case "lab.open": l.open(try p.url())
        case "lab.loadStats": l.loadStats()
        case "lab.select": l.select(p.opt("name"))
        case "lab.scanLayers": l.scanLayers()
        case "lab.addOp":
            l.ops.append(WeightOp(op: try p.str("op"), pattern: p.opt("pattern") ?? "", amount: (raw["amount"] as? NSNumber)?.doubleValue ?? 1,
                                  layers: (raw["layers"] as? [NSNumber] ?? []).map(\.intValue), key: p.opt("key") ?? "", value: p.opt("value") ?? ""))
        case "lab.removeOp": let id = try p.str("id"); l.ops.removeAll { "\($0.id)" == id }
        case "lab.clearOps": l.ops.removeAll()
        case "lab.apply": l.apply()
        case "lab.ask": l.ask(p.opt("text"))
        case "lab.stopAsking": l.stopAsking()
        case "lab.search": l.search()
        case "lab.stopSearch": l.stopSearch()
        case "lab.programWeights": l.programWeights(goal: p.opt("goal"))
        case "lab.cancel": l.cancel()
        case "lab.sparsify": l.sparsify(experts: try p.int("experts"), active: try p.int("active"), recover: try p.int("recover"))
        case "lab.projectedActive":
            guard let m = l.model else { return nil }
            return json(ArchLab.projectedActive(m, experts: try p.int("experts"), active: try p.int("active")))
        case "lab.mergeSpecialists":
            let parts = try (raw["parts"] as? [[String: Any]] ?? []).map { part in
                (model: try ModelInspector.inspect(try Params(d: part).url()), prompts: part["prompts"] as? [String] ?? [])
            }
            l.mergeSpecialists(parts)

        case "train.refresh": t.refresh()
        case "train.saveNotes": t.saveNotes()
        case "train.setStudent": t.setStudent(try p.url())
        case "train.buildDataset": t.buildDataset()
        case "train.extendDataset": t.extendDataset(by: try p.int("by"))
        case "train.addFiles": t.addFiles(p.urls())
        case "train.importCodingTasks":
            if let why = CodeCheck.unavailable { throw QAIError(why) }
            t.importCodingTasks(try p.str("id"), limit: try p.int("limit"))
        case "train.importHuggingFace": t.importHuggingFace()
        case "train.start": t.start()
        case "train.startGym": t.startGym()
        case "train.cancel": t.cancel()

        case "agent.run": app.agent.run(p.opt("text"))
        case "agent.stop": app.agent.stop()

        case "discover.search": d.search()
        case "discover.open":
            let id = try p.str("id")
            guard let m = d.results.first(where: { $0.id == id }) else { throw QAIError("That model is not in the results.") }
            d.open(m)
        case "discover.start":
            let repo = try p.str("repo"), wanted = Set(raw["files"] as? [String] ?? [])
            var files = d.selected?.id == repo ? d.files : []
            if files.isEmpty { files = try await HuggingFaceHub.files(repo) }
            let chosen = files.filter { wanted.contains($0.path) }
            guard !chosen.isEmpty else { throw QAIError("No matching files.") }
            d.start(repo, chosen)
        case "discover.cancel": d.cancel(try p.uuid())
        case "discover.cancelAll": d.cancelAll()
        case "discover.removeJob": let id = try p.uuid(); d.jobs.removeAll { $0.id == id }

        case "nvidia.export": n.export()
        case "nvidia.rehearse": n.rehearse()
        case "nvidia.check": n.check()
        case "nvidia.train": n.train(reconnect: p.bool("reconnect") ?? false)
        case "nvidia.fetch": n.fetch()
        case "nvidia.serve":
            let engine = try p.str("engine")
            guard ["vllm", "trtllm"].contains(engine) else { throw QAIError("Unknown engine.") }   // it becomes a remote command
            n.serve(engine)
        case "nvidia.stopRemote": n.stopRemote()
        case "nvidia.disconnect": n.disconnect()
        case "nvidia.send": n.send()
        case "nvidia.cancel": n.cancel()

        case "toolServers.add":
            let line = try p.str("command").trimmingCharacters(in: .whitespaces)
            let parts = line.lowercased().hasPrefix("http") ? [line] : MCPServerConfig.split(line).map { ($0 as NSString).expandingTildeInPath }
            guard let exe = parts.first else { throw QAIError("Enter a command or URL.") }
            let name = p.opt("name").flatMap { $0.isEmpty ? nil : $0 } ?? (exe as NSString).lastPathComponent
            let config = MCPServerConfig(name: String(name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }), command: exe, args: Array(parts.dropFirst()))
            s.servers.append(config)
            Task { await s.test(config); self.changed() }
        case "toolServers.remove", "toolServers.test", "toolServers.setEnv":
            let id = try p.uuid()
            guard let config = s.servers.first(where: { $0.id == id }) else { throw QAIError("That server no longer exists.") }
            if method == "toolServers.remove" { s.remove(config) }
            else if method == "toolServers.test" { await s.test(config) }
            else { s.setEnv(id, raw["env"] as? [String: String] ?? [:]) }
            envKeys = [:]
        case "toolServers.importJSON":
            let count = s.importJSON(try Data(contentsOf: try p.url()))
            a.flash(count == 0 ? "No new local servers in that file" : "Imported \(count). Turn on the ones you want.")
            envKeys = [:]
            return count
        case "toolServers.stopAll": s.stopAll()

        default: throw QAIError("Unknown method “\(method)”.")
        }
        return nil
    }

    /// The loaded model's details for the memory estimate, read once per model.
    func chatSource(_ url: URL) -> SourceModel? {
        if inspected?.url != url { inspected = (url, try? ModelInspector.inspect(url)) }
        return inspected?.model
    }
}
