import Foundation

extension MockData {
    /// These are stored values. They are selected when a household is created
    /// and do not follow later changes to the language of the interface.
    struct Content {
        let language: AppLanguage

        init(_ language: AppLanguage) {
            self.language = language.resolved
        }

        func name(_ key: String) -> String {
            guard language != .chinese, let pair = Self.names[key] else { return key }
            return language == .japanese ? pair.ja : pair.en
        }

        var familyName: String { name("林家小厨") }
        var petName: String { name("年糕") }

        func monogram(_ givenName: String, englishName: String) -> String? {
            switch language {
            case .japanese: return givenName.first.map(String.init)
            case .english: return englishName.first.map(String.init)
            default: return nil
            }
        }

        func homeName(for owner: String) -> String {
            switch language {
            case .japanese: return "\(owner)の家"
            case .english: return "\(owner)’s household"
            default: return "\(owner)的家"
            }
        }

        static let locationKeys = ["冰箱冷藏", "冰箱冷冻", "厨房吊柜", "调料架", "储物间", "卫生间", "药箱", "玄关柜"]
        static let shoppingCategoryKeys = ["蔬菜水果", "肉蛋水产", "粮油调味", "日用品"]

        var locations: [String] { Self.locationKeys.map(name) }
        var shoppingCategories: [ShoppingCategory] {
            Self.shoppingCategoryKeys.map { ShoppingCategory(name: name($0)) }
        }

        var timezoneCity: String {
            switch language {
            case .japanese: return "东京"
            case .english: return "纽约"
            default: return "上海"
            }
        }

        func subcategory(_ key: String, for item: String) -> String {
            language == .japanese && item == "老酸奶" ? "豆制品" : key
        }

        func unit(_ key: String, for item: String = "") -> String {
            switch language {
            case .japanese:
                // Counters describe the package actually stocked in this household.
                return Self.japaneseUnits[item] ?? Self.units[key]?.ja ?? key
            case .english:
                return Self.englishUnits[item] ?? Self.units[key]?.en ?? key
            default:
                return key
            }
        }

        func stockAmount(_ amount: Double, unit: String, item: String) -> Double {
            if language == .japanese { return amount * (Self.japanesePackageAmounts[item] ?? 1) }
            guard language == .english else { return amount }
            if let packageAmount = Self.englishPackageAmounts[item] { return amount * packageAmount }
            switch unit {
            case "g": return amount / 28.349523125
            case "kg": return amount / 0.45359237
            default: return amount
            }
        }

        var recipeText: [String: SampleRecipe] {
            switch language {
            case .japanese: return Self.japaneseRecipes
            case .english: return Self.englishRecipes
            default: return [:]
            }
        }

        private static let units: [String: (ja: String, en: String)] = [
            "个": ("個", "pcs"), "枚": ("個", "pcs"), "颗": ("個", "pcs"), "只": ("枚", "pcs"),
            "g": ("g", "oz"), "kg": ("kg", "lb"), "把": ("束", "bunch"), "盒": ("パック", "box"),
            "根": ("本", "pcs"), "杯": ("カップ", "cup"), "袋": ("袋", "bag"), "头": ("玉", "bulb"),
            "块": ("かけ", "piece"), "片": ("枚", "slice"), "瓶": ("本", "bottle"), "罐": ("缶", "can"),
            "提": ("パック", "pack"), "卷": ("ロール", "roll"), "支": ("本", "tube"),
            "节": ("本", "pcs"), "条": ("切れ", "fillet"),
        ]
        private static let japaneseUnits = ["纯牛奶": "ml", "西兰花": "株", "燕麦片": "g", "生抽": "ml", "豆瓣酱": "g", "老酸奶": "パック"]
        private static let englishUnits = [
            "纯牛奶": "fl oz", "嫩豆腐": "pack", "挂面": "box", "老酸奶": "cup", "西兰花": "head",
            "儿童退烧贴": "pcs", "燕麦片": "oz", "生抽": "fl oz", "豆瓣酱": "oz",
        ]
        private static let japanesePackageAmounts: [String: Double] = ["纯牛奶": 1_000, "燕麦片": 400, "生抽": 500, "豆瓣酱": 400]
        private static let englishPackageAmounts: [String: Double] = ["纯牛奶": 64, "燕麦片": 18, "生抽": 16, "豆瓣酱": 16]

