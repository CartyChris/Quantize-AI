import Foundation

// MARK: - Brain: the on-disk knowledge / training repository

/// A golden trace: one task and the teacher's (or the user's) ideal answer.
public struct Trace: Codable, Identifiable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var skill: String
    public var prompt: String
    public var answer: String
    public var rubric: String = ""
    /// Optional executable check (assertions appended to the student's code) and its language.
    public var test: String?
    public var language: String?
    /// "train" or "eval" (held out — never trained on).
    public var split: String = "train"
    /// "teacher:<provider>" or "user:<file>".
    public var source: String = ""
    public var createdAt = Date()

    public init(skill: String, prompt: String, answer: String, rubric: String = "", split: String = "train", source: String = "") {
        self.skill = skill; self.prompt = prompt; self.answer = answer; self.rubric = rubric; self.split = split; self.source = source
    }
}

public struct DatasetInfo: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var goal: String
    public var skills: [String] = []
    public var teacher: String = ""
    public var createdAt = Date()
    public var trainCount = 0
    public var evalCount = 0
}

public struct EvalItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String { traceID }
    public var traceID: String
    public var skill: String
    public var prompt: String
    public var answer: String
    public var score: Double?
    public var notes: String?
    /// Result of actually running the answer, when the task has an executable check.
    public var passed: Bool?
    /// Hidden tests passed out of the total, for partial credit.
    public var testsPassed: Int?
    public var testsTotal: Int?
}

public struct EvalSummary: Codable, Hashable, Sendable {
    /// 0–100, the mean teacher grade.
    public var score: Double
    public var items: [EvalItem]
    public var tokensPerSecond: Double?
    /// How many answers were really executed, and how many worked.
    public var executed: Int { items.filter { $0.passed != nil }.count }
    /// Share of all hidden tests passed (0–100): moves when answers get closer, long before whole problems flip.
    public var testShare: Double? {
        let total = items.compactMap(\.testsTotal).reduce(0, +)
        return total == 0 ? nil : Double(items.compactMap(\.testsPassed).reduce(0, +)) / Double(total) * 100
    }
    public var working: Int { items.filter { $0.passed == true }.count }
}

public struct LossPoint: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { iter }
    public var iter: Int
    public var loss: Double
}

public struct TrainConfig: Codable, Hashable, Sendable {
    public var iters = 200
    /// When true, iterations are derived from the dataset size (about three passes).
    public var autoIters = true
    public var batchSize = 2
    public var numLayers = 8
    public var learningRate = 1e-4
    public var maxSeqLength = 1024
    /// lora | dora | full
    public var fineTuneType = "lora"
    public var fuse = true
    public var evaluate = true
    public init() {}
}

public struct TrainRun: Codable, Identifiable, Sendable {
    public var id: String = String(UUID().uuidString.prefix(8))
    /// finetune | coach
    public var kind = "finetune"
    public var modelName: String
    public var modelPath: String
    public var dataset: String
    public var teacher: String = ""
    public var config = TrainConfig()
    public var startedAt = Date()
    public var finishedAt: Date?
    public var status = "running"
    public var error: String?
    public var loss: [LossPoint] = []
    public var valLoss: [LossPoint] = []
    public var peakMemoryGB: Double?
    public var bestIter: Int?
    public var baseline: EvalSummary?
    public var after: EvalSummary?
    public var adapterPath: String?
    public var fusedPath: String?
    public var tunedPrompt: String?
    public var promptHistory: [PromptRound] = []
    /// Code Gym rounds and settings, for runs of kind "gym".
    public var gym: [GymRound]?
    public var gymConfig: GymConfig?
    /// The last saved state of a fine-tune that did not finish, and the iteration it was saved at.
    public var checkpoint: String?
    public var checkpointIter: Int?
    /// Set on a run that carried on another one: its id.
    public var continues: String?
    /// The process doing the training, so a run cut off by a crash is not shown as running for ever.
    public var pid: Int32?
    public var canContinue: Bool { kind == "finetune" && ["stopped", "failed", "interrupted"].contains(status) && checkpointIter != nil && checkpoint.map { FileManager.default.fileExists(atPath: $0) } == true }

    public struct PromptRound: Codable, Hashable, Sendable, Identifiable {
        public var id: Int { round }
        public var round: Int
        public var prompt: String
        public var score: Double
        public var why: String
    }

    public init(modelName: String, modelPath: String, dataset: String) {
        self.modelName = modelName; self.modelPath = modelPath; self.dataset = dataset
        pid = ProcessInfo.processInfo.processIdentifier
    }

    public var gain: Double? {
        guard let b = baseline?.score, let a = after?.score else { return nil }
        return a - b
    }
}

public final class Brain: @unchecked Sendable {
    public let root: URL
    private let fm = FileManager.default
    private let lock = NSLock()

