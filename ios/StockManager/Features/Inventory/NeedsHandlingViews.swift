import SwiftUI

// MARK: - 首页「需要处理」：已经过期的东西集中在这里，就地了结

struct NeedsHandlingSection: View {
    @Environment(AppStore.self) private var store
    var body: some View {
        let list = store.expiredItems
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader(title: L("需要处理"), count: list.count)
                Card(padding: 0) {
                    VStack(spacing: 0) {
                        // 过期物品全部列出，不截断：这里是它们唯一的集中出口
                        ForEach(Array(list.enumerated()), id: \.element.id) { idx, item in
                            NeedsHandlingRow(item: item)
                                .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .move(edge: .leading))))
                            if idx < list.count - 1 { RowDivider(inset: 72) }
                        }
                    }
                    .padding(.vertical, Space.xxs)
                }
            }
            .animation(Motion.snappy, value: list.map(\.id))
        }
    }
}

private struct NeedsHandlingRow: View {
    @Environment(AppStore.self) private var store
    let item: InventoryItem

    var body: some View {
        let ago = abs(store.daysLeft(item) ?? 0)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) {
                itemLink(daysOverdue: ago).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                itemLink(daysOverdue: ago)
                actions.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
    }

    private func itemLink(daysOverdue ago: Int) -> some View {
        NavigationLink(value: Route.item(item.id)) {
            HStack(spacing: Space.s) {
                ItemGlyph(symbol: store.symbol(for: item), size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Tone.ink)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text("过期 \(ago) 天")
                            .foregroundStyle(Tone.expired)
                            .layoutPriority(1)
                        if !item.location.isEmpty { Text("· \(item.location)").foregroundStyle(Tone.inkSoft) }
                    }
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.name)，过期 \(ago) 天")
    }

    private var actions: some View {
        AdaptiveStack(spacing: Space.s) {
            // 次级：日期记错了
            Button { store.sheet = .fixExpiry(item.id) } label: {
                Text("改日期").font(.subheadline.weight(.medium)).foregroundStyle(Tone.inkSoft)
                    .padding(.vertical, 8).padding(.horizontal, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("\(item.name) 改保质期")

            // 主动作：扔掉了 → 从这里和库存里消失
            Button {
                _ = store.commit("扔掉 \(item.name)", toast: nil) { store.discardExpired(item.id) }
            } label: {
                Text("扔掉了").font(.subheadline.weight(.semibold)).foregroundStyle(Tone.expired)
                    .padding(.vertical, 8).padding(.horizontal, 14)
                    .background(Tone.expired.opacity(0.12), in: Capsule())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(L("\(item.name) 扔掉了"))
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 改保质期（日期记错了）

struct FixExpirySheet: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let itemID: UUID
    @State private var expiry: Date = .now
    @State private var opened: Date = .now
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            if let item = store.item(itemID) {
                let preview = previewItem(item)
                let left = store.daysLeft(preview)
                let stillExpired = (left ?? 0) < 0
                Form {
                    Section {
                        HStack(spacing: 12) {
                            ItemGlyph(symbol: store.symbol(for: item), size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.title(.headline))
                                Text("现在记的是 \(store.expiryLabel(item) ?? "")").font(.footnote).foregroundStyle(Tone.inkSoft)
                            }
                        }
                    }
                    Section {
                        DatePicker("保质期到", selection: $expiry, displayedComponents: .date)
                        if item.openedAt != nil, item.daysAfterOpen != nil {
                            DatePicker("开封日", selection: $opened, in: ...Date.now, displayedComponents: .date)
                        }
                    } footer: {
                        if let d = item.daysAfterOpen, item.openedAt != nil {
                            Text("开封后 \(d) 天内吃完，按两者里更早的那天算。")
                        }
                    }
                    Section {
                        HStack {
                            Text("改完后")
                            Spacer()
                            Text(left.map { expiryText(days: $0) } ?? L("不记保质期"))
                                .font(.data(.headline))
                                .foregroundStyle(store.expiryTone(preview))
                        }
                    } footer: {
                        Text(stillExpired ? L("这个日期还是过期的，它会留在「需要处理」里。") : L("保存后它离开「需要处理」，按新日期回到库存。"))
                    }
                }
                .paperBackground()
                .navigationTitle("改保质期")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            let ok = store.commit("改保质期", toast: L("已改好 \(item.name) 的保质期")) {
                                store.fixExpiry(item.id, expiry: preview.expiry, openedAt: preview.openedAt)
                            }
                            if ok { dismiss() }
                        }
                        .fontWeight(.semibold)
                        .disabled(stillExpired)
                    }
                }
                .onAppear {
                    guard !loaded else { return }
                    loaded = true
                    // 默认给一个不过期的日期：原日期若已过，从今天起算
                    expiry = max(item.expiry ?? .now, Calendar.current.startOfDay(for: .now))
                    opened = item.openedAt ?? .now
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func previewItem(_ item: InventoryItem) -> InventoryItem {
        var p = item
        p.expiry = expiry
        if p.openedAt != nil { p.openedAt = opened }
        return p
    }
}
