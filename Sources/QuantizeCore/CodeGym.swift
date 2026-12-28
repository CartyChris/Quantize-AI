import Foundation

// MARK: - Code Gym: verified coding training
//
// Each round: the teacher writes fresh exercises with hidden tests → the student tries each one several times → every attempt
// is executed → passing attempts become training data as they are (the student learns from its own correct work), and where it
// failed every time, the teacher writes the answer, which must also pass the tests → LoRA fine-tune on everything verified so far
// → optional preference training (correct vs incorrect attempts) → the held-out exam decides whether the round is kept.
// Nothing reaches the training set without passing its tests, and the exam is never trained on.

/// A programming exercise with hidden tests.
public struct CodeTask: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var tier: Int
    public var skill: String
    public var entry: String
    public var prompt: String
    public var tests: String
    public var reference: String?
    /// The student solved it on its own at least once.
    public var selfSolved: Bool?
    public init(id: String = UUID().uuidString, tier: Int = 2, skill: String, entry: String, prompt: String, tests: String, reference: String? = nil) {
        self.id = id; self.tier = tier; self.skill = skill; self.entry = entry; self.prompt = prompt; self.tests = tests; self.reference = reference
    }
}

public enum CodeExam {
    /// The built-in held-out exam: original problems with hidden tests, never used for training.
    public static func builtIn() -> [CodeTask] {
        guard let u = Engines.resources?.appendingPathComponent("coding_exam.json"), let d = try? Data(contentsOf: u),
              let list = try? JSONDecoder().decode([CodeTask].self, from: d) else { return [] }
        return list
    }
}

public struct GymConfig: Codable, Hashable, Sendable {
    public var rounds = 3
    /// New exercises the teacher writes each round.
    public var newTasksPerRound = 24
    /// Attempts per exercise (stops early once it has one correct and one incorrect attempt).
    public var samples = 4
    public var temperature = 0.8
    public var maxTokens = 2048
    /// off | orpo | dpo
    public var preference = "orpo"
    public var useExam = true
    /// Largest share of the training set that may come from the teacher or references when the student has its own correct answers.
    public var teacherShare = 0.5
    /// Extra held-out problems the teacher writes once (never trained on).
    public var teacherExam = 24
    public var fuse = true
    /// Train on a 4-bit copy when the model is too large for memory in full precision (QLoRA).
    public var autoQLoRA = true
    public var teacherConcurrency = 3
    public var train = TrainConfig()
    public init() {
        // mlx-lm's LoRA scale (20) already amplifies updates, so its own default rate is 1e-5; far above that, a small model forgets how to write code.
        train.learningRate = 2e-5; train.numLayers = 16; train.batchSize = 4; train.maxSeqLength = 1536; train.autoIters = true
    }
}

public struct GymRound: Codable, Hashable, Sendable, Identifiable {
    public var id: Int { round }
    public var round: Int
    public var tasks = 0
    public var attempts = 0
    public var passedAttempts = 0
    public var selfSolved = 0
    public var teacherSolved = 0
    public var unsolved = 0
    /// Verified examples in the training set after this round.
    public var examples = 0
    public var pairs = 0
    public var examSFT: Double?
    public var examPrefs: Double?
    /// Share of hidden exam tests passed by the round's best candidate.
    public var examTests: Double?
    public var kept = false
    public var note = ""
    public init(round: Int) { self.round = round }
    public var attemptPassRate: Double { attempts == 0 ? 0 : Double(passedAttempts) / Double(attempts) * 100 }
}

/// How much memory training will need, and what to change when it will not fit.
public enum TrainPlan {
    public struct Estimate: Sendable {
        public var weightsGB: Double
        public var totalGB: Double
        public var fits: Bool
        public var needsQLoRA: Bool
        public var advice: String
    }

    /// The settings, shrunk only as far as needed to fit: batch size first, then sequence length.
    public static func fitted(model: SourceModel, config: TrainConfig, budgetGB: Double) -> (TrainConfig, Estimate) {
        var c = config
        var e = estimate(model: model, config: c, budgetGB: budgetGB)
        while !e.fits {
            if c.batchSize > 1 { c.batchSize = max(1, c.batchSize / 2) }
            else if c.maxSeqLength > 768 { c.maxSeqLength = max(768, c.maxSeqLength * 3 / 4) }
            else { break }
            e = estimate(model: model, config: c, budgetGB: budgetGB)
        }
        if c != config, e.fits { e.advice += " (batch \(c.batchSize), up to \(c.maxSeqLength) tokens per example)" }
        return (c, e)
    }

    public static func estimate(model: SourceModel, config: TrainConfig, budgetGB: Double) -> Estimate {
        let quantized = model.isQuantized || model.bitsPerWeight < 9
        let weights = Double(model.sizeBytes) / 1e9
        let q4 = Double(model.paramCount) * 0.56 / 1e9
        let hidden = Double(max(512, model.embeddingLength)), layers = Double(max(1, model.layerCount)), vocab = Double(max(32_000, model.vocabSize))
        let seq = Double(config.maxSeqLength), batch = Double(max(1, config.batchSize))
        // Gradient checkpointing keeps each block's input, recomputes one block at a time, and holds float32 logits once.
        let act = batch * (seq * hidden * 2 * layers + seq * hidden * 60 + seq * vocab * 6) / 1e9
        func total(_ w: Double) -> Double { w * 1.04 + act + 0.7 }
        let needsQ = !quantized && total(weights) > budgetGB * 0.92 && total(q4) <= budgetGB * 0.92
        let t = needsQ ? total(q4) : total(weights)
        let fits = t <= budgetGB * 0.92
        var advice: String
        if needsQ { advice = String(format: "In full precision this needs about %.0f GB. Training on a 4-bit copy (QLoRA) brings it to about %.0f GB, which fits.", total(weights), t) }
        else if fits { advice = String(format: "About %.0f GB of %.0f GB available.", t, budgetGB) }
        else {
            let shorter = config.maxSeqLength > 1024 ? " Shorten the sequence length to 1024." : ""
            let lighter = config.batchSize > 1 ? " Use batch size 1." : ""
            advice = String(format: "About %.0f GB is needed but %.0f GB is available.", t, budgetGB) + lighter + shorter + (quantized ? " A smaller model may be needed." : " Use a 4-bit copy.")
        }
        return Estimate(weightsGB: needsQ ? q4 : weights, totalGB: t, fits: fits, needsQLoRA: needsQ, advice: advice)
    }
}

