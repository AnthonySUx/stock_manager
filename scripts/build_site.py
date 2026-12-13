"""Build the static intro site in site/ for English, Japanese and Chinese.

Run from the repository root after editing the copy below:

    python3 scripts/build_site.py

The output (site/index.html, site/ja/index.html, site/zh/index.html) is
committed, so the server only needs to serve the site/ directory.
"""
from __future__ import annotations

import hashlib
import html
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / "site"
REPO = "https://github.com/AnthonySUx/stock_manager"
QUICKSTART = f"{REPO}/blob/main/docs/app/mac-quickstart.md"
LICENSE = f"{REPO}/blob/main/LICENSE.md"
CREDITS = f"{REPO}/blob/main/ios/CREDITS.md"
HOWTOCOOK = "https://github.com/Anduin2017/HowToCook"

# Copy for each language. Keys ending in "_html" are trusted markup.
# Every other value is escaped when rendered.
COPY: dict[str, dict] = {
    "en": {
        "lang": "en",
        "dir": "",
        "title": "Stock Manager: your family's pantry, shopping list and recipes in one app",
        "description": (
            "Stock Manager is a native iPhone and iPad app. The whole family "
            "shares one pantry, one recipe book and one shopping list. Stock, "
            "recipe suggestions, shopping and step-by-step cooking, all in one app."
        ),
        "nav_label": "Language",
        "eyebrow": "For iPhone and iPad",
        "h1_html": "What's for breakfast? Lunch? <em>Dinner?</em>",
        "lead": (
            "What you have, what you can cook, what you feel like eating: it's "
            "all here. Missing an ingredient? Not sure how to cook it? Want to "
            "ask the family? It's taken care of."
        ),
        "btn_app": "Get it on iPhone & iPad",
        "btn_app_badge": "Coming soon",
        "soon": "Coming soon to the App Store.| Stay tuned!",
        "btn_self": "Self-host from GitHub",
        "chips": ["Milk expires tomorrow", "Added to the shopping list", "Tonight: Chicken stir-fry"],
        "hero_alt": "Home screen: what needs attention first, and today's menu",
        "demo_h2": "See how it works",
        "demo_sub": "Real recordings from the app's built-in demo family.",
        "demos": [
            {
                "clip": "shopping",
                "kicker": "Shopping",
                "h3": "Tick it off. It's in stock.",
                "steps": [
                    "Missing ingredients and items running low land on the list by themselves.",
                    "At the shop, tick what you bought.",
                    "Back home, check quantities and expiry dates once, then put everything into stock.",
                ],
            },
            {
                "clip": "recs",
                "kicker": "Today's picks",
                "h3": "What can we cook? It already knows.",
                "steps": [
                    "Home lists dishes you can cook right now with what's in stock.",
                    "Dishes that use up food expiring soon come first.",
                    "Add one to breakfast, lunch or dinner, or browse every suggestion by meal.",
                ],
            },
            {
                "clip": "menu",
                "kicker": "Today's menu",
                "h3": "Decide dinner together.",
                "steps": [
                    "Open a recipe to see what you have and what's missing.",
                    "Add it to breakfast, lunch or dinner.",
                    "Everyone can say “Want”, “Either way” or “Don't want”.",
                ],
            },
            {
                "clip": "cook",
                "kicker": "Cooking",
                "h3": "Cook step by step. Stock updates itself.",
                "steps": [
                    "Get a prep list sorted by where things are kept: fridge, freezer, cupboard.",
                    "Confirm how much you used, and it comes off your stock.",
                    "Follow one big, clear step at a time. When a step needs a timer, start it with a tap.",
                ],
            },
            {
                "clip": "ai",
                "ai": True,
                "kicker": "AI stock-in",
                "h3": "Say it or snap it. AI fills it in.",
                "steps": [
                    "Type a sentence, say what you bought, and add photos of receipts or groceries. Mix them as you like.",
                    "AI turns it all into one list with quantities, categories and expiry dates.",
                    "Check the batch, merge repeats into what you already have, and stock it all in at once.",
                ],
            },
            {
                "clip": "explore",
                "ai": True,
                "kicker": "Explore recipes",
                "h3": "Not sure what to cook? Ask for ideas.",
                "steps": [
                    "Add everything that's expiring with one tap, or describe what you feel like.",
                    "Get three ideas that fit your ingredients and the equipment you have.",
                    "Expand one into a full recipe draft, then save it or add it to today's menu.",
                ],
            },
        ],
        "video_label": "Screen recording: {}",
        "playing": "Playing. Pause {}",
        "paused": "Paused. Play {}",
        "ai_badge": "Requires the AI assistant",
        "more_h2": "Everything a family kitchen needs",
        "cards": [
            ("⏰", "Expiry at a glance",
             "Remembers quantity, location, owner and expiry date. Items that are expired, expiring soon or running low come first."),
            ("🛒", "Shopping list",
             "Items running low and ingredients a recipe needs are added for you. Back from the shop, tick them off and they go straight into stock."),
            ("✍️", "Add it all in one go",
             "Fill in the form, or let AI do it. Type a sentence, say it out loud, or photograph a receipt or the products themselves. AI turns it into a draft, and you confirm the whole batch at once."),
            ("📖", "About 370 home recipes",
             "About 370 home-style dishes from HowToCook, plus your own. Each one lists the steps, ingredients and equipment. Add the missing ingredients to the shopping list with one tap."),
            ("⭐", "Today's picks",
             "Recipes suggested from your stock and your kitchen equipment, using up food that expires soon first."),
            ("💡", "Explore recipes",
             "Say what you feel like for the next meal, with exact conditions or just a vague idea. AI matches existing recipes or creates new ones, which you can edit and save."),
            ("🍳", "Cooking mode",
             "Step-by-step instructions. Several dishes for one meal can share a cooking session, so you prep together and switch between them. Set timers from the recipe. When you finish, the ingredients used come out of stock."),
            ("👪", "A profile for everyone",
             "The household shares one set of data. Each member has a profile and can set a 4\u2011digit PIN."),
            ("🌏", "Three languages",
             "English, 日本語 and 简体中文. Recipes and units follow the language you choose, so 2\u00a0斤 shows as 2\u00a0jin (1000\u00a0g). What you type yourself stays as you wrote it."),
        ],
        "self_h2": "Prefer to host it yourself?",
        "self_p": (
            "The app talks to a small server that you run at home or in the "
            "cloud, and your family's data stays there. All you need is a Mac "
            "or Linux machine that runs Docker."
        ),
        "btn_quickstart": "Mac quick start",
        "flow": [("iPhone / iPad", "SwiftUI"), ("Caddy", "HTTPS"), ("FastAPI", "Python"),
                 ("MySQL", "Docker"), ("AI model", "optional")],
        "next_h2": "Coming next",
        "next": [
            "Personal accounts and spaces, creating a household and inviting family",
            "Today's menu and reactions shared across the family",
            "A wish list and a weekly meal plan",
            "Importing recipes from files and screenshots",
            "Saving dishes you ate out, with AI guessing how to make them",
        ],
        "faq_h2": "Questions",
        "faq": [
            ("When will it be on the App Store?",
             "Soon. The date will be announced on this page and on GitHub."),
            ("Is it free?",
             "The basic features of the App Store version are free forever. AI features need a subscription. Self-hosting is also free for personal, noncommercial use, with AI running on a provider you set up yourself."),
            ("Do I need AI?",
             "No. Stock, shopping, recipes and cooking all work without it. AI only helps with quick entry and recipe ideas."),
            ("Can I try it first?",
             "Yes. Build the app and choose the offline demo family on the welcome screen. No server is needed."),
            ("Which devices does it run on?",
             "iPhone and iPad with iOS 17 or later."),
        ],
        "cta_h2_html": "What's for dinner? Leave it to the app.",
        "footer_license_html": (
            f'Source available under the <a href="{LICENSE}">PolyForm Noncommercial '
            "License 1.0.0</a>. Free for personal, noncommercial use. Commercial "
            "use needs permission."
        ),
        "footer_recipes_html": (
            f'Recipes from <a href="{HOWTOCOOK}">HowToCook</a> (The Unlicense). The '
            "Japanese and English versions are machine translations and have not "
            "been reviewed by a person."
        ),
        "footer_photos_html": (
            "Demo dish photos from Wikimedia Commons. Authors and licences are "
            f'listed in <a href="{CREDITS}">ios/CREDITS.md</a>.'
        ),
    },
    "ja": {
        "lang": "ja",
        "dir": "ja/",
        "title": "Stock Manager｜家族の在庫・買い物リスト・レシピをひとつに",
        "description": (
            "Stock Manager は iPhone・iPad 向けのネイティブアプリです。家族全員で同じ在庫、"
            "レシピ、買い物リストを共有します。在庫管理、レシピの提案、買い物リスト、"
            "調理のガイドが一つのアプリにそろっています。"
        ),
        "nav_label": "言語",
        "eyebrow": "iPhone・iPad 対応",
        "h1_html": "朝ごはん、お昼、<em>夜ごはん</em>。<span class=\"nb\">何にする？</span>",
        "lead": (
            "家にあるもの、作れるもの、食べたいもの。全部ここにあります。"
            "材料が足りない？作り方が分からない？家族の意見を聞きたい？おまかせください。"
        ),
        "btn_app": "iPhone・iPad 版を入手",
        "btn_app_badge": "近日公開",
        "soon": "App Store で近日公開予定です。|お楽しみに！",
        "btn_self": "GitHub でセルフホスト",
        "chips": ["牛乳の期限は明日まで", "買い物リストに追加", "今夜は肉じゃが"],
        "hero_alt": "ホーム画面：先に対応が必要なものと今日の献立",
        "demo_h2": "使い方を見てみる",
        "demo_sub": "アプリ内蔵のデモ家族で、実際に操作した様子を録画しました。",
        "demos": [
            {
                "clip": "shopping",
                "kicker": "買い物",
                "h3": "チェックするだけで、在庫に入る。",
                "steps": [
                    "足りない食材や残りわずかなものは、自動で買い物リストに入ります。",
                    "お店では、買ったものにチェック。",
                    "家に帰ったら数量と期限を確認して、まとめて在庫に登録。",
                ],
            },
            {
                "clip": "recs",
                "kicker": "今日のおすすめ",
                "h3": "今あるもので、何が作れる？",
                "steps": [
                    "ホームに、今の在庫ですぐ作れる料理が並びます。",
                    "期限の近い食材を使い切れる料理ほど、先に表示されます。",
                    "朝食・昼食・夕食の献立にそのまま追加。食事ごとに、すべてのおすすめも見られます。",
                ],
            },
            {
                "clip": "menu",
                "kicker": "今日の献立",
                "h3": "今夜のごはんは、みんなで決める。",
                "steps": [
                    "レシピを開けば、家にある食材と足りない食材がひと目でわかります。",
                    "朝食・昼食・夕食の献立に追加。",
                    "家族それぞれが「食べたい」「指定なし」「今回はパス」で気持ちを伝えます。",
                ],
            },
            {
                "clip": "cook",
                "kicker": "調理",
                "h3": "手順どおりに作るだけ。在庫は自動で更新。",
                "steps": [
                    "下ごしらえリストは、冷蔵庫・冷凍庫・戸棚など保管場所ごとに表示。",
                    "使った量を確認すると、在庫から自動で引かれます。",
                    "大きな文字で一手順ずつ。タイマーが必要な手順は、タップひとつで開始できます。",
                ],
            },
            {
                "clip": "ai",
                "ai": True,
                "kicker": "AIで在庫に登録",
                "h3": "話すか撮るだけ。入力は AI に任せる。",
                "steps": [
                    "文章を書く、買ったものを話す、レシートや商品を撮る。組み合わせても使えます。",
                    "AI がまとめて1つのリストにし、数量、カテゴリ、期限まで下書きにします。",
                    "まとめて確認します。すでにある在庫とは合算して、一度に登録できます。",
                ],
            },
            {
                "clip": "explore",
                "ai": True,
                "kicker": "レシピを探す",
                "h3": "迷ったら、AI にアイデアをもらう。",
                "steps": [
                    "期限間近の食材をまとめて選ぶか、食べたいものを書きます。",
                    "手持ちの食材と調理器具に合わせて、3品を提案します。",
                    "気になる料理を展開すると、レシピの下書きに。そのまま保存も、今日の献立への追加もできます。",
                ],
            },
        ],
        "video_label": "操作画面の録画：{}",
        "playing": "再生中。{}を一時停止",
        "paused": "一時停止中。{}を再生",
        "ai_badge": "AIアシスタントをオンにして利用",
        "more_h2": "家族の台所に必要なものを、ひとつに",
        "cards": [
            ("⏰", "期限がひと目でわかる",
             "数量、保管場所、持ち主、期限を記録します。期限切れ・期限間近・残りわずかのものを先に知らせます。"),
            ("🛒", "買い物リスト",
             "残りわずかなものやレシピに足りない食材が自動で入ります。買い物から帰ったら、チェックを入れるだけで在庫に入ります。"),
            ("✍️", "まとめて登録",
             "フォームに入力するか、AI でまとめて登録します。文章を入力する、話しかける、レシートや商品を撮る。AI が下書きにまとめ、確認して一度に登録します。"),
            ("📖", "家庭料理レシピ約370品",
             "HowToCook の家庭料理 約 370 品と、自分のレシピ。手順、材料、必要な調理器具を表示します。足りない材料はワンタップで買い物リストへ。"),
            ("⭐", "今日のおすすめ",
             "在庫と家にある調理器具から、期限の近い食材を優先して使うレシピを提案します。"),
            ("💡", "レシピを探す",
             "次の食事に食べたいものを伝えます。条件をはっきり書いても、ぼんやりしたイメージでも大丈夫です。AI が既存のレシピから探すか新しく考え、編集して保存できます。"),
            ("🍳", "調理モード",
             "手順ごとに案内します。一食分の複数の料理をまとめて調理モードに入れ、下ごしらえをまとめたり、料理を切り替えたりできます。レシピに合わせてタイマーを設定でき、作り終えたら使った分を在庫から差し引きます。"),
            ("👪", "家族それぞれのプロフィール",
             "家族で一つのデータを共有します。メンバーごとにプロフィールがあり、4\u00a0桁の PIN も設定できます。"),
            ("🌏", "3つの言語",
             "日本語・English・简体中文。言語を切\u2060り\u2060替\u2060え\u2060る\u2060と、レシピと単位もその言語になります。自分で入力した内容はそのままです。"),
        ],
        "self_h2": "自分のサーバーで動かしたい方へ",
        "self_p": (
            "アプリは、自宅やクラウドで動かす小さなサーバーとつながります。家族のデータは"
            "そのサーバーに保存されます。Docker が動く Mac または Linux があれば始められます。"
        ),
        "btn_quickstart": "Mac クイックスタート（英語）",
        "flow": [("iPhone / iPad", "SwiftUI"), ("Caddy", "HTTPS"), ("FastAPI", "Python"),
                 ("MySQL", "Docker"), ("AI モデル", "任意")],
        "next_h2": "これから追加予定",
        "next": [
            "個人アカウントと個人スペース、家族の作成と招待",
            "今日の献立とリアクションの家族間での共有",
            "食べたいものリストと 1 週間の献立計画",
            "ファイルやスクリーンショットからのレシピ取り込み",
            "外で食べた料理の記録と、AI による作り方の推測",
        ],
        "faq_h2": "よくある質問",
        "faq": [
            ("App Store ではいつ公開されますか？",
             "近日公開予定です。公開日が決まったら、このページと GitHub でお知らせします。"),
            ("料金はかかりますか？",
             "App Store 版の基本機能はずっと無料です。AI 機能はサブスクリプションが必要です。個人・非商用でのセルフホストも無料で、AI は自分で設定したサービスを使います。"),
            ("AI は必須ですか？",
             "いいえ。在庫、買い物、レシピ、調理はすべて AI なしで使えます。AI はかんたん登録と献立のアイデア出しを手伝う機能です。"),
            ("先に試してみることはできますか？",
             "はい。アプリをビルドして、最初の画面でオフラインのデモ家族（佐藤家）を選んでください。サーバーは必要ありません。"),
            ("対応している端末は？",
             "iOS 17 以降の iPhone と iPad です。"),
        ],
        "cta_h2_html": '今日のごはん、<span class="nb">おまかせください。</span>',
        "footer_license_html": (
            f'ソースコードは <a href="{LICENSE}">PolyForm Noncommercial License 1.0.0</a> '
            "で公開しています。個人・非商用の利用は無料です。商用利用には別途許可が必要です。"
        ),
        "footer_recipes_html": (
            f'レシピは <a href="{HOWTOCOOK}">HowToCook</a>（The Unlicense）より。'
            "日本語版と英語版は機械翻訳で、人による確認はまだ行っていません。"
        ),
        "footer_photos_html": (
            "デモの料理写真は Wikimedia Commons より。作者とライセンスは "
            f'<a href="{CREDITS}">ios/CREDITS.md</a> に記載しています。'
        ),
    },
    "zh": {
        "lang": "zh-CN",
        "dir": "zh/",
        "title": "Stock Manager：全家的库存、购物清单和菜谱，一个 App 搞定",
        "description": (
            "Stock Manager 是一个原生 iPhone / iPad App。全家共享同一份库存、菜谱和"
            "购物清单。库存管理、菜谱推荐、购物清单、烹饪指南，一个 App 解决。"
        ),
        "nav_label": "语言",
        "eyebrow": "支持 iPhone 和 iPad",
        "h1_html": "早饭、午饭、<em>晚饭</em>，<span class=\"nb\">吃什么？</span>",
        "lead": (
            "家里有的、能做的、想吃的，都在这\u2060里。"
            "缺材料？不会做？想\u2060问\u2060问\u2060家\u2060人？都\u2060帮\u2060你\u2060安\u2060排\u2060好。"
        ),
        "btn_app": "下载 iPhone / iPad 版",
        "btn_app_badge": "即将上线",
        "soon": "即将上线 App Store，敬请期待！",
        "btn_self": "在 GitHub 上自行部署",
        "chips": ["牛奶明天过期", "已加入购物清单", "今晚吃红烧肉"],
        "hero_alt": "首页：今天要先处理的东西和今日菜单",
        "demo_h2": "看看怎么用",
        "demo_sub": "以下是用 App 内置的演示家庭实际操作的录屏。",
        "demos": [
            {
                "clip": "shopping",
                "kicker": "购物",
                "h3": "勾一下，就入库。",
                "steps": [
                    "做菜缺的、快用完的，自动加进购物清单。",
                    "在超市，买到一样勾一样。",
                    "回到家，核对数量和保\u2060质\u2060期，一次全部入库。",
                ],
            },
            {
                "clip": "recs",
                "kicker": "今日推荐",
                "h3": "今天能做什么，打开就知道。",
                "steps": [
                    "首页直接列出用现有库存就能做的菜。",
                    "能用掉快过期食材的菜，排在前面。",
                    "一键加到早餐、午餐或晚餐，也能按餐别看全部推荐。",
                ],
            },
            {
                "clip": "menu",
                "kicker": "今日菜单",
                "h3": "今晚吃什么，全家一起定。",
                "steps": [
                    "打开菜谱，家里有什么、还缺什么一目了然。缺的一键加进清单。",
                    "加到早餐、午餐或晚餐。",
                    "每个人都能表态：想\u2060吃、都行、不想\u2060吃。",
                ],
            },
            {
                "clip": "cook",
                "kicker": "做饭",
                "h3": "跟着步骤做，库存自动扣。",
                "steps": [
                    "备菜清单按冰箱、冷冻、橱柜分好，照着拿就行。",
                    "确认用量后，自动从库存里扣掉。",
                    "大字号，一次一步。需要计时的步骤，点一下就开始倒计时。",
                ],
            },
            {
                "clip": "ai",
                "ai": True,
                "kicker": "AI 入库",
                "h3": "说一句、拍一张，剩下的交给 AI。",
                "steps": [
                    "打一句话、说出买了什么，再拍下小票和商品，可以混着用。",
                    "AI 合成一张清单，整理出数量、分类和保质期。",
                    "整批核对，已有的库存会合并，一次入库。",
                ],
            },
            {
                "clip": "explore",
                "ai": True,
                "kicker": "菜谱探索",
                "h3": "不知道做什么，就让 AI 出主意。",
                "steps": [
                    "一键带上快过期的食材，或者写下想吃什么。",
                    "按手头的食材和厨具，给出三道菜的灵感。",
                    "展开一道，就是完整的菜谱草稿。可以直接保存，也能加入今日菜单。",
                ],
            },
        ],
        "video_label": "操作录屏：{}",
        "playing": "正在播放。暂停{}",
        "paused": "已暂停。播放{}",
        "ai_badge": "需要开启 AI 助手",
        "more_h2": "一家人的厨房，需要的都在这里",
        "cards": [
            ("⏰", "保质期一眼看清",
             "记住数量、位置、归属、保质期。已过期、快过期、快用完的优先提示。"),
            ("🛒", "购物清单",
             "快用完的、做菜缺的，自动加入清单。从超市回来，勾掉就直接入库。"),
            ("✍️", "一键入库",
             "手动填写，或借助 AI 一键录入。打一句话、说一段话，或者拍下小票和商品，AI 整理成草稿，核对后一次入库。"),
            ("📖", "约 370 道家常菜",
             "内置 HowToCook 约 370 道家常菜，也可以自建菜谱。每道菜标出步骤、食材和所需厨具，缺的食材一键加入购物清单。"),
            ("⭐", "今日推荐",
             "根据库存和家里的厨具推荐菜谱，优先用掉快过期的食材。"),
            ("💡", "菜谱探索",
             "说说下一顿想吃什么，条件写清楚或模糊描述都可以。AI 匹配现有菜谱或生成新菜，可以编辑后保存。"),
            ("🍳", "烹饪模式",
             "按步骤提示。一顿饭的几道菜可以一起进入烹饪模式，统一备菜、来回切换。按菜谱设定时器，做完按用量扣库存。"),
            ("👪", "每人一个身份",
             "一个家庭共用一份数据，每位成员有自己的资料，可以设 4 位进入密码。"),
            ("🌏", "三种语言",
             "简体中文、日本語、English。切换语言后，菜谱和计量单位跟着变，例如「2\u00a0斤」在英文界面显示为 2\u00a0jin (1000\u00a0g)。你自己录入的内容保持原文。"),
        ],
        "self_h2": "想自己部署？",
        "self_p": (
            "App 连接一台你自己运行的小服务器，放在家里或云上都可以，全家的数据都保存在那里。"
            "有一台能跑 Docker 的 Mac 或 Linux 机器就能开始。"
        ),
        "btn_quickstart": "Mac 快速上手（英文）",
        "flow": [("iPhone / iPad", "SwiftUI"), ("Caddy", "HTTPS"), ("FastAPI", "Python"),
                 ("MySQL", "Docker"), ("AI 模型", "可选")],
        "next_h2": "即将推出",
        "next": [
            "个人账号和独立空间，创建家庭、邀请家人加入",
            "今日菜单和表态在全家同步",
            "想吃清单和一周菜单计划",
            "导入菜谱（文件、截图）",
            "记录在外面吃到的美食，并可用 AI 猜测做法",
        ],
        "faq_h2": "常见问题",
        "faq": [
            ("什么时候上架 App Store？",
             "即将上线。确定日期后，会在这个页面和 GitHub 上公布。"),
            ("收费吗？",
             "App Store 版的基础功能永久免费，AI 功能需要订阅。个人、非商业用途自行部署也免费，AI 功能使用你自己配置的服务商。"),
            ("一定要用 AI 吗？",
             "不用。库存、购物、菜谱、做饭都不依赖 AI。AI 只负责快速录入和出菜谱点子。"),
            ("能先试试吗？",
             "可以。构建 App 后，在欢迎页选择离线的演示家庭「林家小厨」，不需要服务器。"),
            ("支持哪些设备？",
             "iOS 17 及以上的 iPhone 和 iPad。"),
        ],
        "cta_h2_html": '今天吃什么，<span class="nb">交给它。</span>',
        "footer_license_html": (
            f'源代码以 <a href="{LICENSE}">PolyForm Noncommercial License 1.0.0</a> '
            "公开。个人及非商业用途免费，商业用途需要另行获得许可。"
        ),
        "footer_recipes_html": (
            f'菜谱来自 <a href="{HOWTOCOOK}">HowToCook</a>（The Unlicense）。'
            "日文和英文版本是机器翻译，还没有人工校对。"
        ),
        "footer_photos_html": (
            "演示菜品照片来自 Wikimedia Commons，作者和许可见 "
            f'<a href="{CREDITS}">ios/CREDITS.md</a>。'
        ),
    },
}

