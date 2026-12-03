import SwiftUI

// 菜品封面：全 App 只有一种比例（4:3）、一种裁切（居中铺满）、一套圆角。
// 有照片用照片；没有照片（新建的菜谱、AI 灵感）用文字封面。两者尺寸比例完全一致。

enum DishPhotos {
    /// 菜名 → 资源名。来源与授权见 README「菜品图来源」。
    static let map: [String: String] = [
        "番茄炒蛋": "dish_fanqie",
        "清炒菠菜": "dish_bocai",
        "蒜蓉西兰花": "dish_xilanhua",
        "青椒肉丝": "dish_qingjiao",
        "鱼香肉丝": "dish_yuxiang",
        "回锅肉": "dish_huiguo",
        "红烧肉": "dish_hongshao",
        "肉末茄子": "dish_qiezi",
        "麻婆豆腐": "dish_mapo",
        "可乐鸡翅": "dish_kele",
        "烤箱蜜汁鸡翅": "dish_mizhi",
        "酸辣土豆丝": "dish_tudousi",
        "西红柿鸡蛋汤": "dish_tang",
        "蛋炒饭": "dish_chaofan",
        "葱油拌面": "dish_banmian",
        "鸡蛋羹": "dish_jidangeng",
        "虾仁滑蛋": "dish_xiaren",
        "空气炸锅薯条": "dish_shutiao",
        "妈妈的酸菜鱼": "dish_suancaiyu",
        "法式吐司": "dish_tusi",
    ]

    /// 内置菜品图只给演示家庭用；连服务器时关掉，免得把别人的照片当成自家菜的封面
    nonisolated(unsafe) static var bundledPhotosEnabled = true

    static func asset(for name: String) -> String? {
        guard bundledPhotosEnabled else { return nil }
        if let a = map[name], UIImage(named: a) != nil { return a }
        // 复刻版本「XX（我的版本）」沿用原菜的照片
        if let base = name.components(separatedBy: "（").first, base != name, let a = map[base], UIImage(named: a) != nil { return a }
        return nil
    }
}

/// 文字封面的配色：六组低饱和的“釉色”，浅色/深色各一套
enum CoverTone: Int, CaseIterable, Identifiable {
    case clay, sage, oat, slate, plum, sand
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .clay: return L("陶")
        case .sage: return L("苔")
        case .oat: return L("麦")
        case .slate: return L("瓦")
        case .plum: return L("梅")
        case .sand: return L("砂")
        }
    }

    var ground: Color {
        switch self {
        case .clay: return .dynamic(0xEBD3C3, 0x3B2920)
        case .sage: return .dynamic(0xD8E2D2, 0x243026)
        case .oat: return .dynamic(0xF0E3C6, 0x372E1C)
        case .slate: return .dynamic(0xD5DEE7, 0x212B36)
        case .plum: return .dynamic(0xE8D5DD, 0x33222A)
        case .sand: return .dynamic(0xE7E0D5, 0x2E2A25)
        }
    }

    var ink: Color {
        switch self {
        case .clay: return .dynamic(0x8C4527, 0xF0B496)
        case .sage: return .dynamic(0x3F5E45, 0xAFCDB2)
        case .oat: return .dynamic(0x7A5A1C, 0xE8CD8E)
        case .slate: return .dynamic(0x3B5470, 0xA9C1DB)
        case .plum: return .dynamic(0x7C3B55, 0xE2A9C0)
        case .sand: return .dynamic(0x5A4F42, 0xD6CBBB)
        }
    }

    /// 菜谱的封面色：存在 recipe.emoji 字段里（形如 "tone:2"）；没有就按菜名稳定取一个
    static func of(style: String, name: String) -> CoverTone {
        if style.hasPrefix("tone:"), let i = Int(style.dropFirst(5)), let t = CoverTone(rawValue: i) { return t }
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return CoverTone(rawValue: sum % CoverTone.allCases.count) ?? .clay
    }

    var styleKey: String { "tone:\(rawValue)" }
}

struct DishCover: View {
    let name: String
    var category: String = ""
    var style: String = ""
    var cornerRadius: CGFloat = Radius.card
    /// 强制使用文字封面（编辑器预览）
    var forceType = false
    /// 用户拍的封面：本地照片（PhotoStore 相对路径）
    var photoFile: String? = nil
    /// 编辑器里刚拍、还没保存的封面
    var pendingPhoto: UIImage? = nil
    /// 服务器上的封面（取图路径）；缩略图用小图
    var serverCover: String? = nil

    init(recipe: Recipe, cornerRadius: CGFloat = Radius.card, thumbnail: Bool = false) {
        self.name = recipe.name
        self.category = recipe.category
        self.style = recipe.emoji
        self.cornerRadius = cornerRadius
        self.photoFile = recipe.photoFile
        self.serverCover = thumbnail ? (recipe.serverCoverThumb ?? recipe.serverCover) : recipe.serverCover
    }

