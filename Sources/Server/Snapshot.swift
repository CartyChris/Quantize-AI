import Foundation
import QuantizeCore

/// Turns a store's Swift values into JSON ones: structs by their property names, enums by raw value,
/// URLs as paths, dates as ISO 8601. Nil is left out.
func json(_ v: Any) -> Any? {
    switch v {
    case let x as String: return x
    case let x as Bool: return x
    case let x as Int: return x
    case let x as Int64: return x
    case let x as Double: return x.isFinite ? x : nil
    case let x as Float: return x.isFinite ? Double(x) : nil
    case let x as Date: return x.ISO8601Format()
    case let x as URL: return x.isFileURL ? x.path : x.absoluteString
    case let x as UUID: return x.uuidString
    default: break
    }
    let m = Mirror(reflecting: v)
    if m.displayStyle == .optional { return m.children.first.flatMap { json($0.value) } }
    if let r = v as? any RawRepresentable { return json(r.rawValue) }
    switch m.displayStyle {
    case .collection, .set:
        return m.children.map { json($0.value) ?? NSNull() }
    case .dictionary:
        var d: [String: Any] = [:]
        for c in m.children {
            let pair = Array(Mirror(reflecting: c.value).children)
            if pair.count == 2, let k = json(pair[0].value) { d["\(k)"] = json(pair[1].value) }
        }
        return d
    case .enum where m.children.isEmpty:
        return "\(v)"
    default:
        if v is any FixedWidthInteger { return Int("\(v)") }
        var d: [String: Any] = [:]
        for c in m.children { if let k = c.label { d[k] = json(c.value) } }
        if let i = v as? any Identifiable, d["id"] == nil { d["id"] = json(i.id as Any) }
        return d
    }
}

/// `value` as a JSON object, with computed properties the views read added.
private func object(_ value: Any, _ extra: [String: Any?] = [:]) -> [String: Any] {
    var d = json(value) as? [String: Any] ?? [:]
    for (k, v) in extra { d[k] = v.flatMap(json) }
    return d
}

private func dict(_ pairs: [String: Any?]) -> [String: Any] {
    pairs.compactMapValues { $0.flatMap(json) }
}

private func source(_ m: SourceModel?, tensors: Bool = false) -> [String: Any]? {
    guard let m else { return nil }
    var d = object(m, ["formatTitle": m.format.title, "precisionLabel": m.precisionLabel, "isQuantized": m.isQuantized,
                       "bitsPerWeight": m.bitsPerWeight, "layerCount": m.layerCount, "kvBytesPerToken": m.kvBytesPerToken])
    d["tensors"] = tensors ? m.tensors.map { object($0, ["layer": $0.layer, "role": $0.role]) } : nil
    return d
}

private func model(_ m: LibraryModel?) -> [String: Any]? { m.map { object($0, ["formatTitle": $0.format.title]) } }
private func profile(_ p: MachineProfile) -> [String: Any] {
    object(p, ["effectiveChip": p.effectiveChip, "effectiveRAM": p.effectiveRAM, "modelBudgetGB": p.modelBudgetGB, "promptText": p.promptText])
}
private func summary(_ e: EvalSummary?) -> [String: Any]? { e.map { object($0, ["executed": $0.executed, "working": $0.working, "testShare": $0.testShare]) } }

extension Server {
    static let keys = ["app", "quantize", "chat", "compare", "activity", "lab", "train", "agent", "discover", "nvidia", "toolServers"]

    func snapshot(_ key: String) -> [String: Any] {
        switch key {
        case "app": return appState()
        case "quantize": return quantizeState()
        case "chat": return chatState()
        case "compare": return compareState()
        case "activity": return activityState()
        case "lab": return labState()
        case "train": return trainState()
        case "agent": return dict(["goal": app.agent.goal, "running": app.agent.running, "lastAnswer": app.agent.lastAnswer, "showBar": app.agent.showBar])
        case "discover": return discoverState()
        case "nvidia": return nvidiaState()
        default: return toolState()
        }
    }

    private func keyed(_ account: String) -> Bool {
        if let k = hasKey[account] { return k }
        let k = !(KeychainStore.get(account) ?? "").isEmpty
        hasKey[account] = k
        return k
    }

