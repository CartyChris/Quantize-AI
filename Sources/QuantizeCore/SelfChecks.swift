import Foundation

/// Checks for the parts that can be tested without a model: run by `qai selftest`.
public enum SelfChecks {
    public static func run() -> [(String, Bool)] {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("qai-selfcheck-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        return cache(dir) + files(dir) + promotion(dir) + words() + tips() + training(dir) + awake()
    }

    private static func cache(_ dir: URL) -> [(String, Bool)] {
        let file = dir.appendingPathComponent("m-Q4_K_M.gguf")
        try? Data(repeating: 7, count: 4096).write(to: file)
        var step = LadderStep(option: QuantCatalog.options(for: .gguf)[0], enabled: true)
        var c = RunCache()
        c.steps[file.lastPathComponent] = .init(request: "r", step: step, stamp: RunCache.stamp(of: file), metrics: StepMetrics())
        c.record(file, key: "k")
        c.save(to: dir)
        let back = RunCache.load(from: dir)
        var out = [
            ("resume: a finished, unchanged step is kept", back.finished(file, request: "r") != nil && back.has(file, key: "k")),
            ("resume: another model or recipe is not mistaken for it", back.finished(file, request: "other") == nil && !back.has(file, key: "other")),
        ]
        let a = RunCache.recipe(step)
        step.overrides = [TensorOverride(pattern: "x", type: "q8_0")]
        out.append(("resume: a changed recipe changes the key", RunCache.hash(a) != RunCache.hash(RunCache.recipe(step)) && RunCache.hash(["ab", "c"]) != RunCache.hash(["a", "bc"])))
        try? Data(repeating: 8, count: 4097).write(to: file)
        out.append(("resume: an edited file is not kept", back.finished(file, request: "r") == nil && !back.has(file, key: "k")))
        try? fm.removeItem(at: file)
        out.append(("resume: a deleted file is not kept", back.finished(file, request: "r") == nil))
        try? Data("{broken".utf8).write(to: RunCache.url(in: dir))
        out.append(("resume: a damaged record is ignored", RunCache.load(from: dir).steps.isEmpty))
        // Reports and run records written by older versions have none of the newer fields.
        let old = #"{"sizeBytes":1,"bpw":4,"quantSeconds":1,"probes":[],"retried":false,"isReference":false,"outputPath":"x","top1":90}"#
        let m = try? JSONDecoder().decode(StepMetrics.self, from: Data(old.utf8))
        out.append(("old results still open", m?.top1 == 90 && m?.top1Margin == nil && m?.reused == nil))
        return out
    }
    private static var fm: FileManager { .default }

    private static func files(_ dir: URL) -> [(String, Bool)] {
        // A GGUF with one 64-number F32 tensor.
        var d = Data("GGUF".utf8)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func str(_ s: String) { put(UInt64(s.utf8.count)); d.append(contentsOf: s.utf8) }
        put(UInt32(3)); put(UInt64(1)); put(UInt64(1))
        str("general.architecture"); put(UInt32(8)); str("llama")
        str("t"); put(UInt32(1)); put(UInt64(64)); put(UInt32(0)); put(UInt64(0))
        while d.count % 32 != 0 { d.append(0) }
        let whole = dir.appendingPathComponent("whole.gguf"), cut = dir.appendingPathComponent("cut.gguf"), part = dir.appendingPathComponent("p-00001-of-00003.gguf")
        let body = d + Data(repeating: 0, count: 256)
        try? body.write(to: whole); try? body.write(to: part); try? body.dropLast(100).write(to: cut)
        let a = try? ModelInspector.inspect(whole), b = try? ModelInspector.inspect(cut), p = try? ModelInspector.inspect(part)
        // A two-file Safetensors model with the second file missing, and one whose only file is cut short.
        func tensorFile(_ url: URL, short: Int) {
            let head = Data(#"{"w":{"dtype":"F32","shape":[16],"data_offsets":[0,64]}}"#.utf8)
            var f = Data(); withUnsafeBytes(of: UInt64(head.count).littleEndian) { f.append(contentsOf: $0) }
            f.append(head); f.append(Data(repeating: 0, count: 64 - short)); try? f.write(to: url)
        }
        func folder(_ n: String, short: Int, index: Bool) -> SourceModel? {
            let u = dir.appendingPathComponent(n); try? fm.createDirectory(at: u, withIntermediateDirectories: true)
            try? Data(#"{"model_type":"llama"}"#.utf8).write(to: u.appendingPathComponent("config.json"))
            tensorFile(u.appendingPathComponent("model-00001-of-00002.safetensors"), short: short)
            if index { try? Data(#"{"weight_map":{"w":"model-00001-of-00002.safetensors","v":"model-00002-of-00002.safetensors"}}"#.utf8).write(to: u.appendingPathComponent("model.safetensors.index.json")) }
            return try? ModelInspector.inspect(u)
        }
        return [
            ("files: a whole GGUF is clean", a != nil && a?.problem == nil),
            ("files: a cut-short GGUF is caught", b?.problem?.contains("incomplete") == true),
            ("files: missing parts of a split GGUF are named", p?.problem?.contains("part 2, 3") == true),
            ("files: a missing Safetensors file is caught", folder("st1", short: 0, index: true)?.problem?.contains("model-00002") == true),
            ("files: a cut-short Safetensors file is caught", folder("st2", short: 9, index: false)?.problem?.contains("incomplete") == true),
            ("files: a whole Safetensors folder is clean", { let m = folder("st3", short: 0, index: false); return m != nil && m?.problem == nil }()),
        ]
    }

    /// An MLX step that was stopped while it was being measured.
    private static func promotion(_ dir: URL) -> [(String, Bool)] {
        let dst = dir.appendingPathComponent("m-4bit"), partial = dir.appendingPathComponent("m-4bit.partial")
        func write(config: Bool, note: String?) {
            try? fm.removeItem(at: partial); try? fm.removeItem(at: dst); try? fm.removeItem(at: Pipeline.doneNote(partial))
            try? fm.createDirectory(at: partial, withIntermediateDirectories: true)
            if config { try? Data("{}".utf8).write(to: partial.appendingPathComponent("config.json")) }
            if let note { try? Data(note.utf8).write(to: Pipeline.doneNote(partial)) }
        }
        let note = #"{"key": "abc", "bpw": 4.5}"#
        write(config: true, note: nil); let unfinished = Pipeline.promote(partial, to: dst, key: "abc")
        write(config: true, note: note); let other = Pipeline.promote(partial, to: dst, key: "xyz")
        let same = Pipeline.promote(partial, to: dst, key: "abc")
        return [
            ("reuse: a half-written MLX step is not taken for a whole one", unfinished == nil),
            ("reuse: a finished MLX step made for other settings is not used", other == nil),
            ("reuse: an MLX step stopped while being measured is kept", same == 4.5 && fm.fileExists(atPath: dst.appendingPathComponent("config.json").path) && !fm.fileExists(atPath: Pipeline.doneNote(partial).path)),
        ]
    }

    private static func words() -> [(String, Bool)] {
        let mem = Explain.failure("ggml_metal: error: Insufficient Memory (kIOGPUCommandBufferCallbackErrorOutOfMemory)")
        return [
            ("errors: out of memory is explained, and the original text is kept", mem.hasPrefix("The Mac ran out of memory") && mem.contains("kIOGPU")),
            ("errors: an unknown architecture is explained", Explain.reason("error loading model: unknown model architecture: 'foo9'")?.contains("kind of model") == true && Explain.reason("ValueError: Model type foo9 not supported.") != nil),
            ("errors: a full disk is explained", Explain.reason("OSError: [Errno 28] No space left on device")?.contains("disk is full") == true),
            ("errors: anything else is left alone", Explain.failure("print_info: model type = 135M") == "print_info: model type = 135M"),
            ("text: cached patterns match like new ones", (0..<3).allSatisfy { "blk.\($0).x".firstMatch(#"blk\.(\d+)"#) == "\($0)" } && "a[1] b[22]".lastMatch(#"\[(\d+)\]"#) == "22"),
        ]
    }

    private static func tips() -> [(String, Bool)] {
        let o = QuantCatalog.options(for: .gguf)
        func row(_ i: Int, _ size: Int64, _ top: Double) -> (LadderStep, StepMetrics) {
            var m = StepMetrics(); m.sizeBytes = size; m.top1 = top; m.top1Margin = 0.8
            return (LadderStep(option: o[i], enabled: true), m)
        }
        let close = Pipeline.plainTips([row(0, 1000, 96), row(1, 700, 95.2)], pick: o[0].key), far = Pipeline.plainTips([row(0, 1000, 96), row(1, 700, 80)], pick: o[0].key)
        return [
            ("results: two steps within the margin are called too close", close.first?.contains("too close to call") == true && close.first?.hasPrefix("30% smaller") == true),
            ("results: a real drop is stated as one", far.first?.contains("16.0% more often") == true),
            ("results: nothing is claimed without measurements", Pipeline.plainTips([(LadderStep(option: o[0], enabled: true), StepMetrics())], pick: o[0].key).isEmpty),
        ]
    }

    private static func training(_ dir: URL) -> [(String, Bool)] {
        let brain = Brain(root: dir.appendingPathComponent("Brain"))
        func make(_ id: String, pid: Int32?, checkpoints: [Int]) {
            var r = TrainRun(modelName: "m", modelPath: "/m", dataset: "d"); r.id = id; r.pid = pid
            brain.save(r)
            let a = brain.root.appendingPathComponent("adapters/m-d-\(id)", isDirectory: true)
            try? fm.createDirectory(at: a, withIntermediateDirectories: true)
            for c in checkpoints { try? Data("x".utf8).write(to: a.appendingPathComponent(String(format: "%07d_adapters.safetensors", c))) }
        }
        try? fm.createDirectory(at: brain.root.appendingPathComponent("runs"), withIntermediateDirectories: true)
        #if os(Windows)
        let other: Int32 = 4   // the System process
        #else
        let other = getppid()
        #endif
        make("gone", pid: 999_999, checkpoints: [20, 60, 40]); make("live", pid: other, checkpoints: [20]); make("early", pid: 999_999, checkpoints: [])
        Trainer.markInterrupted(brain)
        let runs = Dictionary(uniqueKeysWithValues: brain.runs().map { ($0.id, $0) })
        let old = #"{"id":"a","kind":"finetune","modelName":"m","modelPath":"/m","dataset":"d","teacher":"","config":\#(String(decoding: (try? JSONEncoder().encode(TrainConfig())) ?? Data(), as: UTF8.self)),"startedAt":0,"status":"done","loss":[],"valLoss":[],"promptHistory":[]}"#
        return [
            ("training: a run cut off by a crash can continue from its newest checkpoint", runs["gone"]?.status == "interrupted" && runs["gone"]?.checkpointIter == 60 && runs["gone"]?.canContinue == true),
            ("training: a run still going is left alone", runs["live"]?.status == "running"),
            ("training: nothing is offered without a checkpoint", runs["early"]?.status == "interrupted" && runs["early"]?.canContinue == false),
            ("training: old run records still open", (try? JSONDecoder().decode(TrainRun.self, from: Data(old.utf8)))?.status == "done"),
        ]
    }

    private static func awake() -> [(String, Bool)] {
        let k = KeepAwake()
        k.begin("a"); k.begin("b"); k.end(); let held = k.isHolding; k.end()
        return [("sleep: held until the last job ends", held && !k.isHolding)]
    }
}
