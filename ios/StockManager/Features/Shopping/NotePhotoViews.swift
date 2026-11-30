import SwiftUI

// 购物备注照片（#146）连服务器时的界面：编辑购物项里的一排缩略图、全屏看图、设置里的「购物备注照片」。

/// 服务器上的一张图：带令牌取，取过的放在 RemotePhotos 里
struct RemoteImage: View {
    let path: String
    var contentMode: ContentMode = .fill
    @State private var photos = RemotePhotos.shared

    var body: some View {
        ZStack {
            if let img = photos.image(path) {
                Image(uiImage: img).resizable().aspectRatio(contentMode: contentMode)
            } else {
                Rectangle().fill(Tone.wash)
                ProgressView().controlSize(.small)
            }
        }
        .task(id: path) { await photos.load(path) }
    }
}

/// 全屏看图：服务器上的（大图）和刚选还没传的混在一起，左右翻
struct NotePhotoViewer: View {
    enum Page: Hashable { case remote(String), local(Int) }
    /// 当前这张能做什么：放到第一张、删除（来自库存物品的、设置里只看的都传 nil）
    struct Actions {
        var canMoveToFront: (Int) -> Bool
        var moveToFront: (Int) -> Void
        var canDelete: (Int) -> Bool
        var delete: (Int) -> Void
        var note: (Int) -> String?
    }
    @Environment(\.dismiss) private var dismiss
    let pages: [Page]
    let local: [UIImage]
    @State var index: Int
    var actions: Actions? = nil

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.offset) { i, p in
                    Group {
                        switch p {
                        case .remote(let path): RemoteImage(path: path, contentMode: .fit)
                        case .local(let n): Image(uiImage: local[n]).resizable().scaledToFit()
                        }
                    }
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: pages.count > 1 ? .always : .never))
            if let a = actions, pages.indices.contains(index) {
                VStack {
                    Spacer()
                    if let note = a.note(index) { Text(note).font(.footnote).foregroundStyle(.white.opacity(0.8)) }
                    HStack(spacing: Space.s) {
                        if a.canMoveToFront(index) {
                            Button { a.moveToFront(index); dismiss() } label: { Label("放到第一张", systemImage: "arrow.left.to.line") }
                        }
                        if a.canDelete(index) {
                            Button(role: .destructive) { a.delete(index); dismiss() } label: { Label("删除这张", systemImage: "trash") }
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderedProminent).tint(.white.opacity(0.2))
                    .padding(.bottom, 48)
                }
                .frame(maxWidth: .infinity)
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white)
                    .frame(width: 44, height: 44).background(.white.opacity(0.18), in: Circle())
            }
            .padding()
            .accessibilityLabel("关闭")
        }
    }
}

/// 编辑购物项里的「备注图」（连服务器时）。改动先记在 edits 里，点「保存」才发
struct ServerNotePhotosRow: View {
    @Environment(AppStore.self) private var store
    @Binding var edits: NotePhotoEdits
    let loading: Bool
    @State private var capturing = false
    @State private var viewing: Int?

    private var pages: [NotePhotoViewer.Page] {
        edits.kept.map { .remote($0.imageUrl) } + edits.added.indices.map { .local($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                Text("备注图").foregroundStyle(Tone.ink)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                else { Text("\(edits.ownCount)/\(API.notePhotoLimit)").font(.subheadline).monospacedDigit().foregroundStyle(Tone.inkSoft) }
            }
            if !loading {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Space.xs) {
                        ForEach(Array(edits.kept.enumerated()), id: \.element.id) { i, p in
                            VStack(spacing: 3) {
                                thumb(RemoteImage(path: p.thumbUrl), index: i)
                                if p.viaSourceItem {
                                    Text("来自库存物品").font(.caption2).foregroundStyle(Tone.inkFaint).fixedSize()
                                }
                            }
                        }
                        ForEach(Array(edits.added.enumerated()), id: \.offset) { n, img in
                            thumb(Image(uiImage: img).resizable().scaledToFill(), index: edits.kept.count + n)
                                .overlay(alignment: .topTrailing) {
                                    Button { edits.added.remove(at: n) } label: {
                                        Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.55)).font(.title3)
                                    }
                                    .buttonStyle(.plain).padding(2)
                                    .accessibilityLabel("不要这张新照片")
                                }
                        }
                        if edits.canAdd {
                            Button { capturing = true } label: {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])).foregroundStyle(Tone.inkFaint)
                                    .frame(width: 72, height: 72)
                                    .overlay(Image(systemName: edits.isEmpty ? "camera" : "plus").foregroundStyle(Tone.inkSoft))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("加备注图")
                        }
                    }
                }
                Text(edits.isEmpty ? L("要买特定品牌、特定那一款时拍给去买的人看。照片跟着这样东西，下次再买还在。")
                                   : L("点开照片可以删除或放到第一张。保存后全家都能看到。"))
                    .font(.caption).foregroundStyle(Tone.inkFaint)
            }
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $capturing) {
            PhotoCaptureView(title: L("备注图"), limit: API.notePhotoLimit - edits.ownCount,
                             hint: L("要买特定品牌、特定那一款，文字说不清时拍给代买的人看"),
                             initial: []) { imgs in
                edits.added += imgs.prefix(API.notePhotoLimit - edits.ownCount)
            }
            .tint(store.palette.accent)
        }
        .fullScreenCover(item: Binding(get: { viewing.map { ViewIndex(id: $0) } }, set: { viewing = $0?.id })) { v in
            NotePhotoViewer(pages: pages, local: edits.added, index: v.id, actions: viewerActions)
        }
    }

    /// 前面是服务器上的，后面是刚加的（还没传）
    private var viewerActions: NotePhotoViewer.Actions {
        let keptCount = edits.kept.count
        return .init(
            canMoveToFront: { i in i > 0 && i < keptCount && !edits.kept[i].viaSourceItem },
            moveToFront: { i in withAnimation { edits.moveToFront(edits.kept[i]) } },
            canDelete: { i in i >= keptCount || !edits.kept[i].viaSourceItem },
            delete: { i in withAnimation { if i < keptCount { edits.delete(edits.kept[i]) } else { edits.added.remove(at: i - keptCount) } } },
            note: { i in i < keptCount && edits.kept[i].viaSourceItem ? L("来自库存物品，这里不能删") : (i >= keptCount ? L("还没保存") : nil) }
        )
    }

    private struct ViewIndex: Identifiable { let id: Int }

    private func thumb(_ content: some View, index: Int) -> some View {
        Button { viewing = index } label: {
            content.frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(index + 1) 张备注图，点开看大图")
    }

}

