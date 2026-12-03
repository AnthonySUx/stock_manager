import Foundation

/// 匹配适合程度——给人看的是文字，不是分数
enum Fit: Int, Comparable {
    case poor = 0, ok, good, exact
    static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .exact: return "完全匹配"
        case .good: return "很适合"
        case .ok: return "可替代"
        case .poor: return "勉强"
        }
    }
}

struct Canon: Hashable {
    let base: String
    let form: String?
}

struct IngredientMatch: Hashable {
    let item: InventoryItem
    let fit: Fit
    let note: String
}

/// 最大宽容度：同义词、形态、可替代关系都在这里。
enum Matcher {

    // MARK: Ingredient aliases → (base, form)

    private static let groups: [(String, [(String, String?)])] = [
        ("番茄", [("番茄", nil), ("西红柿", nil), ("洋柿子", nil)]),
        ("番茄酱", [("番茄酱", nil), ("番茄沙司", nil)]),
        ("鸡蛋", [("鸡蛋", nil), ("土鸡蛋", "土鸡蛋"), ("柴鸡蛋", "土鸡蛋"), ("草鸡蛋", "土鸡蛋"), ("鸡子儿", nil), ("可生食鸡蛋", nil)]),
        ("面条", [("面条", nil), ("挂面", "挂面"), ("鸡蛋面", "挂面"), ("手擀面", "鲜面"), ("拉面", "鲜面")]),
        ("猪肉", [("猪肉", nil), ("猪肉片", "片"), ("肉片", "片"), ("猪肉块", "块"), ("猪肉丝", "丝"), ("肉丝", "丝"),
                  ("猪肉末", "末"), ("肉末", "末"), ("肉馅", "末"), ("猪肉馅", "末"), ("绞肉", "末"),
                  ("五花肉", "五花"), ("猪五花", "五花"), ("里脊", "里脊"), ("猪里脊", "里脊"), ("里脊肉", "里脊"),
                  ("梅花肉", "梅花"), ("前腿肉", "梅花")]),
        ("牛肉", [("牛肉", nil), ("牛腩", "牛腩"), ("肥牛", "肥牛"), ("肥牛卷", "肥牛"), ("牛里脊", "里脊"), ("牛肉片", "片")]),
        ("鸡翅", [("鸡翅", nil), ("鸡翅中", "翅中"), ("鸡中翅", "翅中"), ("翅中", "翅中"), ("翅根", "翅根")]),
        ("鸡胸肉", [("鸡胸肉", nil), ("鸡胸", nil)]),
        ("鸡腿", [("鸡腿", nil), ("琵琶腿", nil), ("鸡腿肉", nil)]),
        ("土豆", [("土豆", nil), ("马铃薯", nil), ("洋芋", nil)]),
        ("葱", [("葱", nil), ("小葱", "小葱"), ("香葱", "小葱"), ("大葱", "大葱"), ("葱花", "小葱")]),
        ("蒜", [("蒜", nil), ("大蒜", nil), ("蒜头", nil), ("蒜瓣", nil), ("蒜蓉", nil)]),
        ("姜", [("姜", nil), ("生姜", nil), ("老姜", nil), ("姜片", nil)]),
        ("酱油", [("酱油", nil), ("生抽", "生抽"), ("味极鲜", "生抽")]),
        ("老抽", [("老抽", nil)]),
        ("青椒", [("青椒", nil), ("尖椒", "尖椒"), ("杭椒", "尖椒"), ("菜椒", nil)]),
        ("豆腐", [("豆腐", nil), ("嫩豆腐", "嫩"), ("老豆腐", "老"), ("北豆腐", "老"), ("南豆腐", "嫩"), ("内酯豆腐", "嫩")]),
        ("牛奶", [("牛奶", nil), ("纯牛奶", nil), ("鲜牛奶", nil), ("全脂牛奶", nil)]),
        ("酸奶", [("酸奶", nil), ("老酸奶", nil)]),
        ("大米", [("大米", nil), ("米", nil), ("东北大米", nil), ("米饭", "熟")]),
        ("虾", [("虾", nil), ("鲜虾", nil), ("虾仁", "虾仁"), ("基围虾", nil)]),
        ("糖", [("糖", nil), ("白糖", nil), ("白砂糖", nil), ("绵白糖", nil)]),
        ("冰糖", [("冰糖", nil)]),
        ("盐", [("盐", nil), ("食盐", nil)]),
        ("食用油", [("食用油", nil), ("花生油", nil), ("菜籽油", nil), ("玉米油", nil), ("油", nil)]),
        ("西兰花", [("西兰花", nil), ("西蓝花", nil), ("青花菜", nil)]),
        ("菠菜", [("菠菜", nil)]),
        ("茄子", [("茄子", nil), ("长茄子", nil), ("圆茄子", nil)]),
        ("吐司", [("吐司", nil), ("面包片", nil), ("切片面包", nil)]),
        ("燕麦", [("燕麦", nil), ("燕麦片", nil), ("即食燕麦", nil)]),
        ("可乐", [("可乐", nil), ("可口可乐", nil), ("百事可乐", nil)]),
        ("胡萝卜", [("胡萝卜", nil), ("红萝卜", nil)]),
        ("木耳", [("木耳", nil), ("黑木耳", nil)]),
        ("蒜苗", [("蒜苗", nil), ("青蒜", nil)]),
        ("豆瓣酱", [("豆瓣酱", nil), ("郫县豆瓣", nil)]),
        ("草鱼", [("草鱼", nil), ("鲩鱼", nil)]),
        ("酸菜", [("酸菜", nil), ("老坛酸菜", nil)]),
        ("苹果", [("苹果", nil), ("红富士", nil)]),
        ("蜂蜜", [("蜂蜜", nil)]),
    ]

