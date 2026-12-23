import SwiftUI

// MARK: - Card（全 App 唯一的卡片：大圆角、纯色面、一层柔和阴影）

struct Card<Content: View>: View {
    var padding: CGFloat = Space.l
    /// 放在 List 行里时阴影会被行裁切，改用无阴影的平面卡片
    var flat = false
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .surface(shadow: !flat)
    }
}

struct SurfaceStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var radius: CGFloat = Radius.card
    var shadow = true
    func body(content: Content) -> some View {
        content
            .background(Tone.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                // 深色模式下阴影看不见，用一根极细的边代替
                if scheme == .dark {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Tone.hairline, lineWidth: 0.5)
                }
            }
            .shadow(color: Tone.shadow.opacity(shadow ? 0.06 : 0), radius: 18, x: 0, y: 8)
            .shadow(color: Tone.shadow.opacity(shadow ? 0.04 : 0), radius: 2, x: 0, y: 1)
    }
}

extension View {
    func surface(radius: CGFloat = Radius.card, shadow: Bool = true) -> some View { modifier(SurfaceStyle(radius: radius, shadow: shadow)) }
}

/// 卡片内的行分隔：只在需要时出现，左侧与文字对齐
struct RowDivider: View {
    var inset: CGFloat = Space.l
    var body: some View {
        Rectangle().fill(Tone.hairline).frame(height: 0.5).padding(.leading, inset)
    }
}

// MARK: - Section header（标题 + 可选的“全部”。没有副标题。）

