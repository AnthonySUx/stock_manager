import UIKit

/// 照片只存在这台设备上，不进后端主库。
///
/// 目录：Application Support/Photos/
///   shopping/<购物项ID>/<照片ID>.jpg   购物清单备注图
///   recipes/<菜谱ID>/<照片ID>.jpg       菜谱封面照片
/// 模型里只记相对路径（例如 "shopping/<购物项ID>/<照片ID>.jpg"），读的时候拼上根目录。
/// 卸载 App 照片会一起丢掉：这是已接受的代价，不做云端备份。
enum PhotoStore {
    /// 每件购物项备注图的上限。后端还没给配置，先按 3 张
    static var notePhotoLimit = 3

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Photos", isDirectory: true)
    }

    static func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    /// 存一张，返回相对路径
    @discardableResult
    static func save(_ image: UIImage, folder: String, owner: UUID) -> String? {
        let rel = "\(folder)/\(owner.uuidString)/\(UUID().uuidString).jpg"
        let u = url(rel)
        do {
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = downscaled(image).jpegData(compressionQuality: 0.82) else { return nil }
            try data.write(to: u, options: .atomic)
            cache.setObject(downscaled(image), forKey: rel as NSString)
            return rel
        } catch {
            return nil
        }
    }

    static func saveShoppingNote(_ images: [UIImage], item: UUID) -> [String] {
        images.compactMap { save($0, folder: "shopping", owner: item) }
    }

    static func saveRecipeCover(_ image: UIImage, recipe: UUID) -> String? {
        save(image, folder: "recipes", owner: recipe)
    }

    private static let cache = NSCache<NSString, UIImage>()

    static func load(_ relative: String) -> UIImage? {
        if let c = cache.object(forKey: relative as NSString) { return c }
        guard let img = UIImage(contentsOfFile: url(relative).path) else { return nil }
        cache.setObject(img, forKey: relative as NSString)
        return img
    }

    static func delete(_ relative: String) {
        cache.removeObject(forKey: relative as NSString)
        try? FileManager.default.removeItem(at: url(relative))
    }

    /// 差额放回待买时，新的那一项带上同样的备注图（复制一份，各管各的）
    static func copy(_ files: [String], toShopping item: UUID) -> [String] {
        files.compactMap { f in load(f).flatMap { save($0, folder: "shopping", owner: item) } }
    }

    /// 长边压到 1600，备注看清就够
    private static func downscaled(_ image: UIImage) -> UIImage {
        let maxSide: CGFloat = 1600
        let s = image.size
        guard max(s.width, s.height) > maxSide else { return image }
        let k = maxSide / max(s.width, s.height)
        let size = CGSize(width: s.width * k, height: s.height * k)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