LANG_NAMES = [("en", "English", ""), ("ja", "日本語", "ja/"), ("zh", "中文", "zh/")]
CLIP = {"en": "en", "ja": "ja", "zh": "zh"}

FAVICON = (
    "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 100 100'%3E"
    "%3Crect width='100' height='100' rx='24' fill='%23c0502e'/%3E%3Ctext x='50' y='68' "
    "font-size='56' text-anchor='middle' fill='white' font-family='sans-serif' "
    "font-weight='700'%3ES%3C/text%3E%3C/svg%3E"
)


def v(path: str) -> str:
    """Return a site path with a content hash, so caches pick up new files."""
    digest = hashlib.sha256((SITE / path).read_bytes()).hexdigest()[:10]
    return f"{path}?v={digest}"


def e(text: str) -> str:
    """Escape plain copy for HTML."""
    return html.escape(text, quote=True)


def buttons(c: dict, base: str, idx: str) -> str:
    """The two download buttons and the coming-soon message."""
    return f"""<div class="cta">
          <button type="button" class="btn primary js-soon">
            <svg class="apple" viewBox="0 0 17 20" aria-hidden="true"><path d="M14.1 10.6c0-2.6 2.1-3.8 2.2-3.9-1.2-1.8-3.1-2-3.7-2-1.6-.2-3.1.9-3.9.9-.8 0-2-.9-3.4-.9-1.7 0-3.3 1-4.2 2.6-1.8 3.1-.5 7.8 1.3 10.3.9 1.2 1.9 2.6 3.2 2.6 1.3-.1 1.8-.8 3.3-.8 1.6 0 2 .8 3.4.8 1.4 0 2.3-1.3 3.1-2.5 1-1.4 1.4-2.8 1.4-2.9 0 0-2.7-1-2.7-4.2zM11.6 3c.7-.9 1.2-2 1-3.2-1 0-2.2.7-3 1.5-.6.7-1.2 1.9-1 3.1 1.1.1 2.3-.6 3-1.4z"/></svg>
            <span>{e(c["btn_app"])}</span>
            <span class="badge">{e(c["btn_app_badge"])}</span>
          </button>
          <a class="btn ghost" href="{REPO}">
            <svg class="gh" viewBox="0 0 16 16" aria-hidden="true"><path d="M8 0C3.6 0 0 3.6 0 8c0 3.5 2.3 6.5 5.5 7.6.4.1.5-.2.5-.4v-1.4c-2.2.5-2.7-1-2.7-1-.4-.9-.9-1.2-.9-1.2-.7-.5.1-.5.1-.5.8.1 1.2.8 1.2.8.7 1.3 1.9.9 2.4.7.1-.5.3-.9.5-1.1-1.8-.2-3.6-.9-3.6-4 0-.9.3-1.6.8-2.1-.1-.2-.4-1 .1-2.1 0 0 .7-.2 2.2.8.6-.2 1.3-.3 2-.3s1.4.1 2 .3c1.5-1 2.2-.8 2.2-.8.4 1.1.2 1.9.1 2.1.5.6.8 1.3.8 2.1 0 3.1-1.9 3.7-3.6 3.9.3.3.6.8.6 1.5v2.2c0 .2.1.5.6.4C13.7 14.5 16 11.5 16 8c0-4.4-3.6-8-8-8z"/></svg>
            <span>{e(c["btn_self"])}</span>
          </a>
        </div>"""


