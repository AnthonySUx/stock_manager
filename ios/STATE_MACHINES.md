# 前端状态清单

这份文件说明 iOS 客户端的状态从哪里来、怎么变。修改流程、表单、导航或弹窗前，先看这里。

> 2026-11 起，客户端换成了重新设计的版本。旧版的状态原语（`LoadState`、`ActionState`、`AppSessionState` 等）见 git 历史。读写后端数据接入以后，这份文件随之更新。

## 数据来源

- **唯一数据源：** `AppStore`（`@Observable`，`Store/AppStore.swift` 和 `Store+*.swift`）。页面只读它、只通过它的方法改数据。
- **当前是演示数据：** 启动时从 `MockData` 生成，内存里保存，重启复原。
- **后端读写正在接入：**
  - `Networking/` 里已经有客户端（`APIClient`）、后端结构（`API.*`）、到 App 模型的转换（`RemoteMapper`）和连接状态（`ServerConnection`）；
  - 设置 → 服务器连接可以测试连接、只读预览服务器上的数据；
  - 还没有替换演示数据。

## App 壳层

| 状态 | 取值 | 说明 |
|---|---|---|
| `AppStore.phase` (`AppPhase`) | `auth → familySetup → profilePicker → main` | 未登录 → 新家庭设置 → 选成员（可要 4 位进入密码）→ 主界面 |
| `selectedTab` (`AppTab`) | 5 个 Tab | 每个 Tab 的导航路径单独存（`homePath` 等），切 Tab 不丢深度 |
| `sheet` (`SheetRoute?`) | 同一时间最多一个弹窗 | 所有弹窗都从 `SheetHost` 出来 |
| `toast` / `banner` | 有或无 | 操作结果 / 后台任务完成提醒，自动消失 |

## 写操作

- 所有写操作都走 `AppStore.commit(_:toast:_:)`。
- **断网时**（`simulateOffline`，以后是真实网络错误）：不执行改动，保留输入，提示原因并给「重试」。
- **成功时**：写入家里动态，按需弹 toast；可撤销的操作带「撤销」。

## 功能状态

- **服务器连接（`ServerConnection.State`）：** `notConfigured → checking → connected(version, AI 能力) / failed(原因)`。
  - 先查 `/health`（不带令牌），再查 `/settings`（验令牌），最后查 `/capabilities`。
  - 三步都过才把地址存进 UserDefaults、令牌存进钥匙串。
  - 只读预览单独有 `previewing` 和 `previewError`。
- **做饭进度（`CookSession`）：**
  - 确认扣库存后开始，用户点「完成这顿饭 / 完成」或「放弃」才结束；
  - 中途关掉算暂停，首页「接着做」里可以继续；
  - 扣过的库存不回滚。
  - 注意：GitHub #113 定的是「离开做饭模式就丢弃」，两者口径冲突，待定。
- **AI 任务（`AITaskState`，`Store/AITasks.swift`）：**
  - 入库识别分三个阶段：`input → parsing → review`；
  - 解析在后台进行，离开页面不中断，完成后用横幅提醒；
  - 探索（想菜 / 写草稿）同样在后台。
  - 没做完的都出现在首页「接着做」：真没做完 =「继续」，做完等人看 =「查看」，失败 =「重试」。
- **加库存填到一半（`itemDraft`）：** 关掉表单时保存草稿，从「接着做」恢复。
- **首次进入一个 Tab（`LoadGate`）：** 先显示骨架屏，再显示内容。每个 Tab 只发生一次。

## 演示与截图

启动参数（只用于演示、截图和 UI 测试）：

| 参数 | 作用 |
|---|---|
| `-demo` | 直接进入演示家庭；不加 `-picker` 时跳过选成员 |
| `-picker` | 停在选成员页 |
| `-tab <home\|inventory\|shopping\|recipes\|settings>` | 打开指定 Tab |
| `-meal <breakfast\|lunch\|dinner>` | 首页看的餐次 |
| `-palette <terracotta\|pine\|plum>` | 色卡 |
| `-screen <名字>` | 直接打开某个页面或弹窗，名字见 `AppStore.openDemoScreen`，例如 `recipe`、`server`、`mealCook`、`ai` |
| `-homeAnchor <recs\|menu\|…>` | 首页滚到指定区块 |
