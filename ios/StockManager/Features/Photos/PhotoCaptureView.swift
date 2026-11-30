import SwiftUI
import PhotosUI

/// 拍照 / 传图：录入用的那个界面，购物备注传图、菜谱封面也用它。
/// 拍和传可以混着来（拍两张 → 相册选一张 → 再拍两张），过程中不跳走、不丢已拍的；
/// 所有图都进同一个预览区，能逐张看、逐张删，点「用这 N 张」一起交回去。
struct PhotoCaptureView: View {
    let title: String
    let limit: Int
    var hint: String? = nil
    var initial: [UIImage] = []
    let onDone: ([UIImage]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var shots: [Shot] = []
    @State private var current: UUID?
    @State private var showCamera = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var loadingPicks = false
    @State private var confirmDiscard = false
    @State private var loaded = false

    struct Shot: Identifiable, Equatable {
        let id = UUID()
        let image: UIImage
        let fromCamera: Bool
        static func == (a: Shot, b: Shot) -> Bool { a.id == b.id }
    }

    private var remaining: Int { max(0, limit - shots.count) }
    private var changed: Bool { shots.map(\.image) != initial }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                preview
                    .frame(maxHeight: .infinity)
                strip
                controls
            }
            .background(Tone.paper)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { if changed && !shots.isEmpty { confirmDiscard = true } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(shots.isEmpty ? L("完成") : L("用这 \(shots.count) 张")) {
                        onDone(shots.map(\.image))
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(loadingPicks || (shots.isEmpty && initial.isEmpty))
                }
            }
            .confirmationDialog("不用这些照片了？", isPresented: $confirmDiscard, titleVisibility: .visible) {
                Button("不用了", role: .destructive) { dismiss() }
                Button("接着拍", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(changed && !shots.isEmpty)
        .fullScreenCover(isPresented: $showCamera) {
            CameraCapture { image in
                if let image { add([image], fromCamera: true) }
                showCamera = false
            }
        }
        .onChange(of: picks) { _, new in importPicks(new) }
        .onAppear {
            guard !loaded else { return }
            loaded = true
            shots = initial.map { Shot(image: $0, fromCamera: false) }
            current = shots.last?.id
        }
    }

    // MARK: 预览区：大图逐张看，右上角删

    @ViewBuilder
    private var preview: some View {
        if shots.isEmpty {
            VStack(spacing: Space.s) {
                Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44, weight: .light)).foregroundStyle(Tone.inkFaint)
                Text("还没有照片").font(.headline).foregroundStyle(Tone.inkSoft)
                if let hint { Text(hint).font(.footnote).foregroundStyle(Tone.inkFaint).multilineTextAlignment(.center) }
                Text("拍照和相册可以混着用，最多 \(limit) 张").font(.footnote).foregroundStyle(Tone.inkFaint)
            }
            .padding(Space.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            TabView(selection: $current) {
                ForEach(shots) { s in
                    Image(uiImage: s.image)
                        .resizable().scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: Radius.inner, style: .continuous))
                        .padding(.horizontal, Space.page).padding(.vertical, Space.s)
                        .tag(Optional(s.id))
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .overlay(alignment: .topTrailing) {
                if let c = current, let idx = shots.firstIndex(where: { $0.id == c }) {
                    HStack(spacing: Space.xs) {
                        Text("\(idx + 1)/\(shots.count)").font(.data(.footnote, weight: .semibold)).foregroundStyle(Tone.ink)
                            .padding(.horizontal, 10).frame(height: 32).background(.regularMaterial, in: Capsule())
                        Button { remove(c) } label: {
                            Label("删掉这张", systemImage: "trash").font(.footnote.weight(.semibold))
                                .padding(.horizontal, 12).frame(height: 32)
                                .background(.regularMaterial, in: Capsule())
                                .foregroundStyle(Tone.expired)
                        }
                        .buttonStyle(PressableStyle())
                    }
                    .padding(.trailing, Space.page + Space.xs).padding(.top, Space.s + Space.xs)
                }
            }
        }
    }