public enum CodeGym {
    /// What the student is told for every coding task, in training and in the exam alike.
    public static let system = """
    You are an expert Python programmer. Reply with one short sentence naming the approach, then the complete solution \
    in a single ```python code block (with imports). No tests, no example usage, no input() calls.
    """

    static let teacherSystem = """
    You are a senior engineer writing training material for a small coding model. Follow the requested output format exactly.
    """

    struct Written: Decodable { @Lossy var tasks: [W]; struct W: Decodable { var skill: String?; var tier: Int?; var entry: String; var prompt: String; var tests: String; var reference: String } }

    // MARK: Importing

    /// Recognises coding datasets that carry tests (MBPP-style test_list, HumanEval-style check(candidate), or a plain tests column).
    public static func task(from o: [String: Any], source: String) -> CodeTask? {
        func s(_ keys: String...) -> String? { for k in keys { if let v = o[k] as? String, !v.isEmpty { return unix(v) } }; return nil }
        let solution = s("code", "canonical_solution", "solution", "reference", "answer")
        var tests: String?, entry: String?
        if let list = o["test_list"] as? [String], !list.isEmpty {
            tests = unix(((o["test_setup_code"] as? String).map { $0 + "\n" } ?? "") + list.joined(separator: "\n"))
        } else if let t = s("test", "tests"), t.contains("assert") {
            tests = t
            if let e = s("entry_point"), t.contains("def check(") { tests = t + "\n\ncheck(\(e))"; entry = e }
        }
        guard let tests, var prompt = s("prompt", "text", "question", "problem", "instruction") else { return nil }
        // HumanEval prompts are a signature and docstring to complete; the solution body continues them.
        var reference = solution
        if let e = s("entry_point"), prompt.contains("def \(e)") {
            entry = e
            if let body = solution, !body.contains("def \(e)") { reference = prompt + body }
            prompt = "Complete this Python function:\n```python\n\(prompt)\n```"
        }
        if entry == nil, let r = reference ?? solution {
            // The function the tests actually call, among those the solution defines.
            let re = try? NSRegularExpression(pattern: #"def\s+([A-Za-z_]\w*)"#)
            let defs = (re?.matches(in: r, range: NSRange(r.startIndex..., in: r)) ?? []).compactMap { Range($0.range(at: 1), in: r).map { String(r[$0]) } }.filter { !$0.hasPrefix("__") }
            entry = defs.first { tests.contains($0 + "(") } ?? defs.first
        }
        guard let entry else { return nil }
        if !prompt.contains(entry) { prompt += "\nName the function `\(entry)`. It must pass tests like:\n" + tests.split(separator: "\n").prefix(1).joined() }
        return CodeTask(id: source + ":" + UUID().uuidString.prefix(8), tier: 2, skill: "imported", entry: entry, prompt: prompt, tests: tests, reference: reference)
    }

    /// Adds dataset rows with tests to the practice bank. Only exercises whose reference passes (and a stub fails) are kept.
    public static func importTasks(rows: [[String: Any]], source: String, brain: Brain, dataset: String, emit: @escaping @Sendable (TrainEvent) -> Void) async -> Int {
        let exam = CodeExam.builtIn().map { words($0.prompt) }
        let found = rows.compactMap { task(from: $0, source: source) }.filter { t in !exam.contains { similar($0, words(t.prompt)) > 0.45 } }
        var good: [CodeTask] = []
        for (i, t) in found.enumerated() {
            emit(.progress(Double(i) / Double(max(1, found.count)), "Checking imported exercise \(i + 1) of \(found.count)"))
            let ok = t.reference == nil ? true : await validate(t)
            if ok { good.append(t) }
        }
        var bank = tasks(brain, dataset)
        let known = Set(bank.map(\.prompt))
        bank += good.filter { !known.contains($0.prompt) }
        saveTasks(bank, brain, dataset)
        emit(.log("Imported \(good.count) of \(rows.count) rows as exercises with tests (\(found.count - good.count) failed validation, \(rows.count - found.count) had no usable tests)."))
        return good.count
    }

    // MARK: Checks

    static func block(_ code: String) -> String { "```python\n\(unix(code).trimmingCharacters(in: .whitespacesAndNewlines))\n```" }
    /// Datasets written on Windows carry \r\n; a model trained on them learns to emit stray carriage returns.
    static func unix(_ s: String) -> String { s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") }

    /// The training target a small model can actually imitate: one short sentence and the code. Long explanations get copied as style,
    /// not substance, and crowd out the code.
    public static func compact(_ answer: String) -> String {
        guard let code = CodeCheck.extractCode(answer, languages: ["python", "py", "python3"]), answer.contains("```") else { return answer }
        let prose = answer.components(separatedBy: "```").first ?? ""
        var sentence = prose.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        if let end = sentence.range(of: #"[.!?](\s|$)"#, options: .regularExpression) { sentence = String(sentence[..<end.upperBound]).trimmingCharacters(in: .whitespaces) }
        if sentence.count > 200 { sentence = "" }
        return (sentence.isEmpty ? "" : sentence + "\n\n") + block(code)
    }

    /// A task is usable only when its reference passes and a do-nothing stub fails (the tests actually test something).
    static func validate(_ t: CodeTask) async -> Bool {
        guard let ref = t.reference, let ok = await CodeCheck.run(answer: block(ref), test: t.tests, language: "python"), ok.passed else { return false }
        let isClass = ref.range(of: "class \(t.entry)\\b", options: .regularExpression) != nil
        let stub = isClass ? "class \(t.entry):\n    def __init__(self, *a, **k):\n        pass" : "def \(t.entry)(*a, **k):\n    return None"
        guard let bad = await CodeCheck.run(answer: block(stub), test: t.tests, language: "python") else { return false }
        return !bad.passed
    }

    static func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 }) }
    static func similar(_ a: Set<String>, _ b: Set<String>) -> Double { a.isEmpty || b.isEmpty ? 0 : Double(a.intersection(b).count) / Double(a.union(b).count) }

    // MARK: Teacher

