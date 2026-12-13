# 前端状态清单

这份文件说明 iOS 客户端的状态从哪里来、怎么变。修改流程、表单、导航或弹窗前，先看这里。

> 2026-11 起，客户端换成了重新设计的版本。旧版的状态原语（`LoadState`、`ActionState`、`AppSessionState` 等）见 git 历史。

## 数据来源

- **唯一数据源：** `AppStore`（`@Observable`，`Store/AppStore.swift` 和 `Store+*.swift`）。页面只读它、只通过它的方法改数据。
- **两种数据来源**，由 `AppStore.server` 区分：
  - `nil`：演示家庭，启动时从 `MockData` 生成，内存里保存，重启复原。
  - 非 `nil`：家里的服务器（`Store+Server.swift`）。连接时拉成员、分类、库存、购物清单、菜谱摘要、设置和 AI 能力，用 `RemoteMapper` 转成 App 模型放进同一个 `AppStore`，页面不用区分。
- **服务器模式的加载：**
  - `connectServer` → `reloadFromServer`：七个请求并发。`syncing` 期间启动页显示「正在连接」。
  - 菜谱列表带食材和 `updated_at`，连接和刷新时直接用于库存评分。打开菜谱或开始做饭时，`loadRecipeDetail` 才加载该菜谱的步骤。刷新时保留版本仍匹配的详情。
  - 刷新：首页下拉、设置里「立即刷新」、回到前台且距上次超过一分钟。已补齐的菜谱详情保留。
  - 已归档的成员不显示。当前成员被归档时回选人页。
  - 内置菜品图只在演示模式用（`DishPhotos.bundledPhotosEnabled`）。
- **服务器模式的写入（`Store+Sync.swift`）：**
  - `syncedWrites` 里的操作（库存、购物清单）：`commit` 先在本机改，再比较改动前后的库存和购物清单，把差异变成 API 请求，排进一条队按顺序发（`enqueue` / `syncChain`）。
  - 差异规则：
    - 库存只少了数量 → `consume`。其余改动 → `PATCH`。新的 → `POST`。没了的 → `DELETE`。
    - 购物清单：勾选状态变了 → `shopping-check` / `uncheck`。新的 → `POST`。改名、数量、备注 → `PATCH`。
    - 入库（`stockedQty` 增加）→ 一次 `/restock/{id}/done`，带位置、保质期、分类，买少了时带 `remaining_action`（keep / drop，#142）。本机为入库新建或合并的库存不再单独发。做完后从服务器刷新一次。
    - 清单外补登的条目只在本机，入库时直接建库存。
  - 做饭（`扣库存`）：库存的减少不逐件发，而是每道菜一个 `POST /recipes/{id}/cook`（`pushCook`）。一餐几道菜时，扣减全挂在第一道，其余只记「做过」。之后从服务器刷新。「不扣库存，只看步骤」不发任何请求，不算做过。
  - 菜谱：新建 → `POST /recipes`。改 → `PATCH`。删 → `DELETE`。收藏、封面照片、封面颜色不在比较范围内。
  - 先检查再写（`preflight`）：新库存没有服务器分类、菜谱分类不是 10 个之一、导入的菜谱要改或删、菜谱详情还没加载完——这些在本机改动生效前就拦下，`commit` 撤回改动并返回 false，表单保持打开。
  - 设置：提醒天数、时区（城市 → IANA 名）、厨具（→ 13 个编码）都走 `PATCH /settings`。加基础锅具（炒锅等）在 preflight 拦下。
  - 成员：新建 → `POST /members`。改名改颜色 → `PATCH`。移除 → `POST /members/{id}/archive`。进入密码不走 commit：`setServerPin` / `clearServerPin` 直接调 `PUT` / `DELETE /members/{id}/pin`，带服务器校验的现在的密码。
  - 分类管理页直接改 `store.categories`，点「保存」时 `pushCategoryChanges(from:)` 和进页面时的样子比，发新建 / 改名 / `recipe_usage` / 删除。「未细分」就是大类本身，不能删。
  - 这台设备新建的记录，建好后把后端 id 记进 `createdIDs`，后面的改动按它找。
  - 任何请求失败：横幅「…没写进服务器」+ 重试，并立即从服务器刷新，本机以服务器为准。
  - 撤销也走 `commit("撤销")`，所以撤销删除 = 在服务器上重新建一件。
  - `localOnlyWrites`（菜单、表态、做饭进度、购物分类等）照常只改本机。其余提示「这一步还在接入」并不保存。另外两个直接写的：收藏（先改界面，失败恢复）、添加第一个成员。

## App 壳层

| 状态 | 取值 | 说明 |
|---|---|---|
| `AppStore.phase` (`AppPhase`) | `auth → familySetup → profilePicker → main` | 未连接 → 新家庭设置（只有演示模式）→ 选成员（可要 4 位进入密码，服务器模式由 `verify-pin` 校验，错太多次显示等待时间）→ 主界面 |
| 记住的成员 | UserDefaults `server.memberID` | 服务器模式下选过的成员，下次启动直接进。成员不在了就回选人页 |
| `selectedTab` (`AppTab`) | 5 个 Tab | 每个 Tab 的导航路径单独存（`homePath` 等），切 Tab 不丢深度 |
| `sheet` (`SheetRoute?`) | 同一时间最多一个弹窗 | 所有弹窗都从 `SheetHost` 出来 |
| `toast` / `banner` | 有或无 | 操作结果 / 后台任务完成提醒，自动消失 |

## 写操作

