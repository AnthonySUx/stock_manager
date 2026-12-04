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
            "Know what's in the fridge, what's running out and what to cook "
            "tonight. Stock Manager keeps the whole family's pantry, shopping "
            "list and recipes in one app for iPhone and iPad."
        ),
        "nav_label": "Language",
        "eyebrow": "For iPhone and iPad",
        "h1_html": "Breakfast, lunch, <em>dinner</em>. What are we eating?",
        "lead": (
            "Stock Manager remembers what's in the fridge, fills the shopping "
            "list for you and suggests what to cook before food goes off. One "
            "app for the whole family."
        ),
        "btn_app": "Get it on iPhone & iPad",
        "btn_app_badge": "Coming soon",
        "soon": "Coming soon to the App Store.| Stay tuned!",
        "btn_self": "Self-host from GitHub",
        "hero_note": "Coming soon to the App Store. Want it now? Run it on your own server.",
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
                "clip": "menu",
                "kicker": "Today's menu",
                "h3": "Decide dinner together.",
                "steps": [
                    "Open a recipe to see what you have and what's missing.",
                    "Add it to breakfast, lunch or dinner.",
                    "Everyone can say “Want”, “Either way” or “Don't want”.",
                ],
                "note": (
                    "For now, the menu and votes stay on the device where they "
                    "were made. Sharing them with the whole family is coming soon."
                ),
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
        ],
        "video_label": "Screen recording: {}",
        "more_h2": "Everything a family kitchen needs",
        "cards": [
            ("⏰", "Expiry at a glance",
             "Expired, expiring and running-low items come first. Nothing gets forgotten at the back of the fridge."),
            ("✍️", "Add it in one sentence",
             "Type or say “two cartons of milk and a dozen eggs”, or snap a receipt. AI fills in the form, and you check it."),
            ("📖", "About 370 home recipes",
             "Built-in recipes from HowToCook, plus your own. Each one shows what you have and what you still need."),
            ("💡", "Ask for ideas",
             "Describe what you feel like, such as something sour in 15 minutes. Get a match from your recipes, or a new idea."),
            ("👪", "A profile for everyone",
             "One family, one set of data. Everyone picks their own profile, with an optional 4\u2011digit PIN."),
            ("🌏", "Three languages",
             "English, 日本語 and 简体中文. Recipes and units follow your language: 2 斤 shows as 2 jin (1000 g)."),
        ],
        "ai_note": "“Add it in one sentence” and “Ask for ideas” use AI. Both are optional and need an AI provider set up on the server.",
        "self_h2": "Prefer to host it yourself?",
        "self_p": (
            "The app talks to a small server that you run at home or in the "
            "cloud, and your family's data stays there. All you need is a Mac "
            "or Linux machine that runs Docker."
        ),
        "self_note": (
            "Self-hosting is free for personal, noncommercial use. The App "
            "Store version will not connect to self-hosted servers, so "
            "self-hosting means building the app from source."
        ),
        "btn_quickstart": "Mac quick start",
        "flow": [("iPhone / iPad", "SwiftUI"), ("Caddy", "HTTPS"), ("FastAPI", "Python"),
                 ("MySQL", "Docker"), ("AI model", "optional")],
        "next_h2": "Coming next",
        "next": [
            "Today's menu and votes shared with the whole family",
            "Personal accounts, family spaces and invitations",
            "A wish list and a weekly meal plan",
            "Recipe import from files and screenshots",
            "Notes on meals you ate out, with an AI guess at the recipe",
        ],
        "faq_h2": "Questions",
        "faq": [
            ("When will it be on the App Store?",
             "Soon. The date will be announced on this page and on GitHub."),
            ("Is it free?",
             "Self-hosting is free for personal, noncommercial use. Pricing for the App Store version will be announced at launch."),
            ("Do I need AI?",
             "No. Stock, shopping, recipes and cooking all work without it. AI only helps with quick entry and recipe ideas."),
            ("Can I try it first?",
             "Yes. Build the app and choose the offline demo family on the welcome screen. No server is needed."),
            ("Which devices does it run on?",
             "iPhone and iPad with iOS 17 or later."),
        ],
        "cta_h2_html": "Never wonder what's for dinner again.",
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
            "冷蔵庫に何があるか、何が足りないか、今夜は何を作るか。Stock Manager は"
            "家族みんなの在庫、買い物リスト、レシピをひとつにまとめる iPhone・iPad アプリです。"
        ),
        "nav_label": "言語",
        "eyebrow": "iPhone・iPad 対応",
        "h1_html": "朝ごはん、お昼、<em>夜ごはん</em>。<span class=\"nb\">何にする？</span>",
        "lead": (
            "冷蔵庫の中身を覚えて、足りないものは買い物リストへ。期限が近い食材を"
            "使えるレシピも提案します。家族みんなで使えるアプリです。"
        ),
        "btn_app": "iPhone・iPad 版を入手",
        "btn_app_badge": "近日公開",
        "soon": "App Store で近日公開予定です。|お楽しみに！",
        "btn_self": "GitHub でセルフホスト",
        "hero_note": "App Store 版は近日公開。今すぐ使いたい方は、自分のサーバーで動かせます。",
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
                "clip": "menu",
                "kicker": "今日の献立",
                "h3": "今夜のごはんは、みんなで決める。",
                "steps": [
                    "レシピを開けば、家にある食材と足りない食材がひと目でわかります。",
                    "朝食・昼食・夕食の献立に追加。",
                    "家族それぞれが「食べたい」「指定なし」「今回はパス」で気持ちを伝えます。",
                ],
                "note": (
                    "献立とリアクションは、今のところ操作した端末にだけ保存されます。"
                    "家族での共有は近日対応予定です。"
                ),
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
        ],
        "video_label": "操作画面の録画：{}",
        "more_h2": "家族の台所に必要なものを、ひとつに",
        "cards": [
            ("⏰", "期限がひと目でわかる",
             "期限切れ・期限間近・残りわずかのものを先に表示。冷蔵庫の奥で忘れられる食材がなくなります。"),
            ("✍️", "ひと言で登録",
             "「牛乳2本と卵1パック」と入力したり話しかけたり、レシートを撮ったりするだけ。AI が下書きを作り、確認して登録します。"),
            ("📖", "家庭料理レシピ約370品",
             "HowToCook の家庭料理レシピを内蔵。自分のレシピも追加できます。どのレシピも、家にあるものと足りないものを表示します。"),
            ("💡", "献立のアイデアを相談",
             "「15分でできる酸っぱいもの」のように食べたいものを伝えると、手持ちのレシピから選んだり、新しいアイデアを出したりします。"),
            ("👪", "家族それぞれのプロフィール",
             "データは家族でひとつ。メンバーは自分のプロフィールを選んで使い、4桁の PIN も設定できます。"),
            ("🌏", "3つの言語",
             "日本語・English・简体中文に対応。レシピも単位も、選んだ言語に合わせて表示します。"),
        ],
        "ai_note": "「ひと言で登録」と「献立のアイデアを相談」は AI を使う機能です。使わなくても構いません。使う場合は、サーバー側で AI サービスの設定が必要です。",
        "self_h2": "自分のサーバーで動かしたい方へ",
        "self_p": (
            "アプリは、自宅やクラウドで動かす小さなサーバーとつながります。家族のデータは"
            "そのサーバーに保存されます。Docker が動く Mac または Linux があれば始められます。"
        ),
        "self_note": (
            "個人・非商用の利用なら、無料でセルフホストできます。App Store 版はセルフホストの"
            "サーバーには接続できません。セルフホストする場合は、ソースコードからアプリをビルドしてください。"
        ),
        "btn_quickstart": "Mac クイックスタート（英語）",
        "flow": [("iPhone / iPad", "SwiftUI"), ("Caddy", "HTTPS"), ("FastAPI", "Python"),
                 ("MySQL", "Docker"), ("AI モデル", "任意")],
        "next_h2": "これから追加予定",
        "next": [
            "献立とリアクションを家族で共有",
            "個人アカウントと家族スペース、家族の招待",
            "食べたいものリストと1週間の献立計画",
            "ファイルやスクリーンショットからレシピを取り込み",
            "外で食べた料理を記録して、AI がレシピを推測",
        ],
        "faq_h2": "よくある質問",
        "faq": [
            ("App Store ではいつ公開されますか？",
             "近日公開予定です。公開日が決まったら、このページと GitHub でお知らせします。"),
            ("料金はかかりますか？",
             "個人・非商用でのセルフホストは無料です。App Store 版の料金は公開時にお知らせします。"),
            ("AI は必須ですか？",
             "いいえ。在庫、買い物、レシピ、調理はすべて AI なしで使えます。AI はかんたん登録と献立のアイデア出しを手伝う機能です。"),
            ("先に試してみることはできますか？",
             "はい。アプリをビルドして、最初の画面でオフラインのデモ家族を選んでください。サーバーは必要ありません。"),
            ("対応している端末は？",
             "iOS 17 以降の iPhone と iPad です。"),
        ],
        "cta_h2_html": 'もう<span class="nb">「今日なに作ろう」</span>で迷わない。',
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
            "冰箱里有什么、什么快用完了、今晚做什么。Stock Manager 把全家的库存、"
            "购物清单和菜谱放在一起，支持 iPhone 和 iPad。"
        ),
        "nav_label": "语言",
        "eyebrow": "支持 iPhone 和 iPad",
        "h1_html": "早饭、午饭、<em>晚饭</em>，<span class=\"nb\">吃什么？</span>",
        "lead": (
            "冰箱里有什么，它帮你记着。缺什么，自动加进购物清单。快过期的食材，"
            "它会优先推荐用得上的菜谱。全家人一起用。"
        ),
        "btn_app": "下载 iPhone / iPad 版",
        "btn_app_badge": "即将上线",
        "soon": "即将上线 App Store，敬请期待！",
        "btn_self": "在 GitHub 上自行部署",
        "hero_note": "App Store 版即将上线。现在就想用？可以部署在自己的服务器上。",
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
                "clip": "menu",
                "kicker": "今日菜单",
                "h3": "今晚吃什么，全家一起定。",
                "steps": [
                    "打开菜谱，家里有什么、还缺什么一目了然。缺的一键加进清单。",
                    "加到早餐、午餐或晚餐。",
                    "每个人都能表态：想\u2060吃、都行、不想\u2060吃。",
                ],
                "note": "目前今日菜单和表态只保存在当\u2060前设备上。全家同步即将推出。",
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
        ],
        "video_label": "操作录屏：{}",
        "more_h2": "一家人的厨房，需要的都在这里",
        "cards": [
            ("⏰", "保质期一眼看清",
             "已过期、快过期、快用完的排在最前面。冰箱角落里的食材，不会再被忘掉。"),
            ("✍️", "一句话入库",
             "打一句“两盒牛奶、一板鸡蛋”，或者直接说出来、拍张小票。AI 整理成草稿，你核对后入库。"),
            ("📖", "约 370 道家常菜",
             "内置 HowToCook 家常菜谱，也可以添加自己的菜谱。每道菜都标出家里有的和还缺的食材。"),
            ("💡", "不知道吃什么？问问它",
             "说说想吃什么，比如“15 分钟能做好的酸口菜”。它会从现有菜谱里挑，或者给你新点子。"),
            ("👪", "每人一个身份",
             "全家共用一份数据。每个人选自己的身份使用，还可以设 4 位密码。"),
            ("🌏", "三种语言",
             "简体中文、日本語、English。切换语言后，菜谱和计量单位也跟着变，比如「2 斤」在英文界面显示为 2 jin (1000 g)。"),
        ],
        "ai_note": "“一句话入库”和“问问它”用到 AI。这两项可以不用。要用的话，需要在服务器上配置 AI 服务。",
        "self_h2": "想自己部署？",
        "self_p": (
            "App 连接一台你自己运行的小服务器，放在家里或云上都可以，全家的数据都保存在那里。"
            "有一台能跑 Docker 的 Mac 或 Linux 机器就能开始。"
        ),
        "self_note": (
            "个人、非商业用途可以免费自行部署。App Store 版无法连接自建服务器，"
            "自行部署需要从源码构建 App。"
        ),
        "btn_quickstart": "Mac 快速上手（英文）",
        "flow": [("iPhone / iPad", "SwiftUI"), ("Caddy", "HTTPS"), ("FastAPI", "Python"),
                 ("MySQL", "Docker"), ("AI 模型", "可选")],
        "next_h2": "即将推出",
        "next": [
            "今日菜单和表态全家同步",
            "个人账号和家庭空间，邀请家人加入",
            "想吃清单和一周菜单计划",
            "从文件、截图导入菜谱",
            "记录在外面吃到的美食，用 AI 猜做法",
        ],
        "faq_h2": "常见问题",
        "faq": [
            ("什么时候上架 App Store？",
             "即将上线。确定日期后，会在这个页面和 GitHub 上公布。"),
            ("收费吗？",
             "个人、非商业用途自行部署是免费的。App Store 版的价格会在上线时公布。"),
            ("一定要用 AI 吗？",
             "不用。库存、购物、菜谱、做饭都不依赖 AI。AI 只负责快速录入和出菜谱点子。"),
            ("能先试试吗？",
             "可以。构建 App 后，在欢迎页选择离线的演示家庭，不需要服务器。"),
            ("支持哪些设备？",
             "iOS 17 及以上的 iPhone 和 iPad。"),
        ],
        "cta_h2_html": '<span class="nb">从此不再为</span><span class="nb">“吃什么”发愁。</span>',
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
        note = f'<p class="demo-note">{e(d["note"])}</p>' if d.get("note") else ""
        name = f"{CLIP[lang]}-{d['clip']}"
        flip = " flip" if i % 2 else ""
        rows.append(f"""
      <div class="demo{flip} reveal">
        <div class="demo-copy">
          <span class="kicker">{e(d["kicker"])}</span>
          <h3>{e(d["h3"])}</h3>
          <ol class="steps">{steps}</ol>
          {note}
        </div>
        <div class="device">
          <video class="js-clip" muted loop playsinline preload="none" disablepictureinpicture disableremoteplayback x-webkit-airplay="deny"
            poster="{base}{v(f'media/{name}.jpg')}" width="540" height="1174"
            aria-label="{e(c["video_label"].format(d["h3"]))}">
            <source src="{base}{v(f'media/{name}.mp4')}" type="video/mp4">
          </video>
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
        <p class="note">{e(c["hero_note"])}</p>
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
      <p class="fine reveal">{e(c["ai_note"])}</p>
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
        <p class="fine">{e(c["self_note"])}</p>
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
