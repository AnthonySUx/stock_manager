# Stock Manager iOS

原生 SwiftUI 客户端，最低支持 iOS 17，兼容 iPhone 与 iPad，没有第三方依赖。后端是本仓库的 FastAPI 服务。

> **2026-11：客户端已换成重新设计的版本。**
> - 新版目前**用演示数据运行**：一个示例家庭「林家小厨」，有库存、购物清单、菜谱和今日菜单。
> - 读写家庭服务器的数据正在分阶段接入。设置 → 服务器连接已经可以测试连接、只读预览服务器上的数据。
> - 在接通之前，请继续使用手机上已安装的旧版。新版 Debug 包的 bundle id 是 `com.stockmanager.native.dev`，可以和旧版同时安装。
> - 旧版代码在 git 历史里（本次替换之前的提交）。

设计规范见 [DESIGN.md](DESIGN.md)，状态说明见 [STATE_MACHINES.md](STATE_MACHINES.md)，图片署名见 [CREDITS.md](CREDITS.md)。

## 运行

1. 打开 `ios/StockManager.xcodeproj`，选 `StockManager` scheme 和一台 iOS 17 以上的模拟器，按 `Command-R`。
2. 首次启动选「先看看：进入演示家庭」，或者用演示家庭账号登录（登录页上有「填入演示家庭账号」）。这个账号只存在于 App 里，不是服务器账号。
3. 要测试连接家庭服务器，先按仓库根目录的 README 启动 MySQL 和后端，然后进入 设置 → 数据与隐私 → 服务器连接：
   - 地址：模拟器填 `http://localhost:8000`，真机填 Mac 的局域网地址加 `:8000`。会自动补上 `/api`。
   - 家庭令牌：`.env` 里的 `API_TOKEN`。
   - 点「测试连接」，再点「预览服务器上的数据」。预览只读，不会写入任何数据。

## 目录

```
StockManager/
  App/          入口、Tab 与路由、AppInfo（名字和版本只在这里定义）
  Design/       色卡、字体、间距、动效、共享组件、菜品图与文字封面
  Model/        App 的数据模型、食材匹配
  Store/        AppStore（唯一数据源）、演示数据、做饭进度、AI 任务
  Networking/   后端客户端、接口结构、后端 ↔ App 的转换、服务器连接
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
