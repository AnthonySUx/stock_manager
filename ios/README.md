# Stock Manager iOS

原生 SwiftUI 客户端，最低支持 iOS 17，兼容 iPhone 与 iPad，没有第三方依赖。后端是本仓库的 FastAPI 服务。

## 现状

连服务器时，下面这些都读写服务器：成员、分类、库存、购物清单（含备注照片、查重、入库）、菜谱（自建、复刻、封面照片、做过记录和做饭笔记）、设置（提醒天数、时区、厨具、语言）、AI 入库（文字、语音、小票和商品照片）和 AI 探索。服务器没开的 AI 能力不显示入口。

餐计划（#115）也读写服务器：首页「今日菜单」就是餐计划里今天的几顿，右上角日历按钮进「餐计划」，按 7 天翻看以前和以后，安排、改日子或餐次、加菜（菜谱或一句话）、调整顺序、写备注、跳过、删除，复制到别的空间。每道菜用投票表达意见：想吃、无所谓、不想吃，有人不想吃就是红灯，有人想吃且没人反对是绿灯，其余黄灯；只有还没做的饭能投票。原来的确认和驳回已经去掉，谁都能从菜单拿掉一道菜。从一顿饭开始做饭会带上这顿饭，菜都做完服务器把这顿记成做完了。

只存在这台设备上的：做饭进度和计时、购物分类、分类拖动排序、补货阈值、厨具的数量和备注。

连服务器时不提供：转让管理权、解散或退出家庭、删除全部数据。

每人用自己的邮箱账号登录（#208），这台设备可以同时登录几个账号，点一下就切换。家庭令牌、「我是谁」和进入密码已经去掉。每个账号有个人空间，也可以新建共享空间、用邀请码加入别人的空间；首页头像或 设置 › 空间与成员 可以切换空间，打开时进入上次用的空间。空间里的成员只能看，不能在 App 里添加或改别人，加入和离开都走空间。菜谱详情可以「复制到…」自己的另一个空间；库存详情可以把一部分或全部「移到其他空间」，全部移走后原空间只留购买记录。餐计划里的一顿饭也可以「复制到…」另一个空间。删掉的库存、购物项和菜谱放进 设置 › 最近删除，30 天内空间里的人都可以恢复；删除后点「撤销」也是从最近删除恢复同一条。服务器已经有心愿、在外吃过和家里动态的接口，App 还没有接入。

### 语言

设置 → 语言可以选跟随系统、简体中文、English、日本語，切换后立即生效。跟随系统时识别中文和日语，其他语言用英文。发给服务器的请求带上这个语言，AI 写的内容也用它。

- HowToCook 菜谱由服务器按语言返回译文（日文、英文是机器翻译）。
- 库存、购物清单里保存的单位按界面语言显示。「斤」「两」在日文和英文下附上克数，不做公制、英制换算。
- 自己输入的名字和位置不翻译。
- 界面文字都在 `Localizable.xcstrings`（源语言中文）。SwiftUI 里的字面量自动收集，代码里拼的文字用 `L("…")`，存成数据的中文（枚举原值、城市、厨具名）显示时用 `LD(…)`。

Debug 包的 bundle id 是 `com.stockmanager.native.dev`，可以和其他版本同时安装。

设计规范见 [DESIGN.md](DESIGN.md)，状态说明见 [STATE_MACHINES.md](STATE_MACHINES.md)，图片署名见 [CREDITS.md](CREDITS.md)。

## 运行

1. 按 [Mac quick start](../docs/app/mac-quickstart.md) 启动 MySQL 和后端。只看演示家庭可以跳过这一步。
2. 打开 `ios/StockManager.xcodeproj`，选 `StockManager` scheme 和一台 iOS 17 以上的模拟器，按 `Command-R`。
3. 首次启动选「注册新账号」或「登录」：
   - 地址：模拟器填 `http://localhost:8000`，真机填 Mac 的局域网地址加 `:8000`。会自动补上 `/api`。
   - 服务器开了邮件时，注册要先点「发送验证码」。开发环境 `EMAIL_DELIVERY=log` 时验证码写在后端日志里；`disabled` 时不用填。