// MARK: - 设置 · 购物备注照片

struct NotePhotoProductsView: View {
    @Environment(AppStore.self) private var store
    @State private var products: [API.NotePhotoProduct] = []
    @State private var state: LoadState = .loading

    enum LoadState: Equatable { case loading, loaded, off, failed(String) }

    var body: some View {
        List {
            switch state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear)
            case .off:
                Text("服务器没开照片存储，备注图用不了。").foregroundStyle(Tone.inkSoft).listRowBackground(Color.clear)
            case .failed(let m):
                Text(m).foregroundStyle(Tone.inkSoft).listRowBackground(Color.clear)
            case .loaded where products.isEmpty:
                Text("还没有哪样东西有备注图。在购物清单里点开一件，就能给它附图。")
                    .foregroundStyle(Tone.inkSoft).listRowBackground(Color.clear)
            case .loaded:
                Section {
                    ForEach(products) { p in
                        NavigationLink { NotePhotoProductView(product: p) { await load() } } label: {
                            LabeledContent(p.displayName) { Text("\(p.count) 张").monospacedDigit() }
                        }
                        .listRowBackground(Tone.card)
                    }
                } footer: {
                    Text("照片跟着东西走：买完、从清单上去掉都还在，下次再加同一样东西时又会出现。")
                }
            }
        }
        .paperBackground()
        .readableListWidth()
        .navigationTitle("购物备注照片")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = store.server else { return }
        do {
            products = try await client.notePhotoProducts()
            state = .loaded
        } catch APIError.server(status: 503, code: "media_unavailable", _) {
            store.notePhotoStorageOff = true
            state = .off
        } catch is CancellationError {
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// 一样东西的备注图：看大图、删除（删了下次再买就没有了）
struct NotePhotoProductView: View {
    @Environment(AppStore.self) private var store
    let product: API.NotePhotoProduct
    let changed: () async -> Void
    @State private var photos: [API.NotePhoto] = []
    @State private var viewing: Int?
    @State private var deleting: API.NotePhoto?
    @State private var error: String?

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: Space.s)], spacing: Space.s) {
                ForEach(Array(photos.enumerated()), id: \.element.id) { i, p in
                    Button { viewing = i } label: {
                        RemoteImage(path: p.thumbUrl).frame(height: 110).frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("第 \(i + 1) 张，点开看大图")
                }
            }
            .padding(Space.page)
            if let error { Text(error).font(.footnote).foregroundStyle(Tone.expired).padding(.horizontal, Space.page) }
            Text("点开一张可以删除。").font(.caption).foregroundStyle(Tone.inkFaint).padding(.horizontal, Space.page)
        }
        .background(Tone.paper)
        .navigationTitle(product.displayName)
        .task { await load() }
        .confirmationDialog("删除这张备注图？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) { if let p = deleting { Task { await delete(p) } } }
        } message: { Text("全家都看不到了，下次再买「\(product.displayName)」时也不会再出现。") }
        .fullScreenCover(item: Binding(get: { viewing.map { Idx(id: $0) } }, set: { viewing = $0?.id })) { v in
            NotePhotoViewer(pages: photos.map { .remote($0.imageUrl) }, local: [], index: v.id,
                            actions: .init(canMoveToFront: { _ in false }, moveToFront: { _ in },
                                           canDelete: { _ in true }, delete: { i in deleting = photos[i] }, note: { _ in nil }))
        }
    }

    private struct Idx: Identifiable { let id: Int }

    private func load() async {
        guard let client = store.server else { return }
        photos = (try? await client.productNotePhotos(product.productKey)) ?? photos
    }

    private func delete(_ p: API.NotePhoto) async {
        guard let client = store.server else { return }
        do {
            try await client.deleteNotePhoto(p.id)
            withAnimation { photos.removeAll { $0.id == p.id } }
            error = nil
            await changed()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