    private func appState() -> [String: Any] {
        let a = app, status = a.aiStatus, kind = a.activeKind
        _ = a.keyRevision
        var d = dict([
            "section": a.section, "activeProvider": a.activeProvider, "outputRoot": a.outputRoot, "customPython": a.customPython,
            "providerHealth": a.providerHealth, "enginesChecked": a.enginesChecked, "mlxInstalling": a.mlxInstalling,
            "mlxLog": Array(a.mlxLog.suffix(50)), "mlxError": a.mlxError, "libraryLoading": a.libraryLoading, "extraPaths": a.extraPaths,
            "console": Array(a.console.suffix(500)), "toast": a.toast, "petEnabled": a.petEnabled, "hudEnabled": a.hudEnabled,
            "celebrations": a.celebrations, "agentMaxSteps": a.agentMaxSteps, "shareBrainNotes": a.shareBrainNotes, "confettiTick": a.confettiTick,
            "theme": a.theme, "themes": Theme.presets.map(\.name), "appearance": a.appearance, "backdrop": a.backdrop, "scene": a.scene,
            "sceneStrength": a.sceneStrength, "sceneBlur": a.sceneBlur, "sceneSaturation": a.sceneSaturation, "sceneSpeed": a.sceneSpeed,
            "sceneThemed": a.sceneThemed, "sceneParallax": a.sceneParallax, "sceneReacts": a.sceneReacts, "sceneCycle": a.sceneCycle,
            "sceneQuality": a.sceneQuality, "sceneFPS": a.sceneFPS, "sceneYields": a.sceneYields, "scenePauses": a.scenePauses,
            "scenePulse": a.scenePulse, "sceneKind": a.sceneKind, "sceneOn": a.sceneOn, "isWorking": a.isWorking, "textScale": a.textScale,
            "petName": a.petName, "petSize": a.petSize, "petHue": a.petHue, "petChatty": a.petChatty, "notifyWhenDone": a.notifyWhenDone,
            "aiTimeoutMinutes": a.aiTimeoutMinutes, "roles": a.roles, "teacherKinds": a.teacherKinds, "activeKind": kind,
            "activeKindTitle": kind?.title, "activeKindSymbol": kind?.symbol, "freeBytes": Disk.freeBytes(at: a.outputRoot),
            "agentTools": agentTools, "codeCheckUnavailable": CodeCheck.unavailable, "hasHFToken": keyed("huggingface"),
            "brainRoot": a.brain.root, "knowledgeRoot": a.knowledge.root,
        ])
        d["aiStatus"] = dict(["ok": status.ok, "text": status.text, "detail": status.detail])
        d["hardware"] = object(a.hardware, ["ramGB": a.hardware.ramGB, "summary": a.hardware.summary])
        d["providers"] = a.providers.map { c -> [String: Any] in
            let k = c.kind, avail = AIClient(config: c).availability()
            return object(c, ["title": k.title, "subtitle": k.subtitle, "symbol": k.symbol, "usesBaseURL": k.usesBaseURL, "cliName": k.cliName,
                              "ok": avail.ok, "detail": avail.detail, "hasKey": k.usesBaseURL && keyed(c.id)])
        }
        d["roleList"] = AppModel.Role.allCases.map { ["id": $0.rawValue, "title": $0.title] }
        d["llama"] = a.llama.map { object($0, ["canConvert": Engines.convertScript != nil]) }
        d["mlx"] = a.mlx.flatMap(json)
        d["library"] = a.library.compactMap { model($0) }
        d["profile"] = profile(a.profile)
        d["scenes"] = SceneKind.allCases.map { ["id": $0.rawValue, "title": $0.title, "blurb": $0.blurb] }
        d["sections"] = AppSection.allCases.map { ["id": $0.rawValue, "title": $0.title, "symbol": $0.symbol] }
        return d
    }

    private func quantizeState() -> [String: Any] {
        let q = app.quantize
        var d = dict([
            "isInspecting": q.isInspecting, "loadError": q.loadError, "targetFormat": q.targetFormat, "budgetGB": q.budgetGB,
            "budgetChoices": q.budgetChoices, "context": q.context, "goal": q.goal, "planSummary": q.planSummary,
            "planRecommended": q.planRecommended, "planProvider": q.planProvider, "isPlanning": q.isPlanning, "planError": q.planError,
            "useImatrix": q.useImatrix, "aiCalibration": q.aiCalibration, "measureQuality": q.measureQuality, "runProbes": q.runProbes,
            "aiJudge": q.aiJudge, "stopOnCliff": q.stopOnCliff, "cliff": q.cliff, "calibrationFile": q.calibrationFile, "threads": q.threads,
            "probes": q.probes, "isRunning": q.isRunning, "phase": q.phase, "prepTitle": q.prepTitle, "prepFraction": q.prepFraction,
            "rows": q.rows, "reference": q.reference, "referenceLabel": q.referenceLabel, "aiFeed": q.aiFeed, "report": q.report,
            "runError": q.runError, "startedAt": q.startedAt, "finishedAt": q.finishedAt, "enabledCount": q.enabledCount,
            "hasResults": q.hasResults, "recommendedLabel": q.recommendedLabel,
        ])
        d["source"] = source(q.source)
        d["ladder"] = q.ladder.map { s in
            object(s, ["estimate": q.estimate(s).map { object($0, ["total": $0.total]) }, "fit": q.fit(s),
                       "estimatedBytes": q.source.map { s.estimatedBytes(for: $0) }, "hasCustomizations": s.hasCustomizations])
        }
        return d
    }