        private static let names: [String: (ja: String, en: String)] = [
            "林家小厨": ("佐藤家", "The Parkers"),
            "林晓": ("佐藤 美咲", "Emily Parker"), "周屿": ("佐藤 健太", "Daniel Parker"),
            "林妈妈": ("佐藤 和子", "Linda Parker"), "小满": ("佐藤 はる", "Ellie Parker"),
            "年糕": ("もち", "Maple"),

            "食品": ("食品", "Food"), "蔬菜": ("野菜", "Vegetables"), "水果": ("果物", "Fruit"),
            "肉禽": ("肉", "Meat & poultry"), "水产": ("魚介", "Seafood"), "蛋奶": ("卵・乳製品", "Eggs & dairy"),
            "豆制品": ("大豆製品", "Soy products"), "主食": ("米・パン・麺", "Grains & bread"),
            "调味": ("調味料", "Seasonings"), "零食饮料": ("おやつ・飲み物", "Snacks & drinks"),
            "冷冻速食": ("冷凍食品", "Frozen meals"), "日用品": ("日用品", "Household"),
            "纸品": ("紙製品", "Paper goods"), "厨房耗材": ("台所の消耗品", "Kitchen supplies"),
            "收纳": ("収納用品", "Storage supplies"), "药品": ("医薬品", "Medicine"),
            "常备药": ("常備薬", "Medicines"), "外用": ("外用ケア", "First aid"),
            "保健品": ("サプリメント", "Supplements"), "家居清洁": ("掃除・洗濯", "Cleaning & laundry"),
            "洗涤": ("洗剤", "Detergents"), "清洁工具": ("掃除道具", "Cleaning tools"),
            "个人护理": ("身だしなみ", "Personal care"), "洗护": ("ヘア・ボディケア", "Hair & body"),
            "口腔": ("オーラルケア", "Dental care"), "宠物": ("ペット", "Pets"),
            "主粮": ("ペットフード", "Pet food"), "宠物用品": ("ペット用品", "Pet supplies"),
            "母婴": ("ベビー・子ども", "Baby & kids"), "儿童食品": ("子ども向け食品", "Kids’ food"),
            "纸尿裤/用品": ("おむつ・用品", "Diapers & supplies"), "电子/工具": ("電気・工具", "Electronics & tools"),
            "电池": ("電池", "Batteries"), "工具": ("工具", "Tools"), "其他": ("その他", "Other"),
            "蔬菜水果": ("野菜・果物", "Produce"), "肉蛋水产": ("肉・卵・魚介", "Meat, eggs & seafood"),
            "粮油调味": ("米・油・調味料", "Pantry staples"),

            "冰箱冷藏": ("冷蔵庫", "Fridge"), "冰箱冷冻": ("冷凍庫", "Freezer"),
            "厨房吊柜": ("キッチンの戸棚", "Kitchen cabinet"), "调料架": ("調味料ラック", "Spice rack"),
            "储物间": ("パントリー", "Pantry"), "卫生间": ("洗面所", "Bathroom"),
            "药箱": ("救急箱", "Medicine cabinet"), "玄关柜": ("玄関収納", "Hall closet"),

            "菠菜": ("ほうれん草", "spinach"), "西红柿": ("トマト", "tomatoes"), "土鸡蛋": ("卵", "eggs"),
            "里脊": ("豚こま", "pork loin"), "西兰花": ("ブロッコリー", "broccoli"),
            "青椒": ("ピーマン", "bell peppers"), "小葱": ("小ねぎ", "green onions"),
            "嫩豆腐": ("絹ごし豆腐", "tofu"), "纯牛奶": ("牛乳", "milk"), "老酸奶": ("納豆", "yogurt"),
            "茄子": ("なす", "eggplants"), "苹果": ("りんご", "apples"),
            "五花肉": ("牛こま", "chicken breasts"), "猪肉末": ("豚ひき肉", "ground beef"),
            "鸡翅中": ("鶏もも肉", "chicken thighs"), "虾仁": ("むきえび", "shrimp"),
            "三鲜水饺": ("冷凍うどん", "frozen dumplings"), "土豆": ("じゃがいも", "potatoes"),
            "大蒜": ("にんにく", "garlic"), "生姜": ("しょうが", "ginger"),
            "东北大米": ("米", "rice"), "挂面": ("そうめん", "spaghetti"),
            "吐司": ("食パン", "bread"), "燕麦片": ("オートミール", "rolled oats"),
            "生抽": ("めんつゆ", "soy sauce"), "豆瓣酱": ("味噌", "peanut butter"),
            "可乐": ("麦茶", "sparkling water"), "饮用水": ("ミネラルウォーター", "bottled water"),
            "抽纸": ("ティッシュ", "tissues"), "厨房纸": ("キッチンペーパー", "paper towels"),
            "保鲜袋": ("保存袋", "food-storage bags"), "洗洁精": ("食器用洗剤", "dish soap"),
            "洗衣凝珠": ("洗濯用ジェルボール", "laundry pods"), "布洛芬": ("頭痛薬", "ibuprofen"),
            "儿童退烧贴": ("子ども用冷却シート", "kids’ bandages"), "维生素C": ("ビタミンC", "vitamin C"),
            "洗发水": ("シャンプー", "shampoo"), "儿童牙膏": ("子ども用歯みがき", "kids’ toothpaste"),
            "猫粮": ("キャットフード", "cat food"), "猫砂": ("猫砂", "cat litter"),
            "儿童酸奶溶豆": ("子ども用おやつ", "yogurt melts"), "5号电池": ("単3電池", "AA batteries"),

            "香菜": ("大葉", "cilantro"), "牙线": ("デンタルフロス", "dental floss"),
            "生日蜡烛": ("誕生日用ろうそく", "birthday candles"), "料酒": ("料理酒", "olive oil"),
            "炒锅": ("中華鍋", "wok"), "平底锅": ("フライパン", "skillet"),
            "汤锅": ("鍋", "saucepan"), "蒸锅": ("蒸し器", "steamer"),
            "电饭煲": ("炊飯器", "rice cooker"), "微波炉": ("電子レンジ", "microwave"),
            "砂锅": ("土鍋", "Dutch oven"), "菜刀砧板": ("包丁とまな板", "knife & cutting board"),
            "烤箱": ("オーブン", "oven"), "空气炸锅": ("ノンフライヤー", "air fryer"),

            "菜市场买的，叶子嫩": ("八百屋で買った。葉がやわらかい。", "Tender leaves from the farmers market."),
            "农家散养": ("平飼い", "Free-range"), "小满每天早上吃两个": ("はるは朝に卵を2個食べる。", "Ellie has two eggs at breakfast."),
            "猪里脊": ("薄切り", "Boneless"), "1L/盒": ("1 Lパック", "Half-gallon carton"),
            "带皮": ("薄切り", "Boneless, skinless"), "开袋后3天内吃完": ("開封後3日以内に食べ切る。", "Use within 3 days of opening."),
            "1.5L": ("1.5 L", "32 fl oz"), "家里净水器坏了，这周先喝瓶装": ("浄水器の交換まで、今週はボトルの水にする。", "Use bottled water until the filter is replaced."),
            "过期了记得扔": ("期限切れ。処分する。", "Expired. Set aside to discard."),
            "林妈妈从老家带的": ("和子が実家から持ってきた。", "Linda brought it when she moved."),
            "让老板帮忙片好": ("帰りにスーパーで買う。", "Pick up on the way home."),
            "周日给奶奶过生日": ("日曜はおばあちゃんの誕生日。", "Grandma’s birthday is Sunday."),
            "最近吃过": ("最近食べた", "Had it recently"),
            "家常": ("定番", "Weeknight"), "下饭": ("ごはんに合う", "Comfort food"),
        ]
    }

    struct SampleRecipe {
        let name: String
        let category: String
        let minutes: Int
        let ingredients: [(item: String, amount: Double)]
        let tools: [String]
        let steps: [String]

        init(_ name: String, _ category: String, _ ingredients: [(String, Double)],
             _ tools: [String], minutes: Int, _ steps: String...) {
            self.name = name
            self.category = category
            self.minutes = minutes
            self.ingredients = ingredients
            self.tools = tools
            self.steps = steps
        }
    }
}