    private static let aliasTable: [String: Canon] = {
        var t: [String: Canon] = [:]
        for (base, list) in groups { for (alias, form) in list { t[alias] = Canon(base: base, form: form) } }
        return t
    }()

    private static let sortedAliases: [String] = aliasTable.keys.filter { $0.count >= 2 }.sorted { $0.count > $1.count }

    private static let noisePrefixes = ["新鲜", "有机", "冷冻", "冰鲜", "进口", "散装", "精品", "带皮"]

    static func normalize(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: " ", with: "")
        for (open, close) in [("（", "）"), ("(", ")"), ("【", "】")] {
            while let r1 = s.range(of: open), let r2 = s.range(of: close, range: r1.upperBound..<s.endIndex) {
                s.removeSubrange(r1.lowerBound..<r2.upperBound)
            }
        }
        for p in noisePrefixes where s.hasPrefix(p) && s.count > p.count + 1 { s.removeFirst(p.count) }
        return s
    }

    private struct CanonicalKey: Hashable {
        let raw: String
        let spec: String
    }

    // Matcher is also called from networking and import code. All dictionary access
    // is locked. A concurrent miss may compute the same pure result twice.
    private final class CanonicalCache: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [CanonicalKey: Canon] = [:]

        func value(for key: CanonicalKey) -> Canon {
            lock.lock()
            let cached = values[key]
            lock.unlock()
            if let cached { return cached }

            let value = Matcher.uncachedCanonical(key.raw, spec: key.spec)
            lock.lock()
            if values.count >= 8192 { values.removeAll(keepingCapacity: true) }
            values[key] = value
            lock.unlock()
            return value
        }
    }

    private static let canonicalCache = CanonicalCache()

    static func canonical(_ raw: String, spec: String = "") -> Canon {
        canonicalCache.value(for: CanonicalKey(raw: raw, spec: spec))
    }

    static func uncachedCanonical(_ raw: String, spec: String = "") -> Canon {
        let s = normalize(raw)
        var canon: Canon
        if let c = aliasTable[s] { canon = c }
        else if let hit = sortedAliases.first(where: { s.contains($0) }), let c = aliasTable[hit] { canon = c }
        else { canon = Canon(base: s, form: nil) }
        // 规格里写了形态（如“猪肉 · 切片”）也认
        if canon.form == nil, canon.base == "猪肉" {
            for (k, f) in [("片", "片"), ("丝", "丝"), ("块", "块"), ("末", "末"), ("馅", "末")] where spec.contains(k) {
                return Canon(base: canon.base, form: f)
            }
        }
        return canon
    }

    static func sameIngredient(_ a: String, _ b: String) -> Bool {
        canonical(a).base == canonical(b).base
    }

    // MARK: Form suitability

    private static let porkTable: [String: [String: (Fit, String)]] = [
        "片": ["里脊": (.good, "里脊切片最嫩"), "块": (.good, "自己切片即可"), "梅花": (.good, "切片即可"),
               "丝": (.good, "形态接近"), "五花": (.ok, "偏肥，炒出来更香"), "末": (.poor, "肉末做不出片的口感")],
        "丝": ["里脊": (.good, "里脊切丝最合适"), "片": (.good, "切成丝即可"), "块": (.good, "切丝即可"),
               "梅花": (.good, "切丝即可"), "五花": (.ok, "偏肥一些"), "末": (.poor, "肉末做不出丝")],
        "块": ["五花": (.good, "五花肉做红烧最香"), "梅花": (.good, "肥瘦相间"), "里脊": (.ok, "偏瘦，口感较柴"),
               "片": (.ok, "块头偏小"), "丝": (.poor, "太碎了"), "末": (.poor, "形态差太多")],
        "末": ["五花": (.good, "剁碎即可，肥瘦正好"), "梅花": (.good, "剁碎即可"), "块": (.ok, "需要自己剁碎"),
               "里脊": (.ok, "太瘦，可多放点油"), "片": (.ok, "剁碎即可"), "丝": (.ok, "剁碎即可")],
        "五花": ["梅花": (.ok, "肥度稍低"), "块": (.ok, "看部位，偏瘦也能做"), "片": (.ok, "偏薄，口感不同"),
                 "里脊": (.poor, "太瘦，煸不出油"), "末": (.poor, "形态差太多")],
        "里脊": ["梅花": (.good, "嫩度接近"), "块": (.ok, "挑瘦的部分"), "片": (.good, "本来就是瘦肉片"),
                 "五花": (.poor, "太肥"), "末": (.poor, "形态差太多")],
    ]

    static func formFit(base: String, want: String?, have: String?, haveName: String) -> (Fit, String) {
        if want == have { return (.exact, "完全匹配") }
        guard let want else { return (.good, "菜谱没指定形态，\(haveName)可以直接用") }
        guard let have else { return (.good, "按菜谱处理成\(want)即可") }
        if base == "猪肉", let hit = porkTable[want]?[have] { return hit }
        if base == "鸡蛋" { return (.good, "鸡蛋都能互通") }
        if base == "葱" { return (.good, "\(haveName)也行，风味略不同") }
        if base == "酱油" { return (.good, "可以互通") }
        return (.ok, "形态不同（\(haveName)），可替代")
    }

    // MARK: Cross-ingredient substitutes

    private static let substitutes: [String: [(String, Fit, String)]] = [
        "番茄": [("圣女果", .ok, "可替代，偏甜")],
        "鸡胸肉": [("鸡腿", .ok, "可替代，更嫩更油")],
        "鸡腿": [("鸡胸肉", .ok, "可替代，偏柴")],
        "糖": [("冰糖", .good, "可替代，甜度相近")],
        "冰糖": [("糖", .good, "白糖可替代")],
        "酱油": [("老抽", .ok, "颜色更深，少放一点")],
        "牛奶": [("燕麦奶", .ok, "可替代，味道略不同")],
        "葱": [("洋葱", .poor, "风味差别较大")],
        "青椒": [("彩椒", .ok, "可替代，偏甜")],
        "面条": [("意面", .ok, "可替代，口感更筋道")],
    ]

    private static let targetsBySubstitute: [String: Set<String>] = {
        var targets: [String: Set<String>] = [:]
        for (want, candidates) in substitutes {
            for (have, _, _) in candidates { targets[have, default: []].insert(want) }
        }
        return targets
    }()

    static func substitutionTargets(for base: String) -> Set<String> {
        targetsBySubstitute[base] ?? []
    }

    static func substitute(want: String, have: String) -> (Fit, String)? {
        substitutes[want]?.first(where: { $0.0 == have }).map { ($0.1, $0.2) }
    }

    // MARK: Units — 只做别名对应，不做换算

    private static let unitGroups: [[String]] = [
        ["个", "枚", "只", "颗", "個", "pc", "pcs"], ["g", "克"], ["kg", "公斤", "千克"], ["ml", "毫升"], ["l", "升"],
        ["斤"], ["两"], ["根", "条", "本"], ["瓣"], ["片"], ["盒"], ["包", "袋"], ["瓶"], ["把"], ["罐", "听"],
        ["块"], ["头"], ["勺", "汤匙"], ["小勺", "茶匙"], ["杯"], ["提"], ["卷"], ["支"], ["节"], ["份"],
    ]
    static let vagueUnits: Set<String> = ["适量", "少许", "少量", "一点"]

    static func unitKey(_ u: String) -> String {
        let t = u.trimmingCharacters(in: .whitespaces).lowercased()
        return unitGroups.first(where: { $0.contains(t) })?.first ?? t
    }
    static func sameUnit(_ a: String, _ b: String) -> Bool { unitKey(a) == unitKey(b) }
    static func isVague(_ u: String) -> Bool { u.isEmpty || vagueUnits.contains(u) }

    static let commonUnits = ["个", "枚", "g", "kg", "ml", "L", "斤", "盒", "袋", "包", "瓶", "把", "根", "罐", "提", "卷", "支", "片", "份", "头", "块"]

    // MARK: Cookware

    private static let toolGroups: [[String]] = [
        ["炒锅", "铁锅", "炒菜锅"], ["平底锅", "煎锅", "不粘锅"], ["汤锅", "煮锅", "奶锅"], ["蒸锅", "蒸笼", "蒸架"],
        ["电饭煲", "电饭锅"], ["烤箱"], ["空气炸锅"], ["微波炉"], ["高压锅", "压力锅", "电压力锅"],
        ["砂锅", "炖锅", "陶锅"], ["料理机", "破壁机", "搅拌机"], ["打蛋器"], ["菜刀砧板", "菜刀", "砧板"],
    ]
    static let commonCookware = ["炒锅", "平底锅", "汤锅", "蒸锅", "电饭煲", "烤箱", "空气炸锅", "微波炉", "高压锅", "砂锅", "料理机", "打蛋器", "菜刀砧板", "烤盘", "厨房秤"]

    static func toolKey(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespaces)
        return toolGroups.first(where: { $0.contains(t) })?.first ?? t
    }
    static func sameTool(_ a: String, _ b: String) -> Bool { toolKey(a) == toolKey(b) }

    // MARK: Category guessing

    private static let categoryKeywords: [(String, String)] = {
        let raw: [(String, [String])] = [
            ("蔬菜", ["菠菜", "西兰花", "西蓝花", "生菜", "白菜", "芹菜", "韭菜", "番茄", "西红柿", "土豆", "茄子", "黄瓜", "萝卜", "青椒", "尖椒", "蘑菇", "香菇", "豆芽", "葱", "姜", "蒜", "菜", "瓜", "笋", "菇", "椒"]),
            ("水果", ["苹果", "香蕉", "橙", "梨", "葡萄", "草莓", "蓝莓", "桃", "柠檬", "芒果", "西瓜", "果"]),
            ("肉禽", ["五花", "里脊", "排骨", "鸡翅", "鸡腿", "鸡胸", "牛肉", "羊肉", "猪肉", "肉", "鸡", "鸭"]),
            ("水产", ["三文鱼", "鱼", "虾", "蟹", "贝", "海带", "紫菜"]),
            ("蛋奶", ["鸡蛋", "酸奶", "牛奶", "芝士", "黄油", "奶酪", "蛋", "奶"]),
            ("豆制品", ["豆腐", "豆干", "腐竹", "豆皮"]),
            ("主食", ["大米", "面条", "挂面", "吐司", "面包", "馒头", "燕麦", "饺子", "米", "面"]),
            ("调味", ["生抽", "老抽", "料酒", "蚝油", "豆瓣酱", "番茄酱", "胡椒", "花椒", "醋", "盐", "糖", "酱", "油"]),
            ("零食饮料", ["可乐", "饮用水", "矿泉水", "果汁", "咖啡", "茶", "饼干", "薯片", "巧克力", "坚果"]),
            ("纸品", ["抽纸", "卷纸", "纸巾", "湿巾", "厨房纸"]),
            ("厨房耗材", ["保鲜膜", "保鲜袋", "锡纸", "垃圾袋"]),
            ("洗涤", ["洗洁精", "洗衣液", "洗衣凝珠", "柔顺剂", "消毒液", "清洁剂"]),
            ("洗护", ["洗发水", "沐浴露", "护发素", "洗面奶", "面霜", "身体乳"]),
            ("口腔", ["牙膏", "牙刷", "牙线", "漱口水"]),
            ("常备药", ["布洛芬", "感冒", "退烧", "胶囊", "药"]),
            ("外用", ["创可贴", "碘伏", "棉签", "纱布"]),
            ("保健品", ["维生素", "钙片", "鱼油", "益生菌"]),
            ("主粮", ["猫粮", "狗粮", "罐头"]),
            ("宠物用品", ["猫砂", "尿垫"]),
            ("纸尿裤/用品", ["纸尿裤", "尿不湿"]),
            ("电池", ["电池"]),
            ("工具", ["灯泡", "螺丝", "胶带", "充电线"]),
        ]
        var pairs: [(String, String)] = []
        for (sub, keys) in raw { for k in keys { pairs.append((k, sub)) } }
        return pairs.sorted { $0.0.count > $1.0.count }
    }()

    static func guessSubcategoryName(_ name: String) -> String? {
        let s = normalize(name)
        guard !s.isEmpty else { return nil }
        return categoryKeywords.first(where: { s.contains($0.0) })?.1
    }

}
