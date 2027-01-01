import SwiftUI
import QuantizeCore

// MARK: - Palette

enum Theme {
    static let presets: [(name: String, a: Color, b: Color, c: Color)] = [
        ("Indigo", Color(red: 0.25, green: 0.52, blue: 1.0), Color(red: 0.40, green: 0.38, blue: 0.98), Color(red: 0.66, green: 0.36, blue: 0.97)),
        ("Ocean", Color(red: 0.10, green: 0.70, blue: 0.90), Color(red: 0.08, green: 0.50, blue: 0.94), Color(red: 0.18, green: 0.36, blue: 0.90)),
        ("Aurora", Color(red: 0.10, green: 0.75, blue: 0.62), Color(red: 0.12, green: 0.58, blue: 0.78), Color(red: 0.44, green: 0.42, blue: 0.95)),
        ("Sunset", Color(red: 0.98, green: 0.55, blue: 0.25), Color(red: 0.94, green: 0.34, blue: 0.46), Color(red: 0.72, green: 0.30, blue: 0.80)),
        ("Forest", Color(red: 0.36, green: 0.74, blue: 0.36), Color(red: 0.16, green: 0.60, blue: 0.44), Color(red: 0.10, green: 0.48, blue: 0.50)),
        ("Graphite", Color(red: 0.52, green: 0.56, blue: 0.62), Color(red: 0.42, green: 0.46, blue: 0.54), Color(red: 0.34, green: 0.37, blue: 0.45)),
    ]
    // Set once at launch and when the theme changes; the root view is rebuilt on change.
    nonisolated(unsafe) static var blue = presets[0].a
    nonisolated(unsafe) static var indigo = presets[0].b
    nonisolated(unsafe) static var violet = presets[0].c
    static var accent: Color { indigo }

    /// A 3D scene is on, so panels need a solid enough base to read against. Set by the app model; the root view is rebuilt on change.
    nonisolated(unsafe) static var sceneOn = false

    /// The theme's three colours in linear light, for the shaders.
    static func linear(_ name: String) -> (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let p = presets.first { $0.name == name } ?? presets[0]
        func lin(_ c: Color) -> SIMD3<Float> {
            let n = NSColor(c).usingColorSpace(.sRGB) ?? .blue
            func f(_ v: CGFloat) -> Float { Float(pow(Double(v), 2.2)) }
            return [f(n.redComponent), f(n.greenComponent), f(n.blueComponent)]
        }
        return (lin(p.a), lin(p.b), lin(p.c))
    }

    static func apply(_ name: String) {
        let p = presets.first { $0.name == name } ?? presets[0]
        blue = p.a; indigo = p.b; violet = p.c
    }

    static var brand: LinearGradient { LinearGradient(colors: [blue, indigo, violet], startPoint: .topLeading, endPoint: .bottomTrailing) }
    static var brandHorizontal: LinearGradient { LinearGradient(colors: [blue, indigo, violet], startPoint: .leading, endPoint: .trailing) }

    static func fit(_ f: FitLevel?) -> Color {
        switch f {
        case .comfortable: return Color(red: 0.19, green: 0.78, blue: 0.47)
        case .tight: return Color(red: 0.98, green: 0.62, blue: 0.11)
        case .tooBig: return Color(red: 0.96, green: 0.30, blue: 0.33)
        case nil: return .secondary
        }
    }

    static func fidelity(_ v: Double) -> Color {
        if v >= 93 { return fit(.comfortable) }
        if v >= 82 { return Color(red: 0.20, green: 0.70, blue: 0.82) }
        if v >= 65 { return fit(.tight) }
        return fit(.tooBig)
    }