struct SectionHeader: View {
    let title: String
    var count: Int? = nil
    var actionTitle: String? = nil
    /// 放在右侧按钮前面的小图标按钮（比如今日菜单的日历）
    var accessory: AnyView? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            Text(title).font(.title(.title2)).foregroundStyle(Tone.ink)
            if let count {
                Text("\(count)").font(.data(.title3, weight: .semibold)).foregroundStyle(Tone.secondaryText)
                    .contentTransition(.numericText(value: Double(count)))
            }
            Spacer(minLength: Space.xs)
            if let accessory { accessory }
            if let actionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 2) {
                        Text(actionTitle)
                        Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Tone.inkSoft)
                    .padding(.vertical, 6).padding(.horizontal, 10)
                    .background(Tone.wash, in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Tags & chips

/// 状态标签：小圆点 + 文字，没有底色块。用于“剩2天”“待补货”等。
struct StatusBadge: View {
    let text: String
    var tone: Color = Tone.inkSoft
    var symbol: String? = nil
    var filled = false

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol).font(.caption2.weight(.bold))
            } else {
                Circle().fill(tone).frame(width: 6, height: 6)
            }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(filled ? Color.white : tone)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(filled ? AnyShapeStyle(tone) : AnyShapeStyle(tone.opacity(0.11)), in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct ReasonChips: View {
    let reasons: [Reason]
    var body: some View {
        FlowLayout(spacing: 6) {
            ForEach(reasons, id: \.self) { r in
                StatusBadge(text: r.text, tone: r.kind.tone)
            }
        }
    }
}

struct FilterChip: View {
    let text: String
    var onRemove: () -> Void
    var body: some View {
        Button(action: onRemove) {
            HStack(spacing: 6) {
                Text(text)
                Image(systemName: "xmark").font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Tone.ink, in: Capsule())
            .foregroundStyle(Tone.paper)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(L("移除筛选：\(text)"))
    }
}

struct SelectChip: View {
    let text: String
    let selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(selected ? AnyShapeStyle(Tone.ink) : AnyShapeStyle(Tone.wash), in: Capsule())
                .foregroundStyle(selected ? Tone.paper : Tone.ink)
                .animation(Motion.snappy, value: selected)
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Avatars & glyphs

/// 成员头像：名字里的一个字 + 成员色。没有 emoji。
struct MemberAvatar: View {
    let member: Member?
    var size: CGFloat = 28

    var body: some View {
        let color = member?.color ?? Tone.inkFaint
        ZStack {
            Circle().fill(color.opacity(0.18))
            if let member {
                Text(member.monogram)
                    .font(.system(size: size * 0.44, weight: .bold))
                    .foregroundStyle(color)
            } else {
                Image(systemName: "house.fill").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(Tone.inkSoft)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(Tone.card, lineWidth: size > 30 ? 2 : 1.5))
        .accessibilityLabel(member?.name ?? L("全家"))
    }
}

extension Member {
    /// 头像上的字：林晓→晓、林妈妈→妈、小满→满
    var monogram: String {
        if let sampleMonogram { return sampleMonogram }
        let chars = Array(name)
        guard chars.count >= 2 else { return chars.first.map(String.init) ?? "" }
        return String(chars[1])
    }
}

/// 物品图标：圆角方块 + 分类线性图标
struct ItemGlyph: View {
    let symbol: String
    var size: CGFloat = 44
    var tone: Color = Tone.inkSoft

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(tone)
            .frame(width: size, height: size)
            .background(Tone.wash, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

// MARK: - Buttons（三种：主按钮、次按钮、小胶囊。全部胶囊形）

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var fullWidth = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.vertical, 15).padding(.horizontal, 22)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(.tint, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.88 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

struct SoftButtonStyle: ButtonStyle {
    var fullWidth = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(enabled ? Tone.ink : Tone.inkFaint)
            .padding(.vertical, 13).padding(.horizontal, 18)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(Tone.wash, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

struct SmallPillButtonStyle: ButtonStyle {
    var tone: Color? = nil
    var fullWidth = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            .padding(.vertical, 7).padding(.horizontal, 13)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .foregroundStyle(tone.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.tint))
            .background((tone.map { AnyShapeStyle($0.opacity(0.12)) } ?? AnyShapeStyle(.tint.opacity(0.12))), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

// MARK: - Empty / error / loading

struct EmptyStateView: View {
    let art: Illustration.Kind
    let title: String
    var message: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: Space.m) {
            Illustration(kind: art).frame(width: 132, height: 104)
            Text(title).font(.title(.title3)).foregroundStyle(Tone.ink).multilineTextAlignment(.center)
            if let message { Text(message).font(.subheadline).foregroundStyle(Tone.inkSoft).multilineTextAlignment(.center) }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(SoftButtonStyle()).padding(.top, Space.xxs)
            }
        }
        .padding(Space.xl)
        .frame(maxWidth: 420)
        .reveal()
    }
}

struct ErrorStateView: View {
    let message: String
    var retry: () -> Void

    var body: some View {
        VStack(spacing: Space.m) {
            Illustration(kind: .offline).frame(width: 132, height: 104)
            Text("暂时没加载出来").font(.title(.title3)).foregroundStyle(Tone.ink)
            Text(message).font(.subheadline).foregroundStyle(Tone.inkSoft).multilineTextAlignment(.center)
            Button(action: retry) { Label("重试", systemImage: "arrow.clockwise") }
                .buttonStyle(PrimaryButtonStyle(fullWidth: false))
                .padding(.top, Space.xxs)
        }
        .padding(Space.xl)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tone.paper)
        .reveal()
    }
}

/// 加载失败时显示人话 + 重试，绝不显示假默认值。
struct LoadGate<Content: View>: View {
    @Environment(AppStore.self) private var store
    let key: String
    @ViewBuilder var content: Content
    @State private var failed: AppError?
    @State private var attempt = 0

    var body: some View {
        Group {
            if store.loadedKeys.contains(key) {
                content.transition(.opacity)
            } else if let failed {
                ErrorStateView(message: failed.errorDescription ?? L("请稍后再试。")) {
                    self.failed = nil
                    attempt += 1
                }
                .transition(.opacity)
            } else {
                LoadingSkeleton()
                    .transition(.opacity)
                    .task(id: attempt) {
                        // 视图刷新时任务被取消不算失败（否则会误报「服务器暂时不可用」）
                        do { try await store.load(key) } catch is CancellationError { } catch let e as AppError { failed = e } catch { failed = .server }
                    }
            }
        }
        .animation(Motion.smooth, value: store.loadedKeys.contains(key))
        .animation(Motion.smooth, value: failed == nil)
    }
}

/// 骨架屏：一道柔光从左扫到右，而不是整块闪烁
struct LoadingSkeleton: View {
    @State private var phase: CGFloat = -1
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            RoundedRectangle(cornerRadius: 8).fill(Tone.wash).frame(width: 140, height: 14)
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(Tone.wash).frame(height: 220)
            ForEach(0..<4, id: \.self) { _ in
                RoundedRectangle(cornerRadius: Radius.inner, style: .continuous).fill(Tone.wash).frame(height: 64)
            }
            Spacer()
        }
        .padding(Space.page)
        .overlay {
            GeometryReader { geo in
                LinearGradient(colors: [.clear, Tone.card.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.6)
                    .offset(x: phase * geo.size.width * 1.3)
            }
            .mask {
                VStack(alignment: .leading, spacing: Space.m) {
                    RoundedRectangle(cornerRadius: 8).frame(width: 140, height: 14)
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous).frame(height: 220)
                    ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: Radius.inner, style: .continuous).frame(height: 64) }
                    Spacer()
                }
                .padding(Space.page)
            }
        }
        .onAppear { withAnimation(.linear(duration: 1.3).repeatForever(autoreverses: false)) { phase = 1 } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Tone.paper)
        .accessibilityLabel("正在加载")
    }
}

// MARK: - Layout helpers

/// 普通字号横排，辅助功能大字号自动改竖排，避免溢出。
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var size
    var spacing: CGFloat = 10
    @ViewBuilder var content: Content
    var body: some View {
        if size.isAccessibilitySize {
            VStack(alignment: .leading, spacing: spacing) { content }
        } else {
            HStack(alignment: .center, spacing: spacing) { content }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            var size = s.sizeThatFits(.unspecified)
            if size.width > maxWidth { size = s.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil)) }
            if x > 0 && x + size.width > maxWidth { y += rowH + spacing; x = 0; rowH = 0 }
            x += size.width + spacing
            rowH = max(rowH, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            var size = s.sizeThatFits(.unspecified)
            if size.width > bounds.width { size = s.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)) }
            if x > bounds.minX && x + size.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowH = max(rowH, size.height)
        }
    }
}

