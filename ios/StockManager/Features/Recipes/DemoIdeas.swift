import Foundation

enum IdeaEngine {
    static func preface(ingredients: [String], tastes: [String], tools: [String]) -> String {
        var parts: [String] = []
        if !ingredients.isEmpty { parts.append(L("用上 \(ingredients.joined(separator: listSep))")) }
        if !tastes.isEmpty { parts.append(L("想吃 \(tastes.joined(separator: listSep))")) }
        if !tools.isEmpty {
            let listed = tools.prefix(4).joined(separator: listSep)
            if tools.count > 4 {
                let remaining = L("另有 \(tools.count - 4) 件厨具")
                parts.append(L("只用 \(listed)（\(remaining)）"))
            } else {
                parts.append(L("只用 \(listed)"))
            }
        }
        let separator = AppLanguage.current.resolved == .chinese ? "，" : L("句子分隔符")
        return parts.isEmpty ? L("给你三个今晚可以试试的想法：")
            : L("\(parts.joined(separator: separator))。可以试试下面这三道菜：")
    }

    static func ideas(idea: String, ingredients: [String], tastes: [String], store: AppStore, onlyMyTools: Bool) -> [ExploreIdea] {
        let content = MockData.Content(.current)
        // Look up the demo seed key before canonicalizing. The same matcher
        // still handles alternate Chinese names and ingredient forms.
        let matcher = store.ingredientMatcher
        let bases = Set(ingredients.map { name in
            let key = content.stockKey(for: name) ?? name
            // Some demo households substitute local groceries for the original stock.
            switch (content.language, key) {
            case (.english, "五花肉"): return matcher.canonical("鸡胸肉").base
            case (.english, "猪肉末"), (.japanese, "五花肉"): return matcher.canonical("牛肉").base
            default: return matcher.canonical(key).base
            }
        })
        let prompt = ([idea] + tastes).joined(separator: " ").lowercased()
        let sweet = prompt.contains("甜") || prompt.contains("甘") || prompt.contains("sweet")
        let spicy = prompt.contains("辣") || prompt.contains("辛") || prompt.contains("spicy")
        let canBake = !onlyMyTools || store.hasTool(content.name("烤箱"))
        let canAirFry = !onlyMyTools || store.hasTool(content.name("空气炸锅"))
        func make(_ title: String, _ pitch: String, _ ingredients: [(String, Double?, String)],
                  _ tool: String, _ minutes: Int, _ steps: [String]) -> ExploreIdea {
            let localizedIngredients = ingredients.map { name, amount, unit in
                let localizedName = ["米饭", "淀粉", "芝士", "面粉"].contains(name) ? LD(name) : content.name(name)
                let localizedUnit = ["瓣", "碗"].contains(unit) ? LD(unit) : content.unit(unit)
                return (localizedName, amount, localizedUnit)
            }
            return ExploreIdea(title: title, pitch: pitch, ingredients: localizedIngredients,
                               tools: [content.name(tool)], minutes: minutes, demoSteps: steps)
        }


        func spinach() -> ExploreIdea {
            make(L("蒜香菠菜鸡蛋饼"),
                 L("菠菜和蛋液一起煎，边缘金黄，里面软嫩。"),
                 [("菠菜", 150, "g"), ("土鸡蛋", 2, "个"), ("大蒜", 2, "瓣")], "平底锅", 15, [
                L("菠菜洗净切段，蒜切末，鸡蛋加少许盐打散。"),
                L("平底锅倒少许油，炒香蒜末，加入菠菜炒软。"),
                L("倒入蛋液，盖上锅盖小火煎至蛋液凝固。"),
            ])
        }

        func tomato() -> ExploreIdea {
            make(L("番茄滑蛋盖饭"),
                 sweet ? L("番茄略加一点糖炒软，和嫩滑的鸡蛋一起铺在热米饭上。")
                    : L("炒软的番茄和嫩滑的鸡蛋铺在热米饭上。"),
                 [("西红柿", 2, "个"), ("土鸡蛋", 2, "个"), ("米饭", 1, "碗")], "炒锅", 15, [
                L("番茄切块，鸡蛋打散。"),
                sweet ? L("热油炒软番茄，加少许糖，再倒入蛋液轻推至凝固。")
                    : L("热油炒软番茄，倒入蛋液，轻推至凝固。"),
                L("加盐调味，盛在热米饭上。"),
            ])
        }

        func pork() -> ExploreIdea {
            make(L("糖醋小里脊"),
                 L("里脊煎香后裹上糖醋汁，配脆青椒。"),
                 [("里脊", 250, "g"), ("青椒", 1, "个"), ("淀粉", 10, "g")], "炒锅", 20, [
                L("里脊切片，薄裹淀粉，青椒切条。"),
                L("热油煎里脊，下青椒炒到断生。"),
                L("加醋、糖和少许酱油翻匀，收汁后出锅。"),
            ])
        }

        func spicyPork() -> ExploreIdea {
            make(L("辣炒里脊青椒"),
                 L("薄切里脊和青椒快炒，加少许辣椒提味。"),
                 [("里脊", 250, "g"), ("青椒", 1, "个")], "炒锅", 15, [
                L("里脊切薄片，青椒切条。"),
                L("热油炒熟里脊和青椒，用酱油和辣椒调味。"),
            ])
        }

        func skilletBread() -> ExploreIdea {
            make(L("平底锅吐司布丁"),
                 L("吐司吸饱蛋奶液，用平底锅慢煎至金黄。"),
                 [("吐司", 3, "片"), ("土鸡蛋", 2, "个"), ("纯牛奶", 150, "ml")], "平底锅", 15, [
                L("鸡蛋和牛奶打匀，吐司两面浸透。"),
                L("平底锅放少许黄油，小火煎至两面金黄、蛋液凝固。"),
            ])
        }

        func ovenBread() -> ExploreIdea {
            make(L("烤箱芝士吐司布丁"),
                 L("吐司块泡蛋奶液，撒芝士烤到表面金黄。"),
                 [("吐司", 3, "片"), ("土鸡蛋", 2, "个"), ("纯牛奶", 150, "ml"), ("芝士", 30, "g")], "烤箱", 25, [
                L("吐司切块，倒入打匀的蛋奶液。"),
                L("放入耐热烤皿，撒上芝士，烤至芝士金黄、蛋液凝固。"),
            ])
        }

        func skilletPotato() -> ExploreIdea {
            make(L("香煎土豆饼"),
                 L("土豆擦丝拌少许面粉，用平底锅煎脆。"),
                 [("土豆", 2, "个"), ("面粉", 30, "g")], "平底锅", 20, [
                L("土豆擦丝后挤水，拌入面粉和盐。"),
                L("用少量油把土豆丝压成饼，煎至两面金黄。"),
            ])
        }

        func airPotato() -> ExploreIdea {
            make(L("空气炸锅孜然小土豆"),
                 L("小土豆压扁后用空气炸锅烤脆，撒上孜然。"),
                 [("土豆", 3, "个")], "空气炸锅", 25, [
                L("小土豆煮熟，沥干后轻轻压扁。"),
                L("拌油、盐和孜然，放入空气炸锅烤至表面酥脆。"),
            ])
        }

        func broccoli() -> ExploreIdea {
            make(L("西兰花虾仁炒蛋"),
                 L("西兰花、虾仁和嫩炒蛋，一锅就能上桌。"),
                 [("西兰花", 1, "颗"), ("虾仁", 100, "g"), ("土鸡蛋", 2, "个")], "炒锅", 12, [
                L("西兰花切小朵，鸡蛋打散，虾仁擦干。"),
                L("西兰花炒至断生，加入虾仁炒熟。倒入蛋液，翻炒至凝固后调味。"),
            ])
        }

        func eggs() -> ExploreIdea {
            make(L("葱香厚蛋烧"),
                 L("鸡蛋加葱花卷起来，早餐晚餐都合适。"),
                 [("土鸡蛋", 3, "个"), ("小葱", 2, "根")], "平底锅", 10, [
                L("小葱切碎，加少许盐拌入蛋液。"),
                L("锅里薄薄抹油，分次倒入蛋液，每次将凝固的蛋皮卷起。"),
            ])
        }

        func noodles() -> ExploreIdea {
            make(spicy ? L("酸辣葱花汤面") : L("葱花鸡蛋汤面"),
                 spicy ? L("热汤加一点醋和辣椒，配鸡蛋和葱花。") : L("清汤打底，加鸡蛋和葱花，简单暖胃。"),
                 [("挂面", 1, "把"), ("土鸡蛋", 1, "个"), ("小葱", 2, "根")], "汤锅", 12, [
                L("汤煮开后下入面条，按包装时间煮熟。"),
                spicy ? L("打入鸡蛋煮熟，加醋、辣椒和葱花调味。")
                    : L("打入鸡蛋煮熟，撒葱花后盛出。"),
            ])
        }

        func rice() -> ExploreIdea {
            make(L("电饭煲土豆焖饭"),
                 L("土豆切块和米同煮，调味后拌匀即可。"),
                 [("东北大米", 200, "g"), ("土豆", 1, "个")], "电饭煲", 40, [
                L("淘米后按电饭煲刻度加水，土豆去皮切块。"),
                L("放入土豆和少许盐，正常煮饭，煮好后拌匀。"),
            ])
        }


        var pool: [ExploreIdea] = []
        if bases.contains("spinach") || bases.contains("egg") { pool.append(spinach()) }
        if bases.contains("tomato") { pool.append(tomato()) }
        if bases.contains("pork") || bases.contains("ground_pork") { pool.append(spicy ? spicyPork() : pork()) }
        if bases.contains("toast") { pool.append(canBake ? ovenBread() : skilletBread()) }
        if bases.contains("potato") { pool.append(canAirFry ? airPotato() : skilletPotato()) }
        if bases.contains("broccoli") { pool.append(broccoli()) }
        pool += [eggs(), noodles(), rice()]
        return Array(pool.lazy.filter { !onlyMyTools || $0.tools.allSatisfy { store.hasTool($0) } }.prefix(3))
    }

