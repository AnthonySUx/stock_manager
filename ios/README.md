# Stock Manager iOS

原生 SwiftUI 客户端，最低支持 iOS 17，兼容 iPhone 与 iPad，没有第三方依赖。后端是本仓库的 FastAPI 服务。

> **2026-11：客户端已换成重新设计的版本。**
> - **已能读取家庭服务器的数据**：成员（含 4 位进入密码）、分类、库存、购物清单、菜谱、提醒天数和厨具。
> - **库存和购物清单已能写回服务器**：加、改、删、用掉、扔掉、改日期，购物清单的加、改、删、勾选、入库（买少了可以选差额留不留）。
> - **做饭扣库存和自建菜谱也能写回**：开始做饭并确认扣库存时，按每道菜记一次「做过」（「不扣库存，只看步骤」不算做过）；自建菜谱可以新建、修改、删除（分类要选服务器的 10 个之一，导入的菜谱要先复刻再改）。
> - **设置和成员也能写回**：提醒天数、时区、厨具（只记烤箱、空气炸锅等特殊厨具）、分类管理（新建、改名、「进菜谱」开关、删除），成员的添加、改名改颜色、移除（服务器上是归档），自己的进入密码（设、改、取消，由服务器校验现在的密码）。
> - **AI 入库接上了服务器**：文字、语音（录音上传转文字）、小票和商品照片（压缩后上传，一次最多 8 张）都由服务器的 AI 识别，确认时一次建好所有库存，AI 认出是购物清单上的东西会顺手勾掉。服务器没开的方式（看图、语音转文字）不显示；服务器完全没配 AI 时，入口会说明要在服务器上配置。
> - **AI 探索也接上了服务器**：灵感由服务器一条一条推过来；AI 想到的是家里已有的菜谱时直接「看菜谱」，否则可以展开成菜谱草稿，原样保存时服务器会记成 AI 草稿保存的。
> - **菜谱封面用服务器上的照片**：服务器给菜谱设了封面就显示（带家庭令牌取图，列表用小图），没有封面时用文字封面。在手机上给菜谱拍的封面还只存在这台设备上。
> - **和旧版对齐**：导入的菜谱复刻时走服务器的复刻接口（服务器记得是从哪道菜复刻来的）；扣库存确认页可以写做饭笔记，随做饭记录存到服务器；导入菜谱的详情页显示出处、许可和原文链接；分类管理里可以设每个分类的默认保质期，新增库存选了分类就按它预填过期日。
> - 连服务器时不提供：转让管理权、解散 / 退出家庭、删除全部数据（服务器上没有「创建者」，清空全家数据不该是手机上的一个按钮）。分类拖动排序、补货阈值、厨具的数量和备注只存在这台设备上。
> - 今日菜单、表态、做饭进度、购物分类目前只存在这台设备上。
> - 也可以选「先看看：进入演示家庭」，用内置的示例家庭「林家小厨」。
> - 写回接通之前，日常记账请继续用手机上已安装的旧版。新版 Debug 包的 bundle id 是 `com.stockmanager.native.dev`，可以和旧版同时安装。
> - 旧版代码在 git 历史里（本次替换之前的提交）。

设计规范见 [DESIGN.md](DESIGN.md)，状态说明见 [STATE_MACHINES.md](STATE_MACHINES.md)，图片署名见 [CREDITS.md](CREDITS.md)。

## 运行

1. 打开 `ios/StockManager.xcodeproj`，选 `StockManager` scheme 和一台 iOS 17 以上的模拟器，按 `Command-R`。
2. 先按仓库根目录的 README 启动 MySQL 和后端（数据库要升级到最新：`alembic upgrade head`，成员功能需要 0011 之后的迁移）。
3. 首次启动选「连接家里的服务器」：
   - 地址：模拟器填 `http://localhost:8000`，真机填 Mac 的局域网地址加 `:8000`。会自动补上 `/api`。
   - 家庭令牌：`.env` 里的 `API_TOKEN`。
4. 连上后选自己是谁。设了进入密码的成员要输 4 位数字，由服务器校验；服务器上还没有成员时，先添加一个。
5. 之后再打开会自动连接，记住的成员直接进。设置 → 服务器连接 可以立即刷新或断开。首页下拉也能刷新。

只想看界面时，首次启动选「先看看：进入演示家庭」。

## 目录

```
StockManager/
  App/          入口、Tab 与路由、AppInfo（名字和版本只在这里定义）
  Design/       色卡、字体、间距、动效、共享组件、菜品图与文字封面
  Model/        App 的数据模型、食材匹配
  Store/        AppStore（唯一数据源）、演示数据、做饭进度、AI 任务
  Networking/   后端客户端、接口结构、后端 ↔ App 的转换、服务器连接、AI 入库和语音接口
  Media/        录音（16 kHz WAV）、照片压缩、服务器菜谱封面的取图缓存
  Features/     各页面：首页、库存、购物、菜谱、做饭、今日菜单、设置
StockManagerTests/   单元测试：转换、日期、编码、客户端（URLProtocol 打桩）
Supporting/Info.plist  构建设置写不了的 Info.plist 项（局域网 HTTP）
Config/              Debug / Release xcconfig；本机签名放 Local.xcconfig
```

## 本机签名配置

模拟器构建不需要 Apple Developer Team。真机运行时，把示例配置复制成只在本机保存的配置：

```bash
cp ios/Config/Local.xcconfig.example ios/Config/Local.xcconfig
```

打开 `ios/Config/Local.xcconfig`，把 `YOUR_TEAM_ID` 换成 Xcode 里显示的 Team ID。这个文件在 git 忽略里，所以共享工程里不会有个人 Team ID。

## 构建和测试

```bash
./scripts/build.sh build
```

```bash
./scripts/build.sh test       # 需要可用的 iOS 模拟器
```

测试默认使用 `iPhone 17`。如果本机没有这台模拟器，可以设置 `IOS_TEST_DESTINATION`，例如：

```bash
IOS_TEST_DESTINATION='platform=iOS Simulator,name=iPhone 17 Pro' ./scripts/build.sh test
```

## 安全与数据

- 服务器地址存在 `UserDefaults` 里。
- 家庭令牌存在钥匙串里（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），界面上不显示已保存的令牌。
- 演示数据只在内存里，重启后复原。

## 改名

正式名称还没定，暂用「Stock Manager」。改名时要改两处：`StockManager/App/AppInfo.swift` 里的 `displayName`，以及工程里的 `INFOPLIST_KEY_CFBundleDisplayName`。