// MARK: - Overlays

struct ToastOverlay: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if let toast = store.toast {
            HStack(spacing: 10) {
                Image(systemName: toast.symbol)
                    .foregroundStyle(toast.isError ? Tone.expired : Tone.paper.opacity(0.8))
                Text(toast.text).font(.subheadline.weight(.medium)).foregroundStyle(Tone.paper)
                    .padding(.trailing, toast.action == nil ? 20 : 0)
                if let action = toast.action {
                    // 点按区域撑满胶囊右侧整段高度（至少 44pt），不只是「撤销」两个字的字形
                    Button {
                        if toast.id != store.savingID { store.toast = nil }
                        action.run()
                    } label: {
                        Text(action.label)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.tint)
                            .padding(.leading, 4).padding(.trailing, 20)
                            .padding(.vertical, 14)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.leading, 20)
            .padding(.vertical, toast.action == nil ? 14 : 0)
            .background(Tone.ink, in: Capsule())
            .softShadow()
            .padding(.bottom, 70)
            .padding(.horizontal, Space.m)
            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .bottom)),
                                    removal: .opacity.combined(with: .scale(scale: 0.98, anchor: .bottom))))
            .id(toast.id)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

struct BannerOverlay: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        if let banner = store.banner {
            HStack(alignment: .top, spacing: Space.s) {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(Tone.expired).padding(.top, 2)
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(banner.message).font(.subheadline.weight(.medium)).foregroundStyle(Tone.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if let retry = banner.retry {
                            Button(banner.actionTitle) { retry() }.buttonStyle(SmallPillButtonStyle())
                        }
                        if let route = banner.reedit {
                            Button(L("重新编辑")) {
                                store.banner = nil
                                store.sheet = route
                            }.buttonStyle(SmallPillButtonStyle())
                        }
                        Button("知道了") { store.dismissBanner() }.buttonStyle(SmallPillButtonStyle(tone: Tone.inkSoft))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(Space.m)
            .surface(radius: Radius.inner + 4)
            .padding(.horizontal, Space.m)
            .padding(.top, Space.xs)
            .frame(maxWidth: 560)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Form helpers

/// 表单错误：指出哪一格错了，标签不消失。
struct FieldError: View {
    let text: String?
    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.footnote)
                .foregroundStyle(Tone.expired)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}

extension View {
    func paperBackground() -> some View {
        self.scrollContentBackground(.hidden).background(Tone.paper)
    }

    func readableWidth(_ max: CGFloat = 760) -> some View {
        self.frame(maxWidth: max).frame(maxWidth: .infinity)
    }

    /// 列表在宽屏（iPad）上也收成和首页一样宽的一栏；手机上不变
    func readableListWidth(_ max: CGFloat = 760) -> some View {
        modifier(ReadableListWidth(maxWidth: max))
    }

    /// 横向翻页的内容不画出栏外：左右只留一个页边距（手机上正好是屏幕边），上下不裁，阴影照常
    func clipsToColumn() -> some View {
        self.mask { Rectangle().padding(.horizontal, -Space.page).padding(.vertical, -400) }
    }
}

func roundToTenth(_ value: Double) -> Double { (value * 10).rounded() / 10 }

let maxStockQuantity = 999_999_999.999

func editableQuantity(_ value: Double) -> String {
    editableQuantity(value, locale: .current)
}

func editableQuantity(_ value: Double, locale: Locale) -> String {
    value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...3)))
        .replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".")
}

