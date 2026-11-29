# 前端状态清单

这份文件说明 iOS 客户端的状态从哪里来、怎么变。修改流程、表单、导航或弹窗前，先看这里。

> 2026-11 起，客户端换成了重新设计的版本。旧版的状态原语（`LoadState`、`ActionState`、`AppSessionState` 等）见 git 历史。读写后端数据接入以后，这份文件随之更新。

## 数据来源

- **唯一数据源：** `AppStore`（`@Observable`，`Store/AppStore.swift` 和 `Store+*.swift`）。页面只读它、只通过它的方法改数据。
- **两种数据来源**，由 `AppStore.server` 区分：
  - `nil`：演示家庭，启动时从 `MockData` 生成，内存里保存，重启复原；
  - 非 `nil`：家里的服务器（`Store+Server.swift`）。连接时拉成员、分类、库存、购物清单、菜谱摘要和设置，用 `RemoteMapper` 转成 App 模型放进同一个 `AppStore`，页面不用区分。
- **服务器模式的加载：**
  - `connectServer` → `reloadFromServer`：六个请求并发；`syncing` 期间启动页显示「正在连接」。
  - 菜谱列表只有摘要，`loadRecipeDetailsInBackground` 在后台每批 6 个补齐食材和步骤；打开详情时 `loadRecipeDetail` 立即补齐这一道。`recipeDetailsLoaded` 记录已补齐的。
  - 刷新：首页下拉、设置里「立即刷新」、回到前台且距上次超过一分钟。已补齐的菜谱详情保留。
  - 已归档的成员不显示；当前成员被归档时回选人页。
  - 内置菜品图只在演示模式用（`DishPhotos.bundledPhotosEnabled`）。
- **服务器模式的写入（读取阶段）：** `commit` 只放行 `localOnlyWrites` 里只存在本机的操作，其余提示「这一步还在接入」并不保存。已接上的写入：收藏（先改界面，失败恢复）、添加第一个成员。

## App 壳层

| 状态 | 取值 | 说明 |
|---|---|---|
| `AppStore.phase` (`AppPhase`) | `auth → familySetup → profilePicker → main` | 未连接 → 新家庭设置（只有演示模式）→ 选成员（可要 4 位进入密码；服务器模式由 `verify-pin` 校验，错太多次显示等待时间）→ 主界面 |
| 记住的成员 | UserDefaults `server.memberID` | 服务器模式下选过的成员，下次启动直接进；成员不在了就回选人页 |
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