    /// The teacher writes new exercises with tests and a reference solution. Only exercises that validate are returned.
    static func writeTasks(teacher: AIClient, count: Int, focus: String, avoidEntries: Set<String>, avoidPrompts: [Set<String>], concurrency: Int = 3, studentRate: Double? = nil, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> [CodeTask] {
        // A model learns most from problems just past what it can do; far harder ones teach it very little.
        let level: String
        switch studentRate ?? 50 {
        case ..<15: level = "The student is a very small model that currently solves almost none of these, so make them EASY to MEDIUM: about half easy one-function tasks (strings, lists, dicts, arithmetic), the rest medium. No hard problems yet."
        case ..<45: level = "Mix difficulty: about 40% easy, 40% medium, 20% hard."
        default: level = "The student is doing well: about a quarter medium and three quarters hard (dynamic programming, parsing, graphs, intervals, simulation, careful edge cases)."
        }
        var out: [CodeTask] = [], entries = avoidEntries, failures = 0
        while out.count < count, failures < 3 {
            try Task.checkCancellation()
            let calls = min(max(1, concurrency), (count - out.count + 7) / 8)
            let avoid = entries.sorted().suffix(120).joined(separator: ", ")
            let replies = try await withThrowingTaskGroup(of: String?.self) { g in
                for c in 0..<calls {
                    let prompt = """
                    Write 8 NEW, original Python programming exercises to train a small coding model. \(level)
                    \(focus.isEmpty ? "" : "Concentrate on these skills, where the model is weakest right now: \(focus)\n")Batch \(c + 1) of \(calls): make these different from what another writer would produce for the same request (vary domains: text, numbers, data records, games, scheduling, geometry, finance).
                    Each exercise must be one self-contained function (or one small class) using only the standard library, with a precise statement: the exact signature line, input and output types, and the edge cases.
                    Do not use these function names: \(avoid).
                    Do not copy well-known benchmark problems; invent fresh ones.
                    "tests" is 5 to 8 plain assert lines that call the function (deterministic, no printing, no files, no network). "reference" is a correct solution.
                    Reply with JSON only: {"tasks": [{"skill": "<one word>", "tier": 1|2|3, "entry": "<function or class name>", "prompt": "<the full exercise statement>", "tests": "<assert lines>", "reference": "<python code>"}]}
                    """
                    g.addTask {
                        do { return try await teacher.complete(system: teacherSystem, prompt: prompt) }
                        catch is CancellationError { throw CancellationError() }
                        catch { emit(.log("The teacher could not write exercises: \(error.localizedDescription.prefix(160))")); return nil }
                    }
                }
                var r: [String] = []; for try await x in g { if let x { r.append(x) } }; return r
            }
            var candidates: [CodeTask] = []
            for reply in replies {
                guard let written = try? JSONExtract.decode(Written.self, from: reply) else { emit(.log("One batch of exercises could not be read.")); continue }
                for w in written.tasks where !entries.contains(w.entry) && w.prompt.count > 30 && w.tests.contains("assert") {
                    let wd = words(w.prompt)
                    if avoidPrompts.contains(where: { similar($0, wd) > 0.45 }) { continue }      // keep clear of the exam
                    candidates.append(CodeTask(tier: min(3, max(1, w.tier ?? 2)), skill: (w.skill ?? "general").lowercased(), entry: w.entry, prompt: w.prompt, tests: w.tests, reference: w.reference))
                    entries.insert(w.entry)
                }
            }
            let checked = await withTaskGroup(of: (CodeTask, Bool).self) { g in
                for c in candidates { g.addTask { (c, await validate(c)) } }
                var r: [(CodeTask, Bool)] = []; for await x in g { r.append(x) }; return r
            }
            let good = checked.filter(\.1).map(\.0)
            if good.isEmpty { failures += 1 }
            emit(.log("Teacher wrote \(candidates.count) exercises; \(good.count) passed validation (reference passes its tests, an empty stub fails them)."))
            out += good
        }
        return Array(out.prefix(count))
    }

    /// The student failed every attempt: the teacher writes the answer the student should have given, which must pass the tests.
    static func teacherSolve(teacher: AIClient, task: CodeTask, failed: String?, error: String?) async -> String? {
        var feedback = ""
        if let failed {
            feedback = "\n\nA weaker model's attempt failed (for your information only — do not mention it):\n\(String(failed.prefix(1500)))\nResult: \(String((error ?? "").prefix(300)))"
        }
        let prompt = """
        TASK:
        \(task.prompt)\(feedback)

        Write the ideal answer to the TASK. It will be used word for word as the model's answer, so address the task directly. \
        Format: ONE short sentence naming the approach, then the complete solution in a single ```python block (with imports). Keep the code simple and direct. No tests, no example usage.
        """
        for attempt in 0..<2 {
            let p = attempt == 0 ? prompt : prompt + "\n\nYour previous answer failed the hidden tests. Think again about the edge cases."
            guard let raw = try? await teacher.complete(system: teacherSystem, prompt: p) else { continue }
            let a = compact(raw)
            guard let o = await CodeCheck.run(answer: a, test: task.tests, language: "python") else { continue }
            if o.passed { return a }
        }
        return nil
    }

    // MARK: Student

    static func ask(_ server: ModelServer, _ prompt: String, temperature: Double, seed: Int, maxTokens: Int, system: String = CodeGym.system) async throws -> String {
        var p = ChatParams(temperature: temperature, topP: temperature == 0 ? 1 : 0.95, maxTokens: maxTokens, seed: seed)
        p.thinking = false
        return try await ChatClient.complete(server: server, messages: [ChatMessage(role: "system", content: system), ChatMessage(role: "user", content: prompt)], params: p).text
    }

    /// Greedy pass@1 on held-out tasks: one answer each, executed against its hidden tests.
    /// Runs every top-level assert of a test on its own, so an answer gets credit for each check it passes.
    static func partialHarness(_ tests: String) -> String {
        """
        import ast as __a
        __n = __k = 0
        for __node in __a.parse(\(String(reflecting: tests))).body:
            __code = compile(__a.Module([__node], []), "<tests>", "exec")
            if isinstance(__node, __a.Assert):
                __n += 1
                try:
                    exec(__code, globals()); __k += 1
                except Exception:
                    pass
            else:
                try:
                    exec(__code, globals())
                except Exception:
                    pass
        print("QAI_TESTS %d/%d" % (__k, __n))
        """
    }

    public static func gradeForTest(_ answer: String, _ t: CodeTask) async -> (Int, Int)? { await grade(answer, t).map { ($0.0, $0.1) } }

    /// (passed, total) hidden tests for an answer; nil when it cannot run at all.
    static func grade(_ answer: String, _ t: CodeTask) async -> (Int, Int, String)? {
        guard let o = await CodeCheck.run(answer: answer, test: partialHarness(t.tests), language: "python") else { return nil }
        guard o.passed, let r = o.output.range(of: #"QAI_TESTS (\d+)/(\d+)"#, options: .regularExpression) else { return (0, max(1, t.tests.components(separatedBy: "assert").count - 1), o.output) }
        let nums = o.output[r].dropFirst(10).split(separator: "/").compactMap { Int($0) }
        return nums.count == 2 ? (nums[0], nums[1], "") : nil
    }

    /// Several samples, judged by what they DO: each runs on the same example calls, and the answer whose behaviour the most samples
    /// share wins. Picking by agreement in behaviour rather than wording avoids reinforcing a confidently wrong answer.
    public static func votedAnswer(server: ModelServer, task t: CodeTask, samples n: Int, maxTokens: Int, first: String? = nil, system: String = CodeGym.system, entryFromAnswer: Bool = false) async throws -> String {
        let greedy: String
        if let first { greedy = first } else { greedy = try await ask(server, t.prompt, temperature: 0, seed: 7, maxTokens: maxTokens) }
        guard n > 1, entryFromAnswer || t.prompt.contains("def \(t.entry)") || t.prompt.contains("`\(t.entry)(") || t.prompt.contains(" \(t.entry)(") else { return greedy }
        // The model proposes inputs; the tests stay hidden.
        var p = ChatParams(temperature: 0, topP: 1, maxTokens: 300, seed: 11); p.thinking = false
        let callText = try await ChatClient.complete(server: server, messages: [ChatMessage(role: "user", content: "\(t.prompt)\n\nDo not solve it. Write 6 different example calls to \(t.entry), including edge cases, one Python expression per line, nothing else.")], params: p).text
        let calls = Array(Set(callText.components(separatedBy: "\n").compactMap { exampleCall($0, entry: t.entry) })).sorted().prefix(6)
        guard calls.count >= 2 else { return greedy }
        var candidates = [greedy]
        for k in 1..<n { candidates.append(try await ask(server, t.prompt, temperature: 0.8, seed: 500 + k, maxTokens: maxTokens, system: system)) }
        let probe = """
        import json as __j
        __out = []
        for __c in \(String(reflecting: Array(calls))):
            try:
                __out.append(repr(eval(__c)))
            except Exception as __e:
                __out.append("ERR:" + type(__e).__name__)
        print("QAI_SIG " + __j.dumps(__out))
        """
        var groups: [String: [Int]] = [:]
        for (i, c) in candidates.enumerated() {
            guard let o = await CodeCheck.run(answer: c, test: probe, language: "python", timeout: 6), o.passed, let r = o.output.range(of: "QAI_SIG ") else { continue }
            let sig = String(o.output[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if sig.components(separatedBy: "ERR:").count - 1 == calls.count { continue }      // crashes on every input
            groups[sig, default: []].append(i)
        }
        // Largest group wins; ties go to the group with fewer errors, then to the greedy answer.
        let best = groups.max { a, b in
            if a.value.count != b.value.count { return a.value.count < b.value.count }
            let ea = a.key.components(separatedBy: "ERR:").count, eb = b.key.components(separatedBy: "ERR:").count
            if ea != eb { return ea > eb }
            return !b.value.contains(0) && a.value.contains(0) ? false : b.value.contains(0)
        }
        return best.map { candidates[$0.value.contains(0) ? 0 : $0.value[0]] } ?? greedy
    }

    /// Pulls `entry(...)` out of a line however the model dressed it: numbering, `>>>`, print(...), assignment or a trailing comment.
    static func exampleCall(_ line: String, entry: String) -> String? {
        guard let start = line.range(of: entry + "(") else { return nil }
        var depth = 0, end: String.Index?
        for i in line[start.lowerBound...].indices {
            let c = line[i]
            if c == "(" || c == "[" || c == "{" { depth += 1 }
            if c == ")" || c == "]" || c == "}" { depth -= 1; if depth == 0 { end = i; break } }
        }
        guard let end else { return nil }
        return String(line[start.lowerBound...end])
    }

    /// The first function an answer defines (Chat has no task spec, so the answer names the entry point).
    public static func entryPoint(in answer: String) -> String? {
        guard let code = CodeCheck.extractCode(answer, languages: ["python", "py", "python3"]),
              let r = code.range(of: #"(?m)^def\s+([A-Za-z_]\w*)"#, options: .regularExpression) else { return nil }
        return String(code[r].dropFirst(4)).trimmingCharacters(in: .whitespaces)
    }

    /// The harness's verdict, from measured results only. More problems solved wins; at an equal count, a rise of at least
    /// 3 points in hidden tests passed wins (finer progress on a small exam). Fewer problems solved never wins.
    public static func improves(_ a: EvalSummary, over b: EvalSummary) -> Bool {
        if a.working != b.working { return a.working > b.working }
        return (a.testShare ?? 0) >= (b.testShare ?? 0) + 3
    }

    /// Pass@1 on held-out tasks (greedy, or behaviour-voted over `vote` samples), with partial credit per hidden test.
    public static func runExam(server: ModelServer, tasks: [CodeTask], phase: String, maxTokens: Int, vote: Int = 1, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> EvalSummary {
        var items: [EvalItem] = []
        for (i, t) in tasks.enumerated() {
            try Task.checkCancellation()
            emit(.progress(Double(i) / Double(max(1, tasks.count)), "\(phase): exam question \(i + 1) of \(tasks.count)"))
            let a = vote > 1 ? try await votedAnswer(server: server, task: t, samples: vote, maxTokens: maxTokens) : try await ask(server, t.prompt, temperature: 0, seed: 7, maxTokens: maxTokens)
            let g = await grade(a, t)
            let ok = g.map { $0.0 == $0.1 && $0.1 > 0 } ?? false
            var item = EvalItem(traceID: t.id, skill: t.skill, prompt: t.prompt, answer: a, score: ok ? 10 : 0,
                                notes: ok ? "✓ passed the hidden tests" : (g.map { "✗ passed \($0.0) of \($0.1) hidden tests" } ?? "✗ could not run"), passed: ok)
            item.testsPassed = g?.0; item.testsTotal = g?.1
            items.append(item)
        }
        let s = EvalSummary(score: items.isEmpty ? 0 : Double(items.filter { $0.passed == true }.count) / Double(items.count) * 100, items: items)
        emit(.eval(s, phase: phase))
        return s
    }

    // MARK: Files

    static func tasksFile(_ brain: Brain, _ dataset: String) -> URL { brain.datasetDir(dataset).appendingPathComponent("code-tasks.json") }
    static func examFile(_ brain: Brain, _ dataset: String) -> URL { brain.datasetDir(dataset).appendingPathComponent("code-exam.json") }
    public static func teacherExam(_ brain: Brain, _ dataset: String) -> [CodeTask] {
        (try? Data(contentsOf: examFile(brain, dataset))).flatMap { try? JSONDecoder().decode([CodeTask].self, from: $0) } ?? []
    }
    static func prefsFile(_ brain: Brain, _ dataset: String) -> URL { brain.datasetDir(dataset).appendingPathComponent("preferences.jsonl") }

    public static func tasks(_ brain: Brain, _ dataset: String) -> [CodeTask] {
        (try? Data(contentsOf: tasksFile(brain, dataset))).flatMap { try? JSONDecoder().decode([CodeTask].self, from: $0) } ?? []
    }
    static func saveTasks(_ t: [CodeTask], _ brain: Brain, _ dataset: String) {
        if let d = try? JSONEncoder().encode(t) { try? d.write(to: tasksFile(brain, dataset), options: .atomic) }
    }

    static func appendLines(_ text: String, to url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close()
    }

    static func jsonl(_ objects: [[String: Any]]) -> String {
        objects.compactMap { (try? JSONSerialization.data(withJSONObject: $0)).flatMap { String(data: $0, encoding: .utf8) } }.joined(separator: "\n") + "\n"
    }

    /// Chat-format training files with the same system prompt the exam uses.
    static func exportSFT(_ traces: [Trace], to dir: URL) throws -> (Int, Int) {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func obj(_ t: Trace) -> [String: Any] { ["messages": [["role": "system", "content": system], ["role": "user", "content": t.prompt], ["role": "assistant", "content": unix(t.answer)]]] }
        let shuffled = traces.shuffled()
        let valid = Array(shuffled.prefix(max(4, traces.count / 10)))
        try jsonl(shuffled.map(obj)).write(to: dir.appendingPathComponent("train.jsonl"), atomically: true, encoding: .utf8)
        try jsonl(valid.map(obj)).write(to: dir.appendingPathComponent("valid.jsonl"), atomically: true, encoding: .utf8)
        return (traces.count, valid.count)
    }

    // MARK: Training processes

    static func runSFT(python: URL, model: URL, layers: Int, data: URL, adapter: URL, config: TrainConfig, examples: Int, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> (loss: [LossPoint], val: [LossPoint], peak: Double?) {
        guard let script = Engines.resources?.appendingPathComponent("qai_train.py") else { throw QAIError("The training script is missing from this copy of Quantize AI.") }
        let batch = max(1, min(config.batchSize, examples / 2))
        let iters = config.autoIters ? min(1500, max(12, examples * 3 / batch)) : max(10, config.iters)
        let report = max(1, min(10, iters / 30)), evalEvery = max(10, iters / 6)
        let args = [script.path, "--model", model.path, "--train", "--data", data.path, "--fine-tune-type", config.fineTuneType,
                    "--iters", "\(iters)", "--batch-size", "\(batch)", "--num-layers", "\(min(config.numLayers, layers))",
                    "--learning-rate", "\(config.learningRate)", "--max-seq-length", "\(config.maxSeqLength)", "--adapter-path", adapter.path,
                    "--mask-prompt", "--steps-per-report", "\(report)", "--steps-per-eval", "\(evalEvery)", "--val-batches", "2",
                    "--save-every", "\(iters)", "--grad-checkpoint"]
        emit(.log("$ python " + args.joined(separator: " ")))
        let loss = Box<[LossPoint]>([]), val = Box<[LossPoint]>([]), peak = Box<Double?>(nil)
        let r = try await ProcessRunner.run(python, args: args, env: ToolLocator.environment(extra: ["PYTHONUNBUFFERED": "1"])) { line, _ in
            guard line.hasPrefix("QAI "), let d = line.dropFirst(4).data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let it = (o["iter"] as? NSNumber)?.intValue, let l = (o["loss"] as? NSNumber)?.doubleValue else {
                if line.contains("Error") { emit(.log(line)) }
                return
            }
            let p = LossPoint(iter: it, loss: l)
            if (o["event"] as? String) == "train" {
                loss.value.append(p)
                if let m = (o["peak"] as? NSNumber)?.doubleValue, m > 0 { peak.value = m }
                emit(.loss(train: p, val: nil, peakGB: peak.value))
                emit(.progress(Double(it) / Double(iters), "Fine-tuning: step \(it) of \(iters) · loss \(String(format: "%.3f", l))"))
            } else { val.value.append(p); emit(.loss(train: nil, val: p, peakGB: peak.value)) }
        }
        guard r.exitCode == 0, FileManager.default.fileExists(atPath: adapter.appendingPathComponent("adapters.safetensors").path) else {
            throw QAIError("Fine-tuning stopped early.\n" + r.combined.split(separator: "\n").suffix(4).joined(separator: "\n"))
        }
        return (loss.value, val.value, peak.value)
    }

    /// Preference training on top of the fine-tuned adapter. Returns false (and keeps the fine-tune) when it cannot run.
    static func runPreferences(python: URL, model: URL, layers: Int, pairs: URL, from sft: URL, adapter: URL, method: String, count: Int, config: TrainConfig, emit: @escaping @Sendable (TrainEvent) -> Void) async -> Bool {
        guard let script = Engines.resources?.appendingPathComponent("qai_prefs.py"), FileManager.default.fileExists(atPath: script.path) else { return false }
        let iters = min(300, max(20, count))
        let args = [script.path, "--model", model.path, "--data", pairs.path, "--adapter-path", adapter.path, "--method", method,
                    "--iters", "\(iters)", "--learning-rate", "\(config.learningRate / 4)", "--num-layers", "\(min(config.numLayers, layers))",
                    "--max-seq", "\(config.maxSeqLength)", "--resume-adapter-file", sft.appendingPathComponent("adapters.safetensors").path]
        emit(.log("$ python " + args.joined(separator: " ")))
        let r = try? await ProcessRunner.run(python, args: args, env: ToolLocator.environment(extra: ["PYTHONUNBUFFERED": "1"])) { line, _ in
            guard let start = line.firstIndex(of: "{"), let o = try? JSONSerialization.jsonObject(with: Data(line[start...].utf8)) as? [String: Any] else { return }
            switch o["event"] as? String {
            case "loss":
                if let it = (o["iter"] as? NSNumber)?.intValue {
                    let acc = (o["reward_acc"] as? NSNumber)?.doubleValue ?? 0
                    emit(.progress(Double(it) / Double(iters), "Preference training (\(method.uppercased())): " + String(format: "step %d of %d · prefers the correct answer %.0f%% of the time", it, iters, acc * 100)))
                }
            case "error": emit(.log("Preference training: \(o["message"] as? String ?? "error")"))
            default: break
            }
        }
        let ok = r?.exitCode == 0 && FileManager.default.fileExists(atPath: adapter.appendingPathComponent("adapters.safetensors").path)
        if !ok { emit(.log("Preference training did not finish: " + (r?.combined.split(separator: "\n").suffix(3).joined(separator: " ") ?? "could not start"))) }
        return ok
    }

    /// Makes a 4-bit copy of a model for QLoRA training.
    public static func quantizedCopy(of model: SourceModel, python: URL, outputRoot: URL, emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> URL {
        let base = Pipeline.cleanBaseName(model)
        let out = outputRoot.appendingPathComponent("\(base)/\(base)-MLX-4bit-train", isDirectory: true)
        if FileManager.default.fileExists(atPath: out.appendingPathComponent("config.json").path) { return out }
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        emit(.stage("Making a 4-bit training copy (QLoRA)"))
        let r = try await ProcessRunner.run(python, args: ["-m", "mlx_lm", "convert", "--hf-path", model.url.path, "--mlx-path", out.path, "-q", "--q-bits", "4"])
        guard r.exitCode == 0 else { throw QAIError("Could not make the 4-bit training copy.\n" + r.combined.suffix(400)) }
        return out
    }

    // MARK: The loop

    public static func run(student source: SourceModel, teachers: [AIClient], brain: Brain, dataset: DatasetInfo, config: GymConfig, outputRoot: URL,
                           budgetGB: Double, customPython: String? = nil, extraExam: [CodeTask] = [], emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> TrainRun {
        if let why = CodeCheck.unavailable { throw QAIError(why) }
        return try await Tracer.span("Code Gym: " + source.name, kind: .run, output: { String(format: "exam %.1f%% → %.1f%%", $0.baseline?.score ?? 0, $0.after?.score ?? 0) }) {
            try await runUntraced(student: source, teachers: teachers, brain: brain, dataset: dataset, config: config, outputRoot: outputRoot, budgetGB: budgetGB, customPython: customPython, extraExam: extraExam, emit: emit)
        }
    }

    static func runUntraced(student source: SourceModel, teachers: [AIClient], brain: Brain, dataset: DatasetInfo, config: GymConfig, outputRoot: URL,
                            budgetGB: Double, customPython: String?, extraExam: [CodeTask], emit: @escaping @Sendable (TrainEvent) -> Void) async throws -> TrainRun {
        guard source.format != .gguf else {
            throw QAIError("Training changes weights, so it needs the model's MLX or Safetensors version. Find it in Discover (search the same name with MLX), then train that and quantize the result.")
        }
        guard let rt = await Engines.detectMLX(customPython: customPython) else { throw QAIError("Training needs the MLX runtime. Open Settings → Engines to install it.") }
        let fm = FileManager.default
        var student = source
        var config = config
        let (fittedTrain, plan) = TrainPlan.fitted(model: source, config: config.train, budgetGB: budgetGB)
        config.train = fittedTrain
        emit(.ai("Memory plan: " + plan.advice))
        if plan.needsQLoRA && config.autoQLoRA {
            let q = try await quantizedCopy(of: source, python: rt.python, outputRoot: outputRoot, emit: emit)
            student = try ModelInspector.inspect(q)
        } else if !plan.fits { throw QAIError("This model will not fit in memory for training. " + plan.advice) }

        var run = TrainRun(modelName: source.name, modelPath: student.url.path, dataset: dataset.id)
        run.kind = "gym"; run.config = config.train; run.teacher = teachers.map(\.name).joined(separator: ", "); run.gym = []; run.gymConfig = config
        brain.save(run)
        func finish(_ status: String, _ error: String? = nil) { run.status = status; run.error = error ?? run.error; run.finishedAt = Date(); brain.save(run) }

        do {
            var bank = tasks(brain, dataset.id)
            let builtIn = config.useExam ? CodeExam.builtIn() : []
            // A second held-out exam in the teacher's own style, written once and never trained on.
            var written = teacherExam(brain, dataset.id)
            if written.isEmpty, config.teacherExam > 0, let teacher = teachers.first {
                emit(.stage("\(teacher.config.kind.title) is writing \(config.teacherExam) held-out exam problems"))
                written = try await writeTasks(teacher: teacher, count: config.teacherExam, focus: "", avoidEntries: Set(builtIn.map(\.entry) + bank.map(\.entry)),
                                               avoidPrompts: builtIn.map { words($0.prompt) }, concurrency: config.teacherConcurrency, emit: emit)
                for i in written.indices { written[i].id = "T" + String(format: "%02d", i + 1) }
                if let d = try? JSONEncoder().encode(written) { try? d.write(to: examFile(brain, dataset.id), options: .atomic) }
            }
            let exam = builtIn + written + extraExam
            guard !exam.isEmpty else { throw QAIError("There is no held-out exam to measure progress with.") }
            let examWords = exam.map { words($0.prompt) }
            let work = brain.root.appendingPathComponent("runs/\(run.id)-work", isDirectory: true)
            defer { try? fm.removeItem(at: work) }
            let adapters = brain.root.appendingPathComponent("adapters/\(Pipeline.cleanBaseName(source))-code-\(run.id)", isDirectory: true)
            var bestAdapter: URL?

            // One server per model state; the exam and the attempts share it.
            func withStudent<T>(_ adapter: URL?, _ body: (ModelServer) async throws -> T) async throws -> T {
                var o = ModelServer.Options(contextSize: 4096); o.adapterPath = adapter?.path
                let s = ModelServer(modelURL: student.url, format: .mlx, options: o)
                emit(.progress(nil, "Loading the student model"))
                try await s.start()
                do { let r = try await body(s); s.stop(); return r } catch { s.stop(); throw error }
            }

            emit(.stage("Exam before training (\(exam.count) held-out problems)"))
            var best = try await withStudent(nil) { try await runExam(server: $0, tasks: exam, phase: "Before", maxTokens: config.maxTokens, emit: emit) }
            run.baseline = best; run.after = best
            brain.save(run)
            emit(.ai(String(format: "Starting point: %d of %d exam problems solved (%.0f%%).", best.working, exam.count, best.score)))

            for round in 1...max(1, config.rounds) {
                try Task.checkCancellation()
                var info = GymRound(round: round)

                // 1. New exercises, aimed at what the exam shows is weak (skill names only — never exam text).
                if let teacher = teachers.first, config.newTasksPerRound > 0 {
                    let bySkill = Dictionary(grouping: best.items, by: \.skill).mapValues { i in Double(i.filter { $0.passed == true }.count) / Double(max(1, i.count)) }
                    let weak = bySkill.filter { $0.value < 0.8 }.sorted { $0.value < $1.value }.prefix(4).map(\.key)
                    emit(.stage("Round \(round) of \(config.rounds) · \(teacher.config.kind.title) is writing \(config.newTasksPerRound) exercises"))
                    let fresh = try await writeTasks(teacher: teacher, count: config.newTasksPerRound, focus: weak.joined(separator: ", "),
                                                     avoidEntries: Set(bank.map(\.entry) + exam.map(\.entry)), avoidPrompts: examWords, concurrency: config.teacherConcurrency,
                                                     studentRate: run.gym?.last?.attemptPassRate, emit: emit)
                    bank += fresh
                    saveTasks(bank, brain, dataset.id)
                }
                let todo = bank.filter { $0.selfSolved != true }
                guard !todo.isEmpty else { emit(.ai("Every exercise is already solved by the student. Add a teacher or more exercises.")); break }

                // 2. The student attempts every exercise it has not yet solved on its own.
                emit(.stage("Round \(round) · the student attempts \(todo.count) exercises"))
                let current = bestAdapter
                let results: [(CodeTask, String?, [String], String?)] = try await withStudent(current) { server in
                    var out: [(CodeTask, String?, [String], String?)] = []
                    for (i, t) in todo.enumerated() {
                        try Task.checkCancellation()
                        emit(.progress(Double(i) / Double(todo.count), "Round \(round): exercise \(i + 1) of \(todo.count) · \(info.passedAttempts) of \(info.attempts) attempts correct so far"))
                        var good: String?, bad: [String] = [], lastError: String?
                        for k in 0..<max(1, config.samples) {
                            let a = try await ask(server, t.prompt, temperature: config.temperature, seed: 100 * round + k, maxTokens: config.maxTokens)
                            let o = await CodeCheck.run(answer: a, test: t.tests, language: "python")
                            info.attempts += 1
                            if o?.passed == true {
                                info.passedAttempts += 1
                                let c = compact(a)
                                let short = (await CodeCheck.run(answer: c, test: t.tests, language: "python"))?.passed == true ? c : a
                                if good == nil || short.count < good!.count { good = short }
                            }
                            else { bad.append(a); lastError = o?.output }
                            if good != nil && !bad.isEmpty { break }
                        }
                        out.append((t, good, bad, lastError))
                    }
                    return out
                }

                // 3. Verified answers: the student's own where it succeeded, the teacher's where it did not.
                var pairs: [[String: Any]] = []
                var newTraces: [Trace] = []
                let needTeacher = results.filter { $0.1 == nil }
                for r in results where r.1 != nil {
                    info.selfSolved += 1
                    if let i = bank.firstIndex(where: { $0.id == r.0.id }) { bank[i].selfSolved = true }
                    var t = Trace(skill: r.0.skill, prompt: r.0.prompt, answer: r.1!, split: "train", source: "self:verified")
                    t.test = r.0.tests; t.language = "python"
                    newTraces.append(t)
                    if let wrong = r.2.first { pairs.append(["prompt": r.0.prompt, "chosen": r.1!, "rejected": wrong, "system": system]) }
                }
                if let teacher = teachers.first, !needTeacher.isEmpty {
                    emit(.stage("Round \(round) · \(teacher.config.kind.title) solves the \(needTeacher.count) exercises the student missed"))
                    let done = Box(0)
                    let solved = await withTaskGroup(of: (CodeTask, String?, String?).self) { g in
                        var next = 0, out: [(CodeTask, String?, String?)] = []
                        func add() {
                            guard next < needTeacher.count else { return }
                            let r = needTeacher[next]; let tc = teachers[next % teachers.count]; next += 1
                            g.addTask { (r.0, await teacherSolve(teacher: tc, task: r.0, failed: r.2.first, error: r.3), r.2.first) }
                        }
                        for _ in 0..<max(1, config.teacherConcurrency) { add() }
                        while let x = await g.next() {
                            out.append(x); done.value += 1
                            emit(.progress(Double(done.value) / Double(needTeacher.count), "Teacher answers: \(done.value) of \(needTeacher.count)"))
                            add()
                        }
                        return out
                    }
                    for (task, solvedAnswer, wrong) in solved {
                        // The exercise's own reference passed validation, so it is a verified answer too.
                        guard let answer = solvedAnswer ?? task.reference.map({ "A direct solution:\n\n" + block($0) }) else { info.unsolved += 1; continue }
                        info.teacherSolved += 1
                        var t = Trace(skill: task.skill, prompt: task.prompt, answer: answer, split: "train", source: "teacher:verified")
                        t.test = task.tests; t.language = "python"
                        newTraces.append(t)
                        if let wrong { pairs.append(["prompt": task.prompt, "chosen": answer, "rejected": wrong, "system": system]) }
                    }
                } else {
                    // No teacher: an imported exercise's own reference solution passed validation, so it is a verified answer.
                    for r in needTeacher {
                        guard let ref = r.0.reference else { info.unsolved += 1; continue }
                        var t = Trace(skill: r.0.skill, prompt: r.0.prompt, answer: block(ref), split: "train", source: "reference:verified")
                        t.test = r.0.tests; t.language = "python"
                        newTraces.append(t); info.teacherSolved += 1
                        if let wrong = r.2.first { pairs.append(["prompt": r.0.prompt, "chosen": block(ref), "rejected": wrong, "system": system]) }
                    }
                }
                info.tasks = todo.count
                for t in newTraces { brain.append(t, to: dataset.id); emit(.trace(t)) }
                if !pairs.isEmpty { appendLines(jsonl(pairs), to: prefsFile(brain, dataset.id)) }
                saveTasks(bank, brain, dataset.id)
                emit(.ai(String(format: "Round %d: the student got %.0f%% of its attempts right and solved %d of %d exercises itself; the teacher solved %d more; %d stayed unsolved.",
                                round, info.attemptPassRate, info.selfSolved, todo.count, info.teacherSolved, info.unsolved)))

                // 4. Fine-tune from the original weights on every verified answer so far (a replay buffer, so nothing learned is forgotten).
                // One verified answer per exercise: exercises the student keeps missing get a fresh answer every round, and repeats
                // would otherwise pile up and over-weight them. The student's own correct answer wins over a teacher's or a reference.
                let all = brain.traces(dataset.id).filter { $0.split == "train" && $0.test != nil && ($0.source.hasSuffix(":verified") || $0.source.hasPrefix("user")) }
                var byPrompt: [String: Trace] = [:]
                for t in all {
                    if let old = byPrompt[t.prompt], old.source.hasPrefix("self"), !t.source.hasPrefix("self") { continue }
                    byPrompt[t.prompt] = t
                }
                var verified = Array(byPrompt.values)
                // Keep the data mostly in the student's own voice: answers it wrote itself shift it least. Teacher and reference
                // answers are capped at teacherShare of the set whenever the student has solved anything on its own.
                let own = verified.filter { $0.source.hasPrefix("self") }, other = verified.filter { !$0.source.hasPrefix("self") }
                if !own.isEmpty, config.teacherShare < 1 {
                    let cap = Int(Double(own.count) * config.teacherShare / max(0.01, 1 - config.teacherShare))
                    verified = own + Array(other.shuffled().prefix(cap))
                    if other.count > cap { emit(.log("Training on \(own.count) of the student's own answers and \(cap) of \(other.count) teacher/reference answers (teacher share \(Int(config.teacherShare * 100))%).")) }
                }
                info.examples = verified.count
                guard verified.count >= 4 else { info.note = "Too few verified answers to train on yet."; run.gym?.append(info); brain.save(run); emit(.round(info)); continue }
                emit(.stage("Round \(round) · fine-tuning on \(verified.count) verified answers"))
                let data = work.appendingPathComponent("r\(round)-sft", isDirectory: true)
                _ = try exportSFT(verified, to: data)
                let sft = adapters.appendingPathComponent("r\(round)-sft", isDirectory: true)
                let curve = try await runSFT(python: rt.python, model: student.url, layers: student.layerCount, data: data, adapter: sft, config: config.train, examples: verified.count, emit: emit)
                run.loss = curve.loss; run.valLoss = curve.val; run.peakMemoryGB = curve.peak

                emit(.stage("Round \(round) · exam after fine-tuning"))
                let afterSFT = try await withStudent(sft) { try await runExam(server: $0, tasks: exam, phase: "Round \(round)", maxTokens: config.maxTokens, emit: emit) }
                info.examSFT = afterSFT.score
                var candidate = (sft, afterSFT)

                // 5. Preference training: prefer the correct attempt over the incorrect one, starting from the fine-tune.
                let allPairs = (try? String(contentsOf: prefsFile(brain, dataset.id), encoding: .utf8))?.split(separator: "\n").count ?? 0
                info.pairs = allPairs
                if config.preference != "off", allPairs >= 8 {
                    emit(.stage("Round \(round) · preference training on \(allPairs) right-vs-wrong pairs"))
                    let pd = work.appendingPathComponent("r\(round)-prefs", isDirectory: true)
                    try? fm.createDirectory(at: pd, withIntermediateDirectories: true)
                    try? fm.removeItem(at: pd.appendingPathComponent("train.jsonl"))
                    try? fm.copyItem(at: prefsFile(brain, dataset.id), to: pd.appendingPathComponent("train.jsonl"))
                    let pa = adapters.appendingPathComponent("r\(round)-\(config.preference)", isDirectory: true)
                    if await runPreferences(python: rt.python, model: student.url, layers: student.layerCount, pairs: pd, from: sft, adapter: pa, method: config.preference, count: allPairs, config: config.train, emit: emit) {
                        let afterP = try await withStudent(pa) { try await runExam(server: $0, tasks: exam, phase: "Round \(round) + \(config.preference.uppercased())", maxTokens: config.maxTokens, emit: emit) }
                        info.examPrefs = afterP.score
                        if improves(afterP, over: afterSFT) { candidate = (pa, afterP) }
                        else { emit(.ai(String(format: "Preference training scored %.0f%% vs %.0f%% without it, so this round keeps the plain fine-tune.", afterP.score, afterSFT.score))) }
                    }
                }

                // 6. Keep the round only if the held-out exam improved.
                info.examTests = candidate.1.testShare
                if improves(candidate.1, over: best) {
                    info.kept = true
                    emit(.ai(String(format: "Round %d raised the exam from %.0f%% to %.0f%%. Keeping it.", round, best.score, candidate.1.score)))
                    best = candidate.1; bestAdapter = candidate.0
                    run.after = best; run.adapterPath = candidate.0.path
                } else {
                    info.note = String(format: "Exam %.0f%% did not beat %.0f%%, so these weights were set aside; the verified answers stay for the next round.", candidate.1.score, best.score)
                    emit(.ai("Round \(round): " + info.note))
                }
                run.gym?.append(info)
                brain.save(run)
                emit(.round(info))
            }

            // Keep only the winning adapter; the others are superseded (they can be large for big models).
            for d in (try? fm.contentsOfDirectory(at: adapters, includingPropertiesForKeys: nil)) ?? [] where d.standardizedFileURL != bestAdapter?.standardizedFileURL { try? fm.removeItem(at: d) }
            if let a = bestAdapter, config.fuse {
                emit(.stage("Saving the improved model"))
                run.fusedPath = await Trainer.fuse(model: student, adapter: a.path, dataset: "code", python: rt.python, outputRoot: outputRoot, emit: emit)
            }
            let startScore = run.baseline?.score ?? 0
            brain.remember("Code Gym on \(source.name) (\(run.gym?.count ?? 0) rounds, teacher \(run.teacher.isEmpty ? "none" : run.teacher)): " + String(format: "held-out exam %.0f%% → %.0f%%.", startScore, best.score))
            finish("done")
            return run
        } catch is CancellationError {
            finish("stopped"); throw CancellationError()
        } catch {
            finish("failed", error.localizedDescription); throw error
        }
    }
}
