import SwiftUI
import UIKit
import LankCore

/// Paper, ink and sky: technical sheet, solid slabs, hairlines, and one cobalt-to-cyan accent.
/// Dark mode turns the sheet over: black paper, white lines and slabs, same sky.
/// Text on an `ink` slab is always `onInk`; only text straight on the sky panel is plain white.
enum Ink {
    static let paper = pair(0xF5F5F4, 0x0A0B0D)
    static let sheet = pair(0xFCFCFB, 0x131518)
    static let ink = pair(0x090A0C, 0xF2F2EF)
    static let onInk = pair(0xFFFFFF, 0x090A0C)
    static let soft = pair(0x52575E, 0xA9AEB6)      // secondary text
    static let hair = pair(0xB8BDC2, 0x4A4F57)
    static let faint = pair(0xDEE0E3, 0x26292E)
    static let cobalt = pair(0x0E4FD6, 0x5B9BFF)    // accent for text and chart marks
    static let sky = pair(0x1C8CF5, 0x1C8CF5)
    static let pale = pair(0xBFE3FF, 0x0E4FD6)      // secondary text on an ink slab
    static let alert = pair(0xC7291A, 0xFF7B6E)     // problems only, always with an icon and words
    static let skyGradient = LinearGradient(colors: [rgb(0x0E4FD6), rgb(0x1C8CF5), rgb(0x59C2FF)], startPoint: .topLeading, endPoint: .bottomTrailing)

    static func rgb(_ v: UInt32) -> Color {
        Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { t in
            let v = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
}

/// Chosen on the setup screen.
enum Appearance: String, CaseIterable {
    case system, light, dark
    static let key = "appearance"
    var label: String { self == .system ? "Automatic" : rawValue.capitalized }
    var scheme: ColorScheme? { self == .system ? nil : self == .light ? .light : .dark }
}

extension Font {
    /// Tight, heavy, lowercase headlines. Pair with `.tracking(-size * 0.045)` via `Display`.
    static func display(_ size: CGFloat) -> Font { .custom("HelveticaNeue-Bold", size: size, relativeTo: .largeTitle) }
    static let head = Font.custom("HelveticaNeue-Bold", size: 18, relativeTo: .headline)
    static let bodyText = Font.custom("HelveticaNeue", size: 16, relativeTo: .body)
    static let bodyBold = Font.custom("HelveticaNeue-Bold", size: 16, relativeTo: .body)
    static let small = Font.custom("HelveticaNeue", size: 13, relativeTo: .footnote)
    static let smallBold = Font.custom("HelveticaNeue-Bold", size: 13, relativeTo: .footnote)
    /// Addresses and other values that must line up.
    static let mono = Font.system(.footnote, design: .monospaced)
}

/// Big lowercase wordmark-style text: "scan.", "air."
struct Display: View {
    let text: String; var size: CGFloat = 52
    init(_ text: String, size: CGFloat = 52) { self.text = text; self.size = size }
    var body: some View {
        Text(text).font(.display(size)).tracking(-size * 0.045).lineLimit(1).minimumScaleFactor(0.5)
            .foregroundStyle(Ink.ink).accessibilityAddTraits(.isHeader)
    }
}

/// Small deterministic generator, so decorations never change between redraws.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: Int) { state = UInt64(bitPattern: Int64(seed)) &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

/// White sheet with a dot grid and a few drafting lines. Use as the background of every screen.
struct Paper: View {
    var seed = 7
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Ink.paper))
            var dots = Path()
            for y in stride(from: 18.0, to: size.height, by: 36) {
                for x in stride(from: 18.0, to: size.width, by: 36) { dots.addEllipse(in: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)) }
            }
            ctx.fill(dots, with: .color(Ink.hair))
            var g = SeededRandom(seed), lines = Path()
            for _ in 0..<7 {
                let r = CGRect(x: .random(in: -40...size.width * 0.8, using: &g), y: .random(in: 0...size.height, using: &g),
                               width: .random(in: 60...220, using: &g), height: .random(in: 40...260, using: &g))
                lines.addRect(r)
            }
            ctx.stroke(lines, with: .color(Ink.faint), lineWidth: 0.7)
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}

/// Row of tiny barcode-like registration marks. Purely decorative.
struct Ticks: View {
    var seed = 1; var color = Ink.ink; var height: CGFloat = 8
    var body: some View {
        Canvas { ctx, size in
            var g = SeededRandom(seed), x = 0.0
            while x < size.width {
                let w = [1.5, 1.5, 3, 10, 22].randomElement(using: &g)!, tall = Bool.random(using: &g)
                if Double.random(in: 0...1, using: &g) > 0.35 {
                    ctx.fill(Path(CGRect(x: x, y: tall && w < 4 ? 0 : size.height * 0.4, width: min(w, size.width - x), height: tall && w < 4 ? size.height : 1.5)), with: .color(color))
                }
                x += w + [3.0, 5, 12].randomElement(using: &g)!
            }
        }
        .frame(height: height).accessibilityHidden(true)
    }
}

