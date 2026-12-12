import SwiftUI

/// Settings › 最近删除 (#208, part 4): the current space's deleted records, newest first.
/// Any member can restore. The server removes records for good 30 days after deletion.
struct TrashView: View {
    @Environment(AppStore.self) private var store
    @State private var entries: [API.TrashEntry]?
    @State private var loadError: String?
    @State private var restoring: Set<String> = []

    var body: some View {
        Group {
            if let entries {
                if entries.isEmpty {
                    EmptyStateView(art: .shelf, title: L("最近没有删除东西"),
                                   message: L("删除的库存、购物项和菜谱会在这里放 30 天"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list(entries)
                }
            } else if let loadError {
                EmptyStateView(art: .offline, title: L("没能读取最近删除"), message: loadError,
                               actionTitle: L("重试")) { Task { await load() } }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .paperBackground()
        .navigationTitle("最近删除")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    private func list(_ entries: [API.TrashEntry]) -> some View {
        List {
            Section {
                ForEach(entries, id: \.key) { entry in
                    TrashRow(entry: entry, restoring: restoring.contains(entry.key)) {
                        Task { await restore(entry) }
                    }
                }
            } footer: {
                Text("这里是「\(store.currentSpace?.name ?? store.family?.name ?? "")」里删除的东西。空间里的人都可以恢复，30 天后会彻底删除。")
            }
        }
    }

    @MainActor
    private func load() async {
        do {
            entries = try await store.loadTrash()
            loadError = nil
        } catch is CancellationError {
        } catch APIError.sessionInvalid {
        } catch {
            if entries == nil { loadError = error.localizedDescription }
            else { store.showToast(error.localizedDescription, symbol: "wifi.exclamationmark", error: true) }
        }
    }

    @MainActor
    private func restore(_ entry: API.TrashEntry) async {
        restoring.insert(entry.key)
        defer { restoring.remove(entry.key) }
        do {
            try await store.restoreTrash(entry)
            withAnimation { entries?.removeAll { $0.key == entry.key } }
        } catch APIError.sessionInvalid {
        } catch {
            store.showToast(L("没能恢复：\(error.localizedDescription)"), symbol: "exclamationmark.triangle", error: true)
            // Someone else may have restored it, or it was purged: show the list as it is now.
            await load()
        }
    }
}

private struct TrashRow: View {
    let entry: API.TrashEntry
    let restoring: Bool
    let restore: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: entry.kind?.symbol ?? "doc")
                .font(.title3).foregroundStyle(Tone.inkSoft).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(.body.weight(.medium)).foregroundStyle(Tone.ink).lineLimit(2)
                Text(detail).font(.caption).foregroundStyle(Tone.inkSoft)
            }
            Spacer(minLength: 8)
            if restoring {
                ProgressView()
            } else {
                Button("恢复", action: restore)
                    .buttonStyle(SmallPillButtonStyle())
                    .accessibilityLabel(L("恢复「\(entry.title)」"))
            }
        }
    }

    private var detail: String {
        var parts = [entry.kind?.title ?? entry.type]
        if let date = entry.deletedDate {
            parts.append(L("\(date.humanAgo)删除"))
            let left = 30 - (Calendar.current.dateComponents([.day], from: date, to: .now).day ?? 0)
            if left <= 7 { parts.append(left <= 1 ? L("即将彻底删除") : L("\(left) 天后彻底删除")) }
        }
        if let name = entry.deletedByMemberName, !name.isEmpty { parts.append(L("\(name) 删的")) }
        return parts.joined(separator: " · ")
    }
}