    /// Frosted white in light mode, a faint lift in dark mode.
    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    /// The theme's mid-tones are too dim to read as text on charcoal (and some too pale on white), so text versions are nudged toward contrast.
    static func readable(_ c: Color) -> Color {
        let n = NSColor(c)
        return dynamic(dark: n.blended(withFraction: 0.38, of: .white) ?? n, light: n.blended(withFraction: 0.22, of: .black) ?? n)
    }
    private static let plainSurface = dynamic(dark: NSColor(white: 1, alpha: 0.05), light: NSColor(white: 1, alpha: 0.72))
    private static let sceneSurface = dynamic(dark: NSColor(red: 0.055, green: 0.058, blue: 0.075, alpha: 0.80), light: NSColor(white: 1, alpha: 0.86))
    static var surface: Color { sceneOn ? sceneSurface : plainSurface }
    private static let sceneFill = dynamic(dark: NSColor(red: 0.07, green: 0.073, blue: 0.092, alpha: 0.74), light: NSColor(white: 1, alpha: 0.80))
    /// Small tiles and rows that sit straight on the backdrop.
    static var fill: Color { sceneOn ? sceneFill : Color.primary.opacity(0.05) }
    private static let scenePane = dynamic(dark: NSColor(red: 0.05, green: 0.053, blue: 0.068, alpha: 0.66), light: NSColor(white: 1, alpha: 0.72))
    /// Side panes and bars that hold controls or text.
    static var pane: Color { sceneOn ? scenePane : .clear }

    static let cardRadius: CGFloat = 18
}

// MARK: - Surfaces

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    var highlighted = false
    var fill = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
            .background {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .fill(Theme.surface)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(highlighted ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Color.primary.opacity(0.07)), lineWidth: highlighted ? 1.5 : 1)
            }
    }
}

extension View {
    /// Liquid Glass on macOS 26 and later, a material everywhere else.
    @ViewBuilder func floatingGlass(cornerRadius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)   // older Xcode versions don't know Liquid Glass and could not build the app
        if #available(macOS 26.0, *) {
            self.background(shape.fill(Theme.sceneOn ? Theme.surface : .clear)).glassEffect(.regular, in: shape)
        } else { materialGlass(shape) }
        #else
        materialGlass(shape)
        #endif
    }

    private func materialGlass(_ shape: RoundedRectangle) -> some View {
        self.background(shape.fill(Theme.sceneOn ? Theme.surface : .clear)).background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.12), radius: 18, y: 6)
    }

    func sectionTitle() -> some View {
        self.font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.sceneOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)).textCase(.uppercase).kerning(0.6)
            .shadow(color: Theme.sceneOn ? Color(nsColor: .windowBackgroundColor).opacity(0.9) : .clear, radius: 4)
    }
}

// MARK: - Empty states

extension View {
    /// Centres an empty-state message in the whole pane. Content inside a scroll view hugs its leading edge, so the message goes over it instead.
    @ViewBuilder func emptyState<Actions: View>(_ show: Bool, _ title: String, symbol: String, _ text: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) -> some View {
        let buttons = actions()
        self.frame(maxWidth: .infinity, maxHeight: .infinity).overlay {
            if show { EmptyPane(title: title, symbol: symbol, text: text) { buttons } }
        }
    }
}

struct EmptyPane<Actions: View>: View {
    let title: String
    let symbol: String
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .medium)).foregroundStyle(Theme.brand)
                .frame(width: 82, height: 82)
                .background(Circle().fill(Theme.indigo.opacity(0.12)))
                .accessibilityHidden(true)
            Text(title).font(.system(size: 19, weight: .semibold, design: .rounded)).multilineTextAlignment(.center)
            Text(text).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 400)
            HStack(spacing: 8) { actions }.padding(.top, 2)
        }
        .padding(.horizontal, 34).padding(.vertical, 28)
        .readableSurface(24)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Small components

/// Places views side by side and starts a new line when the next one doesn't fit. In a narrow window a plain row squeezed its labels to one letter per line.
struct Wrap: Layout {
    var spacing: CGFloat = 18
    var line: CGFloat = 10

    private func rows(_ width: CGFloat, _ views: Subviews) -> [[(Int, CGSize)]] {
        var out: [[(Int, CGSize)]] = [[]], x: CGFloat = 0
        for i in views.indices {
            let s = views[i].sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { out.append([]); x = 0 }
            out[out.count - 1].append((i, s))
            x += s.width + spacing
        }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var widest: CGFloat = 0, tall: CGFloat = 0
        for (n, row) in rows(width, subviews).enumerated() {
            var w: CGFloat = 0, h: CGFloat = 0
            for (k, item) in row.enumerated() {
                w += item.1.width + (k > 0 ? spacing : 0)
                h = max(h, item.1.height)
            }
            widest = max(widest, w)
            tall += h + (n > 0 ? line : 0)
        }
        return CGSize(width: width.isFinite ? min(width, widest) : widest, height: tall)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var h: CGFloat = 0
            for item in row { h = max(h, item.1.height) }
            var x: CGFloat = bounds.minX
            for (i, s) in row {
                let top: CGFloat = y + (h - s.height) / 2
                subviews[i].place(at: CGPoint(x: x, y: top), proposal: ProposedViewSize(s))
                x += s.width + spacing
            }
            y += h + line
        }
    }
}