    static func draft(from idea: ExploreIdea, store: AppStore, tastes: [String]) -> Recipe {
        Recipe(name: idea.title, emoji: "", category: L("AI 灵感"), source: .user, minutes: idea.minutes,
               servings: 2, difficulty: L("简单"),
               ingredients: idea.ingredients.map { RecipeIngredient(name: $0.0, amount: $0.1, unit: $0.2, optional: $0.1 == nil) },
               tools: idea.tools.map { RecipeTool(name: $0) },
               steps: idea.demoSteps.map { RecipeStep(text: $0) },
               tastes: tastes, createdBy: store.meID, createdAt: .now, note: idea.pitch, fromAIDraft: true)
    }

    static func draftText(_ recipe: Recipe) -> String {
        let time = L("\(recipe.minutes) 分钟")
        let ingredients = recipe.ingredients.map {
            let quantity = $0.quantityText()
            switch AppLanguage.current.resolved {
            case .english: return "\($0.name) (\(quantity))"
            case .japanese: return "\($0.name)（\(quantity)）"
            default: return "\($0.name)\(quantity)"
            }
        }.joined(separator: listSep)
        let tools = recipe.tools.map(\.name).joined(separator: listSep)
        let steps = recipe.steps.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
        return "\(recipe.name) · \(time)\n\n\(L("食材："))\(ingredients)\n\(L("厨具："))\(tools)\n\n\(steps)"
    }
}