    private func chatState() -> [String: Any] {
        let c = app.chat
        var status = "idle", failure: String?
        switch c.status {
        case .idle: break
        case .loading: status = "loading"
        case .ready: status = "ready"
        case .failed(let why): status = "failed"; failure = why
        }
        var d = dict([
            "status": status, "statusError": failure, "input": c.input, "isGenerating": c.isGenerating, "loadSeconds": c.loadSeconds,
            "conversationID": c.conversationID, "previewHTML": c.previewHTML, "trainedContext": c.trainedContext,
            "systemPrompt": c.systemPrompt, "temperature": c.temperature, "topP": c.topP, "topK": c.topK, "minP": c.minP,
            "repeatPenalty": c.repeatPenalty, "maxTokens": c.maxTokens, "contextSize": c.contextSize, "kvCacheType": c.kvCacheType,
            "contextShift": c.contextShift, "extendContext": c.extendContext, "thinking": c.thinking, "autoContinue": c.autoContinue,
            "maxContinues": c.maxContinues, "useKnowledge": c.useKnowledge, "runCode": c.runCode, "bestOf": c.bestOf,
            "draftPath": c.draftPath, "cpuMoeLayers": c.cpuMoeLayers, "apiBase": c.apiBase,
        ])
        d["model"] = model(c.model)
        d["memoryNeed"] = c.model.flatMap { chatSource($0.url) }.flatMap { c.memoryNeed(for: $0) }
        d["messages"] = c.messages.map { m in object(m, ["html": m.streaming ? nil : ChatStore.html(in: m.content), "sent": nil]) }
        d["attachments"] = c.attachments.map { ["id": $0.id.uuidString, "name": $0.name, "chars": $0.text.count] as [String: Any] }
        d["history"] = c.history.map { dict(["id": $0.id, "title": $0.title, "updated": $0.updated, "modelName": $0.modelName]) }
        return d
    }

    private func compareState() -> [String: Any] {
        let c = app.compare
        var d = dict(["selected": c.selected, "prompt": c.prompt, "isRunning": c.isRunning, "verdict": c.verdict, "isJudging": c.isJudging])
        d["results"] = c.results.map { r in object(r, ["model": model(r.model)]) }
        return d
    }

    private func activityState() -> [String: Any] {
        let a = app.activity
        var d = dict(["expanded": a.expanded, "dismissed": a.dismissed, "focus": a.focus, "currentID": a.current?.id, "isBusy": a.isBusy])
        d["jobs"] = a.jobs.map { j in object(j, ["running": j.running, "steps": Array(j.steps.suffix(60))]) }
        return d
    }

    private func labState() -> [String: Any] {
        let l = app.lab
        var d = dict([
            "error": l.error, "stats": l.stats, "statsLoading": l.statsLoading, "metric": l.metric, "metrics": LabStore.Metric.allCases,
            "selected": l.selected, "grid": l.grid, "gridFor": l.gridFor, "gridLoading": l.gridLoading, "importance": l.importance,
            "scanning": l.scanning, "leastImportant": l.leastImportant(4), "outputName": l.outputName, "busy": l.busy, "progress": l.progress,
            "note": l.note, "lastOutput": l.lastOutput, "sparse": l.sparse, "programGoal": l.programGoal, "programRounds": l.programRounds,
            "programLog": l.programLog, "program": l.program, "question": l.question, "asking": l.asking, "askNote": l.askNote,
            "answers": l.answers, "labAI": l.labAI, "aiTitle": l.ai?.config.kind.title,
            "searchMode": l.searchMode, "searchQuery": l.searchQuery, "searchKind": l.searchKind, "searchWithAI": l.searchWithAI,
            "searchKinds": SearchKind.allCases.map { ["id": $0.rawValue, "title": $0.title] }, "searchPrivacy": WeightSearch.privacy,
            "searching": l.searching, "searchNote": l.searchNote, "searchError": l.searchError, "searchResult": l.searchResult, "searchAnswer": l.searchAnswer,
        ])
        d["model"] = source(l.model, tensors: true)
        d["sparsifySupported"] = l.model.map { $0.format != .gguf && ArchLab.supported.contains($0.architecture) }
        d["ops"] = l.ops.map { object($0, ["summary": $0.summary]) }
        return d
    }

