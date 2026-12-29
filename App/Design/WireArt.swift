import SwiftUI

/// Tangle of thin blades and loops thrown out from a single knot. Drifts slowly while `active`.
struct WireArt: View {
    var seed: Int
    var active: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(seed: Int, active: Bool) { self.seed = seed; self.active = active }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active || reduceMotion)) { tl in
            // Phase comes from the clock, so pausing and resuming never makes the strands jump far.
            let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            Canvas { ctx, size in Self.draw(&ctx, size, seed: seed, t: t, dark: scheme == .dark) }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private static func draw(_ ctx: inout GraphicsContext, _ size: CGSize, seed: Int, t: Double, dark: Bool) {
        var g = SeededRandom(seed)
        func u(_ a: Double, _ b: Double) -> Double { a + (b - a) * Double(g.next() >> 11) / 9007199254740992 }
        let c = CGPoint(x: size.width * 0.68, y: size.height * 0.42)
        let reach = hypot(size.width, size.height) * 0.62
        let black = Ink.rgb(0x090A0C), white = Ink.rgb(0xFCFCFB)
        let line = dark ? white : black, blade = dark ? black : white

        for i in 0..<6 {
            let a = u(0, 6.283), r1 = reach * u(0.12, 0.34), r2 = r1 * u(0.25, 0.8), rot = u(0, 3.14) + t * 0.05
            let m = CGAffineTransform(translationX: c.x + cos(a) * r1 * 0.7, y: c.y + sin(a) * r1 * 0.7).rotated(by: rot)
            let loop = Path(ellipseIn: CGRect(x: -r1, y: -r2, width: r1 * 2, height: r2 * 2)).applying(m)
            ctx.stroke(loop, with: .color(i % 3 == 0 ? .white.opacity(0.9) : line.opacity(0.75)), lineWidth: i % 3 == 0 ? 2.2 : 0.8)
        }
        for i in 0..<64 {
            let pick = u(0, 1)
            var a = pick < 0.36 ? u(-0.72, -0.2) : pick < 0.68 ? u(2.35, 2.95) : pick < 0.9 ? u(1.1, 2.2) : u(0, 6.283)
            a += sin(t + Double(i) * 1.7) * 0.035
            let len = reach * u(0.35, 1.15)
            let half = reach * u(0.004, 0.036) * (pick > 0.68 && pick < 0.9 ? 1.5 : 1)
            let bend = u(-0.32, 0.32) * len
            let s = CGPoint(x: c.x + u(-0.05, 0.05) * reach, y: c.y + u(-0.05, 0.05) * reach)
            let dx = cos(a), dy = sin(a)
            func at(_ l: Double, _ o: Double) -> CGPoint { CGPoint(x: s.x + dx * l - dy * o, y: s.y + dy * l + dx * o) }
            var p = Path()
            p.move(to: s)
            p.addCurve(to: at(len, bend * 0.4), control1: at(len * 0.3, bend * 0.5 + half), control2: at(len * 0.72, bend + half))
            p.addCurve(to: s, control1: at(len * 0.72, bend - half), control2: at(len * 0.3, bend * 0.5 - half))
            p.closeSubpath()
            let f = u(0, 1)
            if f < 0.72 { ctx.fill(p, with: .color(blade)) }
            else if f < 0.88 { ctx.fill(p, with: .color(Ink.rgb(0x0E4FD6))) }
            ctx.stroke(p, with: .color(line.opacity(0.85)), lineWidth: 0.7)
        }
    }
}
