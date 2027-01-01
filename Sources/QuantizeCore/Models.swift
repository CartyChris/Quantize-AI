import Foundation
#if os(Windows)
import WinSDK
#endif

// MARK: - Hardware

public struct Hardware: Sendable {
    public let ramBytes: Int64
    public let chip: String
    public let cores: Int
    public let performanceCores: Int

    public var ramGB: Double { Double(ramBytes) / 1_073_741_824 }
    public var summary: String { "\(chip) · \(Int(ramGB.rounded())) GB" }

    #if canImport(Darwin)
    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var v: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
        return Int(v)
    }

    public static let current: Hardware = {
        let ram = Int64(ProcessInfo.processInfo.physicalMemory)
        let chip = sysctlString("machdep.cpu.brand_string") ?? "Mac"
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let perf = sysctlInt("hw.perflevel0.physicalcpu") ?? cores
        return Hardware(ramBytes: ram, chip: chip, cores: cores, performanceCores: max(1, perf))
    }()
    #else
    public static let current: Hardware = {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        var chip = processorName() ?? "PC"
        if let gpu = nvidiaGPU() { chip += " + " + gpu }
        return Hardware(ramBytes: Int64(ProcessInfo.processInfo.physicalMemory), chip: chip, cores: cores, performanceCores: max(1, cores))
    }()

    private static func processorName() -> String? {
        #if os(Windows)
        var buf = [WCHAR](repeating: 0, count: 256)
        var size = DWORD(buf.count * MemoryLayout<WCHAR>.size)
        let status = "HARDWARE\\DESCRIPTION\\System\\CentralProcessor\\0".withCString(encodedAs: UTF16.self) { key in
            "ProcessorNameString".withCString(encodedAs: UTF16.self) { value in
                RegGetValueW(HKEY_LOCAL_MACHINE, key, value, DWORD(RRF_RT_REG_SZ), nil, &buf, &size)
            }
        }
        return status == 0 ? String(decodingCString: buf, as: UTF16.self).trimmingCharacters(in: .whitespaces) : nil
        #else
        let info = (try? String(contentsOfFile: "/proc/cpuinfo", encoding: .utf8)) ?? ""
        return info.firstMatch(#"model name\s*:\s*([^\n]+)"#)
        #endif
    }

    /// The first NVIDIA GPU and its memory, when the driver's nvidia-smi is installed.
    private static func nvidiaGPU() -> String? {
        guard let smi = ToolLocator.find("nvidia-smi") else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = smi; p.arguments = ["--query-gpu=name,memory.total", "--format=csv,noheader,nounits"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let parts = (text.split(whereSeparator: \.isNewline).first ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard p.terminationStatus == 0, parts.count == 2, let mb = Double(parts[1]) else { return nil }
        return "\(parts[0]) \(Int((mb / 1024).rounded())) GB"
    }
    #endif
}

// MARK: - Source model

public enum ModelFormat: String, Codable, Sendable, CaseIterable {
    case gguf, mlx, hf
    public var title: String {
        switch self {
        case .gguf: return "GGUF"
        case .mlx: return "MLX"
        case .hf: return "Safetensors"
        }
    }
}

public struct SourceModel: Identifiable, Hashable, Sendable {
    public var id: String { url.path }
    public let url: URL
    public let format: ModelFormat
    public var name: String
    public var architecture: String
    public var paramCount: Int64
    public var sizeBytes: Int64
    public var precisionLabel: String
    public var bitsPerWeight: Double
    public var isQuantized: Bool
    public var layerCount: Int
    public var contextLength: Int
    public var embeddingLength: Int
    public var headCount: Int
    public var kvHeadCount: Int
    public var vocabSize: Int
    public var hasChatTemplate: Bool
    public var details: [DetailRow]
    public var tensorMix: [TensorMixRow]
    public var tensors: [TensorInfo] = []
    /// Set when the files on disk are not whole, such as a download that was cut short. Nothing made from such a model can work.
    public var problem: String?

    /// One entry of the tensor directory (no weights), used by the Weight Lab and the 3D map.
    public struct TensorInfo: Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let shape: [Int]
        public let type: String
        public let bits: Double
        public let params: Int64
        /// Transformer block index, or nil for embeddings / output / norms.
        public var layer: Int? {
            (name.firstMatch(#"(?:^|\.)(?:blk|layers|h)\.(\d+)\."#)).flatMap(Int.init)
        }
        /// Short role inside the block, e.g. "attn_q" or "mlp.down_proj".
        public var role: String {
            var r = name
            if let range = r.range(of: #"^.*?(?:blk|layers|h)\.\d+\."#, options: .regularExpression) { r.removeSubrange(range) }
            for suffix in [".weight", ".scales", ".biases"] where r.hasSuffix(suffix) { r.removeLast(suffix.count) }
            return r
        }
    }

    public struct DetailRow: Hashable, Sendable { public let key: String; public let value: String }
    public struct TensorMixRow: Hashable, Sendable, Identifiable {
        public var id: String { type }
        public let type: String
        public let tensors: Int
        public let params: Int64
    }

    public static func == (a: SourceModel, b: SourceModel) -> Bool { a.url == b.url && a.sizeBytes == b.sizeBytes }
    public func hash(into h: inout Hasher) { h.combine(url) }

    /// Bytes of KV cache per context token (f16 keys+values across all layers).
    public var kvBytesPerToken: Int64 {
        guard layerCount > 0, embeddingLength > 0 else { return 0 }
        let heads = max(1, headCount)
        let kvHeads = kvHeadCount > 0 ? kvHeadCount : heads
        let headDim = embeddingLength / heads
        return Int64(layerCount) * 2 * Int64(kvHeads * headDim) * 2
    }

    /// Short machine-readable description handed to the AI planner.
    public var plannerCard: String {
        var lines = [
            "name: \(name)", "format: \(format.rawValue)", "architecture: \(architecture)",
            "parameters: \(Fmt.params(paramCount)) (\(paramCount))",
            "file_size: \(Fmt.bytes(sizeBytes))", "current_precision: \(precisionLabel)",
            String(format: "current_bits_per_weight: %.2f", bitsPerWeight),
            "already_quantized: \(isQuantized)", "layers: \(layerCount)",
            "hidden_size: \(embeddingLength)", "attention_heads: \(headCount)", "kv_heads: \(kvHeadCount)",
            "native_context: \(contextLength)", "vocab_size: \(vocabSize)",
        ]
        if !tensorMix.isEmpty {
            lines.append("tensor_types: " + tensorMix.map { "\($0.type)×\($0.tensors) (\(Fmt.params($0.params)) params)" }.joined(separator: ", "))
        }
        return lines.joined(separator: "\n")
    }
}

public enum ModelInspector {
    /// Resolves whatever the user dropped (file or folder) into an inspectable model.
    public static func inspect(_ input: URL) throws -> SourceModel {
        let url = input.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw QAIError("Nothing found at \(url.path).")
        }
        if !isDir.boolValue {
            if GGUFFile.isGGUF(url) { return try inspectGGUF(url) }
            if ["safetensors", "json"].contains(url.pathExtension.lowercased()) {
                return try inspect(url.deletingLastPathComponent())
            }
            throw QAIError("“\(url.lastPathComponent)” is not a GGUF file. Drop a .gguf file, or a folder containing an MLX / Hugging Face model.")
        }
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        let hasConfig = items.contains { $0.lastPathComponent == "config.json" }
        let hasWeights = items.contains { $0.pathExtension == "safetensors" }
        if hasConfig && hasWeights { return try inspectSafetensorsFolder(url, items: items) }
        let ggufs = items.filter { $0.pathExtension.lowercased() == "gguf" && !$0.lastPathComponent.lowercased().contains("mmproj") }
            .sorted { Disk.size(of: $0) > Disk.size(of: $1) }
        if let first = ggufs.first { return try inspectGGUF(first) }
        // Hugging Face cache layout: models--org--name/snapshots/<rev>/
        let snapshots = url.appendingPathComponent("snapshots")
        if let revs = try? FileManager.default.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil), let rev = revs.first {
            return try inspect(rev)
        }
        throw QAIError("No model found in “\(url.lastPathComponent)”. Expected a .gguf file, or config.json plus .safetensors weights.")
    }

    // MARK: GGUF

    static func inspectGGUF(_ url: URL) throws -> SourceModel {
        let g = try GGUFFile(url: url)
        let md = g.metadata
        let arch = md["general.architecture"]?.string ?? "unknown"
        func archInt(_ suffix: String) -> Int { Int(md["\(arch).\(suffix)"]?.int ?? 0) }

        var size = Disk.size(of: url)
        // Split GGUF: sum sibling shards.
        let base = url.lastPathComponent
        if let prefix = base.firstMatch(#"^(.*)-\d{5}-of-\d{5}\.gguf$"#) {
            let sibs = (try? FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
            size = sibs.filter { $0.lastPathComponent.hasPrefix(prefix + "-") && $0.pathExtension == "gguf" }.reduce(0) { $0 + Disk.size(of: $1) }
        }

        var mix: [String: (Int, Int64)] = [:]
        var params: Int64 = 0
        var weightBits: Double = 0
        for t in g.tensors {
            let n = t.elements
            params += n
            let tn = GGUFFile.tensorTypeNames[t.type] ?? "T\(t.type)"
            mix[tn, default: (0, 0)].0 += 1
            mix[tn, default: (0, 0)].1 += n
            weightBits += Double(n) * (GGUFFile.tensorTypeBits[t.type] ?? 16)
        }
        let mixRows = mix.map { SourceModel.TensorMixRow(type: $0.key, tensors: $0.value.0, params: $0.value.1) }
            .sorted { $0.params > $1.params }
        let bpw = params > 0 ? weightBits / Double(params) : 0
        let ftype = md["general.file_type"]?.int
        var precision = ftype.flatMap { GGUFFile.fileTypeNames[$0] } ?? (mixRows.first?.type ?? "?")
        if ftype == nil, let dominant = mixRows.first?.type { precision = dominant }
        let quantized = bpw < 15.5

        let fileStem = url.deletingPathExtension().lastPathComponent
        var name = md["general.name"]?.string ?? fileStem
        if name.isEmpty || name.count > 80 { name = fileStem }

        var details: [SourceModel.DetailRow] = []
        for key in g.metadataOrder {
            guard let v = md[key] else { continue }
            if key.hasPrefix("tokenizer.ggml.") && v.count != nil && key != "tokenizer.ggml.tokens" { continue }
            if key == "tokenizer.chat_template" {
                details.append(.init(key: key, value: "present (\(v.string?.count ?? 0) chars)"))
            } else {
                details.append(.init(key: key, value: v.display))
            }
        }

        let infos = g.tensors.map { t in
            SourceModel.TensorInfo(name: t.name, shape: t.dims.map { Int($0) }, type: GGUFFile.tensorTypeNames[t.type] ?? "T\(t.type)", bits: GGUFFile.tensorTypeBits[t.type] ?? 16, params: t.elements)
        }
        var model = SourceModel(
            url: url, format: .gguf, name: name, architecture: arch, paramCount: params, sizeBytes: size,
            precisionLabel: precision, bitsPerWeight: bpw, isQuantized: quantized,
            layerCount: archInt("block_count"), contextLength: archInt("context_length"),
            embeddingLength: archInt("embedding_length"), headCount: archInt("attention.head_count"),
            kvHeadCount: archInt("attention.head_count_kv"),
            vocabSize: md["tokenizer.ggml.tokens"]?.count ?? archInt("vocab_size"),
            hasChatTemplate: md["tokenizer.chat_template"] != nil, details: details, tensorMix: mixRows)
        model.tensors = infos
        let short = g.missingBytes(fileSize: Disk.size(of: url))
        if short > 0 {
            model.problem = "This file is incomplete: \(Fmt.bytes(short)) is missing from the end, usually because a download was cut short. Download it again."
        } else if let n = base.firstMatch(#"-\d{5}-of-(\d{5})\.gguf$"#).flatMap(Int.init), let prefix = base.firstMatch(#"^(.*)-\d{5}-of-\d{5}\.gguf$"#) {
            let dir = url.deletingLastPathComponent(), total = String(format: "%05d", n)
            let missing = (1...max(1, n)).filter { !FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(prefix)-\(String(format: "%05d", $0))-of-\(total).gguf").path) }
            if !missing.isEmpty { model.problem = "This model comes in \(n) parts and \(missing.count) \(missing.count == 1 ? "is" : "are") missing: part \(missing.prefix(6).map(String.init).joined(separator: ", ")). Put every part in the same folder." }
        }
        return model
    }

    // MARK: Safetensors folders (MLX or Hugging Face)

    struct STHeader {
        var format: String?
        var tensors: [(name: String, dtype: String, elements: Int64, shape: [Int])] = []
        /// Where the last tensor ends, counted from the start of the file.
        var end: Int64 = 0
    }

    static func readSafetensorsHeader(_ url: URL) throws -> STHeader {
        let fh = try FileHandle(forReadingFrom: url.resolvingSymlinksInPath())
        defer { try? fh.close() }
        guard let lenData = try fh.read(upToCount: 8), lenData.count == 8 else { throw QAIError("Corrupt safetensors file.") }
        let len = lenData.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian
        guard len > 0, len < 512 << 20 else { throw QAIError("Corrupt safetensors header.") }
        guard let json = try fh.read(upToCount: Int(len)),
              let obj = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
            throw QAIError("Unreadable safetensors header.")
        }
        var h = STHeader()
        if let meta = obj["__metadata__"] as? [String: Any] { h.format = meta["format"] as? String }
        for (k, v) in obj where k != "__metadata__" {
            guard let d = v as? [String: Any], let dtype = d["dtype"] as? String, let shape = d["shape"] as? [Any] else { continue }
            let n = shape.reduce(Int64(1)) { $0 * ((($1 as? NSNumber)?.int64Value) ?? 1) }
            h.tensors.append((k, dtype, n, shape.map { ($0 as? NSNumber)?.intValue ?? 1 }))
            if let last = (d["data_offsets"] as? [NSNumber])?.last { h.end = max(h.end, 8 + Int64(len) + last.int64Value) }
        }
        return h
    }

    static func inspectSafetensorsFolder(_ url: URL, items: [URL]) throws -> SourceModel {
        let cfgData = try Data(contentsOf: url.appendingPathComponent("config.json"))
        let cfg = (try JSONSerialization.jsonObject(with: cfgData) as? [String: Any]) ?? [:]
        func int(_ keys: String...) -> Int {
            for k in keys { if let n = cfg[k] as? NSNumber { return n.intValue } }
            if let text = cfg["text_config"] as? [String: Any] {
                for k in keys { if let n = text[k] as? NSNumber { return n.intValue } }
            }
            return 0
        }
        let quant = (cfg["quantization"] as? [String: Any]) ?? (cfg["quantization_config"] as? [String: Any])
        let qBits = (quant?["bits"] as? NSNumber)?.intValue

        let weights = items.filter { $0.pathExtension == "safetensors" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var isMLX = quant?["group_size"] != nil
        var params: Int64 = 0
        var mix: [String: (Int, Int64)] = [:]
        var weightBytes: Int64 = 0
        var infos: [SourceModel.TensorInfo] = []
        var broken: [String] = []
        for w in weights {
            weightBytes += Disk.size(of: w)
            guard let h = try? readSafetensorsHeader(w) else { broken.append(w.lastPathComponent); continue }
            if h.end > Disk.size(of: w) { broken.append(w.lastPathComponent) }
            if h.format == "mlx" { isMLX = true }
            for t in h.tensors {
                if qBits != nil, t.name.hasSuffix(".scales") || t.name.hasSuffix(".biases") { continue }
                var n = t.elements
                var label = t.dtype
                if let qBits, t.dtype == "U32" {
                    n = n * 32 / Int64(max(1, qBits))
                    label = "\(qBits)-bit"
                }
                params += n
                mix[label, default: (0, 0)].0 += 1
                mix[label, default: (0, 0)].1 += n
                let bits: Double = t.dtype == "U32" ? Double(qBits ?? 4) + 0.5 : (t.dtype == "F32" ? 32 : 16)
                infos.append(.init(name: t.name, shape: t.shape, type: label, bits: bits, params: n))
            }
        }
        let size = Disk.size(of: url)
        let bpw = params > 0 ? Double(weightBytes) * 8 / Double(params) : 0
        let mixRows = mix.map { SourceModel.TensorMixRow(type: $0.key, tensors: $0.value.0, params: $0.value.1) }.sorted { $0.params > $1.params }
        let dominant = mixRows.first?.type ?? "?"
        let precision: String
        if let qBits { precision = "\(qBits)-bit" }
        else if dominant == "F16" { precision = "FP16" }
        else if dominant == "BF16" { precision = "BF16" }
        else if dominant == "F32" { precision = "FP32" }
        else { precision = dominant }

        var name = url.lastPathComponent
        if url.path.contains("/snapshots/"), let repo = url.path.firstMatch(#"models--([^/]+)/snapshots"#) {
            name = repo.components(separatedBy: "--").last ?? repo
        }
        let tokCfg = url.appendingPathComponent("tokenizer_config.json")
        let hasTemplate = FileManager.default.fileExists(atPath: url.appendingPathComponent("chat_template.jinja").path)
            || ((try? String(contentsOf: tokCfg, encoding: .utf8))?.contains("\"chat_template\"") ?? false)

        var details: [SourceModel.DetailRow] = []
        for key in cfg.keys.sorted() {
            guard let v = cfg[key] else { continue }
            if v is [String: Any] || v is [Any] {
                if let d = try? JSONSerialization.data(withJSONObject: v), let s = String(data: d, encoding: .utf8) {
                    details.append(.init(key: key, value: s.count > 160 ? String(s.prefix(160)) + "…" : s))
                }
            } else {
                details.append(.init(key: key, value: "\(v)"))
            }
        }
        let heads = int("num_attention_heads", "n_head")
        var model = SourceModel(
            url: url, format: isMLX ? .mlx : .hf, name: name,
            architecture: (cfg["model_type"] as? String) ?? "unknown", paramCount: params, sizeBytes: size,
            precisionLabel: precision, bitsPerWeight: bpw, isQuantized: qBits != nil,
            layerCount: int("num_hidden_layers", "n_layer"), contextLength: int("max_position_embeddings", "n_positions"),
            embeddingLength: int("hidden_size", "n_embd"), headCount: heads,
            kvHeadCount: int("num_key_value_heads") == 0 ? heads : int("num_key_value_heads"),
            vocabSize: int("vocab_size"), hasChatTemplate: hasTemplate, details: details, tensorMix: mixRows)
        // The index names every shard; a folder without one of them loads only part of the model.
        if let d = try? Data(contentsOf: url.appendingPathComponent("model.safetensors.index.json")), let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let map = o["weight_map"] as? [String: String] {
            let have = Set(weights.map(\.lastPathComponent)), missing = Set(map.values).subtracting(have).sorted()
            if !missing.isEmpty { model.problem = "\(missing.count) of this model's \(Set(map.values).count) weight files \(missing.count == 1 ? "is" : "are") missing: \(missing.prefix(3).joined(separator: ", "))\(missing.count > 3 ? "…" : ""). Download the model again." }
        }
        if model.problem == nil, let b = broken.first {
            model.problem = "\(b)\(broken.count > 1 ? " and \(broken.count - 1) more" : "") \(broken.count > 1 ? "are" : "is") incomplete, usually because a download was cut short. Download the model again."
        }
        model.tensors = infos.sorted { ($0.layer ?? -1, $0.name) < ($1.layer ?? -1, $1.name) }
        return model
    }
}

// MARK: - Memory fit

public enum FitLevel: String, Codable, Sendable {
    case comfortable, tight, tooBig
    public var title: String {
        switch self {
        case .comfortable: return "Fits"
        case .tight: return "Tight"
        case .tooBig: return "Too big"
        }
    }
}

public struct MemoryEstimate: Sendable {
    public let weights: Int64
    public let context: Int64
    public let overhead: Int64
    public var total: Int64 { weights + context + overhead }

    public func fit(budgetGB: Double) -> FitLevel {
        let budget = budgetGB * 1_073_741_824
        let t = Double(total)
        if t <= budget * 0.70 { return .comfortable }
        if t <= budget * 0.86 { return .tight }
        return .tooBig
    }

    public static func estimate(weightBytes: Int64, model: SourceModel, context: Int) -> MemoryEstimate {
        let ctx = max(512, context)
        var kv = model.kvBytesPerToken * Int64(ctx)
        if kv == 0 { kv = Int64(Double(weightBytes) * 0.08) }
        let overhead = Int64(400_000_000) + Int64(Double(weightBytes) * 0.03)
        return MemoryEstimate(weights: weightBytes, context: kv, overhead: overhead)
    }
}

// MARK: - Quantization catalog

public struct QuantOption: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let format: ModelFormat
    public let bpw: Double
    public let needsImatrix: Bool
    public let defaultOn: Bool
    public let quality: String
    public let blurb: String
    public var mlxBits: Int? = nil
    public var mlxRecipe: String? = nil
}

public enum QuantCatalog {
    public static let gguf: [QuantOption] = [
        .init(key: "Q8_0", format: .gguf, bpw: 8.50, needsImatrix: false, defaultOn: true, quality: "Near-lossless", blurb: "Practically indistinguishable from the original. The reference tier."),
        .init(key: "Q6_K", format: .gguf, bpw: 6.56, needsImatrix: false, defaultOn: true, quality: "Excellent", blurb: "Very high quality, a third smaller than Q8."),
        .init(key: "Q5_K_M", format: .gguf, bpw: 5.70, needsImatrix: false, defaultOn: true, quality: "Great", blurb: "High quality; a safe pick when you have headroom."),
        .init(key: "Q5_K_S", format: .gguf, bpw: 5.57, needsImatrix: false, defaultOn: false, quality: "Great", blurb: "Slightly smaller Q5 with uniform tensors."),
        .init(key: "Q4_K_M", format: .gguf, bpw: 4.89, needsImatrix: false, defaultOn: true, quality: "Sweet spot", blurb: "The community default: best balance of size and quality."),
        .init(key: "Q4_K_S", format: .gguf, bpw: 4.67, needsImatrix: false, defaultOn: false, quality: "Good", blurb: "A little smaller than Q4_K_M for a small quality cost."),
        .init(key: "IQ4_XS", format: .gguf, bpw: 4.46, needsImatrix: true, defaultOn: false, quality: "Good", blurb: "Importance-weighted 4-bit. Smaller than Q4_K_S at similar quality."),
        .init(key: "Q3_K_L", format: .gguf, bpw: 4.30, needsImatrix: false, defaultOn: false, quality: "Fair", blurb: "3-bit with 5-bit protection on sensitive tensors."),
        .init(key: "Q3_K_M", format: .gguf, bpw: 4.00, needsImatrix: false, defaultOn: true, quality: "Fair", blurb: "Noticeable loss, still useful when memory is tight."),
        .init(key: "IQ3_M", format: .gguf, bpw: 3.76, needsImatrix: true, defaultOn: false, quality: "Fair", blurb: "Importance-weighted 3-bit; beats Q3_K_M per byte."),
        .init(key: "Q3_K_S", format: .gguf, bpw: 3.64, needsImatrix: false, defaultOn: false, quality: "Low", blurb: "Uniform 3-bit. Visible degradation."),
        .init(key: "IQ3_XXS", format: .gguf, bpw: 3.25, needsImatrix: true, defaultOn: false, quality: "Low", blurb: "Very small importance-weighted 3-bit."),
        .init(key: "Q2_K", format: .gguf, bpw: 3.16, needsImatrix: false, defaultOn: true, quality: "Last resort", blurb: "Heavy loss. Only for squeezing a large model in."),
        .init(key: "IQ2_M", format: .gguf, bpw: 2.93, needsImatrix: true, defaultOn: false, quality: "Last resort", blurb: "Importance-weighted 2-bit. Big models only."),
        .init(key: "IQ2_XXS", format: .gguf, bpw: 2.38, needsImatrix: true, defaultOn: false, quality: "Extreme", blurb: "Smallest practical size. Expect clear capability loss."),
    ]

    public static let mlx: [QuantOption] = [
        .init(key: "8bit", format: .mlx, bpw: 8.5, needsImatrix: false, defaultOn: true, quality: "Near-lossless", blurb: "Practically indistinguishable from full precision.", mlxBits: 8),
        .init(key: "6bit", format: .mlx, bpw: 6.5, needsImatrix: false, defaultOn: true, quality: "Excellent", blurb: "Very high quality at three quarters the size of 8-bit.", mlxBits: 6),
        .init(key: "5bit", format: .mlx, bpw: 5.5, needsImatrix: false, defaultOn: true, quality: "Great", blurb: "High quality with meaningful savings.", mlxBits: 5),
        .init(key: "mixed_4_6", format: .mlx, bpw: 4.8, needsImatrix: false, defaultOn: false, quality: "Sweet spot+", blurb: "4-bit with 6-bit protection on sensitive layers (Q4_K_M-style).", mlxBits: 4, mlxRecipe: "mixed_4_6"),
        .init(key: "4bit", format: .mlx, bpw: 4.5, needsImatrix: false, defaultOn: true, quality: "Sweet spot", blurb: "The MLX community default.", mlxBits: 4),
        .init(key: "mixed_3_6", format: .mlx, bpw: 4.0, needsImatrix: false, defaultOn: true, quality: "Fair", blurb: "3-bit body with 6-bit protection where it matters most.", mlxBits: 3, mlxRecipe: "mixed_3_6"),
        .init(key: "mixed_3_4", format: .mlx, bpw: 3.66, needsImatrix: false, defaultOn: false, quality: "Fair", blurb: "3-bit body with 4-bit protected layers.", mlxBits: 3, mlxRecipe: "mixed_3_4"),
        .init(key: "3bit", format: .mlx, bpw: 3.5, needsImatrix: false, defaultOn: true, quality: "Low", blurb: "Uniform 3-bit. Visible degradation.", mlxBits: 3),
        .init(key: "mixed_2_6", format: .mlx, bpw: 3.14, needsImatrix: false, defaultOn: false, quality: "Last resort", blurb: "2-bit body, 6-bit protected layers.", mlxBits: 2, mlxRecipe: "mixed_2_6"),
        .init(key: "2bit", format: .mlx, bpw: 2.5, needsImatrix: false, defaultOn: false, quality: "Extreme", blurb: "Smallest size. Expect clear capability loss.", mlxBits: 2),
    ]

    public static func options(for format: ModelFormat) -> [QuantOption] { format == .gguf ? gguf : mlx }

    public static func option(_ key: String, format: ModelFormat) -> QuantOption? {
        options(for: format).first { $0.key.caseInsensitiveCompare(key) == .orderedSame }
    }

    /// GGML tensor types accepted by `--tensor-type` / embedding overrides.
    public static let ggufTensorTypes = ["f32", "f16", "bf16", "q8_0", "q6_k", "q5_k", "q4_k", "q3_k", "q2_k", "iq4_xs", "iq3_s", "iq3_xxs", "iq2_s", "iq2_xs", "iq2_xxs"]
}

// MARK: - Ladder

public struct TensorOverride: Codable, Hashable, Sendable {
    public var pattern: String
    /// GGML tensor type for GGUF (e.g. "q6_k"); bit width as string for MLX (e.g. "6").
    public var type: String
    public init(pattern: String, type: String) { self.pattern = pattern; self.type = type }
}

public struct LadderStep: Identifiable, Hashable, Codable, Sendable {
    public var id: String { label }
    public var label: String
    public var format: ModelFormat
    public var quant: String
    public var bpw: Double
    public var enabled: Bool
    public var needsImatrix: Bool
    public var quality: String
    public var rationale: String
    public var mlxBits: Int?
    public var mlxRecipe: String?
    public var groupSize: Int?
    public var tokenEmbeddingType: String?
    public var outputTensorType: String?
    public var overrides: [TensorOverride]
    public var fromAI: Bool

    public init(option: QuantOption, enabled: Bool) {
        label = option.key; format = option.format; quant = option.key; bpw = option.bpw
        self.enabled = enabled; needsImatrix = option.needsImatrix; quality = option.quality
        rationale = option.blurb; mlxBits = option.mlxBits; mlxRecipe = option.mlxRecipe
        groupSize = nil; tokenEmbeddingType = nil; outputTensorType = nil; overrides = []; fromAI = false
    }

    public func estimatedBytes(for model: SourceModel) -> Int64 {
        Int64(Double(model.paramCount) * bpw / 8) + 6_000_000
    }

    public var hasCustomizations: Bool {
        tokenEmbeddingType != nil || outputTensorType != nil || !overrides.isEmpty || groupSize != nil
    }
}

public enum Planner {
    /// Deterministic plan used when no AI provider is connected (and as the AI's starting point).
    public static func defaultLadder(for model: SourceModel, target: ModelFormat? = nil, budgetGB: Double, context: Int) -> [LadderStep] {
        let format: ModelFormat = target ?? (model.format == .gguf ? .gguf : .mlx)
        let options = QuantCatalog.options(for: format)
        let smaller = options.filter { $0.bpw < model.bitsPerWeight * 0.97 || model.bitsPerWeight == 0 }
        var steps = smaller.map { LadderStep(option: $0, enabled: $0.defaultOn) }
        func fit(_ s: LadderStep) -> FitLevel {
            MemoryEstimate.estimate(weightBytes: s.estimatedBytes(for: model), model: model, context: context).fit(budgetGB: budgetGB)
        }
        // Make sure the largest step that fits comfortably is part of the run.
        if let idx = steps.firstIndex(where: { fit($0) == .comfortable }) {
            steps[idx].enabled = true
        } else if let idx = steps.lastIndex(where: { fit($0) != .tooBig }) {
            steps[idx].enabled = true
        } else if let last = steps.indices.last {
            // Nothing fits: push all the way down.
            for i in steps.indices where steps[i].bpw <= 3.3 { steps[i].enabled = true }
            steps[last].enabled = true
        }
        // Skip steps that are far too large for the budget unless they are the reference tier.
        for i in steps.indices where fit(steps[i]) == .tooBig && i != 0 {
            let est = Double(steps[i].estimatedBytes(for: model)) / 1_073_741_824
            if est > budgetGB * 1.6 { steps[i].enabled = false }
        }
        return steps
    }

    public static func recommended(in steps: [LadderStep], model: SourceModel, budgetGB: Double, context: Int) -> LadderStep? {
        let enabled = steps.filter(\.enabled)
        func fit(_ s: LadderStep) -> FitLevel {
            MemoryEstimate.estimate(weightBytes: s.estimatedBytes(for: model), model: model, context: context).fit(budgetGB: budgetGB)
        }
        return enabled.first { fit($0) == .comfortable } ?? enabled.last { fit($0) == .tight } ?? enabled.last
    }
}