- 所有写操作都走 `AppStore.commit(_:toast:_:)`。
- **模拟断网时**（设置里的 `simulateOffline`）：不执行改动，保留输入，提示原因并给「重试」。
- **成功时**：写入家里动态，按需弹 toast。可撤销的操作带「撤销」。

## 功能状态

- **服务器连接（`ServerConnection.State`）：** `notConfigured → checking → connected(version, AI 能力) / failed(原因)`。
  - 先查 `/health`（不带令牌），再查 `/settings`（验令牌），最后查 `/capabilities`。
  - 三步都过才把地址存进 UserDefaults、令牌存进钥匙串。
  - 只读预览单独有 `previewing` 和 `previewError`。
- **做饭进度（`CookSession`）：**
  - 确认扣库存后开始，用户点「完成这顿饭 / 完成」或「放弃」才结束。
  - 中途关掉算暂停，首页「接着做」里可以继续。
  - 扣过的库存不回滚。
  - 和 GitHub #113 的口径不同（#113 是「每道菜做好时扣、离开就丢弃」）：决定保留现在的做法——备菜 → 一次扣完 → 逐道做，中途关掉是暂停。
  - 做着做着可以「加一道菜」（`addDishToCook`）：先核对这道菜的扣减，确认后排到最后。连服务器时这道菜单独记一次做饭。
  - 每道菜的食材清单勾到哪了记在 `checkedIngredients`。
  - 连服务器时进度和计时存在 UserDefaults（`cookState.v1`），首次连上后 `restoreCookState` 接回来，菜谱已经不在的那几道丢掉。这台设备上新建的饭和菜，刷新时沿用本机 id（`keepingLocalIDs`），进度一直对得上；进度存下时带上它们的服务器 id，重开 App 后换成服务器的 id（`CookSession.remapped`）。断开服务器时清掉。演示家庭不存。
  - 做饭页打开时屏幕不灭（`isIdleTimerDisabled`）。
- **做饭计时（`CookTimer`，`Store/CookTimers.swift`）：**
  - 属于一次做饭（`sessionKey`），不属于正开着的那道菜。可以同时跑好几个。
  - 状态：跑着（存 `endDate`，几点到）→ 暂停（存 `pausedRemaining`，撤掉通知）→ 继续（按剩下的重新排通知）→ 到点（`finished`，等「知道了」或「+1 分钟」重新跑）。任何时候可以取消（撤掉通知）。
  - 存的是「几点到」，App 被挂起或杀掉后回来仍然准。
  - 到点提醒：开计时时就排好本地通知（`UNTimeIntervalNotificationTrigger`）。App 在前台时 `checkCookTimers` 每秒查一次，刚到点的震动，没给通知权限时再响一声。在后台到点的回来不再响。前台也显示通知横幅。点通知回到那次做饭。
  - 第一次开计时时请求通知权限。
  - 完成或放弃这次做饭时，计时和通知一起取消。有计时在跑时先确认。
  - 建议时长来自服务器步骤的 `timers`（#150）。演示菜谱和本机新建的菜谱按同样的规则从文字里认（`StepTimer.parse`）。有范围时先按短的计。
- **AI 任务（`AITaskState`，`Store/AITasks.swift`）：**
  - 入库识别分三个阶段：`input → parsing → review`。
  - 演示家庭在本机模拟识别。连服务器时，一轮有文字就先提交文字任务，有照片就接着提交照片任务，每轮最多 8 张照片。前一步成功后先把增量操作应用到当前草稿，再把新草稿交给下一步。
  - 入库会话在内存中记录每个任务的 ID、轮次和步骤。服务器任务从 `queued` 到 `running`，最终为 `succeeded`、`failed` 或 `cancelled`。App 用 `wait=25` 等待，短暂断线或超时会退避重试同一任务。进度反映已完成的步骤。
  - 收起弹窗不影响识别。App 挂起期间，已受理的步骤继续在服务器运行。回前台后仍用同一任务 ID 等待，最后一步成功后进入确认页。离开弹窗后完成时用 App 内横幅提醒。
  - 用户取消时对当前任务发出 `DELETE`，停止提交后续步骤。失败保留此前成功的步骤和草稿。服务器重启返回 `job_interrupted` 时，「重新识别」从失败步骤重新提交。
  - 启动连接服务器及回到前台时，首页「接着做」刷新其他入库任务的状态和时间。运行中的任务可取消，已结束的任务可删除。确认页依赖当前会话的手机草稿，其他会话的结果只显示状态。
  - 探索（想菜 / 写草稿）同样在后台。
  - 没做完的都出现在首页「接着做」：真没做完 =「继续」，做完等人看 =「查看」，失败 =「重试」。
- **加库存填到一半（`itemDraft`）：** 关掉表单时保存草稿，从「接着做」恢复。
- **首次进入一个 Tab（`LoadGate`）：** 先显示骨架屏，再显示内容。每个 Tab 只发生一次。

## 演示与截图

启动参数（只用于演示、截图和 UI 测试）：

| 参数 | 作用 |
|---|---|
| `-demo` | 直接进入演示家庭。不加 `-picker` 时跳过选成员 |
| `-picker` | 停在选成员页 |
| `-tab <home\|inventory\|shopping\|recipes\|settings>` | 打开指定 Tab |
| `-meal <breakfast\|lunch\|dinner>` | 首页看的餐次 |
| `-palette <terracotta\|pine\|plum>` | 色卡 |
| `-screen <名字>` | 直接打开某个页面或弹窗，名字见 `AppStore.openDemoScreen`，例如 `recipe`、`server`、`mealCook`、`ai` |
| `-homeAnchor <recs\|menu\|…>` | 首页滚到指定区块 |