    init(name: String, category: String = "", style: String = "", cornerRadius: CGFloat = Radius.card, photo: UIImage?) {
        self.name = name
        self.category = category
        self.style = style
        self.cornerRadius = cornerRadius
        self.pendingPhoto = photo
    }

    init(name: String, category: String = "", style: String = "", cornerRadius: CGFloat = Radius.card, forceType: Bool = false) {
        self.name = name
        self.category = category
        self.style = style
        self.cornerRadius = cornerRadius
        self.forceType = forceType
    }

    var body: some View {
        Color.clear
            .aspectRatio(4.0 / 3.0, contentMode: .fit)
            .overlay { DishArtwork(name: name, category: category, style: style, forceType: forceType, photoFile: photoFile, pendingPhoto: pendingPhoto, serverCover: serverCover) }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// 封面内容本身（铺满给定框，不管比例和圆角）：详情页的通栏大图也用它，保证与封面同一来源。
/// 顺序：本地拍的封面 > 服务器上的封面 > 内置菜品图 > 文字封面。
/// 服务器封面取到之前先显示后面的，取到后换上。
struct DishArtwork: View {
    let name: String
    var category: String = ""
    var style: String = ""
    var forceType = false
    var photoFile: String? = nil
    var pendingPhoto: UIImage? = nil
    var serverCover: String? = nil

    init(name: String, category: String = "", style: String = "", forceType: Bool = false, photoFile: String? = nil,
         pendingPhoto: UIImage? = nil, serverCover: String? = nil) {
        self.name = name; self.category = category; self.style = style
        self.forceType = forceType; self.photoFile = photoFile; self.pendingPhoto = pendingPhoto
        self.serverCover = forceType ? nil : serverCover
    }

    init(recipe: Recipe) {
        self.init(name: recipe.name, category: recipe.category, style: recipe.emoji, photoFile: recipe.photoFile, serverCover: recipe.serverCover)
    }

    private var remote: UIImage? { serverCover.flatMap { RemotePhotos.shared.image($0) } }

    var hasPhoto: Bool {
        pendingPhoto != nil || photoFile.flatMap(PhotoStore.load) != nil || remote != nil || (!forceType && DishPhotos.asset(for: name) != nil)
    }

    var body: some View {
        Group {
            if let local = pendingPhoto ?? photoFile.flatMap(PhotoStore.load) {
                Image(uiImage: local).resizable().scaledToFill()
            } else if let remote {
                Image(uiImage: remote).resizable().scaledToFill()
            } else if !forceType, let asset = DishPhotos.asset(for: name) {
                Image(asset).resizable().scaledToFill().overlay(Tone.ink.opacity(0.02))
            } else {
                TypeCover(name: name, category: category, tone: CoverTone.of(style: style, name: name))
            }
        }
        .task(id: serverCover) {
            if let serverCover { await RemotePhotos.shared.load(serverCover) }
        }
    }
}

/// 文字封面：色块 + 一个大圆 + 一条细线 + 菜的全名。
/// 左上角留空：卡片会在那里叠「现在就能做」之类的标签，分类写在菜名下面。
struct TypeCover: View {
    let name: String
    let category: String
    let tone: CoverTone

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let compact = w < 150
            ZStack(alignment: .topLeading) {
                tone.ground
                // 几何：右上一个大圆，下方一条细横线
                Circle()
                    .fill(tone.ink.opacity(0.10))
                    .frame(width: h * 1.05, height: h * 1.05)
                    .offset(x: w - h * 0.62, y: -h * 0.30)
                if !compact {
                    Circle()
                        .fill(tone.ink)
                        .frame(width: max(5, w * 0.035), height: max(5, w * 0.035))
                        .offset(x: w - h * 0.62 + h * 0.18, y: h * 0.58)
                }
                if compact {
                    // 缩略图：全名居中，放不下就缩小、最多三行
                    Text(name)
                        .font(.system(size: h * 0.30, weight: .heavy))
                        .foregroundStyle(tone.ink)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.3)
                        .padding(w * 0.08)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Spacer(minLength: 0)
                        Rectangle().fill(tone.ink.opacity(0.5)).frame(width: w * 0.1, height: 1.5)
                            .padding(.bottom, h * 0.04)
                        Text(name)
                            .font(.system(size: h * 0.22, weight: .heavy))
                            .foregroundStyle(tone.ink)
                            .lineLimit(2)
                            .minimumScaleFactor(0.4)
                            .padding(.leading, -h * 0.005)
                        if !category.isEmpty {
                            Text(LD(category))
                                .font(.system(size: max(10, w * 0.042), weight: .semibold))
                                .tracking(2)
                                .foregroundStyle(tone.ink.opacity(0.7))
                                .padding(.top, h * 0.03)
                        }
                    }
                    .padding(w * 0.07)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// 列表里的方形缩略图：同样 4:3，固定宽度
struct DishThumb: View {
    let recipe: Recipe
    var width: CGFloat = 76
    var body: some View {
        DishCover(recipe: recipe, cornerRadius: Radius.tile + 2, thumbnail: true)
            .frame(width: width, height: width * 3 / 4)
    }
}
