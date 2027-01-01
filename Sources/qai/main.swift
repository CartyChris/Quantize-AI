import Foundation
import QuantizeCore

// Headless test harness for the Quantize AI engine.
// usage:
//   qai inspect <path>
//   qai plan <path> [--budget 24] [--ai claudeCode|codex|...]
//   qai run <path> --out <dir> [--steps Q8_0,Q4_K_M] [--budget 24] [--format gguf|mlx] [--ai kind] [--no-probes] [--no-quality] [--no-imatrix] [--fresh] [--chunks 6]
//   qai ai <kind> [model]
//   qai chat <modelpath> <prompt>
//   qai library <outputRoot>

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func has(_ name: String) -> Bool { args.contains(name) }
func die(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }

func client(_ kind: String?, model: String? = nil) -> AIClient? {
    guard let kind, let k = AIProviderKind(rawValue: kind) else { return nil }
    return AIClient(config: AIProviderConfig(kind: k, model: model, baseURL: flag("--base")), apiKey: flag("--base") == nil ? nil : "local")
}

guard let cmd = args.first else { die("usage: qai inspect|plan|run|ai|chat|library|search …") }

let sem = DispatchSemaphore(value: 0)
KeepAwake.shared.begin("qai \(cmd)")   // released when the process ends
Task {
    do {
        switch cmd {
        case "inspect":
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            print(m.plannerCard)
            print("kv_bytes_per_token: \(m.kvBytesPerToken)  chat_template: \(m.hasChatTemplate)  details: \(m.details.count) rows")
            print("clean_base_name: \(Pipeline.cleanBaseName(m))")
            if let p = m.problem { print("problem: \(p)") }
        case "plan":
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let budget = Double(flag("--budget") ?? "") ?? Hardware.current.ramGB
            var ladder = Planner.defaultLadder(for: m, budgetGB: budget, context: 8192)
            if let ai = client(flag("--ai"), model: flag("--model")) {
                let reply = try await ai.complete(system: AIPrompts.system, prompt: AIPrompts.plan(model: m, hardware: .current, budgetGB: budget, context: 8192, goal: flag("--goal") ?? "", current: ladder))
                print("--- raw AI reply ---\n\(reply)\n---")
                let plan = try JSONExtract.decode(AIPlan.self, from: reply)
                ladder = AIPlanner.ladder(from: plan, model: m, fallback: ladder)
                print("summary: \(plan.summary ?? "-")\nrecommended: \(plan.recommended ?? "-") imatrix: \(String(describing: plan.useImatrix))")
            }
            for s in ladder {
                let est = s.estimatedBytes(for: m)
                let fit = MemoryEstimate.estimate(weightBytes: est, model: m, context: 8192).fit(budgetGB: budget)
                let custom = s.hasCustomizations ? " emb=\(s.tokenEmbeddingType ?? "-") out=\(s.outputTensorType ?? "-") ov=\(s.overrides.map { "\($0.pattern)=\($0.type)" })" : ""
                print("\(s.enabled ? "✓" : "·") \(s.label.padding(toLength: 10, withPad: " ", startingAt: 0)) \(String(format: "%.2f", s.bpw)) bpw  ~\(Fmt.bytes(est))  \(fit.title)\(custom)")
            }
        case "run":
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            guard let out = flag("--out") else { die("--out required") }
            let budget = Double(flag("--budget") ?? "") ?? Hardware.current.ramGB
            var opts = RunOptions(outputRoot: URL(fileURLWithPath: out), budgetGB: budget)
            opts.targetFormat = flag("--format").flatMap(ModelFormat.init(rawValue:)) ?? (m.format == .gguf ? .gguf : .mlx)
            opts.runProbes = !has("--no-probes")
            opts.measureQuality = !has("--no-quality")
            opts.useImatrix = !has("--no-imatrix")
            opts.aiCalibration = has("--ai-calibration")
            opts.reuse = !has("--fresh")   // by default, steps an earlier run finished are kept
            if let n = flag("--chunks").flatMap(Int.init) { opts.evalChunks = max(1, n) }
            var ladder = Planner.defaultLadder(for: m, target: opts.targetFormat, budgetGB: budget, context: 8192)
            if let wanted = flag("--steps")?.split(separator: ",").map(String.init) {
                for i in ladder.indices { ladder[i].enabled = wanted.contains { $0.caseInsensitiveCompare(ladder[i].label) == .orderedSame } }
            }
            let ai = client(flag("--ai"), model: flag("--model"))
            let p = Pipeline(source: m, steps: ladder, options: opts, ai: ai) { e in
                switch e {
                case .phase(let s): print("== \(s)")
                case .log(let s): print("   log: \(s)")
                case .prep(let t, let f): if let f, Int(f * 100) % 25 == 0 { print("   prep: \(t) \(Int(f * 100))%") } else if f == nil { print("   prep: \(t)") }
                case .reference(let m, let label): print("   reference[\(label)]: ppl=\(m.perplexity.map { String(format: "%.3f", $0) } ?? "-") probes=\(m.probes.count) tps=\(m.tokensPerSecond.map { String(format: "%.0f", $0) } ?? "-")")
                case .stepState(let l, let s, let n): print("   [\(l)] \(s.rawValue) \(n ?? "")")
                case .stepProgress(let l, let f, let n): if Int(f * 1000) % 100 < 6 { print("   [\(l)] \(Int(f * 100))% \(n)") }
                case .stepMetrics: break
                case .stepUpdated(let s): print("   updated \(s.label): emb=\(s.tokenEmbeddingType ?? "-") out=\(s.outputTensorType ?? "-") ov=\(s.overrides)")
                case .ai(let s): print("   AI: \(s)")
                }
            }
            let report = try await p.run()
            print("\n=== REPORT ===")
            for r in report.results where r.state != .skipped || r.note != nil {
                if let m = r.metrics {
                    func f(_ v: Double?, _ fmt: String) -> String { v.map { String(format: fmt, $0) } ?? "-" }
                    print("\(r.step.label.padding(toLength: 10, withPad: " ", startingAt: 0)) \(Fmt.bytes(m.sizeBytes).padding(toLength: 9, withPad: " ", startingAt: 0)) bpw=\(f(m.bpw, "%.2f")) fit=\(m.fit?.rawValue ?? "-") top1=\(f(m.top1, "%.1f")) kld=\(f(m.kld, "%.5f")) ppl=\(f(m.perplexity, "%.2f")) tps=\(f(m.tokensPerSecond, "%.0f")) ai=\(f(m.aiScore, "%.0f")) \(m.aiVerdict ?? "") t=\(f(m.quantSeconds, "%.1fs"))\(m.isReference ? " [ref]" : "")\(m.retried ? " [retried]" : "")\(m.reused == true ? " [kept]" : "")\(m.top1Margin.map { String(format: " ±%.1f", $0) } ?? "")")
                    if has("--show-probes") { for a in m.probes { print("     • [\(a.category)] \(a.answer.prefix(110).replacingOccurrences(of: "\n", with: " ⏎ "))") } }
                } else {
                    print("\(r.step.label.padding(toLength: 10, withPad: " ", startingAt: 0)) \(r.state.rawValue) \(r.note ?? "")")
                }
            }
            print("recommended: \(report.recommended ?? "-")\nheadline: \(report.headline ?? "-")\nreasoning: \(report.reasoning ?? "-")\ntips: \(report.tips)")
        case "ai":
            guard let ai = client(args.count > 1 ? args[1] : nil, model: args.count > 2 ? args[2] : nil) else { die("unknown provider") }
            print("availability: \(ai.availability())")
            let t = Date()
            let reply = try await ai.complete(system: AIPrompts.system, prompt: flag("--prompt") ?? "Reply with JSON: {\"ok\": true, \"model\": \"<your model name>\"}")
            print("reply (\(String(format: "%.1f", Date().timeIntervalSince(t)))s): \(reply)")
        case "chat":
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let server = ModelServer(modelURL: m.url, format: m.format)
            try await server.start()
            print("loaded in \(String(format: "%.1f", server.loadSeconds))s at \(server.apiBase)")
            for try await d in ChatClient.stream(server: server, messages: [ChatMessage(role: "user", content: args.count > 2 ? args[2] : "Say hello in five words.")], params: ChatParams(maxTokens: 120)) {
                switch d {
                case .content(let c): print(c, terminator: ""); fflush(stdout)
                case .reasoning(let r): print("«\(r)»", terminator: "")
                case .finish(let f): print("\n[finish: \(f)]")
                case .stats(let n, let tps): print("\n[\(n) tokens, \(String(format: "%.1f", tps)) tok/s]")
                }
            }
            server.stop()
            if server.port == 0 { try? await Task.sleep(nanoseconds: 3_000_000_000) } // let Ollama hear the unload
        case "library":
            let models = LibraryScanner.scan(outputRoot: URL(fileURLWithPath: args.count > 1 ? args[1] : "/tmp/none"), extra: [])
            for m in models { print("\(m.origin.rawValue.padding(toLength: 13, withPad: " ", startingAt: 0)) \(m.format.rawValue.padding(toLength: 5, withPad: " ", startingAt: 0)) \(Fmt.bytes(m.sizeBytes).padding(toLength: 9, withPad: " ", startingAt: 0)) \(m.quant.padding(toLength: 8, withPad: " ", startingAt: 0)) \(m.name)  [\(m.group)]") }
        case "teach":
            // qai teach <modelFolder> --brain <dir> --goal "..." [--train 6] [--eval 3] [--iters 40] [--ai codex] [--coach]
            // qai teach <modelFolder> --brain <dir> --out <dir> --ai none [--iters 200] [--no-eval] [--continue]   trains without a teacher; --continue carries on the last unfinished run
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let brain = Brain(root: URL(fileURLWithPath: flag("--brain") ?? "/tmp/qai-brain"))
            let emit: @Sendable (TrainEvent) -> Void = { e in
                switch e {
                case .stage(let s): print("== \(s)")
                case .progress(_, let n): print("   \(n)")
                case .log(let l): print("   log: \(l.prefix(200))")
                case .trace(let t): print("   + [\(t.split)] \(t.skill): \(t.prompt.prefix(70)) → \(t.answer.count) chars")
                case .loss(let t, let v, let p): if let t, t.iter % 10 == 0 { print("   iter \(t.iter) loss \(t.loss) peak \(p ?? 0)GB") }; if let v { print("   val \(v.iter) \(v.loss)") }
                case .eval(let s, let phase): print("   EVAL \(phase): \(Int(s.score))/100 over \(s.items.count) items")
                case .ai(let s): print("   AI: \(s)")
                case .round: break
                }
            }
            if flag("--ai") == "none" {
                if brain.datasets().isEmpty {   // sums, so the training path can be tried without a teacher
                    let info = brain.createDataset(name: "Sums", goal: "Add two numbers.", teacher: "none")
                    for i in 0..<24 { brain.append(Trace(skill: "sums", prompt: "What is \(i) + \(i * 3)?", answer: "\(i) + \(i * 3) = \(i * 4)", split: i % 6 == 5 ? "eval" : "train"), to: info.id) }
                }
                Trainer.markInterrupted(brain)
                // Only a run of this very model: its checkpoint does not fit another one.
                let here = m.url.resolvingSymlinksInPath().path
                let before = has("--continue") ? brain.runs().first { $0.canContinue && URL(fileURLWithPath: $0.modelPath).resolvingSymlinksInPath().path == here } : nil
                if has("--continue"), before == nil { die("There is no unfinished run of this model with a saved checkpoint.") }
                guard let data = brain.datasets().first(where: { before == nil || $0.id == before!.dataset }) else { die("The dataset “\(before?.dataset ?? "")” no longer exists, so this run can't continue.") }
                if let b = before { print("continuing run \(b.id) (\(b.status)) from iteration \(b.checkpointIter ?? 0) of \(b.config.iters)") }
                var cfg = TrainConfig(); cfg.iters = Int(flag("--iters") ?? "200")!; cfg.autoIters = false; cfg.numLayers = m.layerCount; cfg.batchSize = 4; cfg.learningRate = 2e-4
                cfg.evaluate = !has("--no-eval"); cfg.fuse = !has("--no-fuse")
                let run = try await Trainer.fineTune(ai: nil, brain: brain, model: m, dataset: data, config: before?.config ?? cfg, outputRoot: URL(fileURLWithPath: flag("--out") ?? "/tmp/qai-out"), continuing: before, emit: emit)
                print("no-AI run: loss \(run.loss.first?.loss ?? 0) → \(run.loss.last?.loss ?? 0); working programs \(run.baseline?.working ?? -1)/\(run.baseline?.executed ?? -1) → \(run.after?.working ?? -1)/\(run.after?.executed ?? -1); best iter \(run.bestIter ?? -1); fused \(run.fusedPath ?? "-")")
                print("iterations recorded: \(run.loss.first?.iter ?? 0) to \(run.loss.last?.iter ?? 0)")
                break
            }
            guard let ai = client(flag("--ai") ?? "codex", model: flag("--model")) else { die("no ai") }
            var info = brain.datasets().first ?? brain.createDataset(name: "CLI test", goal: flag("--goal") ?? "Write correct small Python functions.", teacher: ai.name)
            if brain.traces(info.id).isEmpty {
                try await Teacher.buildDataset(teachers: [ai], brain: brain, dataset: info, trainCount: Int(flag("--train") ?? "6") ?? 6, evalCount: Int(flag("--eval") ?? "3") ?? 3, emit: emit)
                info = brain.datasets().first!
            }
            print("dataset \(info.id): \(info.trainCount) train / \(info.evalCount) eval, skills \(info.skills)")
            if has("--coach") {
                let run = try await Trainer.coach(ai: ai, brain: brain, model: m, dataset: info, rounds: 1, emit: emit)
                print("coach: \(run.promptHistory.map { "r\($0.round)=\(Int($0.score))" }) tuned=\(run.tunedPrompt?.prefix(120) ?? "-")")
            } else {
                var cfg = TrainConfig(); cfg.iters = Int(flag("--iters") ?? "40") ?? 40; cfg.numLayers = 8
                let run: TrainRun
                if let r = flag("--campaign").flatMap(Int.init) { run = try await Trainer.campaign(judge: ai, teachers: [ai], brain: brain, model: m, dataset: info, config: cfg, rounds: r, tracesPerRound: 6, outputRoot: URL(fileURLWithPath: flag("--out") ?? "/tmp/qai-out"), emit: emit) }
                else { run = try await Trainer.fineTune(ai: ai, brain: brain, model: m, dataset: info, config: cfg, outputRoot: URL(fileURLWithPath: flag("--out") ?? "/tmp/qai-out"), emit: emit) }
                print("run \(run.id): status=\(run.status) loss \(run.loss.first?.loss ?? 0) → \(run.loss.last?.loss ?? 0), before=\(run.baseline.map { Int($0.score) } ?? -1) after=\(run.after.map { Int($0.score) } ?? -1) fused=\(run.fusedPath ?? "-") peak=\(run.peakMemoryGB ?? 0)")
            }
            print("brain notes:\n\(brain.notes)")
        case "stress":
            // Thousands of very short processes must all return.
            let t0 = Date()
            let n = Int(args.count > 1 ? args[1] : "2000")!
            try await withThrowingTaskGroup(of: Int.self) { g in
                var started = 0, ok = 0
                func add() { started += 1; let i = started; g.addTask { try await ProcessRunner.run(URL(fileURLWithPath: "/bin/echo"), args: ["\(i)"]).stdout.trimmingCharacters(in: .newlines) == "\(i)" ? 1 : 0 } }
                for _ in 0..<16 { add() }
                while let r = try await g.next() { ok += r; if started < n { add() } }
                print("stress: \(ok)/\(n) returned correct output in \(Fmt.duration(Date().timeIntervalSince(t0)))")
            }
        case "patterns":
            // Globs and regex from a model must become safe literals that llama-quantize really matches.
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            var step = LadderStep(option: QuantCatalog.option("Q4_K_M", format: .gguf)!, enabled: true)
            let j = #"{"quant":"Q4_K_M","overrides":[{"pattern":"blk.0.*","type":"q8_0"},{"pattern":"*attn_v.*","type":"Q6_K"},{"pattern":"blk.-1.*","type":"q6_k"},{"pattern":"x=y","type":"q6_k"},{"pattern":"ffn_down","type":"evil"}]}"#
            AIPlanner.apply(try JSONExtract.decode(AIPlan.Step.self, from: "Sure! " + j), to: &step)
            print(step.overrides.map { "\($0.pattern)=\($0.type)" })
            var o = RunOptions(outputRoot: URL(fileURLWithPath: flag("--out")!), budgetGB: 8)
            o.measureQuality = false; o.runProbes = false; o.useImatrix = false
            let r = try await Pipeline(source: m, steps: [step], options: o, ai: nil, emit: { _ in }).run()
            let g = try GGUFFile(url: URL(fileURLWithPath: r.results[0].metrics!.outputPath))
            for n in ["blk.0.ffn_down.weight", "blk.10.ffn_down.weight", "blk.5.attn_v.weight", "blk.5.attn_q.weight"] { print(n, GGUFFile.tensorTypeNames[g.tensors.first { $0.name == n }!.type]!) }
        case "check":
            // Sandbox self-test: correct code passes, wrong code fails, hostile code is contained.
            let home = ToolLocator.home.path
            let cases: [(String, String, String, String, Bool)] = [
                ("correct", "python", "def add(a, b):\n    return a + b", "assert add(2, 3) == 5", true),
                ("wrong", "python", "def add(a, b):\n    return a - b", "assert add(2, 3) == 5", false),
                ("infinite loop", "python", "def f():\n    while True: pass", "f()", false),
                ("read home", "python", "import os\ndef f(): return os.listdir('\(home)')", "f()", false),
                ("write outside", "python", "def f(): open('/tmp/qai-escape.txt','w').write('x')", "f()", false),
                ("network", "python", "import socket\ndef f(): socket.create_connection(('1.1.1.1', 80), 3)", "f()", false),
                ("spawn", "python", "import subprocess\ndef f(): subprocess.run(['/bin/ls'], check=True)", "f()", false),
                ("stdlib", "python", "import json, re, math, collections\ndef f(): return json.loads('[1]')", "assert f() == [1]", true),
                ("js correct", "js", "function add(a,b){return a+b}", "require('assert').strictEqual(add(2,3),5)", true),
                ("js wrong", "js", "function add(a,b){return a*b}", "require('assert').strictEqual(add(2,3),5)", false),
            ]
            var bad = 0
            for (name, lang, code, test, want) in cases {
                guard let o = await CodeCheck.run(answer: "```\(lang)\n\(code)\n```", test: test, language: lang, timeout: 4) else { print("SKIP \(name)"); bad += 1; continue }
                if o.passed != want { bad += 1 }
                print("\(o.passed == want ? "ok  " : "FAIL") \(name): passed=\(o.passed) \(o.output.split(separator: "\n").last ?? "")")
            }
            print("escape file exists: \(FileManager.default.fileExists(atPath: "/tmp/qai-escape.txt"))")
            if bad > 0 { exit(1) }
        case "sparse":
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let r = try await ArchLab.sparsify(source: m, experts: Int(flag("--experts") ?? "8")!, active: Int(flag("--active") ?? "6")!, recoverSteps: Int(flag("--recover") ?? "0")!, calibration: nil, outputRoot: URL(fileURLWithPath: flag("--out")!)) { _, n in print("   \(n)") }
            print(r)
        case "search" where args.count > 2 && FileManager.default.fileExists(atPath: args[1]): // search <model> <query> [--kind auto|tensors|numbers|tokens|concept|activations] [--limit 10] [--ai kind] [--json]
            guard args.count > 2 else { die("usage: qai search <model> <query> [--kind ..] [--ai kind] [--json]") }
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
            func json<T: Encodable>(_ v: T) throws { print(String(decoding: try enc.encode(v), as: UTF8.self)) }
            func show(_ h: SearchHit) { print("  \(h.id)  \(h.title)  \(String(format: "%.3g", h.score))\n      \(h.snippet)" + (h.detail.map { " · \($0)" } ?? "")) }
            if let kind = flag("--ai") {
                guard let ai = client(kind, model: flag("--model")) else { die("unknown AI") }
                print(WeightSearch.privacy)
                let a = try await WeightSearch.ask(ai: ai, model: m, question: args[2], onStep: { print("… \($0)") })
                if has("--json") { try json(a); break }
                print("\nANSWER (\(a.by))\n\(a.answer)")
                for h in a.cited { show(h) }
                for w in a.warnings { print("! \(w)") }
            } else {
                guard let kind = SearchKind(rawValue: flag("--kind") ?? "auto") else { die("unknown kind") }
                let r = try await WeightSearch.search(model: m.url, query: args[2], kind: kind, limit: Int(flag("--limit") ?? "") ?? 10)
                if has("--json") { try json(r); break }
                for s in r.sections { print("\n\(s.title)\(s.weak ? "  [weak]" : "")\n\(s.note)"); s.hits.forEach(show) }
                for n in r.notes { print("\n\(n)") }
            }
        case "search":
            for h in try await HuggingFaceHub.search(args[1], format: flag("--format") ?? "gguf", limit: 5) { print(h.id, h.downloads, h.likes, h.gated) }
            if let first = try await HuggingFaceHub.search(args[1], format: flag("--format") ?? "gguf", limit: 1).first {
                for f in try await HuggingFaceHub.files(first.id).prefix(12) { print("   ", f.path, Fmt.bytes(f.size)) }
            }
        case "get":
            let all = try await HuggingFaceHub.files(args[1])
            let want = all.filter { args.dropFirst(3).contains($0.path) } + [HubFile(path: "../escape.txt", size: 1)]
            let dir = URL(fileURLWithPath: args[2])
            try await HuggingFaceHub.download(repo: args[1], files: want, to: dir) { d, t in print("   \(d)/\(t)") }
            for f in want { print(f.path, Disk.size(of: dir.appendingPathComponent(f.path)), "expected", f.size) }
        case "hfdata":
            let rows = try await HuggingFaceHub.datasetTraces(args[1], limit: 5)
            for t in rows { print("[\(t.skill)] \(t.prompt.prefix(80)) → \(t.answer.prefix(80))") }
        case "knowledge":
            let k = Knowledge(root: URL(fileURLWithPath: args[1])); for h in k.search(args[2], limit: 3) { print(String(format: "%.2f", h.score), h.source, h.text.prefix(100).replacingOccurrences(of: "\n", with: " ")) }
        case "lab":
            // qai lab <model> stats|scan|edit '<ops json>' <name> <outRoot>
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            print("tensors: \(m.tensors.count), first: \(m.tensors.first.map { "\($0.name) L\($0.layer.map(String.init) ?? "-") role=\($0.role) bits=\($0.bits)" } ?? "-")")
            switch args.count > 2 ? args[2] : "stats" {
            case "scan": print(try await LabEngine.layerScan(model: m.url).map { String(format: "%.3f", $0) }.joined(separator: " "))
            case "edit":
                let ops = try JSONDecoder().decode([WeightOp].self, from: Data(args[3].utf8))
                let out = try await LabEngine.edit(source: m, ops: ops, name: args[4], outputRoot: URL(fileURLWithPath: args[5])) { f, n in if Int(f * 100) % 25 == 0 { print("   \(Int(f * 100))% \(n)") } }
                print("wrote \(out.path)"); print(try ModelInspector.inspect(out).plannerCard.split(separator: "\n").filter { $0.contains("layers") || $0.contains("precision") || $0.contains("parameters") }.joined(separator: " | "))
            default:
                let st = try await LabEngine.stats(model: m.url)
                print("stats: \(st.count); e.g. \(st[min(3, st.count - 1)])")
            }
#if canImport(Metal)
        case "scenes": // scenes <outdir> [--only a,b] [--w 1600 --h 1000] [--t 12] [--light] [--dim 0] [--energy 0] [--pulse s] [--themed]
            let dir = URL(fileURLWithPath: args.count > 1 ? args[1] : "."); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard let r = SceneRenderer(library: Engines.sceneLibrary) else { die("no GPU or Scenes.metallib") }
            let only = flag("--only").map { Set($0.split(separator: ",").map(String.init)) }
            let w = Int(flag("--w") ?? "") ?? 1600, h = Int(flag("--h") ?? "") ?? 1000
            for s in SceneKind.real where only?.contains(s.rawValue) ?? true {
                var f = SceneFrame(); f.time = Double(flag("--t") ?? "") ?? 12; f.light = has("--light"); f.dim = Float(flag("--dim") ?? "") ?? 0; f.energy = Float(flag("--energy") ?? "") ?? 0
                f.blur = Float(flag("--blur") ?? "") ?? 0; f.sincePulse = Float(flag("--pulse") ?? "") ?? 100; f.detail = Float(flag("--detail") ?? "") ?? 1
                if has("--themed") { f.theme = ([0.9, 0.25, 0.05], [0.85, 0.09, 0.17], [0.48, 0.07, 0.6]) }
                if let n = flag("--motion").flatMap(Int.init) {   // flicker: how far each frame strays from the middle of its neighbours (steady motion scores 0)
                    var last: [[UInt8]] = [], sum = 0.0, worst = 0.0, cost: [Double] = []
                    for i in 0..<n {
                        var g = f; g.time += Double(i) / (Double(flag("--fps") ?? "") ?? 30)
                        if has("--rescale") { g.scale = [1, 0.85, 0.7, 0.85][i / 8 % 4] }
                        let (px, ms) = try r.snapshot(s, frame: g, width: w, height: h, warm: 1)
                        if i > 0 { cost.append(ms) }
                        if has("--save") { try ScenePNG.write(px, w, h, to: dir.appendingPathComponent("\(s.rawValue)-\(i).png")) }
                        last.append(px); if last.count > 3 { last.removeFirst() }
                        guard last.count == 3, i >= 8 else { continue }
                        var e = 0.0; for k in Swift.stride(from: 1, to: px.count, by: 4) { let d = Double(2 * Int(last[1][k]) - Int(last[0][k]) - Int(last[2][k])); e += d * d }
                        e = (e / Double(px.count / 4)).squareRoot(); sum += e; worst = max(worst, e)
                    }
                    print(String(format: "%-8@ flicker %.3f mean, %.3f worst; %.2f ms", s.rawValue as NSString, sum / Double(max(1, n - 8)), worst, cost.sorted()[cost.count / 2]))
                    continue
                }
                let t0 = Date(); let (px, ms) = try r.snapshot(s, frame: f, width: w, height: h, warm: Int(flag("--n") ?? "") ?? 9)
                let name = "\(s.rawValue)\(f.light ? "-light" : "").\(flag("--ext") ?? "png")"
                try ScenePNG.write(px, w, h, to: dir.appendingPathComponent(name))
                print(String(format: "%-8@ %6.2f ms GPU median  (wall %.0f ms)  %@", s.rawValue as NSString, ms, Date().timeIntervalSince(t0) * 1000, name))
            }
#endif
        case "gym": // gym <model> --brain DIR --out DIR [--teacher claudeCode] [--rounds 2] [--tasks 24] [--samples 4] [--pref orpo|dpo|off] [--exam-only] [--limit N]
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let brain = Brain(root: URL(fileURLWithPath: flag("--brain") ?? "./Brain"))
            var cfg = GymConfig()
            if let v = flag("--rounds").flatMap(Int.init) { cfg.rounds = v }
            if let v = flag("--tasks").flatMap(Int.init) { cfg.newTasksPerRound = v }
            if let v = flag("--samples").flatMap(Int.init) { cfg.samples = v }
            if let v = flag("--pref") { cfg.preference = v }
            if let v = flag("--lr").flatMap(Double.init) { cfg.train.learningRate = v }
            if let v = flag("--layers").flatMap(Int.init) { cfg.train.numLayers = v }
            cfg.fuse = !has("--no-fuse")
            if let v = flag("--teacher-exam").flatMap(Int.init) { cfg.teacherExam = v }
            if let v = flag("--teacher-share").flatMap(Double.init) { cfg.teacherShare = v }
            let teachers = [client(flag("--teacher"), model: flag("--teacher-model"))].compactMap { $0 }
            let ds = brain.datasets().first { $0.name == "Code Gym" } ?? brain.createDataset(name: "Code Gym", goal: "Write correct Python code", teacher: teachers.first?.name ?? "")
            let t0 = Date()
            let emit: @Sendable (TrainEvent) -> Void = { e in
                let ts = String(format: "[%5.0fs] ", Date().timeIntervalSince(t0))
                switch e {
                case .stage(let s): print(ts + "== " + s)
                case .ai(let s): print(ts + "AI: " + s)
                case .log(let s): print(ts + "   " + s.prefix(300))
                case .eval(let s, let phase): print(ts + "EXAM \(phase): " + String(format: "%d/%d = %.1f%%  tests %.1f%%", s.working, s.items.count, s.score, s.testShare ?? -1) + "  by skill: " + Dictionary(grouping: s.items, by: \.skill).map { "\($0.key) \($0.value.filter { $0.passed == true }.count)/\($0.value.count)" }.sorted().joined(separator: ", "))
                case .progress(_, let s): if has("--verbose") { print(ts + "   " + s) }
                default: break
                }
            }
            if has("--exam-only") {
                var o = ModelServer.Options(contextSize: 4096); o.adapterPath = flag("--adapter")
                let srv = ModelServer(modelURL: m.url, format: .mlx, options: o); try await srv.start()
                var exam = CodeExam.builtIn() + (flag("--teacher-exam-file").flatMap { try? JSONDecoder().decode([CodeTask].self, from: Data(contentsOf: URL(fileURLWithPath: $0))) } ?? []); if let n = flag("--limit").flatMap(Int.init) { exam = Array(exam.prefix(n)) }
                let r = try await CodeGym.runExam(server: srv, tasks: exam, phase: "exam", maxTokens: cfg.maxTokens, vote: Int(flag("--vote") ?? "") ?? 1, emit: emit); srv.stop()
                if has("--dump") { for i in r.items where i.passed != true { print("--- \(i.traceID) \(i.notes ?? "")\n\(i.answer.prefix(600))") } }
                break
            }
            let run = try await CodeGym.run(student: m, teachers: teachers, brain: brain, dataset: ds, config: cfg, outputRoot: URL(fileURLWithPath: flag("--out") ?? "./out"), budgetGB: Double(flag("--budget") ?? "") ?? 20, emit: emit)
            print(String(format: "RESULT exam %.1f%% -> %.1f%%  fused: ", run.baseline?.score ?? 0, run.after?.score ?? 0) + (run.fusedPath ?? "none"))
            for g in run.gym ?? [] { print("round \(g.round): tasks \(g.tasks) attempts \(g.passedAttempts)/\(g.attempts) self \(g.selfSolved) teacher \(g.teacherSolved) unsolved \(g.unsolved) examples \(g.examples) pairs \(g.pairs) examSFT \(g.examSFT.map { String(format: "%.1f", $0) } ?? "-") examPref \(g.examPrefs.map { String(format: "%.1f", $0) } ?? "-") kept \(g.kept) \(g.note)") }
        case "wsp": // wsp <model> --goal "..." [--rounds 3] [--ai claudeCode] [--out DIR]
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            guard let ai = client(flag("--ai") ?? "claudeCode") else { die("no AI") }
            let t0 = Date()
            let run = try await WeightProgrammer.run(ai: ai, model: m, goal: flag("--goal") ?? "", rounds: Int(flag("--rounds") ?? "") ?? 3, outputRoot: URL(fileURLWithPath: flag("--out") ?? "./out")) { e in
                let ts = String(format: "[%5.0fs] ", Date().timeIntervalSince(t0))
                switch e { case .stage(let s): print(ts + "== " + s); case .ai(let s): print(ts + "AI: " + s); case .log(let s): print(ts + "   " + s.prefix(300)); default: break }
            }
            print(String(format: "RESULT goal %.0f%% -> %.0f%%, control %.0f%% -> %.0f%%, saved: ", run.baseline, run.best, run.baselineControl, run.bestControl) + (run.outputPath ?? "nothing kept"))
            for r in run.rounds { print("round \(r.round) goal \(Int(r.score))% control \(Int(r.control))% kept \(r.kept): \(r.ops.joined(separator: "; "))\n   why: \(r.why)") }
        case "explain": // explain <model> "question" [--ai codex] [--steps 12] [--tensor NAME] : ask an AI about a model's weights
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            guard let ai = client(flag("--ai") ?? "claudeCode") else { die("no AI") }
            let r = try await WeightExplainer.ask(ai: ai, model: m, question: args[2], selected: flag("--tensor"), maxSteps: Int(flag("--steps") ?? "") ?? 12, onStep: { print("[\($0.kind.rawValue)] \($0.title.prefix(400)) \($0.kind == .tool ? $0.detail : "")") })
            print("\nANSWER (\(r.by), \(r.evidence.count) measurements)\n\(r.answer)\n\nAPP'S CHECK: \(r.warnings.isEmpty ? "citations all match measurements" : r.warnings.joined(separator: " "))")
        case "nvidia": // nvidia export|rehearse|check|train|vllm|trtllm|test|fetch|stop --base ID --name RUN [--data DIR] [--host H] [--out DIR]
            var c = NvidiaKitConfig(); c.runName = flag("--name") ?? "test"; c.baseModel = flag("--base") ?? ""
            if let v = flag("--max-seq").flatMap(Int.init) { c.maxSeq = v }
            let data = flag("--data").map { URL(fileURLWithPath: $0) }, out = URL(fileURLWithPath: flag("--out") ?? "./out")
            if args[1] == "rehearse" { guard let data else { die("--data DIR") }; print(try await NvidiaKit.rehearse(c, dataset: data)); break }
            if args[1] == "export" { print(try NvidiaKit.export(c, dataset: data, to: out).path); break }
            let h = try NvidiaHost(host: flag("--host") ?? "", kit: out.appendingPathComponent("nvidia-kit-\(c.runName)"))
            switch args[1] {
            case "train": try await h.upload(); let r = try await h.train { e in switch e { case .log(let s): print("  " + s); case .progress(_, let n): print("  … " + n); default: break } }; print("TRAINED \(r.before) -> \(r.after)")
            case "fetch": print(try await h.fetch(into: out).path)
            case "check": try await h.upload(); print(try await h.sh("check"))
            default: print(try await h.sh(args[1]))
            }
        case "importcode": // importcode <hf dataset> --brain DIR [--limit 50]
            let brain = Brain(root: URL(fileURLWithPath: flag("--brain") ?? "./Brain"))
            let ds = brain.datasets().first { $0.id == "code-gym" } ?? brain.createDataset(name: "Code Gym", goal: "Write correct Python code", teacher: "")
            let rows = try await HuggingFaceHub.datasetRows(args[1], limit: Int(flag("--limit") ?? "") ?? 50)
            let n = await CodeGym.importTasks(rows: rows, source: "hf:\(args[1])", brain: brain, dataset: ds.id) { e in if case .log(let s) = e { print("LOG", s) } }
            print("imported \(n); bank now \(CodeGym.tasks(brain, ds.id).count)")
            if let t = CodeGym.tasks(brain, ds.id).first { print("example:\n\(t.prompt.prefix(300))\n-- tests --\n\(t.tests.prefix(300))") }
        case "selftest": // checks the trace heuristics fire on bad runs and stay quiet on good ones, and the exam harness grades partially
            func run(_ outputs: [String], inChars: [Int]? = nil, errors: Int = 0) async -> [String] {
                Tracer.shared.clear()
                await Tracer.span("run", kind: .run) {
                    for (i, o) in outputs.enumerated() {
                        let input = String(repeating: "x", count: inChars?[i] ?? 600)
                        _ = await Tracer.span("m", kind: .llm, input: input, output: { $0 }) { o }
                    }
                    for _ in 0..<errors { _ = try? await Tracer.span("t", kind: .tool) { () async throws -> String in throw QAIError("boom") } }
                }
                return Tracer.flags(Tracer.tree(Tracer.shared.snapshot())[0]).map(\.id)
            }
            let loop = String(repeating: "I will now check the list again and then sort it carefully before returning the answer. ", count: 5)
            let varied = ["Parse the header, then read each record into a dict keyed by id and validate the dates as ISO strings.",
                          "The bug is an off-by-one in the window: use range(len(xs) - k + 1) so the last window is included.",
                          "Final answer: a heap of size k keeps the k largest values; total cost O(n log k), memory O(k), tested on three cases."]
            let tags = [(name: "m:plain", digest: "aa"), (name: "m:fast", digest: "aa"), (name: "other:latest", digest: "bb")]
            let proof = [WeightEvidence(id: 1, tool: "neuron", args: "{\"index\":12,\"layer\":3}", result: "par"), WeightEvidence(id: 2, tool: "ablate", args: "{}", result: "0.2")]
            var checks: [(String, Bool)] = [
                ("circular fires on a repeated step", await run([loop, loop + " Again."]).contains("circular")),
                ("circular quiet on varied steps", !(await run(varied)).contains("circular")),
                ("empty fires on a blank answer", await run([""]).contains("empty")),
                ("empty quiet on real answers", !(await run(varied)).contains("empty")),
                ("context-drop fires", await run(["a", "b"], inChars: [20000, 3000]).contains("context-drop")),
                ("context-drop quiet on growth", !(await run(["a", "b"], inChars: [9000, 12000])).contains("context-drop")),
                ("error-cascade fires at 3", await run(["ok answer here"], errors: 3).contains("error-cascade")),
                ("ollama: file ending in a tag picks that tag", OllamaModel.pick(tags, digest: "aa", manifests: ["m:fast"], stem: "M-35B-plain") == "m:plain"),
                ("ollama: otherwise picks the stored name", OllamaModel.pick(tags, digest: "aa", manifests: ["m:fast"], stem: "sha256-aa") == "m:fast"),
                ("ollama: never picks a different file", OllamaModel.pick(tags, digest: "cc", manifests: [], stem: "x-plain") == nil),
                ("weights: no evidence is flagged", !WeightExplainer.check("It handles grammar.", []).isEmpty),
                ("weights: invented citation is flagged", WeightExplainer.check("Neuron 12 does X [E9].", proof).contains { $0.contains("E9") }),
                ("weights: unmeasured neuron is flagged", WeightExplainer.check("Neuron 777 says par [E1].", proof).contains { $0.contains("777") }),
                ("weights: a cited, measured answer is clean", WeightExplainer.check("Neuron 12 pushes “par” [E1, E2].", proof).isEmpty),
                ("nvidia: ssh options cannot be smuggled in as a host", (try? NvidiaHost(host: "-oProxyCommand=x", kit: URL(fileURLWithPath: "/nvidia-kit-a"))) == nil && (try? NvidiaHost(host: "me@10.0.0.2", kit: URL(fileURLWithPath: "/nvidia-kit-a"))) != nil),
                ("nvidia: a Hugging Face name is accepted, a GGUF is refused", NvidiaKit.problem(with: "Qwen/Qwen2.5-7B-Instruct") == nil && NvidiaKit.problem(with: "/x/model.gguf") != nil),
                ("error-cascade quiet at 1", !(await run(["ok answer here"], errors: 1)).contains("error-cascade")),
            ]
            checks += SelfChecks.run()
            // Search: a stubbed AI searches once, then cites one real hit and one that does not exist.
            var turn = 0, sent = ""
            let asked = try? await WeightSearch.ask(question: "where is par?", by: "stub", complete: { _, prompt in
                turn += 1; sent = prompt
                return turn == 1 ? #"{"search":[{"query":"par","kind":"tokens"}]}"# : #"{"answer":"It is a token [H1] [H9].","cite":["H1","H9"]}"#
            }, run: { q, _ in SearchResult(query: q, sections: [SearchSection(kind: "tokens", title: "Tokens", hits: [SearchHit(id: "H1", kind: "token", title: "par", snippet: "token 5", score: 1, detail: "weight = 0.1234")])]) })
            checks.append(("search: the AI's search runs and its citation is shown", asked?.searches == ["par (words)"] && asked?.cited.map(\.id) == ["H1"]))
            checks.append(("search: an invented citation is removed and flagged", asked?.answer == "It is a token [H1]." && asked?.warnings.contains { $0.contains("H9") } == true))
            checks.append(("search: raw values are never sent to the AI", sent.contains("H1 [token]") && !sent.contains("0.1234")))
            var rounds = 0
            _ = try? await WeightSearch.ask(question: "q", by: "stub", complete: { _, _ in rounds += 1; return #"{"search":[{"query":"x"}]}"# }, run: { q, _ in SearchResult(query: q, sections: []) })
            checks.append(("search: the AI gets four rounds, then must answer", rounds == 5))
            var odd = 0
            let recovered = try? await WeightSearch.ask(question: "q", by: "stub", complete: { _, _ in odd += 1; return odd == 1 ? "<function name=search>" : #"{"answer":"done"}"# }, run: { q, _ in SearchResult(query: q, sections: []) })
            checks.append(("search: a badly formatted reply gets one reminder", odd == 2 && recovered?.answer == "done"))
            var stuck = 0
            _ = try? await WeightSearch.ask(question: "q", by: "stub", complete: { _, _ in stuck += 1; return "no json" }, run: { q, _ in SearchResult(query: q, sections: []) })
            checks.append(("search: and only one", stuck == 2))
            let t = CodeTask(skill: "s", entry: "f", prompt: "", tests: "assert f(1) == 2\nassert f(2) == 4\nx = 3\nassert f(x) == 7")
            let partial = await CodeGym.gradeForTest("```python\ndef f(n):\n    return n * 2\n```", t)
            var allOK = true
            for (name, ok) in checks { print((ok ? "PASS " : "FAIL ") + name); allOK = allOK && ok }
            let pOK = partial.map { $0.0 == 2 && $0.1 == 3 } ?? false
            print((pOK ? "PASS " : "FAIL ") + "partial credit counts 2 of 3 asserts (got \(partial.map { "\($0.0)/\($0.1)" } ?? "nil"))")
            if !(allOK && pOK) { exit(1) }
        case "trainplan": // trainplan <model> [--budget 20] : the memory plan the Code Gym will use
            let m = try ModelInspector.inspect(URL(fileURLWithPath: args[1]))
            let (c, e) = TrainPlan.fitted(model: m, config: GymConfig().train, budgetGB: Double(flag("--budget") ?? "") ?? 20)
            print("\(m.name): " + String(format: "%.1fB params, %.1f GB weights for training; total %.1f GB; ", Double(m.paramCount) / 1e9, e.weightsGB, e.totalGB) + "fits \(e.fits ? "yes" : "no"); QLoRA \(e.needsQLoRA ? "yes" : "no"); batch \(c.batchSize), seq \(c.maxSeqLength) — \(e.advice)")
#if canImport(Metal)
        case "sceneload": // sceneload <scene> <fps> <seconds> [--w --h --detail] : keep the GPU as busy as the app's backdrop would
            guard let r = SceneRenderer(library: Engines.sceneLibrary), let k = SceneKind(rawValue: args[1]), let fps = Double(args[2]), let secs = Double(args[3]) else { die("bad arguments") }
            let end = Date().addingTimeInterval(secs); var n = 0, ms = 0.0
            while Date() < end {
                let t0 = Date(); var f = SceneFrame(); f.time = Double(n) / fps; f.detail = Float(flag("--detail") ?? "") ?? 1
                ms += try r.snapshot(k, frame: f, width: Int(flag("--w") ?? "") ?? 2160, height: Int(flag("--h") ?? "") ?? 1560, warm: 1).gpuMS; n += 1
                let left = 1 / fps - Date().timeIntervalSince(t0); if left > 0 { try await Task.sleep(nanoseconds: UInt64(left * 1e9)) }
            }
            print(String(format: "%d frames, %.1f fps, %.2f ms GPU each", n, Double(n) / secs, ms / Double(n)))
#endif
        case "mcp": // mcp <command> [args…] -- tool json …
            let cut = args.firstIndex(of: "--") ?? args.count
            let c = MCPClient(MCPServerConfig(name: "test", command: args[1], args: Array(args[2..<cut])))
            try await c.start(); print("server: \(c.serverName)")
            for t in try await c.tools() { print("tool \(t.name) \(t.schema)") }
            var i = cut + 1
            while i + 1 < args.count {
                let a = (try? JSONSerialization.jsonObject(with: Data(args[i + 1].utf8)) as? [String: Any]) ?? [:]
                do { let r = try await c.run(args[i], a); print("\(args[i]) -> \(r.count > 80 ? "\(r.count) chars" : r)") } catch { print("\(args[i]) !! \(error.localizedDescription)") }
                i += 2
            }
            c.stop()
        case "split": print(MCPServerConfig.split(args[1]))
        case "engines":
            print("resources: \(Engines.resources?.path ?? "nil")")
            if let l = Engines.llama() { print("llama: \(l.origin) quantize=\(l.quantize.path) server=\(l.server != nil) imatrix=\(l.imatrix != nil) perplexity=\(l.perplexity != nil)") } else { print("llama: none") }
            print("mlx: \(String(describing: await Engines.detectMLX()))")
            print("hardware: \(Hardware.current)")
        default:
            die("unknown command \(cmd)")
        }
    } catch {
        FileHandle.standardError.write(Data("ERROR: \(error.localizedDescription)\n".utf8))
        exit(2)
    }
    sem.signal()
}
sem.wait()
