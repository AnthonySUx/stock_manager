import SwiftUI

/// 空状态插图：同一套画风——2pt 圆头线条、一枚淡主色圆底、一颗主色小点。
/// 全部用矢量路径绘制（120×96 画布），随容器缩放，深浅色自动适配。
struct Illustration: View {
    enum Kind { case pot, basket, shelf, search, offline, calm, pan, book }
    let kind: Kind

    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width / 120, geo.size.height / 96)
            ZStack {
                Circle().fill(.tint.opacity(0.10))
                    .frame(width: 76 * s, height: 76 * s)
                    .position(x: 60 * s, y: 52 * s)
                Ground().stroke(Tone.inkFaint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .frame(width: 120 * s, height: 96 * s)
                Drawing(kind: kind)
                    .stroke(Tone.inkSoft, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .frame(width: 120 * s, height: 96 * s)
                Circle().fill(.tint)
                    .frame(width: 7 * s, height: 7 * s)
                    .position(accent(kind, s))
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .accessibilityHidden(true)
    }

    private func accent(_ k: Kind, _ s: CGFloat) -> CGPoint {
        switch k {
        case .pot: return CGPoint(x: 60 * s, y: 22 * s)
        case .basket: return CGPoint(x: 82 * s, y: 30 * s)
        case .shelf: return CGPoint(x: 76 * s, y: 42 * s)
        case .search: return CGPoint(x: 52 * s, y: 44 * s)
        case .offline: return CGPoint(x: 60 * s, y: 70 * s)
        case .calm: return CGPoint(x: 86 * s, y: 26 * s)
        case .pan: return CGPoint(x: 52 * s, y: 30 * s)
        case .book: return CGPoint(x: 76 * s, y: 30 * s)
        }
    }

    /// 一条地平线，让所有插图“落地”
    private struct Ground: Shape {
        func path(in r: CGRect) -> Path {
            let sx = r.width / 120, sy = r.height / 96
            var p = Path()
            p.move(to: CGPoint(x: 14 * sx, y: 86 * sy)); p.addLine(to: CGPoint(x: 106 * sx, y: 86 * sy))
            return p
        }
    }

    private struct Drawing: Shape {
        let kind: Kind
        func path(in r: CGRect) -> Path {
            let sx = r.width / 120, sy = r.height / 96
            func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: CGFloat) -> CGRect { CGRect(x: x * sx, y: y * sy, width: w * sx, height: h * sy) }
            var p = Path()
            switch kind {
            case .pot:
                // 汤锅 + 锅盖 + 两缕热气
                p.addRoundedRect(in: rect(34, 46, 52, 34, 0), cornerSize: CGSize(width: 10 * sx, height: 10 * sy))
                p.move(to: P(30, 46)); p.addLine(to: P(90, 46))
                p.move(to: P(26, 56)); p.addLine(to: P(34, 56))
                p.move(to: P(86, 56)); p.addLine(to: P(94, 56))
                p.move(to: P(54, 40)); p.addQuadCurve(to: P(60, 34), control: P(60, 40))
                p.move(to: P(50, 32)); p.addQuadCurve(to: P(48, 22), control: P(54, 27))
                p.move(to: P(70, 32)); p.addQuadCurve(to: P(72, 22), control: P(66, 27))
            case .basket:
                // 购物篮
                p.move(to: P(30, 48)); p.addLine(to: P(90, 48))
                p.move(to: P(34, 48)); p.addLine(to: P(40, 80)); p.addLine(to: P(80, 80)); p.addLine(to: P(86, 48))
                p.move(to: P(44, 48)); p.addQuadCurve(to: P(76, 48), control: P(60, 18))
                p.move(to: P(50, 58)); p.addLine(to: P(52, 72))
                p.move(to: P(60, 58)); p.addLine(to: P(60, 72))
                p.move(to: P(70, 58)); p.addLine(to: P(68, 72))
            case .shelf:
                // 冰箱：一扇门，两层隔板，一只罐子
                p.addRoundedRect(in: rect(38, 20, 44, 62, 0), cornerSize: CGSize(width: 8 * sx, height: 8 * sy))
                p.move(to: P(38, 40)); p.addLine(to: P(82, 40))
                p.move(to: P(74, 26)); p.addLine(to: P(74, 34))
                p.move(to: P(74, 48)); p.addLine(to: P(74, 58))
                p.addRoundedRect(in: rect(46, 64, 12, 12, 0), cornerSize: CGSize(width: 3 * sx, height: 3 * sy))
            case .search:
                p.addEllipse(in: rect(36, 24, 34, 34, 0))
                p.move(to: P(64, 52)); p.addLine(to: P(80, 70))
                p.move(to: P(46, 34)); p.addQuadCurve(to: P(44, 44), control: P(43, 38))
            case .offline:
                // 一朵云和一道断线
                p.move(to: P(36, 58))
                p.addQuadCurve(to: P(44, 42), control: P(34, 44))
                p.addQuadCurve(to: P(66, 34), control: P(52, 28))
                p.addQuadCurve(to: P(84, 46), control: P(82, 32))
                p.addQuadCurve(to: P(84, 58), control: P(92, 52))
                p.addLine(to: P(36, 58))
                p.move(to: P(60, 62)); p.addLine(to: P(60, 64))
                p.move(to: P(48, 72)); p.addLine(to: P(72, 66))
            case .calm:
                // 一只空盘子和一片叶子
                p.addEllipse(in: rect(30, 58, 60, 18, 0))
                p.addEllipse(in: rect(44, 62, 32, 10, 0))
                p.move(to: P(70, 46)); p.addQuadCurve(to: P(88, 30), control: P(72, 30))
                p.addQuadCurve(to: P(70, 46), control: P(86, 46))
                p.move(to: P(70, 46)); p.addLine(to: P(66, 52))
            case .pan:
                // 平底锅
                p.addEllipse(in: rect(30, 50, 46, 22, 0))
                p.move(to: P(74, 60)); p.addLine(to: P(96, 54))
                p.move(to: P(44, 44)); p.addQuadCurve(to: P(46, 34), control: P(40, 38))
                p.move(to: P(58, 44)); p.addQuadCurve(to: P(60, 34), control: P(54, 38))
            case .book:
                // 摊开的菜谱
                p.move(to: P(60, 34)); p.addQuadCurve(to: P(32, 30), control: P(46, 26)); p.addLine(to: P(32, 74))
                p.addQuadCurve(to: P(60, 78), control: P(46, 70)); p.addLine(to: P(60, 34))
                p.addQuadCurve(to: P(88, 30), control: P(74, 26)); p.addLine(to: P(88, 74))
                p.addQuadCurve(to: P(60, 78), control: P(74, 70))
                p.move(to: P(40, 44)); p.addLine(to: P(52, 46))
                p.move(to: P(40, 54)); p.addLine(to: P(52, 56))
                p.move(to: P(68, 46)); p.addLine(to: P(80, 44))
            }
            return p
        }
    }
}
