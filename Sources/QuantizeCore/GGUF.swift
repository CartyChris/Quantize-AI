import Foundation

/// Minimal, dependency-free GGUF header reader (metadata + tensor directory, never the weights).
public struct GGUFFile {
    public enum Value {
        case uint(UInt64), int(Int64), float(Double), bool(Bool), string(String)
        case array(count: Int, sample: [Value])

        public var string: String? { if case .string(let s) = self { return s }; return nil }
        public var int: Int64? {
            switch self {
            case .uint(let u): return Int64(clamping: u)
            case .int(let i): return i
            case .float(let f): return Int64(f)
            default: return nil
            }
        }
        public var count: Int? { if case .array(let c, _) = self { return c }; return nil }
        public var display: String {
            switch self {
            case .uint(let u): return "\(u)"
            case .int(let i): return "\(i)"
            case .float(let f): return String(format: "%g", f)
            case .bool(let b): return b ? "true" : "false"
            case .string(let s): return s.count > 160 ? String(s.prefix(160)) + "…" : s
            case .array(let c, let sample):
                let head = sample.prefix(4).map(\.display).joined(separator: ", ")
                return "[\(c) items" + (head.isEmpty ? "]" : ": \(head)…]")
            }
        }
    }

    public struct Tensor {
        public let name: String
        public let dims: [UInt64]
        public let type: UInt32
        public var offset: UInt64 = 0
        public var elements: Int64 { dims.reduce(Int64(1)) { $0 * Int64(clamping: $1) } }
    }

    public let version: UInt32
    public let metadata: [String: Value]
    public let metadataOrder: [String]
    public let tensors: [Tensor]
    /// Where the weights begin in the file.
    public let dataStart: UInt64

    /// How many bytes the file is short of what its own directory promises. 0 for a whole file.
    public func missingBytes(fileSize: Int64) -> Int64 {
        var end: UInt64 = 0
        for t in tensors {
            let bits: Double = GGUFFile.tensorTypeBits[t.type] ?? 0
            let bytes = UInt64(Double(t.elements) * bits / 8)
            end = max(end, dataStart + t.offset + bytes)
        }
        return max(0, Int64(clamping: end) - fileSize)
    }

    // MARK: Type tables

    public static let tensorTypeNames: [UInt32: String] = [
        0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 6: "Q5_0", 7: "Q5_1", 8: "Q8_0", 9: "Q8_1",
        10: "Q2_K", 11: "Q3_K", 12: "Q4_K", 13: "Q5_K", 14: "Q6_K", 15: "Q8_K",
        16: "IQ2_XXS", 17: "IQ2_XS", 18: "IQ3_XXS", 19: "IQ1_S", 20: "IQ4_NL", 21: "IQ3_S",
        22: "IQ2_S", 23: "IQ4_XS", 24: "I8", 25: "I16", 26: "I32", 27: "I64", 28: "F64",
        29: "IQ1_M", 30: "BF16", 34: "TQ1_0", 35: "TQ2_0", 39: "MXFP4",
    ]

    public static let tensorTypeBits: [UInt32: Double] = [
        0: 32, 1: 16, 2: 4.5, 3: 5, 6: 5.5, 7: 6, 8: 8.5, 9: 9, 10: 2.625, 11: 3.4375, 12: 4.5,
        13: 5.5, 14: 6.5625, 15: 8, 16: 2.0625, 17: 2.3125, 18: 3.0625, 19: 1.5625, 20: 4.5,
        21: 3.4375, 22: 2.5, 23: 4.25, 24: 8, 25: 16, 26: 32, 27: 64, 28: 64, 29: 1.75, 30: 16,
        34: 1.6875, 35: 2.0625, 39: 4.25,
    ]

    public static let fileTypeNames: [Int64: String] = [
        0: "F32", 1: "F16", 2: "Q4_0", 3: "Q4_1", 7: "Q8_0", 8: "Q5_0", 9: "Q5_1", 10: "Q2_K",
        11: "Q3_K_S", 12: "Q3_K_M", 13: "Q3_K_L", 14: "Q4_K_S", 15: "Q4_K_M", 16: "Q5_K_S",
        17: "Q5_K_M", 18: "Q6_K", 19: "IQ2_XXS", 20: "IQ2_XS", 21: "Q2_K_S", 22: "IQ3_XS",
        23: "IQ3_XXS", 24: "IQ1_S", 25: "IQ4_NL", 26: "IQ3_S", 27: "IQ3_M", 28: "IQ2_S",
        29: "IQ2_M", 30: "IQ4_XS", 31: "IQ1_M", 32: "BF16", 36: "TQ1_0", 37: "TQ2_0", 38: "MXFP4_MOE",
    ]

    // MARK: Reading

    private final class Reader {
        let fh: FileHandle
        var buf = Data()
        var pos = 0
        private var dropped = 0
        /// Bytes read so far, counted from the start of the file.
        var consumed: Int { dropped + pos }
        init(_ fh: FileHandle) { self.fh = fh }

        func ensure(_ n: Int) throws {
            if buf.count - pos >= n { return }
            if pos > 0 { buf.removeSubrange(0..<pos); dropped += pos; pos = 0 }
            while buf.count < n {
                guard let chunk = try fh.read(upToCount: max(1 << 20, n - buf.count)), !chunk.isEmpty else {
                    throw QAIError("Unexpected end of GGUF file.")
                }
                buf.append(chunk)
            }
        }

