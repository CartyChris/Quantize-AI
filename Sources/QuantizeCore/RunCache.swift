import Foundation

// MARK: - What an earlier run already finished

/// A small record kept beside the finished steps, so a stopped, crashed or repeated run picks up where it left off
/// instead of quantizing and measuring everything again. Nothing is reused unless the model, the recipe, the
/// calibration text and the finished file are all the same as when the record was written.
public struct RunCache: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        /// The step as it was asked for, and as it ended up (an AI retry can add protective overrides).
        var request: String
        var step: LadderStep
        /// Size and modification time of the finished file, so an edited or replaced file is never taken for the old one.
        var stamp: String
        var metrics: StepMetrics
        var qualityKey: String?
        var probesKey: String?
        var judge: String?
    }

    var steps: [String: Entry] = [:]
    /// The original model's own measurements.
    var reference: Entry?
    /// Files made on the way (importance matrix, F16 conversion): name → key and stamp.
    var files: [String: [String]] = [:]

    public init() {}

    static func url(in dir: URL) -> URL { dir.appendingPathComponent(".quantize-cache.json") }

    public static func load(from dir: URL) -> RunCache {
        guard let d = try? Data(contentsOf: url(in: dir)), let c = try? JSONDecoder().decode(RunCache.self, from: d) else { return RunCache() }
        return c
    }

    func save(to dir: URL) {
        if let d = try? JSONEncoder().encode(self) { try? d.write(to: RunCache.url(in: dir), options: .atomic) }
    }

    /// The finished step, when its file is still exactly what was recorded.
    func finished(_ file: URL, request: String) -> Entry? {
        guard let e = steps[file.lastPathComponent], e.request == request, !e.stamp.isEmpty, e.stamp == RunCache.stamp(of: file) else { return nil }
        return e
    }

    func has(_ file: URL, key: String) -> Bool {
        guard let f = files[file.lastPathComponent], f.count == 2, f[0] == key else { return false }
        return !f[1].isEmpty && f[1] == RunCache.stamp(of: file)
    }

    mutating func record(_ file: URL, key: String) { files[file.lastPathComponent] = [key, RunCache.stamp(of: file)] }

    // MARK: Identity

    /// FNV-1a, 64 bit. Used to notice changes, not to keep anything secret.
    public static func hash(_ parts: [String]) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for p in parts {
            for b in p.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
            h = (h ^ 0xff) &* 0x0000_0100_0000_01b3   // keeps ["ab","c"] apart from ["a","bc"]
        }
        return String(h, radix: 16)
    }

    private static func files(in url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return [] }
        guard isDir.boolValue else { return [url] }
        return ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [])
            .filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Name, size and modification time of a file, or of every file in a model folder.
    public static func stamp(of url: URL) -> String {
        let parts = files(in: url).map { f -> String in
            let a = try? FileManager.default.attributesOfItem(atPath: f.resolvingSymlinksInPath().path)
            let size = (a?[.size] as? Int64) ?? 0, time = (a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(f.lastPathComponent):\(size):\(Int(time * 1000))"
        }
        return parts.isEmpty ? "" : hash(parts)
    }

    /// The stamp plus 64 KB from the start, middle and end of each weight file. Cheap even for a 100 GB model.
    public static func fingerprint(of model: SourceModel) -> String {
        var parts = [stamp(of: model.url)]
        for f in files(in: model.url) where ["gguf", "safetensors"].contains(f.pathExtension.lowercased()) || f == model.url {
            let real = f.resolvingSymlinksInPath()
            guard let fh = try? FileHandle(forReadingFrom: real) else { continue }
            let size = UInt64(max(0, Disk.size(of: real))), window: UInt64 = 65_536
            for at in Set([0, size / 2, size > window ? size - window : 0]).sorted() {
                try? fh.seek(toOffset: at)
                if let d = try? fh.read(upToCount: Int(window)) { parts.append(String(digest(d), radix: 16)) }
            }
            try? fh.close()
        }
        return hash(parts)
    }

    private static func digest(_ d: Data) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in for b in raw { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 } }
        return h
    }

    /// Everything about a step that changes the bytes it produces.
    static func recipe(_ s: LadderStep) -> [String] {
        [s.format.rawValue, s.quant, "\(s.mlxBits ?? 0)", s.mlxRecipe ?? "", "\(s.groupSize ?? 0)", s.tokenEmbeddingType ?? "", s.outputTensorType ?? ""]
            + s.overrides.map { "\($0.pattern)=\($0.type)" }
    }
}

// MARK: - Failures in plain words

public enum Explain {
    /// Engine errors are written for engine developers. This adds what went wrong and what to do, and keeps the original text below it.
    public static func failure(_ raw: String) -> String {
        guard let plain = reason(raw) else { return raw }
        return raw.hasPrefix(plain) ? raw : plain + "\n" + raw
    }

    public static func reason(_ raw: String) -> String? {
        let t = raw.lowercased()
        func any(_ s: String...) -> Bool { s.contains { t.contains($0) } }
        if any("no space left on device", "disk quota exceeded", "not enough space") {
            return "The disk is full. Free some space, then run again. Finished steps are kept."
        }
        if any("outofmemory", "out of memory", "insufficient memory", "failed to allocate", "cannot allocate memory", "std::bad_alloc", "unable to allocate", "[metal::malloc]") {
            return "The Mac ran out of memory. Close other apps, or choose a smaller step or a shorter context, then run again."
        }
        if any("is not within the file bounds", "tensor data is not within", "file is corrupted", "invalid magic", "unexpected end of gguf", "incomplete metadata", "file not fully covered", "metadataincompletebuffer", "invalidheader") {
            return "The model file is incomplete or damaged, most often because a download was cut short. Download it again."
        }
        if any("unknown model architecture", "no module named 'mlx_lm.models", "architecture not supported") || t.range(of: #"model type \S+ not supported|model \S+ (is )?not supported"#, options: .regularExpression) != nil {
            return "This engine doesn't know this kind of model yet. Another format (GGUF or MLX), or a newer engine, may."
        }
        if any("unable to load vocabulary", "error loading model vocabulary", "tokenizer class", "can't load tokenizer") {
            return "The model's tokenizer could not be read. Check that the tokenizer files came with the model."
        }
        if any("operation not permitted", "permission denied") {
            return "macOS did not allow access to that folder. Choose another output folder, or allow it in System Settings → Privacy & Security → Files and Folders."
        }
        return nil
    }
}
