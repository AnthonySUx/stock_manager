import SwiftUI

/// 分类图标：全部是 SF Symbols 线性图标，同一套粗细。按名字映射，用户新建的分类用通用盒子。
enum Glyphs {
    static func symbol(forSub name: String?) -> String {
        switch name {
        case "蔬菜": return "carrot"
        case "水果": return "leaf"
        case "肉禽": return "fork.knife"
        case "水产": return "fish"
        case "蛋奶": return "waterbottle"
        case "豆制品": return "square.grid.2x2"
        case "主食": return "takeoutbag.and.cup.and.straw"
        case "调味": return "drop"
        case "零食饮料": return "cup.and.saucer"
        case "冷冻速食": return "snowflake"
        case "纸品": return "doc.plaintext"
        case "厨房耗材": return "bag"
        case "收纳": return "archivebox"
        case "常备药": return "pills"
        case "外用": return "bandage"
        case "保健品": return "capsule"
        case "洗涤": return "bubbles.and.sparkles"
        case "清洁工具": return "sparkles"
        case "洗护": return "drop.halffull"
        case "口腔": return "mouth"
        case "主粮": return "pawprint"
        case "宠物用品": return "pawprint"
        case "儿童食品": return "birthday.cake"
        case "纸尿裤/用品": return "figure.and.child.holdinghands"
        case "电池": return "battery.75percent"
        case "工具": return "wrench.and.screwdriver"
        default: return "shippingbox"
        }
    }

    static func symbol(forGroup name: String) -> String {
        switch name {
        case "食品": return "fork.knife"
        case "日用品": return "basket"
        case "药品": return "cross.case"
        case "家居清洁": return "bubbles.and.sparkles"
        case "个人护理": return "hands.and.sparkles"
        case "宠物": return "pawprint"
        case "母婴": return "figure.and.child.holdinghands"
        case "电子/工具": return "wrench.and.screwdriver"
        default: return "shippingbox"
        }
    }
}

extension Subcategory { var symbol: String { Glyphs.symbol(forSub: presetName ?? name) } }
extension CategoryGroup { var symbol: String { Glyphs.symbol(forGroup: presetName ?? name) } }

extension AppStore {
    func symbol(for item: InventoryItem) -> String { sub(item.subcategoryID)?.sub.symbol ?? Glyphs.symbol(forSub: nil) }
}

/// 成员可选颜色（代替原来的 emoji 头像）
enum MemberColors {
    static let all: [UInt32] = [0xD9825B, 0x6C8FB0, 0xC9A23E, 0x7FA36B, 0xA76A8C, 0x5E9C97, 0xB5655A, 0x8C7BB8]
}
