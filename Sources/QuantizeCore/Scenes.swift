import Foundation
#if canImport(Metal)
import Metal
import simd
#endif

/// The ambient 3D scenes. Procedural: each one is a few shader functions in Scenes.metal.
public enum SceneKind: String, CaseIterable, Identifiable, Sendable {
    case none, quantum, galaxy, horizon, fjord, abyss, city, glass, clouds
    public var id: String { rawValue }
    public static var real: [SceneKind] { allCases.filter { $0 != .none } }

    public var title: String {
        switch self {
        case .none: return "None"
        case .quantum: return "Quantum Field"
        case .galaxy: return "Spiral Galaxy"
        case .horizon: return "Event Horizon"
        case .fjord: return "Aurora Fjord"
        case .abyss: return "Abyss"
        case .city: return "Neon City"
        case .glass: return "Liquid Glass"
        case .clouds: return "Cloud Sea"
        }
    }
    public var blurb: String {
        switch self {
        case .none: return "Just the colour wash"
        case .quantum: return "Weights snapping to fewer levels"
        case .galaxy: return "90,000 stars in slow rotation"
        case .horizon: return "Light bent around a black hole"
        case .fjord: return "Northern lights over still water"
        case .abyss: return "Jellyfish drifting in the deep"
        case .city: return "A night flight with no end"
        case .glass: return "Iridescent drops in a studio"
        case .clouds: return "Volumetric clouds at golden hour"
        }
    }
    /// Scenes with their own light-mode look. The others are drawn as ink on paper in light mode.
    var lightNative: Bool { self == .quantum || self == .glass || self == .clouds }
    /// Ray-marched scenes are soft by nature, so they render at a fraction of the output size.
    var resolution: Double {
        switch self {
        case .horizon: return 0.72
        case .clouds: return 0.60
        case .fjord: return 0.80
        case .abyss: return 0.85
        default: return 1
        }
    }
    /// Scenes that average frames over time, and the distance history is followed at (0 = each pixel's own).
    var temporal: Float? {
        switch self {
        case .clouds: return 0
        case .horizon: return 17
        case .fjord: return 1000
        default: return nil
        }
    }
    var samples: Int { [.quantum, .city, .glass, .fjord].contains(self) ? 4 : 1 }
    var bloom: Float {
        switch self {
        case .city: return 0.30
        case .horizon: return 0.26
        case .galaxy: return 0.26
        case .abyss: return 0.24
        case .quantum: return 0.16
        case .glass: return 0.10
        case .clouds: return 0.08
        default: return 0.14
        }
    }
    var exposure: Float {
        switch self { case .clouds: return 0.95; case .fjord: return 1.35; case .city: return 1.15; case .galaxy: return 1.25; case .abyss: return 1.15; default: return 1.0 }
    }
    /// Colours the scene was designed with, used unless the person asks for their theme's colours.
    var palette: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        switch self {
        case .galaxy: return ([0.22, 0.46, 1.0], [0.36, 0.30, 0.95], [1.0, 0.16, 0.40])
        case .fjord: return ([0.05, 1.0, 0.45], [0.06, 0.62, 0.85], [0.62, 0.16, 0.90])
        case .abyss: return ([0.08, 0.72, 1.0], [0.34, 0.30, 1.0], [1.0, 0.24, 0.62])
        case .city: return ([0.05, 0.62, 1.0], [0.36, 0.16, 0.95], [1.0, 0.10, 0.48])
        case .glass: return ([0.12, 0.60, 1.0], [0.52, 0.28, 1.0], [1.0, 0.34, 0.50])
        case .quantum: return ([0.04, 0.50, 1.0], [0.34, 0.22, 1.0], [1.0, 0.24, 0.52])
        default: return ([0.20, 0.52, 1.0], [0.34, 0.28, 0.98], [0.72, 0.22, 0.95])
        }
    }
}

public struct SceneFrame: Sendable {
    public var time: Double = 12
    public var energy: Float = 0          // 0…1, rises while the app is working
    public var sincePulse: Float = 100    // seconds since something finished
    public var mouse: SIMD2<Float> = .zero
    public var light = false
    public var theme: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)? // linear; nil = the scene's own palette
    public var dim: Float = 0.3
    public var blur: Float = 0
    public var saturation: Float = 1
    public var detail: Float = 1
    public var scale: Double = 1          // extra resolution factor from the quality governor
    public init() {}
}

