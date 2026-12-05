import Foundation

/// 匹配适合程度——给人看的是文字，不是分数
enum Fit: Int, Comparable, Decodable {
    case poor = 0, ok, good, exact
    static func < (a: Fit, b: Fit) -> Bool { a.rawValue < b.rawValue }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        switch try value.decode(String.self) {
        case "exact": self = .exact
        case "good": self = .good
        case "ok": self = .ok
        case "poor": self = .poor
        default: throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid ingredient fit")
        }
    }

    var label: String {
        switch self {
        case .exact: return L("完全匹配")
        case .good: return L("很适合")
        case .ok: return L("可替代")
        case .poor: return L("勉强")
        }
    }
}

struct Canon: Hashable {
    let base: String
    let form: String?

    var match: LexiconMatch { LexiconMatch(conceptID: base, formID: form) }
}

struct IngredientMatch: Hashable {
    let item: InventoryItem
    let fit: Fit
    let note: String
}

/// 最大宽容度：同义词、形态、可替代关系都在这里。
enum Matcher {

    static func normalize(_ raw: String) -> String { IngredientLexicon.normalize(raw) }

    struct Ingredients {
        var lexicon = IngredientLexicon.bundled
        var householdLocale: String? = AppLanguage.current.serverLocale

        func canonical(_ name: String, spec: String = "") -> Canon {
            canonical(name, spec: spec, recipePath: nil, locale: householdLocale)
        }

        func canonical(_ ingredient: RecipeIngredient) -> Canon {
            if let concept = ingredient.conceptID {
                return Canon(base: concept, form: ingredient.formID)
            }
            return canonical(ingredient.matchName, spec: "", recipePath: ingredient.recipePath,
                             locale: ingredient.sourceName == nil ? householdLocale : "zh-CN")
        }

        private func canonical(_ name: String, spec: String, recipePath: String?, locale: String?) -> Canon {
            let resolution = lexicon.resolution(name, recipePath: recipePath, householdLocale: locale)
            guard let match = resolution.match else {
                return Canon(base: "name:" + resolution.normalizedName, form: nil)
            }
            return Canon(base: match.conceptID,
                         form: match.formID ?? lexicon.specForm(for: match.conceptID, spec: spec))
        }

        func sameIngredient(_ a: String, _ b: String) -> Bool {
            canonical(a).base == canonical(b).base
        }

        func formFit(want: Canon, have: Canon, haveName: String) -> (Fit, String) {
            if let rule = lexicon.formFit(want: want.match, have: have.match) {
                return (rule.fit, rule.description(haveName: haveName))
            }
            if want.form == have.form { return (.exact, Fit.exact.label) }
            guard let wantedForm = want.form else {
                return (.good, L("菜谱没指定形态，\(haveName)可以直接用"))
            }
            guard have.form != nil else {
                let form = lexicon.formName(for: want.base, form: wantedForm, locale: AppLanguage.current.serverLocale) ?? wantedForm
                return (.good, L("按菜谱处理成\(form)即可"))
            }
            return (.ok, L("形态不同（\(haveName)），可替代"))
        }

        func substitute(want: Canon, have: Canon, haveName: String) -> (Fit, String)? {
            lexicon.substitute(want: want.match, have: have.match).map {
                ($0.fit, $0.description(haveName: haveName))
            }
        }

        func guessSubcategoryName(_ name: String) -> String? {
            func category(_ text: String) -> String? {
                Matcher.categoryKeywords.first(where: { text.contains($0.0) })?.1
            }
            if let direct = category(Matcher.normalize(name)) { return direct }
            let concept = canonical(name).base
            return lexicon.preferredName(for: concept, locale: "zh-CN").flatMap(category)
        }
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
        Ingredients().guessSubcategoryName(name)
    }
}