/// Black bar with a clipped corner.
struct SlabShape: Shape {
    var notch: CGFloat = 12
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + notch, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY - notch)); p.closeSubpath()
        }
    }
}

/// Hairline frame with heavier corner brackets.
struct CornerFrame: View {
    var color = Ink.ink
    var body: some View {
        Canvas { ctx, s in
            let r = CGRect(origin: .zero, size: s).insetBy(dx: 0.75, dy: 0.75), l = 9.0
            ctx.stroke(Path(r), with: .color(Ink.hair), lineWidth: 0.7)
            var p = Path()
            for (x, y, dx, dy) in [(r.minX, r.minY, l, l), (r.maxX, r.minY, -l, l), (r.minX, r.maxY, l, -l), (r.maxX, r.maxY, -l, -l)] {
                p.move(to: CGPoint(x: x + dx, y: y)); p.addLine(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x, y: y + dy))
            }
            ctx.stroke(p, with: .color(color), lineWidth: 1.5)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

extension View {
    /// Standard card: opaque sheet, corner brackets, 16 pt padding.
    func card(padding: CGFloat = 16) -> some View { self.padding(padding).frame(maxWidth: .infinity, alignment: .leading).background(Ink.sheet).overlay(CornerFrame()) }
}

/// The black full-width action button.
struct SlabButtonStyle: ButtonStyle {
    var fill: AnyShapeStyle = AnyShapeStyle(Ink.ink)
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.head).foregroundStyle(Ink.onInk).padding(.horizontal, 20).frame(maxWidth: .infinity, minHeight: 56)
            .background(SlabShape().fill(fill)).opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1).contentShape(Rectangle())
    }
}

/// Secondary action: outlined, ink text.
struct LineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.bodyBold).foregroundStyle(Ink.ink).padding(.horizontal, 16).frame(minHeight: 46)
            .background(Ink.sheet).overlay(CornerFrame()).opacity(!enabled ? 0.4 : configuration.isPressed ? 0.6 : 1).contentShape(Rectangle())
    }
}

/// Two or more choices; the chosen one is a black slab.
struct SlabPicker<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { value, label in
                Button { selection = value } label: {
                    Text(label).font(.bodyBold).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selection == value ? Ink.onInk : Ink.ink)
                        .background { if selection == value { SlabShape(notch: 8).fill(Ink.ink) } }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .background(Ink.sheet).overlay(CornerFrame())
    }
}

struct SectionTitle: View {
    let text: String; var trailing: String?
    init(_ text: String, trailing: String? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text).font(.display(24)).tracking(-0.9).foregroundStyle(Ink.ink).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if let t = trailing { Text(t).font(.small).foregroundStyle(Ink.soft).monospacedDigit() }
        }
    }
}

/// One number with its label.
struct Stat: View {
    let label: String; let value: String; var unit: String?; var onSky = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.small).foregroundStyle(onSky ? Color.white : Ink.soft)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.display(26)).tracking(-0.8).monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
                if let u = unit { Text(u).font(.small) }
            }
            .foregroundStyle(onSky ? Color.white : Ink.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
}

/// Small black label: "New", "Hidden", "Demo".
struct Tag: View {
    let text: String; var filled = true
    init(_ text: String, filled: Bool = true) { self.text = text; self.filled = filled }
    var body: some View {
        Text(text).font(.smallBold).foregroundStyle(filled ? Ink.onInk : Ink.ink).padding(.horizontal, 7).padding(.vertical, 3)
            .background { if filled { Rectangle().fill(Ink.ink) } else { Rectangle().stroke(Ink.ink, lineWidth: 1) } }.fixedSize()
    }
}

/// Five-step signal bars with an accessible value.
struct SignalBars: View {
    let rssi: Int; var color = Ink.ink
    var body: some View {
        let on = max(1, Int((SignalQuality.fraction(rssi: rssi) * 5).rounded(.up)))
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...5, id: \.self) { i in Rectangle().fill(i <= on ? color : color.opacity(0.18)).frame(width: 4, height: 4 + CGFloat(i) * 3.4) }
        }
        .accessibilityElement().accessibilityLabel("Signal \(SignalQuality(rssi: rssi).rawValue), \(rssi) dBm")
    }
}

/// Title, one or two plain sentences, optional button.
struct EmptyNote<Action: View>: View {
    let title: String; let message: String; @ViewBuilder var action: Action
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.head).foregroundStyle(Ink.ink)
            Text(message).font(.bodyText).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
            action
        }
        .card()
    }
}
extension EmptyNote where Action == EmptyView {
    init(title: String, message: String) { self.init(title: title, message: message) { EmptyView() } }
}

/// Scrolling page with the paper background, big title and room for the tab bar.
struct Page<Content: View, Accessory: View>: View {
    let title: String; var seed = 7
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) { Display(title); Spacer(minLength: 8); accessory }
                    Ticks(seed: seed)
                }
                content
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollIndicators(.hidden).background(Paper(seed: seed))
    }
}
extension Page where Accessory == EmptyView {
    init(title: String, seed: Int = 7, @ViewBuilder content: () -> Content) { self.init(title: title, seed: seed, accessory: { EmptyView() }, content: content) }
}