    private func trainState() -> [String: Any] {
        let t = app.train
        var d = dict([
            "datasets": t.datasets, "selectedDataset": t.selectedDataset, "dataset": t.dataset, "traces": Array(t.traces.prefix(500)),
            "config": t.config, "coachRounds": t.coachRounds, "method": t.method, "gym": t.gym, "gymRounds": t.gymRounds,
            "campaignRounds": t.campaignRounds, "tracesPerRound": t.tracesPerRound, "hfDataset": t.hfDataset, "hfLimit": t.hfLimit,
            "newName": t.newName, "newGoal": t.newGoal, "trainCount": t.trainCount, "evalCount": t.evalCount, "busy": t.busy,
            "stage": t.stage, "progress": t.progress, "note": t.note, "liveLoss": t.liveLoss, "liveVal": t.liveVal, "peakGB": t.peakGB,
            "error": t.error, "notes": t.notes, "gymPlan": t.gymPlan, "gymTaskCount": CodeGym.tasks(app.brain, "code-gym").count,
        ])
        d["student"] = source(t.student)
        d["gymBank"] = gymBank(t)
        d["before"] = summary(t.before)
        d["after"] = summary(t.after)
        d["runs"] = t.runs.map { r in object(r, ["gain": r.gain, "baseline": summary(r.baseline), "after": summary(r.after)]) }
        return d
    }

    /// What TrainView's Practice card counts, plus the teacher's held-out exam questions (without tests or references).
    private func gymBank(_ t: TrainStore) -> [String: Any] {
        let brain = app.brain, id = "code-gym"
        let bank = CodeGym.tasks(brain, id), exam = CodeGym.teacherExam(brain, id)
        let traces = t.traces.isEmpty || t.selectedDataset != id ? brain.traces(id) : t.traces
        let verified = traces.filter { $0.source.hasSuffix(":verified") }
        var d = dict(["exercises": bank.count, "solvedAlone": bank.filter { $0.selfSolved == true }.count, "verified": verified.count,
                      "own": verified.filter { $0.source.hasPrefix("self") }.count, "exam": CodeExam.builtIn().count + exam.count])
        d["teacherExam"] = exam.map { dict(["id": $0.id, "tier": $0.tier, "skill": $0.skill, "entry": $0.entry, "prompt": $0.prompt]) }
        return d
    }

    private func discoverState() -> [String: Any] {
        let s = app.discover
        var d = dict(["query": s.query, "format": s.format, "loading": s.loading, "error": s.error, "filesLoading": s.filesLoading, "jobs": s.jobs,
                      "weightFiles": HuggingFaceHub.weightFiles(s.files).map(\.path)])
        let hub = { (m: HubModel) in object(m, ["author": m.author, "name": m.name]) }
        d["results"] = s.results.map(hub)
        d["selected"] = s.selected.map(hub)
        d["files"] = s.files.map { object($0) }
        return d
    }

    private func nvidiaState() -> [String: Any] {
        let n = app.nvidia
        var d = dict([
            "config": n.config, "host": n.host, "kit": n.kit, "busy": n.busy, "stage": n.stage, "progress": n.progress, "lines": n.lines,
            "message": n.message, "error": n.error, "ready": n.ready, "serving": n.serving, "connected": n.connected, "prompt": n.prompt,
            "reply": n.reply, "port": n.port, "address": n.address, "baseProblem": n.baseProblem,
        ])
        d["trained"] = n.trained.map { ["before": $0.before, "after": $0.after] }
        return d
    }

    private func toolState() -> [String: Any] {
        let t = app.toolServers
        var status: [String: Any] = [:], env: [String: Any] = [:]
        for (id, s) in t.status { status[id.uuidString] = dict(["ok": s.ok, "text": s.text, "tools": s.tools]) }
        for c in t.servers {
            if envKeys[c.id] == nil { envKeys[c.id] = t.env(c.id).keys.sorted() }   // names only: values are secrets
            env[c.id.uuidString] = envKeys[c.id]
        }
        var d = dict(["servers": t.servers, "testing": Array(t.testing)])
        d["status"] = status
        d["envKeys"] = env
        return d
    }
}
