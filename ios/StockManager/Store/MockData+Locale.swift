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

        /// Reverse lookup for the demo engines, using the same names as the seeded stock.
        func stockKey(for name: String) -> String? {
            Self.englishStock.keys.first { self.name($0).caseInsensitiveCompare(name) == .orderedSame }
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

        func unit(_ key: String) -> String {
            switch language {
            case .japanese: return Self.shoppingUnits[key]?.ja ?? key
            case .english: return Self.shoppingUnits[key]?.en ?? key
            default: return key
            }
        }

        func stock(_ item: String) -> Stock? {
            switch language {
            case .japanese: return Self.japaneseStock[item]
            case .english:
                guard let stock = Self.englishStock[item] else {
                    preconditionFailure("Missing English demo stock specification for \(item)")
                }
                return stock
            default: return nil
            }
        }

        var recipeText: [String: SampleRecipe] {
            switch language {
            case .japanese: return Self.japaneseRecipes
            case .english: return Self.englishRecipes
            default: return [:]
            }
        }

        /// Counts and package sizes are authored for each market. The shared
        /// script supplies the dates and thresholds, including for local overrides.
        struct Stock {
            let quantity: Double
            let unit: String
            let dailyUsage: Double?
            let restock: Double?
            let spec: String?

            init(_ quantity: Double, _ unit: String, dailyUsage: Double? = nil,
                 restock: Double? = nil, spec: String? = nil) {
                self.quantity = quantity
                self.unit = unit
                self.dailyUsage = dailyUsage
                self.restock = restock
                self.spec = spec
            }
        }

        private static let shoppingUnits: [String: (ja: String, en: String)] = [
            "个": ("個", "pcs"), "枚": ("個", "pcs"), "颗": ("個", "pcs"), "只": ("枚", "pcs"),
            "把": ("束", "bunch"), "盒": ("パック", "box"), "根": ("本", "pcs"),
            "杯": ("カップ", "cup"), "袋": ("袋", "bag"), "头": ("玉", "bulb"),
            "块": ("かけ", "piece"), "片": ("枚", "slice"), "瓶": ("本", "bottle"),
            "罐": ("缶", "can"), "提": ("パック", "pack"), "卷": ("ロール", "roll"),
            "支": ("本", "tube"), "节": ("本", "pcs"),
        ]

        private static let japaneseStock: [String: Stock] = [
            "西兰花": .init(1, "株"),
            "纯牛奶": .init(2_000, "ml", dailyUsage: 500, restock: 3_000),
            "老酸奶": .init(4, "パック"),
            "东北大米": .init(4, "kg", dailyUsage: 0.35, restock: 5),
            "燕麦片": .init(400, "g"),
            "生抽": .init(500, "ml"),
            "豆瓣酱": .init(400, "g"),
            "洗洁精": .init(60, "ml", dailyUsage: 10, restock: 600),
            "猫粮": .init(1_200, "g", dailyUsage: 80, restock: 4_000),
        ]

        private static let englishStock: [String: Stock] = [
            // Fridge
            "菠菜": .init(10, "oz"), "西红柿": .init(4, "pcs"),
            "土鸡蛋": .init(4, "pcs", restock: 12), "里脊": .init(12, "oz"),
            "西兰花": .init(1, "head"), "青椒": .init(3, "pcs"),
            "小葱": .init(1, "bunch"), "嫩豆腐": .init(1, "pack"),
            "纯牛奶": .init(64, "fl oz", dailyUsage: 16, restock: 64),
            "老酸奶": .init(4, "cup"), "茄子": .init(2, "pcs"), "苹果": .init(6, "pcs"),

            // Freezer
            "五花肉": .init(1, "lb"), "猪肉末": .init(1, "lb"), "鸡翅中": .init(8, "pcs"),
            "虾仁": .init(8, "oz"), "三鲜水饺": .init(1, "bag"),

            // Pantry and cabinets
            "土豆": .init(5, "pcs"), "大蒜": .init(2, "bulb"), "生姜": .init(1, "piece"),
            "东北大米": .init(5, "lb", dailyUsage: 0.5, restock: 5),
            "挂面": .init(2, "box"), "吐司": .init(6, "slice"), "燕麦片": .init(18, "oz"),
            "生抽": .init(15, "fl oz", spec: "One bottle"), "豆瓣酱": .init(16, "oz"),
            "可乐": .init(6, "can"), "饮用水": .init(8, "bottle"),

            // Household supplies
            "抽纸": .init(2, "box"), "厨房纸": .init(3, "roll"), "保鲜袋": .init(1, "box"),
            "洗洁精": .init(6, "fl oz", dailyUsage: 1, restock: 32), "洗衣凝珠": .init(18, "pcs", restock: 42),
            "布洛芬": .init(1, "bottle"), "儿童退烧贴": .init(2, "pcs"), "维生素C": .init(1, "bottle"),
            "洗发水": .init(1, "bottle"), "儿童牙膏": .init(1, "tube"),
            "猫粮": .init(3, "lb", dailyUsage: 0.2, restock: 8), "猫砂": .init(1, "bag"),
            "儿童酸奶溶豆": .init(2, "bag"), "5号电池": .init(4, "pcs"),
        ]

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

            "菠菜": ("ほうれん草", "Spinach"), "西红柿": ("トマト", "Tomatoes"), "土鸡蛋": ("卵", "Eggs"),
            "里脊": ("豚こま", "Pork loin"), "西兰花": ("ブロッコリー", "Broccoli"),
            "青椒": ("ピーマン", "Bell peppers"), "小葱": ("小ねぎ", "Green onions"),
            "嫩豆腐": ("絹ごし豆腐", "Tofu"), "纯牛奶": ("牛乳", "Milk"), "老酸奶": ("納豆", "Greek yogurt"),
            "茄子": ("なす", "Eggplants"), "苹果": ("りんご", "Apples"),
            "五花肉": ("牛こま", "Chicken breasts"), "猪肉末": ("豚ひき肉", "Ground beef"),
            "鸡翅中": ("鶏もも肉", "Chicken thighs"), "虾仁": ("むきえび", "Shrimp"),
            "三鲜水饺": ("冷凍うどん", "Frozen dumplings"), "土豆": ("じゃがいも", "Potatoes"),
            "大蒜": ("にんにく", "Garlic"), "生姜": ("しょうが", "Ginger"),
            "东北大米": ("米", "Rice"), "挂面": ("そうめん", "Spaghetti"),
            "吐司": ("食パン", "Bread"), "燕麦片": ("オートミール", "Rolled oats"),
            "生抽": ("めんつゆ", "Soy sauce"), "豆瓣酱": ("味噌", "Peanut butter"),
            "可乐": ("麦茶", "Sparkling water"), "饮用水": ("ミネラルウォーター", "Bottled water"),
            "抽纸": ("ティッシュ", "Tissues"), "厨房纸": ("キッチンペーパー", "Paper towels"),
            "保鲜袋": ("保存袋", "Food-storage bags"), "洗洁精": ("食器用洗剤", "Dish soap"),
            "洗衣凝珠": ("洗濯用ジェルボール", "Laundry pods"), "布洛芬": ("頭痛薬", "Ibuprofen"),
            "儿童退烧贴": ("子ども用冷却シート", "Kids’ bandages"), "维生素C": ("ビタミンC", "Vitamin C"),
            "洗发水": ("シャンプー", "Shampoo"), "儿童牙膏": ("子ども用歯みがき", "Kids’ toothpaste"),
            "猫粮": ("キャットフード", "Cat food"), "猫砂": ("猫砂", "Cat litter"),
            "儿童酸奶溶豆": ("子ども用おやつ", "Yogurt melts"), "5号电池": ("単3電池", "AA batteries"),

            "香菜": ("大葉", "Cilantro"), "牙线": ("デンタルフロス", "Dental floss"),
            "生日蜡烛": ("誕生日用ろうそく", "Birthday candles"), "料酒": ("料理酒", "Olive oil"),
            "炒锅": ("中華鍋", "wok"), "平底锅": ("フライパン", "skillet"),
            "汤锅": ("鍋", "saucepan"), "蒸锅": ("蒸し器", "steamer"),
            "电饭煲": ("炊飯器", "rice cooker"), "微波炉": ("電子レンジ", "microwave"),
            "砂锅": ("土鍋", "Dutch oven"), "菜刀砧板": ("包丁とまな板", "knife & cutting board"),
            "烤箱": ("オーブン", "oven"), "空气炸锅": ("ノンフライヤー", "air fryer"),

            "菜市场买的，叶子嫩": ("八百屋で買った。葉がやわらかい。", "Tender leaves from the farmers market."),
            "农家散养": ("平飼い", "Free-range"), "小满每天早上吃两个": ("はるは朝に卵を2個食べる。", "Ellie has two eggs at breakfast."),
            "猪里脊": ("薄切り", "Boneless"), "1L/盒": ("1 Lパック", "Half-gallon carton"),
            "带皮": ("薄切り", "Boneless, skinless"), "开袋后3天内吃完": ("開封後3日以内に食べ切る。", "Use within 3 days of opening."),
            "1.5L": ("2 Lボトル", "12 fl oz bottle"), "家里净水器坏了，这周先喝瓶装": ("浄水器の交換まで、今週はボトルの水にする。", "Use bottled water until the filter is replaced."),
            "过期了记得扔": ("期限切れ。処分する。", "Expired. Set aside to discard."),
            "林妈妈从老家带的": ("和子が実家から持ってきた。", "Linda brought it when she moved."),
            "让老板帮忙片好": ("帰りにスーパーで買う。", "Pick up on the way home."),
            "周日给奶奶过生日": ("日曜はおばあちゃんの誕生日。", "Grandma’s birthday is Sunday."),
            "最近吃过": ("最近食べた", "Had it recently"),
            "想出去吃": ("外で食べたい", "Eat out"),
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
