<div align="center">

# Stock Manager

**家里有什么、今天吃什么、还缺什么，一家人一起看。**

[English](README.md) · [日本語](README.ja.md) · 简体中文

[在 Mac 上运行（英文）](docs/app/mac-quickstart.md) · [文档（英文）](docs/app.md)

</div>

<p align="center">
  <img src="docs/assets/screens/zh-home.webp" width="200" alt="首页：今天要先处理的东西和今日菜单">
  <img src="docs/assets/screens/zh-inventory.webp" width="200" alt="按过期时间分组的库存">
  <img src="docs/assets/screens/zh-shopping.webp" width="200" alt="带补货建议的购物清单">
  <img src="docs/assets/screens/zh-recipe.webp" width="200" alt="菜谱详情：哪些食材在家、哪些快过期">
</p>

Stock Manager 由一个原生 iPhone / iPad App 和一台自己部署的小服务器组成。家里登录一次，所有成员看到的是同一份库存、购物清单和菜谱。

## 能做什么

- **库存**：记数量、位置、归谁、过期日。已过期、快过期、快用完的排在最前面。
- **AI 入库**：打一句话、说一段话或拍一张小票，服务器整理成草稿，核对后一次入库。
- **购物**：做菜缺的食材、快用完的东西会自动进清单。勾掉买到的东西，直接进库存。
- **菜谱**：内置 [HowToCook](https://github.com/Anduin2017/HowToCook) 约 370 道家常菜，也可以自建菜谱。每道菜都标出家里有什么、还缺什么。
- **今天能做什么**：优先推荐能用掉快过期食材的菜，并按家里的厨具筛选。
- **探索**：说说想吃什么，AI 给出几个菜的灵感，喜欢的可以存成菜谱草稿。
- **做饭模式**：一步一步看，可以同时开几个计时。做完按用量扣库存。
- **家庭**：一个家庭账号，每个成员有自己的资料，可以设 4 位进入密码。还有今日菜单、表态和家里动态。
- **三种语言**：简体中文、日本語、English。单位也会翻译，例如「2 斤」在英文界面显示为 `2 jin (1000 g)`。自己输入的名字保持原样。

想先看看？在欢迎页选择离线的演示家庭「林家小厨」。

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
- **AI**：可选。AI 入库、探索和语音输入需要在服务器上配置模型接口，其余功能不需要。

## 开始使用

| 想做的事 | 怎么做 |
|---|---|
| 使用 App | 计划上架 App Store。在那之前可以自己构建，先试试离线的演示家庭。 |
| 给自己家部署 | 从源码构建 App，运行自己的服务器；要用 AI 就自备 AI 服务商。先看 [Mac quick start](docs/app/mac-quickstart.md)，长期运行看 [Production deployment](docs/app/deploy.md)。仅限个人、非商业用途（见[许可证](#许可证)）。 |
| 参与开发 | [Mac quick start](docs/app/mac-quickstart.md)、[Server configuration](docs/app/setup.md)、[ios/README.md](ios/README.md) |

部署文档是英文的。App Store 版不会连接自建服务器；自己部署需要用本仓库构建 iOS App。

## 状态

这是一个个人项目，一家人每天都在用。遇到问题欢迎开 issue。目前不接受外部代码贡献（见 [CONTRIBUTING.md](CONTRIBUTING.md)）。

## 许可证

源代码以 [PolyForm Noncommercial License 1.0.0](LICENSE.md) 公开。个人及其他非商业用途（比如给自己家用）可以使用、修改和分享。出售，或用于收费产品、服务，需要作者另行许可。

这不是 OSI 认可的开源许可证。

## 致谢

第三方内容遵循各自的许可：

- 菜谱：[HowToCook](https://github.com/Anduin2017/HowToCook)（Anduin2017 及贡献者，The Unlicense）。日文和英文版本是机器翻译，还没有人工校对。
- 演示菜品照片来自 Wikimedia Commons（CC0、CC BY、CC BY-SA），作者和许可见 [ios/CREDITS.md](ios/CREDITS.md)。