    // MARK: 缩略图条：所有拍的和传的在一起，点哪张看哪张

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    ForEach(shots) { s in
                        let on = s.id == current
                        Button { withAnimation(Motion.snappy) { current = s.id } } label: {
                            Image(uiImage: s.image).resizable().scaledToFill()
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? Tone.accent : Tone.hairline, lineWidth: on ? 2.5 : 1))
                                .overlay(alignment: .bottomLeading) {
                                    Image(systemName: s.fromCamera ? "camera.fill" : "photo.fill")
                                        .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                        .padding(4).background(.black.opacity(0.35), in: Circle()).padding(3)
                                }
                        }
                        .buttonStyle(PressableStyle())
                        .id(s.id)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                        .accessibilityLabel("第 \(shots.firstIndex(of: s).map { $0 + 1 } ?? 0) 张，\(s.fromCamera ? "拍的" : "相册的")")
                    }
                    ForEach(0..<remaining, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])).foregroundStyle(Tone.inkFaint)
                            .frame(width: 60, height: 60)
                    }
                }
                .padding(.horizontal, Space.page).padding(.vertical, Space.s)
            }
            .onChange(of: current) { _, c in if let c { withAnimation(Motion.snappy) { proxy.scrollTo(c, anchor: .center) } } }
        }
        .animation(Motion.snappy, value: shots)
    }

    // MARK: 拍照 / 相册：随时切换，状态都留在这一页

    private var controls: some View {
        VStack(spacing: Space.xs) {
            if remaining == 0 {
                Text("已到 \(limit) 张上限，删掉一张才能再加").font(.caption).foregroundStyle(Tone.inkSoft)
            }
        HStack(spacing: Space.s) {
            Button { showCamera = true } label: {
                Label("拍照", systemImage: "camera.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(remaining == 0)

            PhotosPicker(selection: $picks, maxSelectionCount: max(1, remaining), matching: .images, photoLibrary: .shared()) {
                HStack(spacing: 6) {
                    if loadingPicks { ProgressView().controlSize(.small) } else { Image(systemName: "photo.on.rectangle") }
                    Text("相册")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SoftButtonStyle(fullWidth: true))
            .disabled(remaining == 0 || loadingPicks)
        }
        }
        .padding(.horizontal, Space.page)
        .padding(.top, Space.xs)
        .padding(.bottom, Space.s)
    }

    // MARK: Actions

    private func add(_ images: [UIImage], fromCamera: Bool) {
        let new = images.prefix(remaining).map { Shot(image: $0, fromCamera: fromCamera) }
        guard !new.isEmpty else { return }
        withAnimation(Motion.snappy) {
            shots.append(contentsOf: new)
            current = new.last?.id
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func remove(_ id: UUID) {
        guard let i = shots.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(Motion.snappy) {
            shots.remove(at: i)
            current = shots.isEmpty ? nil : shots[min(i, shots.count - 1)].id
        }
    }

    private func importPicks(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        loadingPicks = true
        Task {
            var images: [UIImage] = []
            for it in items {
                if let data = try? await it.loadTransferable(type: Data.self), let img = UIImage(data: data) { images.append(img) }
            }
            await MainActor.run {
                add(images, fromCamera: false)
                picks = []
                loadingPicks = false
            }
        }
    }
}

/// 系统相机。模拟器没有相机：用一个模拟取景器代替（拍出来是一张带时间的测试图），只在模拟器里出现。
struct CameraCapture: View {
    let onFinish: (UIImage?) -> Void
    var body: some View {
        #if targetEnvironment(simulator)
        // 模拟器的系统相机没有画面、拍不出照片，这里一律用模拟取景器
        SimulatedCamera(onFinish: onFinish)
        #else
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            SystemCamera(onFinish: onFinish).ignoresSafeArea()
        } else {
            SimulatedCamera(onFinish: onFinish)
        }
        #endif
    }
}

private struct SystemCamera: UIViewControllerRepresentable {
    let onFinish: (UIImage?) -> Void
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ vc: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (UIImage?) -> Void
        init(onFinish: @escaping (UIImage?) -> Void) { self.onFinish = onFinish }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onFinish(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}

private struct SimulatedCamera: View {
    let onFinish: (UIImage?) -> Void
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                HStack {
                    Button("取消") { onFinish(nil) }.foregroundStyle(.white)
                    Spacer()
                    Text("模拟器取景").font(.footnote).foregroundStyle(.white.opacity(0.6))
                }
                .padding(.horizontal, 20)
                RoundedRectangle(cornerRadius: 4).fill(LinearGradient(colors: [Color(white: 0.25), Color(white: 0.12)], startPoint: .top, endPoint: .bottom))
                    .overlay(Image(systemName: "camera.viewfinder").font(.system(size: 60, weight: .ultraLight)).foregroundStyle(.white.opacity(0.4)))
                    .padding(.horizontal, 8)
                Button { onFinish(Self.render()) } label: {
                    Circle().fill(.white).frame(width: 70, height: 70)
                        .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 4).padding(-6))
                }
                .accessibilityLabel("拍照")
                .padding(.bottom, 30)
            }
        }
    }

    /// 模拟拍摄：一张带编号和时间的色块图
    static var counter = 0
    static func render() -> UIImage {
        counter += 1
        let size = CGSize(width: 1200, height: 900)
        let hues: [CGFloat] = [0.07, 0.38, 0.58, 0.92, 0.15]
        let hue = hues[(counter - 1) % hues.count]
        return UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(hue: hue, saturation: 0.35, brightness: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(hue: hue, saturation: 0.45, brightness: 0.65, alpha: 1).setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 700, y: -150, width: 700, height: 700))
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            let text = L("模拟拍摄 \(counter)\n\(f.string(from: .now))") as NSString
            text.draw(at: CGPoint(x: 70, y: 620), withAttributes: [.font: UIFont.systemFont(ofSize: 72, weight: .heavy), .foregroundColor: UIColor.white])
        }
    }
}
