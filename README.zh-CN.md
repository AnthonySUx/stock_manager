<div align="center">

# Stock Manager

**早上吃什么？中午吃什么？晚上吃什么？人生三问，交给它。**

[English](README.md) · [日本語](README.ja.md) · 简体中文

[官网](https://www.mai678.com/zh/) · [在 Mac 上运行（英文）](docs/app/mac-quickstart.md) · [文档（英文）](docs/app.md)

</div>

<p align="center">
  <img src="docs/assets/screens/zh-home.webp" width="200" alt="首页：今天要先处理的东西和今日菜单">
  <img src="docs/assets/screens/zh-inventory.webp" width="200" alt="按过期时间分组的库存">
  <img src="docs/assets/screens/zh-shopping.webp" width="200" alt="带补货建议的购物清单">
</p>

<p align="center">
  <img src="docs/assets/screens/zh-recipe.webp" width="200" alt="菜谱详情：哪些食材在家、哪些快过期">
  <img src="docs/assets/screens/zh-explore.webp" width="200" alt="AI 用快过期的食材给出三道菜">
  <img src="docs/assets/screens/zh-ai.webp" width="200" alt="AI 把语音、小票和商品照片整理成一张入库清单">
</p>

家里有的、能做的、想吃的，都在这里。缺材料？不会做？想问问家人？都帮你安排好。

Stock Manager 是一个原生 iPhone / iPad App。App Store 版正在准备中，现在也可以用自己的服务器部署。全家共享同一份库存、菜谱和购物清单：库存管理、菜谱推荐、购物清单、烹饪指南，一个 App 解决。

## 为什么需要它

打开冰箱，晚上想吃的食材已经偷偷过期。<br>
买菜时雄心勃勃，做菜时脑袋空空。<br>
明知道快过期了，站在厨房却不知道做什么。<br>
家人说"随便吃点"，到底吃点什么？

这些烦恼交给 App：食材一键入库，保质期由它记住。菜谱按库存推荐，不用等到临期再苦思冥想。稀奇古怪的想法，AI 帮你变成靠谱的菜，就算只说"随便"，也能给你推荐。还想要什么，告诉我，App 会持续进化。

## 能做什么

- **库存管理**：记住数量、位置、归属、保质期。已过期、快过期、快用完的优先提示。
- **购物清单**：快用完的、做菜缺的，自动加入清单。从超市回来，勾掉就直接入库。
- **入库**：手动填写，或借助 AI 一键录入（AI 可以关闭）。打一句话、说一段话，或者拍下小票和商品，可以混着用。AI 整理成一张草稿，核对后一次入库。
- **菜谱**：内置 [HowToCook](https://github.com/Anduin2017/HowToCook) 约 370 道家常菜，也可以自建菜谱。每道菜标出步骤、食材和所需厨具，缺的食材一键加入购物清单。
- **今日推荐**：根据库存和家里的厨具推荐菜谱，优先用掉快过期的食材。
- **菜谱探索**：说说下一顿想吃什么，条件写清楚或模糊描述都可以。AI 匹配现有菜谱或生成新菜，可以编辑后保存。
- **烹饪模式**：按步骤提示。一顿饭的几道菜可以一起进入烹饪模式，统一备菜、来回切换。按菜谱设定时器，可以暂停。做完按用量扣库存。
- **家庭**：一个家庭共用一份数据，每位成员有自己的资料，可以设 4 位进入密码。还有今日菜单，可以点菜，对每道菜表态想吃、都行或不想吃。今日菜单、表态和家里动态目前只保存在这台设备上。
- **三种语言**：简体中文、日本語、English。切换语言后，菜谱和计量单位跟着变，例如「2 斤」在英文界面显示为 `2 jin (1000 g)`。你自己录入的内容保持原文。

想先看看？在欢迎页选择离线的演示家庭「林家小厨」。

## 正在做

- 个人账号和独立空间，创建家庭、邀请家人加入
- 今日菜单和表态在全家同步
- 想吃清单和一周菜单计划
- 导入菜谱（文件、截图）
- 记录在外面吃到的美食，并可用 AI 猜测做法

## 结构

```mermaid
flowchart LR
    App["iPhone / iPad<br/>SwiftUI"] -->|HTTPS| Caddy
    Caddy --> API["FastAPI"]
    API --> DB[("MySQL")]
    API -.->|可选| AI["兼容 OpenAI 的<br/>模型接口"]
```

- **iOS App**：SwiftUI，iOS 17 以上，无第三方依赖。见 [`ios/`](ios/README.md)。
- **服务器**：Python FastAPI + SQLAlchemy + Alembic，MySQL 跑在 Docker 里。正式部署时由 Caddy 提供 HTTPS。
- **AI**：入库和菜谱模块的可选功能。AI 入库、探索和语音输入需要在服务器上配置模型接口，其余功能不需要。

## 开始使用

| 想做的事 | 怎么做 |
|---|---|
| 使用 App | 即将上架 App Store。在那之前可以自己构建，先试试离线的演示家庭。 |
| 自行部署 | 从源码构建 App，运行在自己的服务器上。AI 功能需要自行配置 AI 服务商。详见 [Mac quick start](docs/app/mac-quickstart.md)，长期运行看 [Production deployment](docs/app/deploy.md)。仅限个人、非商业用途（见[许可证](#许可证)）。 |
| 参与开发 | [Mac quick start](docs/app/mac-quickstart.md)、[Server configuration](docs/app/setup.md)、[ios/README.md](ios/README.md) |

部署文档是英文的。App Store 版无法连接自建服务器，自己部署需要用本仓库构建 iOS App。

## 许可证

源代码以 [PolyForm Noncommercial License 1.0.0](LICENSE.md) 公开。个人及其他非商业用途（比如给自己家用）可以使用、修改和分享。出售，或用于收费产品、服务，需要作者另行许可。

这不是 OSI 认可的开源许可证。

## 致谢

第三方内容遵循各自的许可：

- 菜谱：[HowToCook](https://github.com/Anduin2017/HowToCook)（Anduin2017 及贡献者，The Unlicense）。日文和英文版本是机器翻译，还没有人工校对。
- 演示菜品照片来自 Wikimedia Commons（CC0、CC BY、CC BY-SA），作者和许可见 [ios/CREDITS.md](ios/CREDITS.md)。