func fmt(_ d: Double) -> String {
    if let integer = Int(exactly: d) { return String(integer) }
    let s = String(format: "%.1f", roundToTenth(d))
    return s.hasSuffix(".0") ? String(s.dropLast(2)) : s
}

func parseNumber(_ s: String, locale: Locale = .current) -> Double? {
    let text = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "，", with: ",")
    guard !text.isEmpty else { return nil }
    let decimal = locale.decimalSeparator ?? "."
    let groupingMarks = [".", ","].filter { $0 != decimal && text.contains($0) }
    guard groupingMarks.count <= 1 else { return nil }
    var parts = text.components(separatedBy: decimal)
    guard parts.count <= 2 else { return nil }

    if let grouping = groupingMarks.first {
        // 分组符只能出现在整数部分，首组后每组都要恰好三位。
        let whole = parts[0]
        let sign = whole.hasPrefix("-") || whole.hasPrefix("+") ? String(whole.prefix(1)) : ""
        let groups = whole.dropFirst(sign.count).components(separatedBy: grouping)
        guard groups.count > 1, (1...3).contains(groups[0].count),
              groups.dropFirst().allSatisfy({ $0.count == 3 }),
              groups.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.dropFirst().allSatisfy({ !$0.contains(grouping) }) else { return nil }
        parts[0] = sign + groups.joined()
    }
    return Double(parts.joined(separator: "."))
}

struct ReadableListWidth: ViewModifier {
    let maxWidth: CGFloat
    func body(content: Content) -> some View {
        GeometryReader { geo in
            let extra = (geo.size.width - maxWidth) / 2
            // 只在宽屏上加：设成 0 会把列表自带的左右缩进（圆角卡片的边距）也一起抹掉
            if extra > 0 {
                content.contentMargins(.horizontal, extra, for: .scrollContent)
            } else {
                content
            }
        }
    }
}