4. 之后再打开会自动进入上次的账号和空间。首页左上角头像可以切换空间或账号；设置 › 空间与成员 可以新建共享空间、邀请别人、用邀请码加入、离开；设置 › 最近删除 可以恢复 30 天内删掉的东西；设置 › 账号 可以添加账号、退出。首页下拉可以刷新。

### 离线演示家庭

首次启动时可直接进入演示家庭。App 按界面正在使用的语言选择数据，App 内的语言设置优先。

| 语言 | 演示家庭 | 成员 | 宠物 |
| --- | --- | --- | --- |
| 简体中文 | 林家小厨 | 林晓、周屿、林妈妈、小满 | 猫「年糕」 |
| 日本語 | 佐藤家 | 佐藤 美咲、佐藤 健太、佐藤 和子、佐藤 はる | 猫「もち」 |
| English | The Parkers | Emily Parker、Daniel Parker、Linda Parker、Ellie Parker | Cat “Maple” |

演示家庭的登录页可以用 `demo@example.com` / `123456`，旧账号 `lin@example.com` 也能进同一个演示家庭。这些账号只存在于 App 里，不连服务器。每套演示数据中有一位成员设置了进入密码 `1234`。在演示家庭切换界面语言会重新生成数据并回到成员选择页。

本地建家时，默认分类和位置按当时的语言生成。选择示例数据会放入该语言的库存和菜谱，未选择时只带入内置菜谱。简体中文沿用原有 HowToCook 菜谱，日文和英文使用原创家常示例。切换界面语言后，已建立的家庭保留原有数据。

## 目录

```
StockManager/
  App/          入口、Tab 与路由、AppInfo（名字和版本只在这里定义）
  Design/       色卡、字体、间距、动效、共享组件、菜品图与文字封面
  Model/        App 的数据模型、食材匹配
  Store/        AppStore（唯一数据源）、演示数据、做饭进度、AI 任务
  Networking/   后端客户端、接口结构、后端 ↔ App 的转换、服务器连接、AI 入库和语音接口
  Media/        录音（16 kHz WAV）、照片压缩、服务器菜谱封面的取图缓存
  Features/     各页面：首页、库存、购物、菜谱、做饭、今日菜单和餐计划、设置
StockManagerTests/   单元测试：转换、日期、编码、客户端（URLProtocol 打桩）
Supporting/Info.plist  构建设置写不了的 Info.plist 项（局域网 HTTP）
Config/              Debug / Release xcconfig，本机签名放 Local.xcconfig
```

## 本机签名配置

模拟器构建不需要 Apple Developer Team。真机运行时，把示例配置复制成只在本机保存的配置：

```bash
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
```

打开 `ios/Config/Local.xcconfig`，把 `YOUR_TEAM_ID` 换成 Xcode 里显示的 Team ID。这个文件在 git 忽略里，所以共享工程里不会有个人 Team ID。

## 构建和测试

在仓库根目录运行：

```bash
./ios/scripts/build.sh build
```

```bash
./ios/scripts/build.sh test       # 需要可用的 iOS 模拟器
```

测试默认使用 `iPhone 17`。如果本机没有这台模拟器，可以设置 `IOS_TEST_DESTINATION`，例如：

```bash
IOS_TEST_DESTINATION='platform=iOS Simulator,name=iPhone 17 Pro' ./ios/scripts/build.sh test
```

## 安全与数据

- 这台设备上的账号列表（服务器地址、邮箱、名字、上次的空间）存在 `UserDefaults` 里。
- 每个账号的会话令牌单独存在钥匙串里（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`）。
- 密码只在设备上用来派生登录密钥（PBKDF2-HMAC-SHA256 + HKDF-SHA256，见 `docs/app/accounts.md`），密码和加密密钥都不保存、不发给服务器。
- 服务器说会话失效时，只删掉那个账号的令牌，回到登录页并填好邮箱。
- 演示数据只在内存里，重启后复原。

## 改名

正式名称还没定，暂用「Stock Manager」。改名时要改两处：`StockManager/App/AppInfo.swift` 里的 `displayName`，以及工程里的 `INFOPLIST_KEY_CFBundleDisplayName`。