#if canImport(Metal)
private struct Uniforms {
    var vp = matrix_identity_float4x4
    var eye = SIMD4<Float>(), right = SIMD4<Float>(), up = SIMD4<Float>(), fwd = SIMD4<Float>()
    var a = SIMD4<Float>(), b = SIMD4<Float>(), c = SIMD4<Float>()
    var t = SIMD4<Float>(), m = SIMD4<Float>(), res = SIMD4<Float>()
    var pvp = matrix_identity_float4x4
    var j = SIMD4<Float>(), k = SIMD4<Float>()
}
private struct Post { var a = SIMD4<Float>(), b = SIMD4<Float>(), c = SIMD4<Float>() }

public final class SceneRenderer {
    public let device: MTLDevice
    private let library: MTLLibrary
    private let noise: MTLTexture
    private let outputFormat: MTLPixelFormat
    private let hdr = MTLPixelFormat.rgba16Float     // small-float formats are too coarse to accumulate in
    private var pipelines: [String: MTLRenderPipelineState] = [:]
    private var down: MTLRenderPipelineState, up: MTLRenderPipelineState, composite: MTLRenderPipelineState, temporal: MTLRenderPipelineState
    private let depthOn: MTLDepthStencilState, depthRead: MTLDepthStencilState, depthOff: MTLDepthStencilState

    // Render targets, rebuilt when the size or the scene's sample count changes.
    private var key = ""
    private var color: MTLTexture!, msaa: MTLTexture?, depth: MTLTexture?
    private var chain: [MTLTexture] = []
    private var frameIndex: Float = 0

