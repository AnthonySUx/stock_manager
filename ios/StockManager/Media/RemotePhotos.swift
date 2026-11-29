import UIKit
import Observation

// 服务器上的菜谱封面：/api/photos/{id}/image 要带家庭令牌，不能直接给 AsyncImage。
// 取过的图放在内存里（同一张图多处显示只取一次），断开服务器时清空。
@MainActor @Observable
final class RemotePhotos {
    static let shared = RemotePhotos()

    /// 连上服务器时设置，断开时清空（和 DishPhotos.bundledPhotosEnabled 同一处）
    nonisolated(unsafe) static var client: APIClient? {
        didSet { Task { @MainActor in shared.clear() } }
    }

    private(set) var images: [String: UIImage] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var order: [String] = []
    private let limit = 120

    func image(_ path: String) -> UIImage? { images[path] }

    func load(_ path: String) async {
        guard images[path] == nil, !loading.contains(path), let client = Self.client else { return }
        loading.insert(path)
        defer { loading.remove(path) }
        // 失败就继续用文字封面，下次出现时再试
        guard let img = try? await client.image(path: path), Self.client != nil else { return }
        images[path] = img
        order.append(path)
        if order.count > limit { images[order.removeFirst()] = nil }
    }

    func clear() {
        images = [:]
        order = []
    }
}
