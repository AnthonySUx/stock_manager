import SwiftUI

// 把数据画出来：剩余天数是一根会缩短的线，库存是一只油表，进度是一圈环。
// 所有图形出现时都“长出来”，数值变化时平滑过渡，时长与曲线统一用 Motion.grow / Motion.snappy。

// MARK: - Meter：横向细条

struct Meter: View {
    var value: Double            // 0...1
    var tone: Color
    var height: CGFloat = 6
    /// 可选的阈值刻度（0...1），比如补货线
    var mark: Double? = nil

    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let v = max(0, min(1, value))
            ZStack(alignment: .leading) {
                Capsule().fill(Tone.wash)
                Capsule().fill(tone)
                    .frame(width: max(v > 0 ? height : 0, w * (shown || reduceMotion ? v : 0)))
                if let mark {
                    Rectangle().fill(Tone.ink.opacity(0.35))
                        .frame(width: 1.5, height: height + 6)
                        .offset(x: w * max(0, min(1, mark)) - 0.75)
                }
            }
        }
        .frame(height: height)
        .onAppear { withAnimation(Motion.grow.delay(0.08)) { shown = true } }
        .animation(Motion.snappy, value: value)
        .accessibilityHidden(true)
    }
}

// MARK: - SegmentBar：n 格，亮 k 格（食材齐了几样、部分买到几份）

struct SegmentBar: View {
    let total: Int
    let filled: Int
    var tone: Color
    var height: CGFloat = 6
    var spacing: CGFloat = 3

    @State private var shown = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<max(total, 1), id: \.self) { i in
                Capsule()
                    .fill(i < (reduceMotion ? filled : shown) ? tone : Tone.wash)
                    .frame(height: height)
            }
        }
        .onAppear { animateIn() }
        .onChange(of: filled) { _, new in withAnimation(Motion.snappy) { shown = new } }
        .accessibilityHidden(true)
    }

    private func animateIn() {
        guard shown == 0 else { return }
        for i in 0..<filled {
            withAnimation(Motion.snappy.delay(0.1 + Double(i) * 0.06)) { shown = i + 1 }
        }
    }
}

// MARK: - Ring：环形进度

struct Ring: View {
    var progress: Double
    var tone: Color
    var lineWidth: CGFloat = 6
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Tone.wash, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: shown || reduceMotion ? max(0.001, min(1, progress)) : 0.001)
                .stroke(tone, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .onAppear { withAnimation(Motion.grow.delay(0.1)) { shown = true } }
        .animation(Motion.snappy, value: progress)
        .accessibilityHidden(true)
    }
}

// MARK: - CountUp：数字出现时从 0 滚到目标值

struct CountUp: View {
    let value: Int
    @State private var shown: Int = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text("\(reduceMotion ? value : shown)")
            .contentTransition(.numericText(value: Double(shown)))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(Motion.grow.delay(0.1)) { shown = value }
            }
            .onChange(of: value) { _, new in withAnimation(Motion.snappy) { shown = new } }
    }
}

// MARK: - 保鲜线：剩余天数占整个保质期的比例

struct FreshnessLine: View {
    @Environment(AppStore.self) private var store
    let item: InventoryItem
    var height: CGFloat = 5

    var body: some View {
        if store.daysLeft(item) != nil {
            Meter(value: store.freshness(item), tone: store.expiryTone(item), height: height)
        }
    }
}

// MARK: - 库存油表：够用几天，竖线是补货线

struct SupplyGauge: View {
    @Environment(AppStore.self) private var store
    let item: InventoryItem
    var height: CGFloat = 5

    var body: some View {
        if let g = store.supplyGauge(item) {
            Meter(value: g.value, tone: store.isLowStock(item) ? Tone.restock : Tone.inkFaint, height: height, mark: g.mark)
        }
    }
}

extension AppStore {
    /// 剩余保鲜比例：0 = 已到期，1 = 刚买
    func freshness(_ item: InventoryItem) -> Double {
        guard let left = daysLeft(item) else { return 1 }
        if left < 0 { return 0.04 }
        let total: Int
        if let exp = effectiveExpiry(item) {
            let start = expiryDrivenByOpening(item) ? (item.openedAt ?? item.createdAt) : item.createdAt
            total = max(1, Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: start), to: Calendar.current.startOfDay(for: exp)).day ?? 1)
        } else { total = max(1, left) }
        return max(0.06, min(1, Double(left + 1) / Double(total + 1)))
    }

    /// 油表：value = 当前够用天数 / 3 倍阈值；mark = 阈值的位置
    func supplyGauge(_ item: InventoryItem) -> (value: Double, mark: Double)? {
        guard let days = daysOfSupply(item), let t = item.thresholdDays, t > 0 else { return nil }
        let window = Double(t) * 3
        return (min(1, days / window), 1.0 / 3.0)
    }
}