def demo_rows(c: dict, lang: str, base: str) -> str:
    rows = []
    for i, d in enumerate(c["demos"]):
        steps = "".join(f"<li>{e(s)}</li>" for s in d["steps"])
        name = f"{CLIP[lang]}-{d['clip']}"
        flip = " flip" if i % 2 else ""
        # 需要开启 AI 助手的功能，在标签旁加一枚提示
        badge = (f'<span class="ai-badge"><span aria-hidden="true">✦</span> {e(c["ai_badge"])}</span>'
                 if d.get("ai") else "")
        rows.append(f"""
      <div class="demo{flip} reveal">
        <div class="demo-copy">
          <div class="tags"><span class="kicker">{e(d["kicker"])}</span>{badge}</div>
          <h3>{e(d["h3"])}</h3>
          <ol class="steps">{steps}</ol>
        </div>
        <div class="device">
          <video id="clip-{name}" class="js-clip" muted loop playsinline preload="none" disablepictureinpicture disableremoteplayback x-webkit-airplay="deny"
            poster="{base}{v(f'media/{name}.jpg')}" width="540" height="1174"
            aria-label="{e(c["video_label"].format(d["h3"]))}">
            <source src="{base}{v(f'media/{name}.mp4')}" type="video/mp4">
          </video>
          <button class="clip-toggle" type="button" aria-controls="clip-{name}"
            aria-label="{e(c["paused"].format(d["h3"]))}"
            data-paused="{e(c["paused"].format(d["h3"]))}"
            data-playing="{e(c["playing"].format(d["h3"]))}"></button>
        </div>
      </div>""")
    return "".join(rows)


