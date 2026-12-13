import Foundation

/// Three local households share the same scenarios and dates relative to today.
enum MockData {

    static let demoEmail = "demo@example.com"
    static let legacyDemoEmail = "lin@example.com"
    static let demoPassword = "123456"
    static let demoInviteCode = "LIN-2026"

    struct Bundle {
        var members: [Member]
        var family: Family
        var categories: [CategoryGroup]
        var items: [InventoryItem]
        var recipes: [Recipe]
        var cookware: [Cookware]
        var shopping: [ShoppingItem]
        var meals: [PlannedMeal]
        var activities: [Activity]
        var cookHistory: [UUID: Date]
        var shoppingCategories: [ShoppingCategory]
        var locations: [String]
    }

    static func accounts() -> [String: String] { [demoEmail: demoPassword, legacyDemoEmail: demoPassword] }

    static func isDemoEmail(_ email: String?) -> Bool {
        email == demoEmail || email == legacyDemoEmail
    }

    static func newInviteCode() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
        let a = String((0..<3).map { _ in letters.randomElement()! })
        return "\(a)-\(Int.random(in: 1000...9999))"
    }

    // MARK: Categories

    static func categories(for language: AppLanguage = .current) -> [CategoryGroup] {
        let content = Content(language)
        func s(_ name: String, _ emoji: String, _ entersRecipes: Bool) -> Subcategory {
            let displayName = content.name(name)
            return Subcategory(name: displayName, emoji: emoji, entersRecipes: entersRecipes,
                               presetName: displayName == name ? nil : name)
        }
        func group(_ name: String, emoji: String, subs: [Subcategory]) -> CategoryGroup {
            let displayName = content.name(name)
            return CategoryGroup(name: displayName, emoji: emoji, subs: subs, presetName: displayName == name ? nil : name)
        }
        return [
            group("食品", emoji: "🍚", subs: [
                s("蔬菜", "🥬", true), s("水果", "🍎", true), s("肉禽", "🍗", true), s("水产", "🐟", true),
                s("蛋奶", "🥚", true), s("豆制品", "🫘", true), s("主食", "🍞", true), s("调味", "🧂", true),
                s("零食饮料", "🥤", false), s("冷冻速食", "🥟", true),
            ]),
            group("日用品", emoji: "🧻", subs: [s("纸品", "🧻", false), s("厨房耗材", "🛍️", false), s("收纳", "🧺", false)]),
            group("药品", emoji: "💊", subs: [s("常备药", "💊", false), s("外用", "🩹", false), s("保健品", "🍊", false)]),
            group("家居清洁", emoji: "🧽", subs: [s("洗涤", "🫧", false), s("清洁工具", "🧽", false)]),
            group("个人护理", emoji: "🪥", subs: [s("洗护", "🧴", false), s("口腔", "🪥", false)]),
            group("宠物", emoji: "🐱", subs: [s("主粮", "🐟", false), s("宠物用品", "🐾", false)]),
            group("母婴", emoji: "🍼", subs: [s("儿童食品", "🧃", false), s("纸尿裤/用品", "🧸", false)]),
            group("电子/工具", emoji: "🔧", subs: [s("电池", "🔋", false), s("工具", "🔧", false)]),
            group("其他", emoji: "📦", subs: [s("其他", "📦", false)]),
        ]
    }

    // MARK: Demo family

    static func demoFamily(owner: Member? = nil, language: AppLanguage = .current) -> Bundle {
        let content = Content(language)
        let isDemo = owner == nil
        let lin = owner ?? Member(name: content.name("林晓"), emoji: "🍊", colorHex: 0xD9825B, email: demoEmail,
                                  sampleMonogram: content.monogram("美咲", englishName: "Emily"))
        let zhou = Member(name: content.name("周屿"), emoji: "🐻", colorHex: 0x6C8FB0, email: "",
                          sampleMonogram: content.monogram("健太", englishName: "Daniel"))
        let mom = Member(name: content.name("林妈妈"), emoji: "🌼", colorHex: 0xC9A23E, email: "", pin: "1234",
                         sampleMonogram: content.monogram("和子", englishName: "Linda"))
        let kid = Member(name: content.name("小满"), emoji: "🐣", colorHex: 0x7FA36B, email: "",
                         sampleMonogram: content.monogram("はる", englishName: "Ellie"))
        let members = [lin, zhou, mom, kid]
        let cats = categories(for: content.language)
        func sid(_ name: String) -> UUID? { cats.flatMap(\.subs).first { ($0.presetName ?? $0.name) == name }?.id }

        func item(_ name: String, _ qty: Double, _ unit: String, _ sub: String, loc: String, exp: Int? = nil,
                  spec: String = "", owner: Member? = nil, by: Member, ago: Int = 2, daily: Double? = nil,
                  threshold: Int? = nil, restock: Double? = nil, plan: Bool = false, opened: Int? = nil,
                  afterOpen: Int? = nil, note: String = "") -> InventoryItem {
            let stock = content.stock(name)
            return InventoryItem(name: content.name(name), spec: stock?.spec ?? content.name(spec),
                                 quantity: stock?.quantity ?? qty, unit: stock?.unit ?? content.unit(unit), subcategoryID: sid(content.subcategory(sub, for: name)),
                                 expiry: exp.map { Date.day($0) }, openedAt: opened.map { Date.day(-$0) }, daysAfterOpen: afterOpen,
                                 location: content.name(loc), ownerID: isDemo ? owner?.id : nil,
                                 createdAt: .day(-ago, hour: 19), createdBy: isDemo ? by.id : lin.id,
                                 note: content.name(note), dailyUsage: stock?.dailyUsage ?? daily,
                                 thresholdDays: threshold, restockQty: stock?.restock ?? restock,
                                 planPriority: plan)
        }

        let catFoodNote: String
        switch content.language {
        case .japanese: catFoodNote = "\(content.petName)のごはん"
        case .english: catFoodNote = "Dry food for \(content.petName)."
        default: catFoodNote = "\(content.petName)的口粮"
        }

        let items: [InventoryItem] = [
            // —— 食品 · 冷藏
            item("菠菜", 300, "g", "蔬菜", loc: "冰箱冷藏", exp: 0, by: mom, ago: 3, note: "菜市场买的，叶子嫩"),
            item("西红柿", 4, "个", "蔬菜", loc: "冰箱冷藏", exp: 2, by: lin, ago: 2),
            item("土鸡蛋", 4, "枚", "蛋奶", loc: "冰箱冷藏", exp: 12, spec: "农家散养", by: zhou, ago: 6, daily: 4, threshold: 3, restock: 16, plan: true, note: "小满每天早上吃两个"),
            item("里脊", 300, "g", "肉禽", loc: "冰箱冷藏", exp: 1, spec: "猪里脊", by: lin, ago: 1),
            item("西兰花", 1, "颗", "蔬菜", loc: "冰箱冷藏", exp: 1, by: mom, ago: 3),
            item("青椒", 3, "个", "蔬菜", loc: "冰箱冷藏", exp: 4, by: lin, ago: 2),
            item("小葱", 1, "把", "蔬菜", loc: "冰箱冷藏", exp: 2, by: mom, ago: 3),
            item("嫩豆腐", 1, "盒", "豆制品", loc: "冰箱冷藏", exp: -1, by: zhou, ago: 5),
            item("纯牛奶", 2, "盒", "蛋奶", loc: "冰箱冷藏", exp: 1, spec: "1L/盒", by: zhou, ago: 4, daily: 0.5, threshold: 2, restock: 6, plan: true),
            item("老酸奶", 4, "杯", "蛋奶", loc: "冰箱冷藏", exp: -3, by: kid, ago: 9),
            item("茄子", 2, "根", "蔬菜", loc: "冰箱冷藏", exp: 4, by: mom, ago: 1),
            item("苹果", 6, "个", "水果", loc: "冰箱冷藏", exp: 9, by: lin, ago: 0, daily: 1, threshold: 2, restock: 8),
            // —— 冷冻
            item("五花肉", 500, "g", "肉禽", loc: "冰箱冷冻", exp: 30, spec: "带皮", by: mom, ago: 8),
            item("猪肉末", 200, "g", "肉禽", loc: "冰箱冷冻", exp: 20, by: mom, ago: 8),
            item("鸡翅中", 8, "只", "肉禽", loc: "冰箱冷冻", exp: 40, by: zhou, ago: 10),
            item("虾仁", 200, "g", "水产", loc: "冰箱冷冻", exp: 25, by: zhou, ago: 10),
            item("三鲜水饺", 1, "袋", "冷冻速食", loc: "冰箱冷冻", exp: 60, by: lin, ago: 12),
            // —— 常温
            item("土豆", 5, "个", "蔬菜", loc: "厨房吊柜", exp: 14, by: mom, ago: 4),
            item("大蒜", 2, "头", "蔬菜", loc: "厨房吊柜", by: mom, ago: 10),
            item("生姜", 1, "块", "蔬菜", loc: "厨房吊柜", exp: 10, by: mom, ago: 6),
            item("东北大米", 4.5, "kg", "主食", loc: "储物间", exp: 160, by: zhou, ago: 20, daily: 0.4, threshold: 4, restock: 10, plan: true),
            item("挂面", 2, "把", "主食", loc: "厨房吊柜", exp: 200, by: lin, ago: 20),
            item("吐司", 6, "片", "主食", loc: "厨房吊柜", exp: 4, by: lin, ago: 2, opened: 2, afterOpen: 3, note: "开袋后3天内吃完"),
            item("燕麦片", 1, "袋", "主食", loc: "厨房吊柜", exp: 90, by: zhou, ago: 15),
            item("生抽", 1, "瓶", "调味", loc: "调料架", exp: 300, by: mom, ago: 40, opened: 30, afterOpen: 180),
            item("豆瓣酱", 1, "瓶", "调味", loc: "调料架", exp: 200, by: mom, ago: 40),
            item("可乐", 6, "罐", "零食饮料", loc: "储物间", exp: 120, by: kid, ago: 7),
            item("饮用水", 8, "瓶", "零食饮料", loc: "玄关柜", spec: "1.5L", by: zhou, ago: 3, daily: 4, threshold: 1, restock: 24, plan: true, note: "家里净水器坏了，这周先喝瓶装"),
            // —— 非食品
            item("抽纸", 2, "提", "纸品", loc: "储物间", by: lin, ago: 18, daily: 0.15, threshold: 14, restock: 3),
            item("厨房纸", 3, "卷", "纸品", loc: "厨房吊柜", by: mom, ago: 18),
            item("保鲜袋", 1, "盒", "厨房耗材", loc: "厨房吊柜", by: mom, ago: 30),
            item("洗洁精", 0.2, "瓶", "洗涤", loc: "厨房吊柜", by: mom, ago: 50, daily: 0.03, threshold: 10, restock: 2),
            item("洗衣凝珠", 18, "颗", "洗涤", loc: "卫生间", by: zhou, ago: 20, daily: 1, threshold: 7, restock: 52),
            item("布洛芬", 1, "盒", "常备药", loc: "药箱", exp: 210, owner: lin, by: lin, ago: 60),
            item("儿童退烧贴", 2, "片", "外用", loc: "药箱", exp: 45, owner: kid, by: lin, ago: 60),
            item("维生素C", 1, "瓶", "保健品", loc: "药箱", exp: -5, owner: mom, by: mom, ago: 200, note: "过期了记得扔"),
            item("洗发水", 1, "瓶", "洗护", loc: "卫生间", owner: zhou, by: zhou, ago: 25, opened: 25, afterOpen: 365),
            item("儿童牙膏", 1, "支", "口腔", loc: "卫生间", exp: 300, owner: kid, by: lin, ago: 25),
            item("猫粮", 1.2, "kg", "主粮", loc: "储物间", by: lin, ago: 12, daily: 0.08, threshold: 10, restock: 4, note: catFoodNote),
            item("猫砂", 1, "袋", "宠物用品", loc: "卫生间", by: zhou, ago: 9, daily: 0.15, threshold: 5, restock: 3),
            item("儿童酸奶溶豆", 2, "袋", "儿童食品", loc: "储物间", exp: 50, owner: kid, by: mom, ago: 10),
            item("5号电池", 4, "节", "电池", loc: "玄关柜", by: zhou, ago: 90),
        ]

        // —— 菜谱
        func ing(_ n: String, _ a: Double?, _ u: String, opt: Bool = false) -> RecipeIngredient { RecipeIngredient(name: n, amount: a, unit: u, optional: opt) }
        func tool(_ n: String, key: Bool = true) -> RecipeTool { RecipeTool(name: n, isKey: key) }
        func steps(_ s: String...) -> [RecipeStep] { s.map { RecipeStep(text: $0) } }
        let recipeText = content.recipeText
        let stockByName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        func recipeName(_ name: String) -> String { recipeText[name]?.name ?? name }

        func recipe(_ name: String, _ emoji: String, _ cat: String, _ src: RecipeSource = .howToCook, min: Int, serv: Int = 2,
                    diff: String = "简单", ings: [RecipeIngredient], tools: [RecipeTool], steps st: [RecipeStep],
                    tastes: [String] = [], fav: Bool = false, by: Member? = nil, ago: Int = 60, forked: String? = nil, note: String = "") -> Recipe {
            let sample = recipeText[name]
            let ingredients = sample?.ingredients.map { ingredient in
                let stock = stockByName[content.name(ingredient.item)]!
                return ing(stock.name, ingredient.amount, stock.unit)
            } ?? ings
            let tools = sample?.tools.map { tool(content.name($0)) } ?? tools
            let author = by.map { isDemo ? $0.id : lin.id }
            return Recipe(name: sample?.name ?? name, emoji: emoji, category: sample?.category ?? cat,
                          source: src, minutes: sample?.minutes ?? min, servings: serv, difficulty: diff,
                          ingredients: ingredients, tools: tools, steps: sample?.steps.map { RecipeStep(text: $0) } ?? st,
                          tastes: sample == nil ? tastes : [content.name("家常")], favorite: fav, createdBy: author,
                          createdAt: .day(-ago), note: sample == nil ? note : "",
                          forkedFrom: sample == nil ? forked : nil,
                          sampleScene: sample.map { _ in cat == "早餐" ? .breakfast : .meal })
        }

        let recipes: [Recipe] = [
            recipe("番茄炒蛋", "🍅", "家常菜", min: 15, ings: [ing("番茄", 2, "个"), ing("鸡蛋", 3, "个"), ing("葱", 1, "根", opt: true), ing("盐", nil, "适量", opt: true), ing("糖", nil, "适量", opt: true)],
                   tools: [tool("炒锅")], steps: steps("番茄顶部划十字，开水烫 30 秒去皮，切块。", "鸡蛋加一点盐打散，热油炒到七成熟盛出。", "锅里补油，下番茄炒出汁，加一小勺糖。", "倒回鸡蛋翻匀，撒葱花出锅。"),
                   tastes: ["家常", "酸甜"], fav: true),
            recipe("清炒菠菜", "🥬", "素菜", min: 10, ings: [ing("菠菜", 300, "g"), ing("蒜", 3, "瓣"), ing("盐", nil, "适量", opt: true)],
                   tools: [tool("炒锅")], steps: steps("菠菜洗净切段，蒜切末。", "菠菜焯水 20 秒去草酸，捞出挤干。", "热油爆香蒜末，下菠菜大火翻炒 1 分钟，加盐出锅。"), tastes: ["清淡"]),
            recipe("蒜蓉西兰花", "🥦", "素菜", min: 12, ings: [ing("西兰花", 1, "颗"), ing("蒜", 5, "瓣"), ing("生抽", nil, "适量", opt: true)],
                   tools: [tool("炒锅"), tool("汤锅", key: false)], steps: steps("西兰花掰小朵，盐水泡 10 分钟。", "开水加几滴油焯 1 分钟。", "蒜末小火炒香，倒入西兰花翻炒，淋生抽。"), tastes: ["清淡"]),
            recipe("青椒肉丝", "🫑", "家常菜", min: 20, ings: [ing("青椒", 2, "个"), ing("猪肉", 200, "g"), ing("生抽", nil, "适量", opt: true), ing("淀粉", nil, "少许", opt: true)],
                   tools: [tool("炒锅")], steps: steps("猪肉切丝，加生抽、淀粉抓匀腌 10 分钟。", "青椒去籽切丝。", "热锅凉油滑炒肉丝至变色盛出。", "下青椒丝炒到断生，倒回肉丝，调味翻匀。"),
                   tastes: ["家常", "下饭"]),
            recipe("鱼香肉丝", "🥢", "家常菜", min: 25, diff: "中等", ings: [ing("猪肉丝", 250, "g"), ing("胡萝卜", 1, "根"), ing("木耳", 30, "g"), ing("青椒", 1, "个"), ing("豆瓣酱", 1, "勺", opt: true)],
                   tools: [tool("炒锅")], steps: steps("调鱼香汁：糖、醋、生抽、淀粉、水各一勺。", "肉丝上浆，胡萝卜、木耳、青椒切丝。", "滑炒肉丝盛出，豆瓣酱炒出红油。", "下配菜炒软，倒入肉丝和鱼香汁收汁。"),
                   tastes: ["酸甜", "下饭"]),
            recipe("回锅肉", "🥓", "川菜", min: 40, diff: "中等", ings: [ing("五花肉", 300, "g"), ing("青椒", 1, "个"), ing("蒜苗", 2, "根"), ing("豆瓣酱", 1, "勺", opt: true)],
                   tools: [tool("汤锅"), tool("炒锅")], steps: steps("五花肉冷水下锅，加姜片煮 20 分钟至筷子能戳透。", "放凉后切薄片。", "小火煸出油至肉片卷曲成灯盏窝。", "加豆瓣酱炒香，下青椒、蒜苗大火翻炒。"),
                   tastes: ["下饭", "微辣"]),
            recipe("红烧肉", "🍖", "家常菜", min: 70, diff: "中等", ings: [ing("五花肉", 500, "g"), ing("冰糖", 20, "g", opt: true), ing("生抽", nil, "适量", opt: true), ing("姜", 1, "块")],
                   tools: [tool("炒锅"), tool("砂锅", key: false)], steps: steps("五花肉切块，冷水下锅焯水洗净。", "小火炒冰糖至枣红色，下肉块翻炒上色。", "加生抽、姜片和没过肉的热水。", "转砂锅小火炖 50 分钟，大火收汁。"),
                   tastes: ["家常", "下饭"], fav: true),
            recipe("肉末茄子", "🍆", "家常菜", min: 20, ings: [ing("茄子", 2, "根"), ing("猪肉末", 150, "g"), ing("蒜", 3, "瓣")],
                   tools: [tool("炒锅")], steps: steps("茄子切条，撒盐腌 10 分钟挤出水分。", "肉末炒散炒香盛出。", "茄子煎软，加蒜末、肉末和调味汁焖 2 分钟。"), tastes: ["下饭"]),
            recipe("麻婆豆腐", "🌶️", "川菜", min: 20, ings: [ing("豆腐", 1, "盒"), ing("猪肉末", 100, "g"), ing("豆瓣酱", 1, "勺"), ing("花椒", nil, "适量", opt: true)],
                   tools: [tool("炒锅")], steps: steps("豆腐切块，淡盐水焯一下。", "肉末炒酥，下豆瓣酱炒出红油。", "加水和豆腐，小火煮 3 分钟。", "分三次勾芡，撒花椒粉。"), tastes: ["麻辣", "下饭"]),
            recipe("可乐鸡翅", "🍗", "家常菜", min: 30, ings: [ing("鸡翅", 8, "只"), ing("可乐", 1, "罐"), ing("姜", 1, "块", opt: true), ing("生抽", nil, "适量", opt: true)],
                   tools: [tool("平底锅")], steps: steps("鸡翅两面划刀，冷水焯水。", "平底锅煎到两面金黄。", "倒入可乐、生抽、姜片，中火煮 15 分钟。", "大火收汁到浓稠。"), tastes: ["甜口"], fav: true),
            recipe("烤箱蜜汁鸡翅", "🔥", "烤箱菜", min: 45, ings: [ing("鸡翅", 8, "只"), ing("蜂蜜", 2, "勺"), ing("生抽", nil, "适量", opt: true)],
                   tools: [tool("烤箱"), tool("烤盘", key: false)], steps: steps("鸡翅划刀，用生抽、蜂蜜腌 2 小时。", "烤箱预热 200°C。", "烤 15 分钟后翻面刷蜜，再烤 10 分钟。"), tastes: ["甜口"]),
            recipe("酸辣土豆丝", "🥔", "素菜", min: 15, ings: [ing("土豆", 2, "个"), ing("青椒", 1, "个"), ing("醋", nil, "适量", opt: true)],
                   tools: [tool("炒锅")], steps: steps("土豆切细丝，清水冲洗淀粉。", "大火热油，下土豆丝快炒 1 分钟。", "加青椒丝、醋、盐翻匀出锅。"), tastes: ["酸辣", "下饭"]),
            recipe("西红柿鸡蛋汤", "🥣", "汤", min: 12, ings: [ing("西红柿", 1, "个"), ing("鸡蛋", 2, "个"), ing("葱", 1, "根", opt: true)],
                   tools: [tool("汤锅")], steps: steps("西红柿切小块，炒出汁。", "加清水煮开。", "淋入蛋液，等 10 秒再推散，撒葱花。"), tastes: ["清淡"]),
            recipe("蛋炒饭", "🍳", "主食", min: 10, serv: 1, ings: [ing("米饭", 1, "碗"), ing("鸡蛋", 2, "个"), ing("葱", 1, "根", opt: true)],
                   tools: [tool("炒锅"), tool("电饭煲", key: false)], steps: steps("隔夜米饭打散。", "鸡蛋炒散盛出。", "下米饭大火炒到粒粒分明，倒回鸡蛋，撒葱花。"), tastes: ["家常"]),
            recipe("葱油拌面", "🍜", "主食", min: 15, serv: 1, ings: [ing("面条", 1, "把"), ing("葱", 5, "根"), ing("生抽", nil, "适量", opt: true), ing("老抽", nil, "少许", opt: true)],
                   tools: [tool("汤锅"), tool("炒锅")], steps: steps("小葱切段，小火慢熬到焦黄，成葱油。", "加生抽、老抽、糖煮开成酱汁。", "面条煮熟，拌入葱油酱汁。"), tastes: ["家常"]),
            recipe("鸡蛋羹", "🥚", "早餐", min: 15, serv: 1, ings: [ing("鸡蛋", 2, "个")],
                   tools: [tool("蒸锅")], steps: steps("鸡蛋加 1.5 倍温水打散，过筛。", "盖保鲜膜扎几个孔。", "水开后中小火蒸 10 分钟，淋生抽香油。"), tastes: ["清淡"]),
            recipe("虾仁滑蛋", "🦐", "家常菜", min: 15, ings: [ing("虾仁", 150, "g"), ing("鸡蛋", 3, "个")],
                   tools: [tool("平底锅")], steps: steps("虾仁用盐、淀粉抓匀。", "虾仁煎到变色。", "倒入蛋液，小火推到半凝固关火。"), tastes: ["清淡", "家常"]),
            recipe("空气炸锅薯条", "🍟", "小食", min: 25, ings: [ing("土豆", 2, "个")],
                   tools: [tool("空气炸锅")], steps: steps("土豆切条泡水 15 分钟，擦干。", "刷一层油，撒盐。", "200°C 炸 15 分钟，中途翻面。"), tastes: ["香脆"]),
            recipe("妈妈的酸菜鱼", "🐟", "家常菜", .user, min: 45, serv: 4, diff: "中等",
                   ings: [ing("草鱼", 1, "条"), ing("酸菜", 1, "袋"), ing("姜", 1, "块"), ing("蒜", 5, "瓣"), ing("花椒", nil, "适量", opt: true)],
                   tools: [tool("炒锅"), tool("汤锅")], steps: steps("鱼片斜刀片薄，用蛋清、淀粉、盐抓匀。", "酸菜切段，和姜蒜一起炒香。", "加开水煮 10 分钟出味，下鱼片煮到变白。", "撒花椒，淋一勺热油。"),
                   tastes: ["酸辣", "下饭"], fav: true, by: mom, ago: 40, note: "鱼片一定要片薄，林妈妈的独门秘方是多放一勺酸菜汤。"),
            recipe("周屿的燕麦早餐碗", "🥣", "早餐", .user, min: 5, serv: 1,
                   ings: [ing("燕麦", 50, "g"), ing("牛奶", 250, "ml"), ing("苹果", 1, "个"), ing("酸奶", 1, "杯", opt: true)],
                   tools: [tool("微波炉", key: false)], steps: steps("燕麦加牛奶，微波炉高火 1 分半。", "苹果切丁铺在上面。", "有酸奶就再加一勺。"), tastes: ["清淡"], by: zhou, ago: 20),
            recipe("法式吐司", "🍞", "早餐", .user, min: 10, serv: 2,
                   ings: [ing("吐司", 2, "片"), ing("鸡蛋", 2, "个"), ing("牛奶", 100, "ml")],
                   tools: [tool("平底锅")], steps: steps("鸡蛋、牛奶、少许糖打匀。", "吐司两面浸透蛋液。", "平底锅小火黄油煎到两面金黄。"), tastes: ["甜口"], by: lin, ago: 12, forked: "法式吐司"),
        ]

        let cookware: [Cookware] = ["炒锅", "平底锅", "汤锅", "蒸锅", "电饭煲", "微波炉", "砂锅", "菜刀砧板"].map {
            Cookware(name: content.name($0), quantity: nil, note: $0 == "砂锅" ? content.name("林妈妈从老家带的") : "",
                     addedBy: isDemo && $0 == "砂锅" ? mom.id : lin.id)
        }

        func rid(_ name: String) -> UUID { recipes.first { $0.name == recipeName(name) }!.id }
        func stockPurchase(_ key: String, _ amount: Double) -> (name: String, amount: Double, unit: String) {
            let item = stockByName[content.name(key)]!
            return (item.name, amount, item.unit)
        }
        let gapItems: [(name: String, amount: Double, unit: String)]
        switch content.language {
        case .japanese:
            gapItems = [stockPurchase("土豆", 2), stockPurchase("五花肉", 150)]
        case .english:
            gapItems = [stockPurchase("西兰花", 1), stockPurchase("五花肉", 1)]
        default:
            gapItems = [("酸菜", 1, "袋"), ("草鱼", 1, "条")]
        }

        let shoppingCats = content.shoppingCategories
        func shoppingItem(_ name: String, _ quantity: Double?, _ unit: String, by member: Member, ago: Int,
                          source: ShoppingSource = .manual, note: String = "", linkedItemID: UUID? = nil,
                          bought: Double = 0, stocked: Double = 0, doneBy: Member? = nil,
                          category: String? = nil) -> ShoppingItem {
            ShoppingItem(name: name, quantity: quantity, unit: unit, source: source, boughtQty: bought,
                         stockedQty: stocked, isDone: doneBy != nil, addedBy: member.id, addedAt: .ago(minutes: ago),
                         note: note, linkedItemID: linkedItemID, doneBy: doneBy?.id,
                         categoryID: shoppingCats.first { $0.name == category.map(content.name) }?.id)
        }
        let gapRecipe = recipeName("妈妈的酸菜鱼")
        let restock = stockByName[content.name("洗洁精")]!
        let yogurtUnit = content.language == .chinese ? "杯" : stockByName[content.name("老酸奶")]!.unit
        let shopping = [
            shoppingItem(content.name("香菜"), 1, content.unit("把"), by: mom, ago: 90, category: "蔬菜水果"),
            shoppingItem(gapItems[0].name, gapItems[0].amount, gapItems[0].unit, by: zhou, ago: 300,
                         source: .recipeGap(gapRecipe), category: content.language == .chinese ? "粮油调味" : "蔬菜水果").forTodayMeal(),
            shoppingItem(gapItems[1].name, gapItems[1].amount, gapItems[1].unit, by: zhou, ago: 300,
                         source: .recipeGap(gapRecipe), note: content.name("让老板帮忙片好"), category: "肉蛋水产").forTodayMeal(),
            shoppingItem(restock.name, restock.restockQty, restock.unit, by: lin, ago: 1500, source: .restock, linkedItemID: restock.id, category: "日用品"),
            shoppingItem(content.name("牙线"), nil, "", by: zhou, ago: 2000, category: "日用品"),
            shoppingItem(content.name("生日蜡烛"), 1, content.unit("盒"), by: kid, ago: 600, note: content.name("周日给奶奶过生日")),
            shoppingItem(content.language == .chinese ? "酸奶" : content.name("老酸奶"), 6, yogurtUnit,
                         by: kid, ago: 3000, bought: 2, category: "肉蛋水产"),
            shoppingItem(content.name("苹果"), 6, content.unit("个"), by: lin, ago: 4000, bought: 6, stocked: 6,
                         doneBy: lin, category: "蔬菜水果"),
            shoppingItem(content.name("料酒"), 1, content.unit("瓶"), by: mom, ago: 4200, bought: 1,
                         doneBy: zhou, category: "粮油调味"),
        ]

        // 餐计划（#115）：今天三餐，再放几顿过去的和以后的，日历里看得到
        let meals: [PlannedMeal] = [
            PlannedMeal(day: .day(0), slot: .breakfast, status: .done, createdBy: zhou.id, dishes: [
                MenuEntry(recipeID: rid("周屿的燕麦早餐碗"), meal: .breakfast, proposedBy: zhou.id, proposedAt: .ago(minutes: 600), origin: .library,
                          status: .cooked(by: zhou.id, at: .day(0, hour: 7))),
            ]),
            PlannedMeal(day: .day(0), slot: .lunch, createdBy: zhou.id, dishes: [
                MenuEntry(recipeID: rid("番茄炒蛋"), meal: .lunch, proposedBy: zhou.id, proposedAt: .ago(minutes: 200), origin: .recommendation,
                          reactions: [lin.id: .want, mom.id: .want, kid.id: .fine]),
                MenuEntry(recipeID: rid("清炒菠菜"), meal: .lunch, proposedBy: mom.id, proposedAt: .ago(minutes: 140), origin: .recommendation,
                          reactions: [mom.id: .want, kid.id: .pass, zhou.id: .fine]),
                MenuEntry(recipeID: rid("西红柿鸡蛋汤"), meal: .lunch, proposedBy: kid.id, proposedAt: .ago(minutes: 130), origin: .library,
                          reactions: [kid.id: .want]),
            ]),
            PlannedMeal(day: .day(0), slot: .dinner, createdBy: lin.id, dishes: [
                MenuEntry(recipeID: rid("红烧肉"), meal: .dinner, proposedBy: lin.id, proposedAt: .ago(minutes: 60), origin: .library,
                          reactions: [zhou.id: .want, kid.id: .want, mom.id: .pass]),
            ]),
            PlannedMeal(day: .day(-1), slot: .dinner, status: .done, createdBy: zhou.id, dishes: [
                MenuEntry(recipeID: rid("虾仁滑蛋"), meal: .dinner, proposedBy: zhou.id, proposedAt: .day(-1, hour: 15),
                          status: .cooked(by: zhou.id, at: .day(-1, hour: 19)), reactions: [lin.id: .want, kid.id: .want]),
                MenuEntry(recipeID: rid("蒜蓉西兰花"), meal: .dinner, proposedBy: mom.id, proposedAt: .day(-1, hour: 15),
                          status: .cooked(by: zhou.id, at: .day(-1, hour: 19)), reactions: [mom.id: .want]),
            ]),
            PlannedMeal(day: .day(-1), slot: .lunch, createdBy: kid.id, dishes: [
                MenuEntry(recipeID: nil, text: content.name("想出去吃"), meal: .lunch, proposedBy: kid.id, proposedAt: .day(-2, hour: 20),
                          reactions: [kid.id: .want, lin.id: .fine]),
            ]),
            PlannedMeal(day: .day(-2), slot: .lunch, status: .done, createdBy: lin.id, dishes: [
                MenuEntry(recipeID: rid("青椒肉丝"), meal: .lunch, proposedBy: lin.id, proposedAt: .day(-2, hour: 9),
                          status: .cooked(by: lin.id, at: .day(-2, hour: 12))),
            ]),
            PlannedMeal(day: .day(1), slot: .dinner, createdBy: kid.id, dishes: [
                MenuEntry(recipeID: rid("可乐鸡翅"), meal: .dinner, proposedBy: kid.id, proposedAt: .ago(minutes: 180), origin: .library,
                          reactions: [kid.id: .want, lin.id: .fine]),
            ]),
        ]

        let declined = recipeName("可乐鸡翅")
        let lunch = recipeName("清炒菠菜")
        let cooked = recipeName("虾仁滑蛋")
        let activityText: [String]
        switch content.language {
        case .japanese:
            activityText = ["「\(declined)」を明日の夕食に移動", "昼食に「\(lunch)」を提案",
                            "\(gapItems[0].name)と\(gapItems[1].name)を買い物リストに追加", "りんごを6個登録",
                            "「\(cooked)」を作り、共有の在庫を2件使用", "調理器具に土鍋を追加"]
        case .english:
            activityText = ["Moved \(declined) to dinner tomorrow", "Suggested \(lunch) for lunch",
                            "Added \(gapItems[0].name) and \(gapItems[1].name) to the shopping list", "Added 6 apples",
                            "Made \(cooked) and used two shared stock items", "Added a Dutch oven"]
        default:
            activityText = ["把「可乐鸡翅」挪到了明天晚餐", "提议午餐吃「清炒菠菜」", "把 酸菜、草鱼 加入了购物清单",
                            "添加了 苹果 6个", "做了「虾仁滑蛋」，扣减 2 项家庭库存", "添加了厨具：砂锅"]
        }
        let activitySlots: [(Member, String, Int)] = [
            (lin, "calendar", 120), (mom, "fork.knife", 140), (zhou, "cart.badge.plus", 300),
            (lin, "plus.circle", 700), (zhou, "flame", 1500), (mom, "frying.pan", 5000),
        ]
        let activities = zip(activitySlots, activityText).map { slot, text in
            Activity(memberID: slot.0.id, text: text, symbol: slot.1, date: .ago(minutes: slot.2))
        }

        let family = Family(name: isDemo ? content.familyName : content.homeName(for: lin.name), creatorID: lin.id,
                            memberIDs: owner == nil ? members.map(\.id) : [lin.id], inviteCode: demoInviteCode)

        return Bundle(members: isDemo ? members : [lin], family: family, categories: cats, items: items, recipes: recipes,
                      cookware: isDemo ? cookware : [], shopping: isDemo ? shopping : [], meals: isDemo ? meals : [],
                      activities: isDemo ? activities : [], cookHistory: isDemo ? [rid("虾仁滑蛋"): .day(-1, hour: 19)] : [:],
                      shoppingCategories: shoppingCats, locations: content.locations)
    }
}