struct Chip: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .secondary
    var filled = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)) }
            Text(text).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .foregroundStyle(filled ? Color.white : (tint == .secondary ? tint : Theme.readable(tint)))
        .background(Capsule().fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.14))))
        .background(Capsule().fill(Theme.sceneOn && !filled ? Theme.surface : .clear))
        .fixedSize()
    }
}

struct FitChip: View {
    let fit: FitLevel?
    var body: some View {
        let symbol: String = { switch fit { case .comfortable: return "checkmark"; case .tight: return "exclamationmark"; case .tooBig: return "xmark"; case nil: return "questionmark" } }()
        Chip(text: fit?.title ?? "Unknown", symbol: symbol, tint: Theme.fit(fit))
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var destructive = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background {
                Capsule().fill(destructive ? AnyShapeStyle(Color(red: 0.93, green: 0.27, blue: 0.31)) : AnyShapeStyle(Theme.brandHorizontal))
                    .shadow(color: (destructive ? Color.red : Theme.indigo).opacity(enabled ? 0.35 : 0), radius: 10, y: 4)
            }
            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
            .opacity(enabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct SoftButtonStyle: ButtonStyle {
    var tint: Color = .primary
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .lineLimit(1).fixedSize()
            .foregroundStyle(tint == .primary ? tint : Theme.readable(tint))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(tint.opacity(configuration.isPressed ? 0.26 : 0.14)))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

struct FidelityRing: View {
    let value: Double
    var size: CGFloat = 44

    var body: some View {
        let color = Theme.fidelity(value)
        ZStack {
            Circle().stroke(color.opacity(0.18), lineWidth: size * 0.11)
            Circle().trim(from: 0, to: max(0.02, min(1, value / 100)))
                .stroke(color, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(value.rounded()))")
                .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.6), value: value)
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    var caption: String? = nil
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).textCase(.uppercase).kerning(0.4)
            Text(value).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.7)
            if let caption { Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

struct FormatIcon: View {
    let format: ModelFormat
    var size: CGFloat = 44

    var body: some View {
        let symbol: String = { switch format { case .gguf: return "shippingbox.fill"; case .mlx: return "cube.transparent.fill"; case .hf: return "square.stack.3d.up.fill" } }()
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(Theme.brand)
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white))
            .shadow(color: Theme.indigo.opacity(0.3), radius: size * 0.18, y: size * 0.08)
    }
}

/// Lightweight Markdown: fenced code blocks become cards, everything else renders inline styles.
struct MarkdownText: View {
    @Environment(AppModel.self) private var app
    let text: String

    private struct Block: Identifiable { let id: Int; let code: Bool; let lang: String; let body: String }

    private var blocks: [Block] {
        var out: [Block] = []
        var inCode = false, lang = "", buf: [String] = []
        func flush(code: Bool) {
            let body = buf.joined(separator: "\n")
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(Block(id: out.count, code: code, lang: lang, body: code ? body : body.trimmingCharacters(in: .newlines))) }
            buf = []
        }
        for line in text.components(separatedBy: "\n") {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                flush(code: inCode)
                inCode.toggle()
                lang = inCode ? String(line.trimmingCharacters(in: .whitespaces).dropFirst(3)) : ""
            } else {
                buf.append(line)
            }
        }
        flush(code: inCode)
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(blocks) { b in
                if b.code {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(b.lang.isEmpty ? "code" : b.lang).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(b.body, forType: .string)
                            } label: { Image(systemName: "doc.on.doc").font(.system(size: 10.5)) }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Copy code")
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        Divider().opacity(0.5)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(b.body).font(.system(size: 12 * app.textScale, design: .monospaced)).textSelection(.enabled).padding(10)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
                } else {
                    Text(inline(b.body)).font(.system(size: 13.5 * app.textScale)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

extension NSWorkspace {
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