def page(lang: str) -> str:
    c = COPY[lang]
    base = "../" if c["dir"] else ""
    nav = "".join(
        f"<span aria-current=\"page\">{name}</span>" if code == lang
        else f'<a href="{base}{path}" hreflang="{COPY[code]["lang"]}">{name}</a>'
        for code, name, path in LANG_NAMES
    )
    alternates = "\n".join(
        f'  <link rel="alternate" hreflang="{COPY[code]["lang"]}" href="{base}{path or "./"}">'
        for code, _, path in LANG_NAMES
    )
    chips = "".join(
        f'<div class="chip c{i}"><span class="dot"></span>{e(t)}</div>'
        for i, t in enumerate(c["chips"], 1)
    )
    cards = "".join(
        f'<div class="card reveal"><div class="ico" aria-hidden="true">{ico}</div>'
        f"<h3>{e(h)}</h3><p>{e(p)}</p></div>"
        for ico, h, p in c["cards"]
    )
    flow_nodes = []
    for i, (name, small) in enumerate(c["flow"]):
        last = i == len(c["flow"]) - 1
        if i:
            flow_nodes.append(f'<span class="arrow" aria-hidden="true">{"⇢" if last else "→"}</span>')
        cls = "node opt" if last else "node"
        flow_nodes.append(f'<div class="{cls}">{e(name)}<small>{e(small)}</small></div>')
    nexts = "".join(f"<li>{e(t)}</li>" for t in c["next"])
    faqs = "".join(
        f"<details class=\"reveal\"><summary>{e(q)}</summary><p>{e(a)}</p></details>"
        for q, a in c["faq"]
    )
    return f"""<!doctype html>
<html lang="{c["lang"]}">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{e(c["title"])}</title>
  <meta name="description" content="{e(c["description"])}">
  <meta property="og:type" content="website">
  <meta property="og:title" content="{e(c["title"])}">
  <meta property="og:description" content="{e(c["description"])}">
  <meta name="theme-color" content="#c0502e">
{alternates}
  <link rel="icon" href="{FAVICON}">
  <link rel="stylesheet" href="{base}{v('style.css')}">
  <script>document.documentElement.classList.add("js")</script>
</head>
<body>
  <header class="top wrap">
    <a class="brand" href="./"><span class="brand-mark" aria-hidden="true">S</span>Stock Manager</a>
    <nav class="lang" aria-label="{e(c["nav_label"])}">{nav}</nav>
  </header>

  <main>
    <section class="hero wrap">
      <div class="hero-copy">
        <p class="eyebrow">{e(c["eyebrow"])}</p>
        <h1>{c["h1_html"]}</h1>
        <p class="lead">{e(c["lead"])}</p>
        {buttons(c, base, "top")}
      </div>
      <div class="hero-visual">
        <div class="device tilt">
          <img src="{base}{v(f'media/{CLIP[lang]}-home.webp')}" width="590" height="1283" alt="{e(c["hero_alt"])}">
        </div>
        <div class="chips" aria-hidden="true">{chips}</div>
      </div>
    </section>

    <section class="demos wrap" id="how">
      <h2 class="reveal">{e(c["demo_h2"])}</h2>
      <p class="sub reveal">{e(c["demo_sub"])}</p>
      {demo_rows(c, lang, base)}
    </section>

    <section class="more wrap">
      <h2 class="reveal">{e(c["more_h2"])}</h2>
      <div class="grid">{cards}</div>
    </section>

    <section class="self wrap">
      <div class="panel reveal">
        <h2>{e(c["self_h2"])}</h2>
        <p>{e(c["self_p"])}</p>
        <div class="flow">{"".join(flow_nodes)}</div>
        <div class="cta">
          <a class="btn primary" href="{REPO}">{e(c["btn_self"])}</a>
          <a class="btn ghost" href="{QUICKSTART}">{e(c["btn_quickstart"])}</a>
        </div>
      </div>
    </section>

    <section class="next wrap">
      <h2 class="reveal">{e(c["next_h2"])}</h2>
      <ul class="next-list reveal">{nexts}</ul>
    </section>

    <section class="faq wrap">
      <h2 class="reveal">{e(c["faq_h2"])}</h2>
      {faqs}
    </section>

    <section class="final wrap">
      <div class="final-band reveal">
        <h2>{c["cta_h2_html"]}</h2>
        {buttons(c, base, "bottom")}
      </div>
    </section>
  </main>

  <footer class="wrap">
    <p>{c["footer_license_html"]}</p>
    <p>{c["footer_recipes_html"]}</p>
    <p>{c["footer_photos_html"]}</p>
    <p><a href="{REPO}">github.com/AnthonySUx/stock_manager</a></p>
  </footer>
  <div class="toast" role="status" aria-live="polite" data-text="{e(c["soon"])}"></div>
  <script src="{base}{v('site.js')}" defer></script>
</body>
</html>
"""


def main() -> None:
    for lang, data in COPY.items():
        out = SITE / data["dir"] / "index.html"
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(page(lang), encoding="utf-8")
        print(f"wrote {out.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
