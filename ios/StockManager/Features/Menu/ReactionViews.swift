import SwiftUI

// MARK: - 菜单意见：像聊天软件的 reaction 一样挂在菜下面
// 只收集意见，不设门槛：不改变菜能不能做，也不会因为反对多就自动下菜单。

extension MenuReaction {
    /// 标记用的颜色：取自当前色卡，和界面是同一套
    var tone: Color {
        switch self {
        case .want: return Tone.accent
        case .fine: return Tone.soon
        case .pass: return Tone.restock
        }
    }
}

/// 自绘表情：和 App 的线性图标同一种笔触（圆脸描边 + 五官），颜色跟色卡走。
/// 想吃 = 眯眼大笑；都行 = 圆眼平嘴；不想吃 = 圆眼撇嘴。
struct ReactionFace: View {
    let kind: MenuReaction
    var size: CGFloat = 20
    var tone: Color? = nil

    var body: some View {
        let c = tone ?? kind.tone
        Canvas { ctx, sz in
            let w = sz.width, h = sz.height
            let lw = max(1.4, w * 0.085)
            let rect = CGRect(x: lw / 2, y: lw / 2, width: w - lw, height: h - lw)
            ctx.fill(Path(ellipseIn: rect), with: .color(c.opacity(0.14)))
            ctx.stroke(Path(ellipseIn: rect), with: .color(c), lineWidth: lw)
            let ex = w * 0.34, ex2 = w * 0.66, ey = h * 0.42
            switch kind {
            case .want:
                // 眯眼：两道向上的弧
                for x in [ex, ex2] {
                    var p = Path()
                    p.addArc(center: CGPoint(x: x, y: ey + h * 0.04), radius: w * 0.075, startAngle: .degrees(200), endAngle: .degrees(340), clockwise: false)
                    ctx.stroke(p, with: .color(c), style: StrokeStyle(lineWidth: lw * 0.9, lineCap: .round))
                }
                // 张嘴笑：实心半月
                var m = Path()
                m.move(to: CGPoint(x: w * 0.30, y: h * 0.58))
                m.addQuadCurve(to: CGPoint(x: w * 0.70, y: h * 0.58), control: CGPoint(x: w * 0.5, y: h * 0.90))
                m.closeSubpath()
                ctx.fill(m, with: .color(c))
            case .fine:
                for x in [ex, ex2] {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - w * 0.05, y: ey - w * 0.05, width: w * 0.1, height: w * 0.1)), with: .color(c))
                }
                var m = Path()
                m.move(to: CGPoint(x: w * 0.34, y: h * 0.66))
                m.addLine(to: CGPoint(x: w * 0.66, y: h * 0.66))
                ctx.stroke(m, with: .color(c), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            case .pass:
                for x in [ex, ex2] {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - w * 0.05, y: ey - w * 0.05, width: w * 0.1, height: w * 0.1)), with: .color(c))
                }
                var m = Path()
                m.move(to: CGPoint(x: w * 0.32, y: h * 0.72))
                m.addQuadCurve(to: CGPoint(x: w * 0.68, y: h * 0.72), control: CGPoint(x: w * 0.5, y: h * 0.52))
                ctx.stroke(m, with: .color(c), style: StrokeStyle(lineWidth: lw, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 一排 reaction：三个标记（表情 + 人数 + 头像角标）+ 右端「谁」展开明细
struct ReactionBar: View {
    @Environment(AppStore.self) private var store
    let entry: MenuEntry
    @Binding var expanded: Bool
    /// 点了哪个态度。默认是菜单里的菜；想吃清单（#116）传自己的
    var react: ((MenuReaction) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: 6) {
                ForEach(MenuReaction.allCases) { r in pill(r) }
                Spacer(minLength: 0)
                Button {
                    withAnimation(Motion.snappy) { expanded.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "person.2").font(.caption.weight(.semibold))
                        Image(systemName: "chevron.down").font(.caption2.weight(.bold))
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                    .foregroundStyle(Tone.inkSoft)
                    .frame(height: 32).padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(expanded ? L("收起意见明细") : L("看谁是什么态度"))
            }
            if expanded {
                ReactionDetail(entry: entry)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func pill(_ r: MenuReaction) -> some View {
        let who = entry.members(r)
        let mine = entry.reactions[store.meID] == r
        return Button {
            if let react { react(r) } else { store.react(entry.id, r) }
        } label: {
            HStack(spacing: 4) {
                ReactionFace(kind: r, size: 19)
                if !who.isEmpty {
                    Text("\(who.count)").font(.data(.footnote, weight: .semibold))
                        .foregroundStyle(mine ? r.tone : Tone.inkSoft)
                        .contentTransition(.numericText(value: Double(who.count)))
                    AvatarStack(ids: who, size: 15)
                }
            }
            .fixedSize()
            .padding(.horizontal, 8).frame(height: 32)
            .background(mine ? r.tone.opacity(0.14) : Tone.wash, in: Capsule())
            .overlay(Capsule().strokeBorder(mine ? r.tone : .clear, lineWidth: 1.2))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in withAnimation(Motion.snappy) { expanded = true } })
        .animation(Motion.snappy, value: who.count)
        .accessibilityLabel("\(r.label) \(who.count) 人\(mine ? "，包括你" : "")")
        .accessibilityHint(mine ? L("再点一下撤回你的态度") : L("点一下表示\(r.label)"))
    }
}

/// 头像角标：最多叠 3 个
struct AvatarStack: View {
    @Environment(AppStore.self) private var store
    let ids: [UUID]
    var size: CGFloat = 16
    var body: some View {
        HStack(spacing: -size * 0.35) {
            ForEach(Array(ids.prefix(3)), id: \.self) { id in
                MemberAvatar(member: store.member(id), size: size)
                    .overlay(Circle().strokeBorder(Tone.card, lineWidth: 1.2))
            }
        }
    }
}

/// 明细：每种态度分别是谁；还没表态的也列出来
struct ReactionDetail: View {
    @Environment(AppStore.self) private var store
    let entry: MenuEntry
    var body: some View {
        let familyIDs = store.family?.memberIDs ?? store.members.map(\.id)
        let silent = familyIDs.filter { entry.reactions[$0] == nil }
        VStack(alignment: .leading, spacing: Space.xs) {
            ForEach(MenuReaction.allCases) { r in
                let who = entry.members(r)
                if !who.isEmpty { row(face: AnyView(ReactionFace(kind: r, size: 18)), title: r.label, ids: who) }
            }
            if !silent.isEmpty {
                row(face: AnyView(Circle().strokeBorder(Tone.inkFaint, style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2.5])).frame(width: 18, height: 18)),
                    title: L("还没投票"), ids: silent, faint: true)
            }
            Text("意见只是参考，做什么由做饭的人定").font(.caption2).foregroundStyle(Tone.inkFaint).padding(.top, 2)
        }
        .padding(Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tone.wash.opacity(0.6), in: RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
    }

    private func row(face: AnyView, title: String, ids: [UUID], faint: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            face.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(faint ? Tone.inkFaint : Tone.ink)
                .frame(width: 48, alignment: .leading)
            FlowLayout(spacing: 6) {
                ForEach(ids, id: \.self) { id in
                    HStack(spacing: 4) {
                        MemberAvatar(member: store.member(id), size: 16)
                        Text(id == store.meID ? L("\(store.memberName(id))（我）") : store.memberName(id))
                            .font(.caption).foregroundStyle(faint ? Tone.inkFaint : Tone.inkSoft)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