    // Temporal accumulation
    private var history: MTLTexture?, spare: MTLTexture?
    private var historyKey = "", age = 0, lastVP = matrix_identity_float4x4, lastTime = 0.0

    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), library url: URL?, output: MTLPixelFormat = .bgra8Unorm_srgb) {
        guard let device, let url, let lib = try? device.makeLibrary(URL: url) else { return nil }
        self.device = device; library = lib; outputFormat = output
        guard let n = Self.makeNoise(device) else { return nil }
        noise = n
        func ds(_ f: MTLCompareFunction, _ w: Bool) -> MTLDepthStencilState? { let d = MTLDepthStencilDescriptor(); d.depthCompareFunction = f; d.isDepthWriteEnabled = w; return device.makeDepthStencilState(descriptor: d) }
        guard let a = ds(.less, true), let b = ds(.less, false), let c = ds(.always, false) else { return nil }
        depthOn = a; depthRead = b; depthOff = c
        func post(_ f: String, _ fmt: MTLPixelFormat) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor(); d.vertexFunction = lib.makeFunction(name: "full_v"); d.fragmentFunction = lib.makeFunction(name: f); d.colorAttachments[0].pixelFormat = fmt
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let p1 = post("down_f", .rg11b10Float), let p2 = post("up_f", .rg11b10Float), let p3 = post("composite_f", output), let p4 = post("temporal_f", hdr) else { return nil }
        down = p1; up = p2; composite = p3; temporal = p4
    }

    /// Smooth tiling 3D noise. One 64³ byte texture feeds every scene.
    private static func makeNoise(_ device: MTLDevice) -> MTLTexture? {
        let n = 64
        let d = MTLTextureDescriptor(); d.textureType = .type3D; d.pixelFormat = .r16Unorm; d.width = n; d.height = n; d.depth = n; d.usage = .shaderRead; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        // Smoothed value noise on a 16³ lattice (4 texels per cell) plus a finer octave, so linear filtering never shows facets.
        var seed: UInt32 = 0x9E3779B9
        func rnd() -> Float { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return Float(seed % 65536) / 65535 }
        func lattice(_ c: Int) -> [Float] { (0..<(c * c * c)).map { _ in rnd() } }
        let l16 = lattice(16), l32 = lattice(32)
        func value(_ l: [Float], _ c: Int, _ x: Float, _ y: Float, _ z: Float) -> Float {
            let s = Float(c) / Float(n), px = x * s, py = y * s, pz = z * s
            let ix = Int(px), iy = Int(py), iz = Int(pz)
            func fade(_ f: Float) -> Float { f * f * f * (f * (f * 6 - 15) + 10) }
            let fx = fade(px - Float(ix)), fy = fade(py - Float(iy)), fz = fade(pz - Float(iz))
            func at(_ a: Int, _ b: Int, _ d: Int) -> Float { l[((iz + d) % c) * c * c + ((iy + b) % c) * c + (ix + a) % c] }
            func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
            let z0 = mix(mix(at(0, 0, 0), at(1, 0, 0), fx), mix(at(0, 1, 0), at(1, 1, 0), fx), fy)
            let z1 = mix(mix(at(0, 0, 1), at(1, 0, 1), fx), mix(at(0, 1, 1), at(1, 1, 1), fx), fy)
            return mix(z0, z1, fz)
        }
        var texels = [UInt16](repeating: 0, count: n * n * n)      // 16 bits: 8 show up as terraces in soft clouds
        for z in 0..<n { for y in 0..<n { for x in 0..<n {
            let v = value(l16, 16, Float(x), Float(y), Float(z)) * 0.78 + value(l32, 32, Float(x), Float(y), Float(z)) * 0.22
            texels[(z * n + y) * n + x] = UInt16(max(0, min(65535, ((v - 0.5) * 1.15 + 0.5) * 65535)))
        } } }
        t.replace(region: MTLRegionMake3D(0, 0, 0, n, n, n), mipmapLevel: 0, slice: 0, withBytes: texels, bytesPerRow: n * 2, bytesPerImage: n * n * 2)
        return t
    }

    private enum Blend { case none, add, premul }

    private func pipeline(_ v: String, _ f: String, _ blend: Blend, samples: Int, depth: Bool) throws -> MTLRenderPipelineState {
        let id = "\(v)|\(f)|\(blend)|\(samples)|\(depth)"
        if let p = pipelines[id] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: v); d.fragmentFunction = library.makeFunction(name: f)
        d.rasterSampleCount = samples
        if depth { d.depthAttachmentPixelFormat = .depth32Float }
        let c = d.colorAttachments[0]!
        c.pixelFormat = hdr
        if blend != .none {
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one; c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = blend == .add ? .one : .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = .one
        }
        let p = try device.makeRenderPipelineState(descriptor: d)
        pipelines[id] = p
        return p
    }

    private func targets(_ scene: SceneKind, _ w: Int, _ h: Int) {
        let id = "\(w)x\(h)s\(scene.samples)"
        guard id != key else { return }
        key = id
        func tex(_ w: Int, _ h: Int, _ fmt: MTLPixelFormat, samples: Int = 1, transient: Bool = false) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(1, w), height: max(1, h), mipmapped: false)
            d.usage = transient ? [.renderTarget] : [.renderTarget, .shaderRead]
            d.storageMode = transient ? .memoryless : .private
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
            return device.makeTexture(descriptor: d)
        }
        color = tex(w, h, hdr)
        msaa = scene.samples > 1 ? tex(w, h, hdr, samples: scene.samples, transient: true) : nil
        depth = tex(w, h, .depth32Float, samples: scene.samples, transient: true)
        chain = []
        var cw = w / 2, ch = h / 2
        for _ in 0..<5 where cw > 4 && ch > 4 { if let t = tex(cw, ch, .rg11b10Float) { chain.append(t) }; cw /= 2; ch /= 2 }
    }

    private func uniforms(_ s: SceneKind, _ f: SceneFrame, _ w: Int, _ h: Int) -> Uniforms {
        let t = Float(f.time), asp = Float(w) / Float(h), mx = f.mouse.x, my = f.mouse.y
        var eye = SIMD3<Float>(0, 0, 5), at = SIMD3<Float>(), roll: Float = 0, fov: Float = 50
        // Wide windows get a slightly tighter vertical view so the composition holds.
        switch s {
        case .quantum:
            let a = 0.35 + sin(t * 0.021) * 0.35
            eye = [sin(a) * 34 + mx * 2, 17.5 + sin(t * 0.04) * 1.5 - my, -cos(a) * 34]; at = [0, 1.5, 4]; fov = 46
        case .galaxy:
            let a = t * 0.010 + 0.6
            eye = [sin(a) * 12.0 + mx * 0.5, 5.1 + sin(t * 0.017) * 1.0 - my * 0.5, cos(a) * 12.0]; at = [0, -0.25, 0]; roll = -0.22; fov = 44
        case .horizon:
            let a = t * 0.006 - 0.4
            eye = [sin(a) * 17 + mx * 0.6, 1.75 + sin(t * 0.020) * 0.35 - my * 0.5, cos(a) * 17]; at = [-1.1 * cos(a), -0.9, 1.1 * sin(a)]; roll = 0.24; fov = 46
        case .fjord:
            eye = [mx * 0.25 + sin(t * 0.02) * 0.3, 0.95 - my * 0.1, 0]; at = [sin(t * 0.013) * 0.6 + mx * 0.3, 3.35, 12]; fov = 54
        case .abyss:
            eye = [mx * 0.3 + sin(t * 0.03) * 0.25, -my * 0.2 + 0.1, 5.4]; at = [0, 0.15, 0]; fov = 46
        case .city:
            let z = Float(fmod(f.time * 0.42, 6979))
            eye = [sin(t * 0.05) * 0.18 + mx * 0.12, 2.15 + sin(t * 0.031) * 0.20 - my * 0.1, z]; at = eye + [sin(t * 0.023) * 0.9 + mx * 0.4, -0.55, 8]; roll = sin(t * 0.027) * 0.015; fov = 54
        case .glass:
            eye = [mx * 0.35 + sin(t * 0.05) * 0.2, -my * 0.25 + 0.1, 6.6]; at = [0.1, 0, 0]; fov = 42
        case .clouds:
            eye = [mx * 0.4, 1.28 + sin(t * 0.03) * 0.06 - my * 0.1, 0]; at = eye + [0.16 + sin(t * 0.011) * 0.05, -0.085, 1]; fov = 52
        case .none: break
        }
        let fwd = simd_normalize(at - eye)
        var right = simd_normalize(simd_cross(fwd, [0, 1, 0])), upv = simd_cross(right, fwd)
        let cr = cos(roll), sr = sin(roll)
        (right, upv) = (right * cr + upv * sr, upv * cr - right * sr)
        let tanH = tan(fov * .pi / 360)
        let n: Float = 0.05, fa: Float = 160
        let view = float4x4(columns: (SIMD4(right.x, upv.x, -fwd.x, 0), SIMD4(right.y, upv.y, -fwd.y, 0), SIMD4(right.z, upv.z, -fwd.z, 0), SIMD4(-simd_dot(right, eye), -simd_dot(upv, eye), simd_dot(fwd, eye), 1)))
        let proj = float4x4(columns: (SIMD4(1 / (asp * tanH), 0, 0, 0), SIMD4(0, 1 / tanH, 0, 0), SIMD4(0, 0, fa / (n - fa), -1), SIMD4(0, 0, n * fa / (n - fa), 0)))
        var u = Uniforms()
        u.vp = proj * view
        u.eye = SIMD4(eye, tanH); u.right = SIMD4(right, asp); u.up = SIMD4(upv, 0); u.fwd = SIMD4(fwd, 0)
        let p = f.theme ?? s.palette
        u.a = SIMD4(p.0, 1); u.b = SIMD4(p.1, 1); u.c = SIMD4(p.2, 1)
        let pulse = f.sincePulse < 4 ? pow(1 - f.sincePulse / 4, 1.5) : 0
        u.t = [t, f.energy, pulse, f.sincePulse]
        u.m = [mx, my, f.light && s.lightNative ? 1 : 0, f.theme == nil ? 0 : 1]
        u.res = [Float(w), Float(h), Float(h) / 1000, f.detail]
        return u
    }

    /// Draws one frame of `scene` into `out`.
    public func encode(_ scene: SceneKind, frame f: SceneFrame, into out: MTLTexture, commands cmd: MTLCommandBuffer) throws {
        let q = max(0.4, min(1, scene.resolution * f.scale))       // below this it turns to mush
        let w = max(16, Int(Double(out.width) * q)), h = max(16, Int(Double(out.height) * q))
        targets(scene, w, h)
        guard color != nil, !chain.isEmpty else { return }
        var u = uniforms(scene, f, w, h)

        guard let distance = scene.temporal else {
            frameIndex = fmod(frameIndex + 1, 64); history = nil; spare = nil; historyKey = ""
            try drawScene(scene, f, &u, cmd)
            finish(scene, f, color, into: out, commands: cmd)
            return
        }
        // Start over when the picture is not a continuation of the last one; a new size just resamples the old picture.
        let id = "\(scene)\(f.light)\(String(describing: f.theme))"
        if id != historyKey || abs(f.time - lastTime) > 0.5 { historyKey = id; age = 0; lastVP = u.vp; lastTime = f.time }
        if history == nil { age = 0 }
        // The first picture is settled in one go, so it never starts out grainy (and a still picture never stays so).
        for _ in 0..<(age == 0 ? 12 : 1) {
            frameIndex = fmod(frameIndex + 1, 64)
            func halton(_ b: Int) -> Float { var i = Int(frameIndex) % 16 + 1, r: Float = 0, k: Float = 1; while i > 0 { k /= Float(b); r += k * Float(i % b); i /= b }; return r - 0.5 }
            u.pvp = lastVP
            u.j = [halton(2) * 2 / Float(w), halton(3) * 2 / Float(h), frameIndex, min(0.92, Float(age) / Float(age + 1))]
            u.k = [distance, scene == .clouds ? Float(f.time - lastTime) * 0.16 : 0, 0, 0]
            try drawScene(scene, f, &u, cmd)
            if spare == nil || spare!.width != w || spare!.height != h {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: hdr, width: w, height: h, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
                spare = device.makeTexture(descriptor: d)
            }
            guard let dst = spare else { return }
            let pass = MTLRenderPassDescriptor(); pass.colorAttachments[0].texture = dst; pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
            guard let e = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
            e.setRenderPipelineState(temporal)
            e.setFragmentTexture(color, index: 0); e.setFragmentTexture(history ?? color, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
            spare = history; history = dst
            lastVP = u.vp; lastTime = f.time; age += 1
        }
        if let history { finish(scene, f, history, into: out, commands: cmd) }
    }

    private func drawScene(_ scene: SceneKind, _ f: SceneFrame, _ u: inout Uniforms, _ cmd: MTLCommandBuffer) throws {

        let pass = MTLRenderPassDescriptor()
        let ca = pass.colorAttachments[0]!
        ca.loadAction = .dontCare
        if let msaa { ca.texture = msaa; ca.resolveTexture = color; ca.storeAction = .multisampleResolve } else { ca.texture = color; ca.storeAction = .store }
        pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1; pass.depthAttachment.storeAction = .dontCare
        guard let e = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setVertexTexture(noise, index: 0); e.setFragmentTexture(noise, index: 0)
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0); e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        let sm = scene.samples
        func draw(_ v: String, _ fr: String, _ n: Int, _ inst: Int = 1, blend: Blend = .none, depth ds: MTLDepthStencilState? = nil, points: Bool = false, variant: Int32 = 0) throws {
            e.setRenderPipelineState(try pipeline(v, fr, blend, samples: sm, depth: true))
            e.setDepthStencilState(ds ?? depthOn)
            var k = variant; e.setVertexBytes(&k, length: 4, index: 1)
            e.drawPrimitives(type: points ? .point : .triangle, vertexStart: 0, vertexCount: n, instanceCount: inst)
        }
        do {
            switch scene {
            case .none: break
            case .quantum:
                try draw("full_v", "quantum_bg", 3, depth: depthOff)
                try draw("quantum_v", "quantum_f", 30, 112 * 112)
            case .galaxy:
                try draw("full_v", "galaxy_bg", 3, depth: depthOff)
                try draw("galaxy_v", "galaxy_f", f.detail > 0.5 ? 620 : 300, blend: .add, depth: depthOff, points: true, variant: 1)
                try draw("galaxy_v", "galaxy_f", f.detail > 0.5 ? 90_000 : 50_000, blend: .add, depth: depthOff, points: true)
            case .horizon: try draw("full_v", "horizon_f", 3, depth: depthOff)
            case .fjord:
                try draw("full_v", "fjord_bg", 3, depth: depthOff)
                try draw("fjord_v", "fjord_f", 320 * 160 * 6, 2)
            case .abyss:
                try draw("full_v", "abyss_bg", 3, depth: depthOff)
                try draw("tent_v", "tent_f", 18 * 30 * 6, 11, blend: .premul, depth: depthOff)
                try draw("bell_v", "bell_f", 22 * 44 * 6, 11, blend: .premul, depth: depthOff)
                try draw("plankton_v", "plankton_f", 1800, blend: .add, depth: depthOff, points: true)
            case .city:
                try draw("full_v", "city_bg", 3, depth: depthOff)
                try draw("city_v", "city_f", 60, 30 * 44, variant: 1)
                try draw("traffic_v", "traffic_f", 150, blend: .add, depth: depthRead, points: true, variant: 1)
                try draw("ground_v", "ground_f", 6, blend: .premul, depth: depthOn)
                try draw("city_v", "city_f", 60, 30 * 44)
                try draw("traffic_v", "traffic_f", 150, blend: .add, depth: depthRead, points: true)
            case .glass:
                try draw("full_v", "glass_bg", 3, depth: depthOff)
                try draw("glass_v", "glass_f", 64 * 112 * 6, 9)
            case .clouds: try draw("full_v", "clouds_f", 3, depth: depthOff)
            }
        } catch { e.endEncoding(); throw error }
        e.endEncoding()
    }

    /// Bloom, tone and dim, into the window.
    private func finish(_ scene: SceneKind, _ f: SceneFrame, _ picture: MTLTexture, into out: MTLTexture, commands cmd: MTLCommandBuffer) {
        func full(_ p: MTLRenderPipelineState, _ src: [MTLTexture], _ dst: MTLTexture, _ post: Post) {
            let d = MTLRenderPassDescriptor(); d.colorAttachments[0].texture = dst; d.colorAttachments[0].loadAction = .dontCare; d.colorAttachments[0].storeAction = .store
            guard let e = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            var post = post
            e.setRenderPipelineState(p)
            for (i, t) in src.enumerated() { e.setFragmentTexture(t, index: i) }
            e.setFragmentBytes(&post, length: MemoryLayout<Post>.stride, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        func texel(_ t: MTLTexture) -> Post { var p = Post(); p.a = [0.5 / Float(t.width), 0.5 / Float(t.height), 0, 0]; return p }
        var src = picture
        for c in chain { full(down, [src], c, texel(src)); src = c }
        // widest level stays untouched as the far-blur source; the rest build the bloom
        for i in stride(from: chain.count - 2, through: 0, by: -1) { full(up, [chain[i + 1]], chain[i], texel(chain[i + 1])) }
        var p = Post()
        p.a = [0, 0, scene.bloom, f.light && !scene.lightNative ? 1 : 0]
        p.b = [f.dim, f.blur, f.saturation, 0.45]
        p.c = [f.light ? 1 : 0, scene.exposure * (f.light && scene.lightNative ? 0.84 : 1), frameIndex, 0]
        full(composite, [picture, chain[0], chain[chain.count - 1]], out, p)
    }

    /// Renders one frame to RGBA bytes and reports GPU time. Used for thumbnails, tests and tuning.
    public func snapshot(_ scene: SceneKind, frame: SceneFrame, width: Int, height: Int, warm: Int = 3) throws -> (bgra: [UInt8], gpuMS: Double) {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: outputFormat, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget]; d.storageMode = .shared
        guard let out = device.makeTexture(descriptor: d), let q = device.makeCommandQueue() else { throw QAIError("No GPU available.") }
        var times: [Double] = []
        for i in 0..<max(1, warm) {
            guard let cmd = q.makeCommandBuffer() else { throw QAIError("No GPU available.") }
            var f = frame; f.time += Double(i) / 30
            try encode(scene, frame: f, into: out, commands: cmd)
            cmd.commit(); cmd.waitUntilCompleted()
            if let e = cmd.error { throw QAIError(e.localizedDescription) }
            times.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        out.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        return (bytes, times.sorted()[times.count / 2])
    }
}

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum ScenePNG {
    /// Writes BGRA bytes as PNG or JPEG, by extension.
    public static func write(_ bgra: [UInt8], _ w: Int, _ h: Int, to url: URL) throws {
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
        guard let p = CGDataProvider(data: Data(bgra) as CFData), let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs, bitmapInfo: CGBitmapInfo(rawValue: info), provider: p, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
              let d = CGImageDestinationCreateWithURL(url as CFURL, (url.pathExtension == "jpg" ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil) else { throw QAIError("Could not write the picture.") }
        CGImageDestinationAddImage(d, img, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(d) else { throw QAIError("Could not write the picture.") }
    }
}
#endif

/// Lowers the render resolution when frames cost more than their share of GPU time, and raises it again when there is room.
public struct SceneGovernor: Sendable {
    public private(set) var scale = 1.0
    private var samples: [Double] = []
    public init() {}

    public mutating func record(_ ms: Double, budget: Double) {
        guard ms > 0, ms < 1000 else { return }
        samples.append(ms)
        guard samples.count >= 20 else { return }
        let med = samples.sorted()[10]; samples = []
        // Cost follows pixel count, so the linear scale moves with the square root.
        if med > budget { scale = max(0.35, scale * max(0.75, (budget / med).squareRoot())) }
        else if med < budget * 0.45, scale < 1 { scale = min(1, scale * 1.08) }
    }
}