    public init(root: URL) {
        self.root = root
        for sub in ["datasets", "runs", "adapters", "knowledge"] {
            try? fm.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
    }

    private var encoder: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
    private var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    public func datasetDir(_ id: String) -> URL { root.appendingPathComponent("datasets/\(id)", isDirectory: true) }
    public var notesURL: URL { root.appendingPathComponent("notes.md") }

    public var notes: String {
        get { (try? String(contentsOf: notesURL, encoding: .utf8)) ?? "" }
        set { try? newValue.write(to: notesURL, atomically: true, encoding: .utf8) }
    }

    public func remember(_ note: String) {
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(10)
        notes = notes + (notes.isEmpty || notes.hasSuffix("\n") ? "" : "\n") + "- [\(stamp)] \(note)\n"
    }

    // Datasets

    public func datasets() -> [DatasetInfo] {
        let dirs = (try? fm.contentsOfDirectory(at: root.appendingPathComponent("datasets"), includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir -> DatasetInfo? in
            guard let d = try? Data(contentsOf: dir.appendingPathComponent("dataset.json")), var info = try? decoder.decode(DatasetInfo.self, from: d) else { return nil }
            let all = traces(info.id)
            info.trainCount = all.filter { $0.split == "train" }.count
            info.evalCount = all.count - info.trainCount
            return info
        }.sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func createDataset(name: String, goal: String, teacher: String) -> DatasetInfo {
        var id = Fmt.safeName(name).lowercased()
        if id.isEmpty { id = "dataset" }
        if fm.fileExists(atPath: datasetDir(id).path) { id += "-" + UUID().uuidString.prefix(4).lowercased() }
        let info = DatasetInfo(id: id, name: name, goal: goal, teacher: teacher)
        save(info)
        return info
    }

    public func save(_ info: DatasetInfo) {
        try? fm.createDirectory(at: datasetDir(info.id), withIntermediateDirectories: true)
        if let d = try? encoder.encode(info) { try? d.write(to: datasetDir(info.id).appendingPathComponent("dataset.json")) }
    }

    public func deleteDataset(_ id: String) { try? fm.trashItem(at: datasetDir(id), resultingItemURL: nil) }

    public func traces(_ dataset: String) -> [Trace] {
        guard let text = try? String(contentsOf: datasetDir(dataset).appendingPathComponent("traces.jsonl"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? decoder.decode(Trace.self, from: Data($0.utf8)) }
    }

    /// Appends one trace immediately, so an interrupted build keeps everything produced so far.
    public func append(_ trace: Trace, to dataset: String) {
        guard let d = try? encoder.encode(trace), var line = String(data: d, encoding: .utf8) else { return }
        line += "\n"
        lock.lock(); defer { lock.unlock() }
        let url = datasetDir(dataset).appendingPathComponent("traces.jsonl")
        if let fh = try? FileHandle(forWritingTo: url) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: Data(line.utf8))
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    public func remove(traceID: String, from dataset: String) {
        let kept = traces(dataset).filter { $0.id != traceID }
        let text = kept.compactMap { (try? encoder.encode($0)).flatMap { String(data: $0, encoding: .utf8) } }.joined(separator: "\n")
        try? (text.isEmpty ? "" : text + "\n").write(to: datasetDir(dataset).appendingPathComponent("traces.jsonl"), atomically: true, encoding: .utf8)
    }

    /// Writes mlx-lm chat-format train/valid files. Returns (train, valid) counts.
    public func exportTrainingFiles(_ dataset: String, to dir: URL) throws -> (Int, Int) {
        let all = traces(dataset)
        let train = all.filter { $0.split == "train" }
        var valid = all.filter { $0.split != "train" }
        guard train.count >= 2 else { throw QAIError("This dataset needs at least two training examples.") }
        if valid.isEmpty { valid = Array(train.suffix(max(1, train.count / 10))) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(_ items: [Trace], _ name: String) throws {
            let lines = try items.map { t -> String in
                let obj: [String: Any] = ["messages": [["role": "user", "content": t.prompt], ["role": "assistant", "content": t.answer]]]
                return String(data: try JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
            }
            try (lines.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write(train, "train.jsonl")
        try write(valid, "valid.jsonl")
        return (train.count, valid.count)
    }

    // Runs

    public func runs() -> [TrainRun] {
        let files = (try? fm.contentsOfDirectory(at: root.appendingPathComponent("runs"), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { try? decoder.decode(TrainRun.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public func save(_ run: TrainRun) {
        if let d = try? encoder.encode(run) { try? d.write(to: root.appendingPathComponent("runs/\(run.id).json")) }
    }

    public func deleteRun(_ id: String) { try? fm.removeItem(at: root.appendingPathComponent("runs/\(id).json")) }

    /// Tuned system prompts produced by coaching, keyed by model path.
    public func tunedPrompt(for modelPath: String) -> String? {
        runs().first { $0.kind == "coach" && $0.modelPath == modelPath && $0.tunedPrompt != nil }?.tunedPrompt
    }
}

// MARK: - Teacher: the frontier model that organises training

public enum TrainEvent: Sendable {
    case stage(String)
    case progress(Double?, String)
    case log(String)
    case trace(Trace)
    case loss(train: LossPoint?, val: LossPoint?, peakGB: Double?)
    case eval(EvalSummary, phase: String)
    case ai(String)
    case round(GymRound)
}

public enum Teacher {
    static let answerSystem = """
    You are a frontier teacher model writing gold-standard answers that will be used to fine-tune a much smaller local model. \
    Answer exactly as the ideal assistant would answer the user: correct, complete and directly usable. When code is asked for, give working code in fenced blocks. \
    No preamble about being a teacher, no questions back, no JSON wrapper. Stay focused — about 400 words unless the task truly needs more.
    """

    struct Curriculum: Decodable { var skills: [String]?; @Lossy var tasks: [Task] }
    /// Models return rubrics and tests as a string or a list of strings; accept both.
    struct Task: Decodable {
        var skill: String?, prompt: String, rubric: String?, language: String?, test: String?
        enum K: String, CodingKey { case skill, prompt, task, request, rubric, language, test }
        init(from d: Decoder) throws {
            let c = try d.container(keyedBy: K.self)
            func text(_ k: K) -> String? {
                if let s = try? c.decode(String.self, forKey: k) { return s }
                return (try? c.decode([String].self, forKey: k))?.joined(separator: "\n")
            }
            guard let p = text(.prompt) ?? text(.task) ?? text(.request) else { throw DecodingError.keyNotFound(K.prompt, .init(codingPath: [], debugDescription: "")) }
            prompt = p; skill = text(.skill); rubric = text(.rubric); language = text(.language); test = text(.test)
        }
    }
    struct Pairs: Decodable { @Lossy var pairs: [Pair]; struct Pair: Decodable { var prompt: String; var answer: String; var skill: String? } }
    struct Grades: Decodable { @Lossy var grades: [Grade]; struct Grade: Decodable { var id: Int; var score: Double; var notes: String? } }
    struct Improved: Decodable { var systemPrompt: String; var why: String? }

    /// Teacher designs tasks, then answers each one. Every trace is saved the moment it exists.
    /// With several teachers, the first designs the curriculum and all of them share the answering.
    public static func buildDataset(teachers: [AIClient], brain: Brain, dataset: DatasetInfo, trainCount: Int, evalCount: Int, focus: String = "", concurrency: Int = 3, emit: @escaping @Sendable (TrainEvent) -> Void) async throws {
        guard let ai = teachers.first else { throw QAIError("Connect an AI to act as the teacher.") }
        var info = dataset
        emit(.stage("Designing the curriculum"))
        var tasks: [(Task, String)] = []
        let existing = brain.traces(info.id).map(\.prompt)
        for (split, wanted) in [("train", trainCount), ("eval", evalCount)] where wanted > 0 {
            var got = 0
            while got < wanted {
                try _Concurrency.Task.checkCancellation()
                let n = min(12, wanted - got)
                emit(.progress(Double(tasks.count) / Double(max(1, trainCount + evalCount)) * 0.15, "\(ai.config.kind.title) is writing \(split == "eval" ? "held-out evaluation" : "training") tasks (\(got)/\(wanted))"))
                let avoid = (existing + tasks.map(\.0.prompt)).suffix(40).map { "- " + String($0.prefix(90)) }.joined(separator: "\n")
                let prompt = """
                Design \(n) \(split == "eval" ? "held-out EVALUATION" : "TRAINING") tasks for fine-tuning a small local model.

                GOAL — what the user wants the local model to get better at:
                \(info.goal)
                \(focus.isEmpty ? "" : "\nFOCUS THIS BATCH ON (where the model is weakest right now):\n\(focus)\n")
                Requirements:
                - Each task is a realistic user request a person would actually type, self-contained, answerable without tools or the internet.
                - Cover the skills the goal implies, from easy to hard; vary format (write code, fix a bug, explain, plan, convert, review).
                - Prefer tasks whose answers can be judged as working / not working.
                \(split == "eval" ? "- These test the same skills as training but must be different problems." : "")
                \(avoid.isEmpty ? "" : "Do not repeat these existing tasks:\n\(avoid)")

                - When a task asks for Python or JavaScript code that can be checked automatically, also give "language" ("python" or "js") and "test": a few assertions that run directly after the answer's code (standard library only, no network or files, must name the exact function the prompt asks for). Otherwise leave both null.

                Reply with JSON: {"skills": ["<skill names>"], "tasks": [{"skill": "<skill>", "prompt": "<the user request>", "rubric": "<2-3 concrete things a correct answer must contain>", "language": null, "test": null}]}
                """
                var curriculum: Curriculum?, why = ""
                for _ in 0..<3 where curriculum == nil {
                    do {
                        let c = try JSONExtract.decode(Curriculum.self, from: try await ai.complete(system: AIPrompts.system, prompt: prompt))
                        if c.tasks.contains(where: { $0.prompt.count > 8 }) { curriculum = c } else { why = "It returned no usable tasks." }
                    } catch is CancellationError { throw CancellationError() } catch { why = error.localizedDescription }
                }
                guard var c = curriculum else { throw QAIError("\(ai.config.kind.title) could not design the lessons. \(why)") }
                c.tasks = c.tasks.filter { $0.prompt.count > 8 }
                for s in c.skills ?? [] where !info.skills.contains(s) { info.skills.append(s) }
                for t in c.tasks.prefix(n) { tasks.append((t, split)) }
                got += min(n, c.tasks.count)
            }
        }
        info.teacher = teachers.map(\.name).joined(separator: ", ")
        brain.save(info)

        emit(.stage("Writing golden answers"))
        let total = tasks.count
        let done = Box(0)
        let failures = Box<[String]>([])
        try await withThrowingTaskGroup(of: Void.self) { group in
            var next = 0
            func add(_ group: inout ThrowingTaskGroup<Void, Error>) {
                guard next < tasks.count else { return }
                let (task, split) = tasks[next]
                let writer = teachers[next % teachers.count]
                next += 1
                group.addTask {
                    var answer: String
                    do { answer = try await writer.complete(system: answerSystem, prompt: task.prompt) }
                    catch is CancellationError { throw CancellationError() }
                    catch {  // one lost answer must not sink the whole set
                        failures.value.append(error.localizedDescription)
                        if failures.value.count > max(3, total / 3) { throw error }
                        emit(.log("\(writer.config.kind.title) could not answer one task: \(error.localizedDescription.prefix(160))"))
                        return
                    }
                    var test = (task.test ?? "").isEmpty ? nil : task.test
                    if let check = test {  // a gold answer that fails its own test is not gold
                        let lang = task.language ?? "python"
                        if var o = await CodeCheck.run(answer: answer, test: check, language: lang) {
                            if !o.passed {
                                let fix = "\(task.prompt)\n\nYour previous answer failed this check:\n\(check)\n\nOutput:\n\(o.output)\n\nGive the corrected, complete answer (or keep your code if the check itself is wrong)."
                                if let again = try? await writer.complete(system: answerSystem, prompt: fix), let o2 = await CodeCheck.run(answer: again, test: check, language: lang) {
                                    o = o2
                                    if o2.passed { answer = again }
                                }
                            }
                            if !o.passed { test = nil; emit(.log("Dropped an unreliable check (\(o.output.suffix(120))) for: \(task.prompt.prefix(80))")) }
                        } else { test = nil }
                    }
                    var trace = Trace(skill: task.skill ?? "general", prompt: task.prompt, answer: answer, rubric: task.rubric ?? "", split: split, source: "teacher:\(writer.config.kind.rawValue)")
                    trace.test = test; trace.language = test == nil ? nil : (task.language ?? "python")
                    brain.append(trace, to: info.id)
                    done.value += 1
                    emit(.trace(trace))
                    emit(.progress(0.15 + 0.85 * Double(done.value) / Double(total), "Golden answer \(done.value) of \(total)"))
                }
            }
            for _ in 0..<max(1, concurrency) { add(&group) }
            while try await group.next() != nil { add(&group) }
        }
        if done.value == 0 { throw QAIError("The teacher could not answer any task. \(failures.value.first ?? "")") }
    }

    /// Turns user-supplied files into traces. JSONL is imported as-is; prose and code are converted by the teacher.
    public static func ingest(files: [URL], ai: AIClient?, brain: Brain, dataset: DatasetInfo, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> Int {
        var added = 0
        for file in files {
            try _Concurrency.Task.checkCancellation()
            guard let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty else { continue }
            let source = "user:\(file.lastPathComponent)"
            if file.pathExtension.lowercased() == "jsonl" || file.pathExtension.lowercased() == "json" {
                for line in text.split(separator: "\n") {
                    guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                    var prompt: String?, answer: String?
                    if let msgs = obj["messages"] as? [[String: Any]] {
                        prompt = msgs.last { ($0["role"] as? String) == "user" }?["content"] as? String
                        answer = msgs.last { ($0["role"] as? String) == "assistant" }?["content"] as? String
                    } else {
                        let p = (obj["prompt"] ?? obj["instruction"] ?? obj["question"] ?? obj["input"]) as? String
                        let extra = (obj["instruction"] != nil ? obj["input"] as? String : nil).map { $0.isEmpty ? "" : "\n\n" + $0 } ?? ""
                        prompt = p.map { $0 + extra }
                        answer = (obj["completion"] ?? obj["output"] ?? obj["answer"] ?? obj["response"]) as? String
                    }
                    guard let p = prompt, let a = answer, !p.isEmpty, !a.isEmpty else { continue }
                    let t = Trace(skill: "user data", prompt: p, answer: a, source: source)
                    brain.append(t, to: dataset.id); emit(.trace(t)); added += 1
                }
                continue
            }
            guard let ai else { throw QAIError("Connect an AI to convert documents into training examples. JSONL files can be imported without one.") }
            let chunks = stride(from: 0, to: min(text.count, 60_000), by: 3000).map { i -> String in
                let s = text.index(text.startIndex, offsetBy: i)
                return String(text[s..<(text.index(s, offsetBy: 3000, limitedBy: text.endIndex) ?? text.endIndex)])
            }
            for (i, chunk) in chunks.enumerated() {
                try _Concurrency.Task.checkCancellation()
                emit(.progress(Double(i) / Double(chunks.count), "\(ai.config.kind.title) is turning \(file.lastPathComponent) into examples (\(i + 1)/\(chunks.count))"))
                let prompt = """
                Turn this material from the user into training examples for a small local model. Goal of the training: \(dataset.goal)

                MATERIAL (\(file.lastPathComponent), part \(i + 1) of \(chunks.count)):
                \(chunk)

                Write 3 to 5 examples grounded in the material: a realistic user request, and the ideal answer using what the material teaches (include code when the material is code). Skip boilerplate and anything that looks like a secret or personal data.
                Reply with JSON: {"pairs": [{"skill": "<short skill name>", "prompt": "<user request>", "answer": "<ideal answer>"}]}
                """
                guard let reply = try? await ai.complete(system: AIPrompts.system, prompt: prompt), let pairs = try? JSONExtract.decode(Pairs.self, from: reply) else { continue }
                for p in pairs.pairs where !p.prompt.isEmpty && !p.answer.isEmpty {
                    let t = Trace(skill: p.skill ?? "user data", prompt: p.prompt, answer: p.answer, source: source)
                    brain.append(t, to: dataset.id); emit(.trace(t)); added += 1
                }
            }
        }
        return added
    }

    /// Runs the student on held-out tasks, then has the teacher grade every answer.
    public static func evaluate(ai: AIClient?, model: URL, format: ModelFormat, adapter: String? = nil, systemPrompt: String? = nil, tasks: [Trace], phase: String, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> EvalSummary {
        guard !tasks.isEmpty else { throw QAIError("This dataset has no held-out evaluation tasks.") }
        var options = ModelServer.Options(contextSize: 4096)
        options.adapterPath = adapter
        let server = ModelServer(modelURL: model, format: format, options: options)
        emit(.progress(nil, "Loading the student model"))
        try await server.start()
        var items: [EvalItem] = []
        var speeds: [Double] = []
        do {
            for (i, t) in tasks.enumerated() {
                try _Concurrency.Task.checkCancellation()
                emit(.progress(Double(i) / Double(tasks.count) * 0.6, "\(phase): student answering task \(i + 1) of \(tasks.count)"))
                var msgs: [ChatMessage] = []
                if let s = systemPrompt, !s.isEmpty { msgs.append(ChatMessage(role: "system", content: s)) }
                msgs.append(ChatMessage(role: "user", content: t.prompt))
                let r = try await ChatClient.complete(server: server, messages: msgs, params: ChatParams(temperature: 0, topP: 1, maxTokens: 2048, seed: 7))
                items.append(EvalItem(traceID: t.id, skill: t.skill, prompt: t.prompt, answer: r.text))
                if let s = r.tokensPerSecond { speeds.append(s) }
            }
        } catch { server.stop(); throw error }
        server.stop()

        for i in items.indices {  // run what can be run
            guard let t = tasks.first(where: { $0.id == items[i].traceID }), let test = t.test else { continue }
            emit(.progress(0.6, "\(phase): running the student's code for task \(i + 1)"))
            guard let o = await CodeCheck.run(answer: items[i].answer, test: test, language: t.language ?? "python") else { continue }
            items[i].passed = o.passed
            if ai == nil { items[i].score = o.passed ? 10 : 0 }
            items[i].notes = o.passed ? "Ran and passed its check" : "Did not work: \(o.output.split(separator: "\n").last.map(String.init) ?? "failed")"
        }

        if let ai {
            let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
            for start in stride(from: 0, to: items.count, by: 4) {
                try _Concurrency.Task.checkCancellation()
                let batch = Array(items[start..<min(items.count, start + 4)])
                emit(.progress(0.6 + 0.4 * Double(start) / Double(items.count), "\(phase): \(ai.config.kind.title) is grading answers \(start + 1)–\(start + batch.count)"))
                let body = batch.enumerated().map { i, item -> String in
                    let t = byID[item.traceID]
                    let ran = item.passed.map { $0 ? "\nEXECUTION: the code ran and passed its test." : "\nEXECUTION: the code FAILED its test (\(item.notes ?? ""))." } ?? ""
                    return "ITEM \(i + 1)\(ran)\nTASK: \(String(item.prompt.prefix(900)))\nMUST CONTAIN: \(t?.rubric ?? "")\nGOLD ANSWER: \(String((t?.answer ?? "").prefix(1200)))\nSTUDENT ANSWER: \(String(item.answer.prefix(1500)))"
                }.joined(separator: "\n\n")
                let prompt = """
                Grade a small local model's answers against your gold answers. Score each 0–10 for whether the answer is correct and would actually work for the user (10 = as good as the gold answer, 5 = partly right or needs fixing, 0 = wrong, empty or off-topic). Judge substance, not wording.

                \(body)

                Reply with JSON: {"grades": [{"id": <item number>, "score": <0-10>, "notes": "<one short sentence>"}]}
                """
                var graded: Grades?, why = ""
                for _ in 0..<3 where graded == nil {
                    do { graded = try JSONExtract.decode(Grades.self, from: try await ai.complete(system: AIPrompts.system, prompt: prompt)) }
                    catch is CancellationError { throw CancellationError() }
                    catch { why = error.localizedDescription; try await _Concurrency.Task.sleep(nanoseconds: 2_000_000_000) }
                }
                // An ungraded answer is not a zero: treating it as one would throw away good training.
                guard let g = graded, Set(g.grades.map(\.id)).isSuperset(of: 1...batch.count) else { throw QAIError("\(ai.config.kind.title) could not grade the answers. \(why)") }
                do {
                    for grade in g.grades where grade.id >= 1 && grade.id <= batch.count {
                        let k = start + grade.id - 1
                        var s = min(10, max(0, grade.score))
                        if items[k].passed == false { s = min(s, 4) }   // real results outrank opinions
                        if items[k].passed == true { s = max(s, 7) }
                        items[k].score = s
                        items[k].notes = [items[k].passed.map { $0 ? "✓ ran" : "✗ failed to run" }, grade.notes].compactMap { $0 }.joined(separator: " — ")
                    }
                }
            }
        }
        let scored = items.compactMap(\.score)
        let summary = EvalSummary(score: scored.isEmpty ? 0 : scored.reduce(0, +) / Double(scored.count) * 10, items: items, tokensPerSecond: speeds.isEmpty ? nil : speeds.reduce(0, +) / Double(speeds.count))
        emit(.eval(summary, phase: phase))
        return summary
    }

    static func improvePrompt(ai: AIClient, goal: String, current: String, eval: EvalSummary) async throws -> Improved {
        let worst = eval.items.sorted { ($0.score ?? 0) < ($1.score ?? 0) }.prefix(5).map {
            "TASK: \(String($0.prompt.prefix(400)))\nSTUDENT (score \(Int($0.score ?? 0))/10): \(String($0.answer.prefix(500)))\nGRADER NOTE: \($0.notes ?? "")"
        }.joined(separator: "\n\n")
        let prompt = """
        You are coaching a small, heavily quantized local model by rewriting its system prompt. It cannot be retrained — only the system prompt changes.

        GOAL: \(goal)
        CURRENT SYSTEM PROMPT:
        \(current.isEmpty ? "(none)" : current)
        CURRENT SCORE: \(Int(eval.score))/100

        ITS WEAKEST ANSWERS:
        \(worst)

        Write a better system prompt. Small models follow short, concrete rules: prefer a numbered checklist, explicit output formats, one compact worked example if it helps, and guards against the specific mistakes above. Keep it under 260 words.
        Reply with JSON: {"system_prompt": "<the new system prompt>", "why": "<one sentence on what you changed>"}
        """
        return try JSONExtract.decode(Improved.self, from: try await ai.complete(system: AIPrompts.system, prompt: prompt))
    }
}

// MARK: - Training runs

public enum Trainer {
    /// The newest numbered checkpoint of a run. mlx-lm writes one at every save interval.
    static func lastCheckpoint(_ brain: Brain, _ id: String) -> (file: URL, iter: Int)? {
        let fm = FileManager.default, root = brain.root.appendingPathComponent("adapters")
        guard let dir = ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).first(where: { $0.lastPathComponent.hasSuffix("-" + id) }) else { return nil }
        return ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).compactMap { f in
            f.lastPathComponent.firstMatch(#"^(\d{7})_adapters\.safetensors$"#).flatMap(Int.init).map { (f, $0) }
        }.max { $0.1 < $1.1 }
    }

    /// Runs whose process is gone were cut off by a crash or a restart. Says so, and finds what can be carried on.
    public static func markInterrupted(_ brain: Brain) {
        for var run in brain.runs() where run.status == "running" {
            if let p = run.pid, p != ProcessInfo.processInfo.processIdentifier, kill(p, 0) == 0 { continue }
            if run.pid == nil, Date().timeIntervalSince(run.startedAt) < 86_400 { continue }   // from an older version: only when it is surely over
            run.status = "interrupted"; run.finishedAt = run.finishedAt ?? Date()
            let before = brain.runs().first { $0.id == run.continues }?.checkpointIter ?? 0
            if run.kind == "finetune", run.adapterPath == nil, let c = lastCheckpoint(brain, run.id) { run.checkpoint = c.file.path; run.checkpointIter = before + c.iter }
            brain.save(run)
        }
    }

    /// Full teacher-led fine-tune: baseline eval → LoRA training → post eval → fuse into a new model.
    public static func fineTune(ai: AIClient?, brain: Brain, model: SourceModel, dataset: DatasetInfo, config: TrainConfig, outputRoot: URL, customPython: String? = nil, resumeAdapter: String? = nil, knownBaseline: EvalSummary? = nil, continuing: TrainRun? = nil, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> TrainRun {
        guard model.format != .gguf else {
            throw QAIError("Fine-tuning runs on MLX or Safetensors models. For a GGUF model, use Coach (prompt training), or fine-tune its MLX/Safetensors original and quantize the result.")
        }
        guard let rt = await Engines.detectMLX(customPython: customPython) else { throw QAIError("Fine-tuning needs the MLX runtime. Open Settings → Engines to install it.") }
        var run = TrainRun(modelName: model.name, modelPath: model.url.path, dataset: dataset.id)
        run.config = config
        run.teacher = ai?.name ?? ""
        let done = continuing?.checkpointIter ?? 0   // iterations an earlier, unfinished run already did
        run.continues = continuing?.id
        brain.save(run)
        let lossBox = Box<[LossPoint]>([]), valBox = Box<[LossPoint]>([])
        /// The curves so far, with those of the run being carried on in front.
        let curves: @Sendable () -> ([LossPoint], [LossPoint]) = {
            ((continuing?.loss.filter { $0.iter <= done } ?? []) + lossBox.value,
             (continuing?.valLoss.filter { $0.iter <= done } ?? []) + valBox.value.map { LossPoint(iter: $0.iter + done, loss: $0.loss) })
        }
        func finish(_ status: String, _ error: String? = nil) {
            if run.loss.isEmpty { (run.loss, run.valLoss) = curves() }
            run.status = status; run.error = error ?? run.error; run.finishedAt = Date()
            if status != "done", run.adapterPath == nil, let c = Trainer.lastCheckpoint(brain, run.id) { run.checkpoint = c.file.path; run.checkpointIter = done + c.iter }
            brain.save(run)
        }
        do {
            let fm = FileManager.default
            let dataDir = brain.root.appendingPathComponent("runs/\(run.id)-data", isDirectory: true)
            let (nTrain, nValid) = try brain.exportTrainingFiles(dataset.id, to: dataDir)
            defer { try? fm.removeItem(at: dataDir) }
            let evalTasks = brain.traces(dataset.id).filter { $0.split != "train" }
            let adapter = brain.root.appendingPathComponent("adapters/\(Pipeline.cleanBaseName(model))-\(dataset.id)-\(run.id)", isDirectory: true)

            if let knownBaseline = knownBaseline ?? continuing?.baseline { run.baseline = knownBaseline }
            else if config.evaluate, !evalTasks.isEmpty {
                emit(.stage("Measuring the model before training"))
                run.baseline = try await Teacher.evaluate(ai: ai, model: model.url, format: .mlx, tasks: evalTasks, phase: "Before", emit: emit)
                brain.save(run)
            }

            emit(.stage(done > 0 ? "Carrying on from iteration \(done)" : "Fine-tuning on \(nTrain) golden traces"))
            let planned = config.autoIters ? min(2000, max(16, nTrain * 3 / max(1, min(config.batchSize, nTrain)))) : max(10, config.iters)
            let iters = done > 0 ? max(2, planned - done) : planned
            let report = max(1, min(10, iters / 40))
            let evalEvery = max(2, iters / 8)
            let batch = max(1, min(config.batchSize, nTrain, nValid))  // mlx-lm needs at least one full batch in each split
            guard let script = Engines.resources?.appendingPathComponent("qai_train.py") else { throw QAIError("The training script is missing from this copy of Quantize AI.") }
            let args = [script.path, "--model", model.url.path, "--train", "--data", dataDir.path,
                        "--fine-tune-type", config.fineTuneType, "--iters", "\(iters)", "--batch-size", "\(batch)",
                        "--num-layers", "\(min(config.numLayers, max(1, model.layerCount)))", "--learning-rate", "\(config.learningRate)",
                        "--max-seq-length", "\(config.maxSeqLength)", "--adapter-path", adapter.path, "--mask-prompt",
                        "--steps-per-report", "\(report)", "--steps-per-eval", "\(evalEvery)",
                        "--val-batches", "\(max(1, min(5, nValid / batch)))", "--save-every", "\(evalEvery)", "--grad-checkpoint"]
                + ((continuing?.checkpoint ?? resumeAdapter.map { $0 + "/adapters.safetensors" }).map { ["--resume-adapter-file", $0] } ?? [])
            emit(.log("$ python " + args.joined(separator: " ")))
            let peak = Box<Double?>(nil), record = run
            let r = try await ProcessRunner.run(rt.python, args: args, env: ToolLocator.environment(extra: ["PYTHONUNBUFFERED": "1"])) { line, _ in
                if line.hasPrefix("QAI "), let d = line.dropFirst(4).data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let it = (o["iter"] as? NSNumber)?.intValue, let l = (o["loss"] as? NSNumber)?.doubleValue {
                    let p = LossPoint(iter: it + done, loss: l)
                    if (o["event"] as? String) == "train" {
                        lossBox.value.append(p)
                        if let m = (o["peak"] as? NSNumber)?.doubleValue, m > 0 { peak.value = m }
                        emit(.loss(train: p, val: nil, peakGB: peak.value))
                        emit(.progress(Double(it + done) / Double(iters + done), "Iteration \(it + done) of \(iters + done) · loss \(String(format: "%.3f", l))"))
                    } else {
                        valBox.value.append(LossPoint(iter: it, loss: l))   // counted from this process's start, as its checkpoint files are
                        var soFar = record; (soFar.loss, soFar.valLoss) = curves(); soFar.peakMemoryGB = peak.value
                        brain.save(soFar)   // so a crash keeps the curves as well as the checkpoint
                        emit(.loss(train: nil, val: p, peakGB: peak.value))
                    }
                } else if line.contains("Error") || line.contains("Trainable parameters") { emit(.log(line)) }
            }
            (run.loss, run.valLoss) = curves()
            run.peakMemoryGB = peak.value
            guard r.exitCode == 0, fm.fileExists(atPath: adapter.appendingPathComponent("adapters.safetensors").path) else {
                let why = r.combined.split(separator: "\n").suffix(4).joined(separator: "\n")
                let saved = Trainer.lastCheckpoint(brain, run.id).map { " It was saved at iteration \($0.iter + done), so you can carry on from there." } ?? ""
                throw QAIError("Training stopped early." + saved + "\n" + (Explain.reason(r.combined).map { $0 + "\n" } ?? "") + why)
            }
            // Keep the checkpoint with the lowest validation loss, not simply the last one (guards against overfitting).
            if let low = valBox.value.filter({ $0.iter > 1 }).min(by: { $0.loss < $1.loss }),
               let best = [low.iter, low.iter + 1].map({ LossPoint(iter: $0, loss: low.loss) }).first(where: { fm.fileExists(atPath: adapter.appendingPathComponent(String(format: "%07d_adapters.safetensors", $0.iter)).path) }), best.iter < iters {
                let ckpt = adapter.appendingPathComponent(String(format: "%07d_adapters.safetensors", best.iter))
                if fm.fileExists(atPath: ckpt.path) {
                    try? fm.removeItem(at: adapter.appendingPathComponent("adapters.safetensors"))
                    try? fm.copyItem(at: ckpt, to: adapter.appendingPathComponent("adapters.safetensors"))
                    run.bestIter = best.iter + done
                    emit(.ai("Validation loss was lowest at iteration \(best.iter + done) of \(iters + done); using that checkpoint to avoid overfitting."))
                }
            }
            for f in (try? fm.contentsOfDirectory(at: adapter, includingPropertiesForKeys: nil)) ?? [] where f.lastPathComponent.range(of: #"^\d{7}_adapters"#, options: .regularExpression) != nil { try? fm.removeItem(at: f) }
            run.adapterPath = adapter.path
            brain.save(run)
            if var old = continuing {   // its checkpoint has been used; keep the record, without offering to continue it again
                old.checkpoint = nil; old.checkpointIter = nil; brain.save(old)
            }

            if config.evaluate, !evalTasks.isEmpty {
                emit(.stage("Measuring the model after training"))
                do { run.after = try await Teacher.evaluate(ai: ai, model: model.url, format: .mlx, adapter: adapter.path, tasks: evalTasks, phase: "After", emit: emit) }
                catch is CancellationError { throw CancellationError() }
                catch { emit(.ai("The trained model could not be graded, so it is kept without a score. \(error.localizedDescription)")); run.error = "Not graded: \(error.localizedDescription)" }
                brain.save(run)
            }

            if config.fuse, let g = run.gain, g < 0 {
                emit(.ai(String(format: "Training made the model worse on held-out tasks (%.0f → %.0f), so it was not saved as a new model. The adapter is kept; try more traces, fewer iterations or a lower learning rate.", run.baseline?.score ?? 0, run.after?.score ?? 0)))
            } else if config.fuse {
                emit(.stage("Saving the trained model"))
                run.fusedPath = await fuse(model: model, adapter: adapter.path, dataset: dataset.id, python: rt.python, outputRoot: outputRoot, emit: emit)
            }
            if run.after == nil, evalTasks.isEmpty == false, config.evaluate { /* not graded: no lesson to record */ }
            else if let g = run.gain {
                brain.remember(String(format: "Fine-tuned %@ on “%@” (%d traces, %d iters): teacher score %.0f → %.0f.", model.name, dataset.name, nTrain, iters, run.baseline?.score ?? 0, run.after?.score ?? 0) + (g < 0 ? " It got worse — try fewer iterations or a lower learning rate." : ""))
            }
            finish("done")
            return run
        } catch is CancellationError {
            finish("stopped"); throw CancellationError()
        } catch {
            finish("failed", error.localizedDescription); throw error
        }
    }

    /// Self-improving loop: find the weakest skills, have the teachers write lessons for exactly those, train, keep only real gains.
    public static func campaign(judge: AIClient, teachers: [AIClient], brain: Brain, model: SourceModel, dataset: DatasetInfo, config: TrainConfig, rounds: Int, tracesPerRound: Int, outputRoot: URL, customPython: String? = nil, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> TrainRun {
        let evalTasks = brain.traces(dataset.id).filter { $0.split != "train" }
        guard !evalTasks.isEmpty else { throw QAIError("A campaign needs held-out tasks to measure progress. Add some to this dataset.") }
        emit(.stage("Measuring the starting point"))
        var best = try await Teacher.evaluate(ai: judge, model: model.url, format: .mlx, tasks: evalTasks, phase: "Before", emit: emit)
        let start = best
        var bestAdapter: String?, bestRun: TrainRun?
        for round in 1...max(1, rounds) {
            try _Concurrency.Task.checkCancellation()
            // Only skill names and grader notes reach the teacher — never the held-out questions themselves.
            let bySkill = Dictionary(grouping: best.items, by: \.skill).mapValues { i in i.compactMap(\.score).reduce(0, +) / Double(max(1, i.compactMap(\.score).count)) }
            let weak = bySkill.sorted { $0.value < $1.value }.prefix(3)
            let notes = best.items.sorted { ($0.score ?? 0) < ($1.score ?? 0) }.prefix(4).compactMap(\.notes)
            let focus = weak.map { String(format: "- %@ (scoring %.0f/10)", $0.key, $0.value) }.joined(separator: "\n") + "\nObserved mistakes: " + notes.joined(separator: "; ")
            emit(.ai("Round \(round): focusing on \(weak.map(\.key).joined(separator: ", "))."))
            emit(.stage("Round \(round) of \(rounds) · writing \(tracesPerRound) targeted lessons"))
            let current = brain.datasets().first { $0.id == dataset.id } ?? dataset
            try await Teacher.buildDataset(teachers: teachers, brain: brain, dataset: current, trainCount: tracesPerRound, evalCount: 0, focus: focus, emit: emit)
            var cfg = config; cfg.fuse = false; cfg.evaluate = true
            let run = try await fineTune(ai: judge, brain: brain, model: model, dataset: dataset, config: cfg, outputRoot: outputRoot, customPython: customPython, resumeAdapter: bestAdapter, knownBaseline: best, emit: emit)
            guard let after = run.after else { throw QAIError("Round \(round) trained, but could not be graded, so the campaign stopped. Its adapter is kept in the Brain. \(run.error ?? "")") }
            if after.score > best.score {
                emit(.ai(String(format: "Round %d improved %.0f → %.0f. Keeping it.", round, best.score, after.score)))
                best = after; bestAdapter = run.adapterPath; bestRun = run
            } else {
                emit(.ai(String(format: "Round %d did not improve on %.0f, so its weights were discarded; the lessons are kept for the next round.", round, best.score)))
            }
        }
        var summary = bestRun ?? TrainRun(modelName: model.name, modelPath: model.url.path, dataset: dataset.id)
        if bestRun != nil { brain.deleteRun(summary.id) }
        summary.id = String(UUID().uuidString.prefix(8)); summary.kind = "campaign"; summary.baseline = start; summary.after = best
        summary.teacher = teachers.map(\.name).joined(separator: ", "); summary.finishedAt = Date(); summary.status = "done"
        if let a = bestAdapter, let rt = await Engines.detectMLX(customPython: customPython) {
            emit(.stage("Saving the trained model"))
            summary.fusedPath = await fuse(model: model, adapter: a, dataset: dataset.id, python: rt.python, outputRoot: outputRoot, emit: emit)
        }
        brain.save(summary)
        brain.remember(String(format: "Campaign on %@ with “%@”: %.0f → %.0f over %d rounds.", model.name, dataset.name, start.score, best.score, rounds))
        return summary
    }

    static func fuse(model: SourceModel, adapter: String, dataset: String, python: URL, outputRoot: URL, emit: @escaping @Sendable (TrainEvent) -> Void) async -> String? {
        emit(.progress(nil, "Fusing the adapter into a standalone model"))
        let base = Pipeline.cleanBaseName(model)
        let out = outputRoot.appendingPathComponent("\(base)/\(base)-MLX-\(Fmt.safeName(dataset))-tuned", isDirectory: true)
        let work = out.deletingLastPathComponent().appendingPathComponent(out.lastPathComponent + ".partial", isDirectory: true)
        let fm = FileManager.default
        try? fm.removeItem(at: work)
        try? fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let f = try? await ProcessRunner.run(python, args: ["-m", "mlx_lm", "fuse", "--model", model.url.path, "--adapter-path", adapter, "--save-path", work.path]), f.exitCode == 0 else {
            emit(.log("Fusing failed; the adapter is still saved."))
            return nil
        }
        // Training an already-tuned model would otherwise overwrite its own source.
        let final = out.standardizedFileURL == model.url.standardizedFileURL ? out.deletingLastPathComponent().appendingPathComponent(out.lastPathComponent + "-2", isDirectory: true) : out
        try? fm.removeItem(at: final)
        try? fm.moveItem(at: work, to: final)
        return final.path
    }

    /// Prompt-only training for any model (including GGUF): the teacher rewrites the system prompt until scores stop improving.
    public static func coach(ai: AIClient, brain: Brain, model: SourceModel, dataset: DatasetInfo, rounds: Int, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> TrainRun {
        var run = TrainRun(modelName: model.name, modelPath: model.url.path, dataset: dataset.id)
        run.kind = "coach"; run.teacher = ai.name
        brain.save(run)
        func finish(_ status: String, _ error: String? = nil) { run.status = status; run.error = error; run.finishedAt = Date(); brain.save(run) }
        do {
            let tasks = brain.traces(dataset.id).filter { $0.split != "train" }
            let format: ModelFormat = model.format == .gguf ? .gguf : .mlx
            emit(.stage("Measuring the model with no coaching"))
            var best = try await Teacher.evaluate(ai: ai, model: model.url, format: format, tasks: tasks, phase: "Round 0", emit: emit)
            run.baseline = best
            var bestPrompt = "", current = "", lastEval = best
            run.promptHistory.append(.init(round: 0, prompt: "", score: best.score, why: "No system prompt"))
            brain.save(run)
            for round in 1...max(1, rounds) {
                try _Concurrency.Task.checkCancellation()
                emit(.stage("Coaching round \(round) of \(rounds)"))
                emit(.progress(nil, "\(ai.config.kind.title) is rewriting the system prompt"))
                let improved = try await Teacher.improvePrompt(ai: ai, goal: dataset.goal, current: current, eval: lastEval)
                current = improved.systemPrompt
                emit(.ai("Round \(round): \(improved.why ?? "new system prompt")"))
                lastEval = try await Teacher.evaluate(ai: ai, model: model.url, format: format, systemPrompt: current, tasks: tasks, phase: "Round \(round)", emit: emit)
                run.promptHistory.append(.init(round: round, prompt: current, score: lastEval.score, why: improved.why ?? ""))
                if lastEval.score > best.score { best = lastEval; bestPrompt = current }
                run.after = best; run.tunedPrompt = bestPrompt.isEmpty ? nil : bestPrompt
                brain.save(run)
            }
            if !bestPrompt.isEmpty { brain.remember(String(format: "Coached %@ on “%@”: system prompt raised the teacher score %.0f → %.0f.", model.name, dataset.name, run.baseline?.score ?? 0, best.score)) }
            finish("done")
            return run
        } catch is CancellationError {
            finish("stopped"); throw CancellationError()
        } catch {
            finish("failed", error.localizedDescription); throw error
        }
    }
}

// MARK: - Agent: lets the connected AI operate the app through tools

public struct AgentTool: Sendable {
    public let name: String
    public let summary: String
    /// Human-readable argument schema, e.g. `{"path": string, "steps": [string]}`.
    public let args: String
    public let run: @Sendable ([String: Any]) async throws -> String
    public init(name: String, summary: String, args: String, run: @escaping @Sendable ([String: Any]) async throws -> String) {
        self.name = name; self.summary = summary; self.args = args; self.run = run
    }
}

public struct AgentStep: Identifiable, Sendable {
    public enum Kind: String, Sendable { case thought, tool, result, final, error, info }
    public let id = UUID()
    public let time = Date()
    public let kind: Kind
    public let title: String
    public let detail: String
    public init(_ kind: Kind, _ title: String, _ detail: String = "") { self.kind = kind; self.title = title; self.detail = detail }
}

public enum AgentRunner {
    struct Reply: Decodable { var thought: String?; var tool: String?; var final: String? }

    /// A plain JSON tool loop, so it works with every provider — CLIs included.
    public static func run(ai: AIClient, goal: String, tools: [AgentTool], context: String, maxSteps: Int = 12, onStep: @escaping @Sendable (AgentStep) -> Void) async throws -> String {
        try await Tracer.span("Agent: " + String(goal.prefix(60)), kind: .run, input: goal, output: { $0 }) {
            try await runUntraced(ai: ai, goal: goal, tools: tools, context: context, maxSteps: maxSteps, onStep: onStep)
        }
    }

    static func runUntraced(ai: AIClient, goal: String, tools: [AgentTool], context: String, maxSteps: Int, role: String? = nil, onStep: @escaping @Sendable (AgentStep) -> Void) async throws -> String {
        let toolList = tools.map { "- \($0.name) \($0.args) — \($0.summary)" }.joined(separator: "\n")
        let system = """
        \(role ?? "You are the operator of Quantize AI, a macOS studio for quantizing, editing, training and running local language models. You act for the user by calling the app's tools, one per turn, until the goal is done.")

        TOOLS
        \(toolList)

        RULES
        - Reply with exactly one JSON object and nothing else.
        - To act: {"thought": "<why, one or two sentences>", "tool": "<tool name>", "args": {…}}
        - When the goal is achieved or cannot be: {"thought": "<brief>", "final": "<what you did and what the user should know, in plain language>"}
        - Look before you act: list or inspect models before using them. Never invent paths — use ones a tool returned.
        - Long operations (quantizing, training) block until they finish and return their results.
        - Do not delete or overwrite the user's original models.
        """
        var transcript = "CURRENT STATE\n\(context)\n\nGOAL\n\(goal)\n"
        for step in 1...max(1, maxSteps) {
            try Task.checkCancellation()
            let next = role != nil && step == maxSteps ? "This is the last step: reply with your final answer now, from the evidence you have." : "Reply with your next JSON object."
            let reply = try await ai.complete(system: system, prompt: transcript + "\nSTEP \(step) of at most \(maxSteps). \(next)")
            // Small local models often just answer. With a custom role that is a usable final answer, not an error.
            // Tool-call markup in some other format is neither: ask again.
            if role != nil, JSONExtract.firstObject(in: reply) == nil, reply.count > 80, !reply.contains("<invoke"), !reply.contains("<tool") { onStep(AgentStep(.final, reply)); return reply }
            guard let json = JSONExtract.firstObject(in: reply), let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                transcript += "\nSTEP \(step): your reply was not valid JSON, so nothing was run. Reply with one JSON object only, as plain text in the form shown above; no other tool-call format works here.\n"
                onStep(AgentStep(.error, "Reply was not valid JSON", String(reply.prefix(300))))
                continue
            }
            if let t = obj["thought"] as? String, !t.isEmpty { onStep(AgentStep(.thought, t)) }
            if let final = obj["final"] as? String {
                onStep(AgentStep(.final, final))
                return final
            }
            guard let name = obj["tool"] as? String, let tool = tools.first(where: { $0.name == name }) else {
                transcript += "\nSTEP \(step): unknown tool “\((obj["tool"] as? String) ?? "")”. Use one of the listed tools.\n"
                onStep(AgentStep(.error, "Unknown tool \((obj["tool"] as? String) ?? "?")"))
                continue
            }
            let args = (obj["args"] as? [String: Any]) ?? [:]
            let argText = (try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            onStep(AgentStep(.tool, name, argText))
            var result: String
            do {
                let input = (try? JSONSerialization.data(withJSONObject: args)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                result = try await Tracer.span(tool.name, kind: .tool, input: input, output: { $0 }) { try await tool.run(args) }
            }
            catch is CancellationError { throw CancellationError() }
            catch { result = "ERROR: \(error.localizedDescription)" }
            onStep(AgentStep(result.hasPrefix("ERROR") ? .error : .result, name, result))
            transcript += "\nSTEP \(step): called \(name) \(argText)\nRESULT: \(String(result.prefix(2400)))\n"
        }
        let msg = "Stopped after \(maxSteps) steps without finishing."
        onStep(AgentStep(.error, msg))
        return msg
    }
}