        func scalar<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let n = MemoryLayout<T>.size
            try ensure(n)
            var v: T = 0
            withUnsafeMutableBytes(of: &v) { dst in
                buf.copyBytes(to: dst.bindMemory(to: UInt8.self), from: (buf.startIndex + pos)..<(buf.startIndex + pos + n))
            }
            pos += n
            return T(littleEndian: v)
        }

        func string() throws -> String {
            let len = Int(try scalar(UInt64.self))
            guard len >= 0, len < 1 << 28 else { throw QAIError("Corrupt GGUF string length.") }
            try ensure(len)
            let d = buf.subdata(in: (buf.startIndex + pos)..<(buf.startIndex + pos + len))
            pos += len
            return String(data: d, encoding: .utf8) ?? String(decoding: d, as: UTF8.self)
        }

        func skipString() throws {
            let len = Int(try scalar(UInt64.self))
            guard len >= 0, len < 1 << 28 else { throw QAIError("Corrupt GGUF string length.") }
            try skip(len)
        }

        func skip(_ n: Int) throws {
            var left = n
            while left > 0 {
                let step = min(left, 1 << 20)
                try ensure(step)
                pos += step
                left -= step
            }
        }
    }

    private static func fixedSize(_ type: UInt32) -> Int? {
        switch type {
        case 0, 1, 7: return 1
        case 2, 3: return 2
        case 4, 5, 6: return 4
        case 10, 11, 12: return 8
        default: return nil
        }
    }

    private static func readValue(_ r: Reader, type: UInt32, depth: Int = 0) throws -> Value {
        switch type {
        case 0: return .uint(UInt64(try r.scalar(UInt8.self)))
        case 1: return .int(Int64(try r.scalar(Int8.self)))
        case 2: return .uint(UInt64(try r.scalar(UInt16.self)))
        case 3: return .int(Int64(try r.scalar(Int16.self)))
        case 4: return .uint(UInt64(try r.scalar(UInt32.self)))
        case 5: return .int(Int64(try r.scalar(Int32.self)))
        case 6: return .float(Double(Float(bitPattern: try r.scalar(UInt32.self))))
        case 7: return .bool(try r.scalar(UInt8.self) != 0)
        case 8: return .string(try r.string())
        case 10: return .uint(try r.scalar(UInt64.self))
        case 11: return .int(try r.scalar(Int64.self))
        case 12: return .float(Double(bitPattern: try r.scalar(UInt64.self)))
        case 9:
            let inner = try r.scalar(UInt32.self)
            let count = Int(try r.scalar(UInt64.self))
            guard count >= 0, depth < 4 else { throw QAIError("Corrupt GGUF array.") }
            var sample: [Value] = []
            if let sz = fixedSize(inner) {
                let keep = min(count, 8)
                for _ in 0..<keep { sample.append(try readValue(r, type: inner, depth: depth + 1)) }
                try r.skip((count - keep) * sz)
            } else {
                for i in 0..<count {
                    if inner == 8, i >= 8 { try r.skipString(); continue }   // vocabularies hold 100,000s of strings; only the sample is kept
                    let v = try readValue(r, type: inner, depth: depth + 1)
                    if i < 8 { sample.append(v) }
                }
            }
            return .array(count: count, sample: sample)
        default:
            throw QAIError("Unknown GGUF value type \(type).")
        }
    }

    public init(url: URL) throws {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        let r = Reader(fh)
        let magic = try r.scalar(UInt32.self)
        guard magic == 0x4655_4747 else { throw QAIError("Not a GGUF file (bad magic).") }
        version = try r.scalar(UInt32.self)
        guard version >= 2, version <= 3 else { throw QAIError("Unsupported GGUF version \(version).") }
        let tensorCount = Int(try r.scalar(UInt64.self))
        let kvCount = Int(try r.scalar(UInt64.self))
        guard tensorCount >= 0, tensorCount < 1_000_000, kvCount >= 0, kvCount < 1_000_000 else {
            throw QAIError("Corrupt GGUF header.")
        }
        var md: [String: Value] = [:]
        var order: [String] = []
        for _ in 0..<kvCount {
            let key = try r.string()
            let type = try r.scalar(UInt32.self)
            md[key] = try GGUFFile.readValue(r, type: type)
            order.append(key)
        }
        var ts: [Tensor] = []
        ts.reserveCapacity(tensorCount)
        for _ in 0..<tensorCount {
            let name = try r.string()
            let nd = Int(try r.scalar(UInt32.self))
            guard nd <= 8 else { throw QAIError("Corrupt GGUF tensor entry.") }
            var dims: [UInt64] = []
            for _ in 0..<nd { dims.append(try r.scalar(UInt64.self)) }
            let type = try r.scalar(UInt32.self)
            ts.append(Tensor(name: name, dims: dims, type: type, offset: try r.scalar(UInt64.self)))
        }
        let align = UInt64(max(1, md["general.alignment"]?.int ?? 32))
        dataStart = (UInt64(r.consumed) + align - 1) / align * align
        metadata = md
        metadataOrder = order
        tensors = ts
    }

    public static func isGGUF(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        return (try? fh.read(upToCount: 4)) == Data([0x47, 0x47, 0x55, 0x46])
    }
}
