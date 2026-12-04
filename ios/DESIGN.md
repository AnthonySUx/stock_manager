# Stock Manager iOS 设计规范

本文档是 iOS 客户端的设计地基，对应 `StockManager/Design/` 里的代码。新页面只从这里取颜色、间距、字体和动效，不在页面里写字面值。

> 2026-11 起，iOS 客户端换成了重新设计的版本。旧版的规范（系统语义背景、四套无障碍色卡）见 git 历史。旧版的色盲友好色卡暂不迁移。

## 1. 颜色

- 所有颜色都从 `Tone` 取（`Design/Theme.swift`）。每个颜色在渲染时读当前色卡，所以换色卡就是整套一起换。
- 一张色卡（`ColorCard`）包含：
  - 底 `paper`、卡片 `card`、凹陷区 `wash`。
  - 三级文字 `ink` / `inkSoft` / `inkFaint`，分割线 `hairline`。
  - 主色 `accent`、辅助色 `accent2`。
  - 状态色 `expired` / `urgent` / `soon` / `fresh` / `restock`，阴影 `shadow`。
- 每个颜色都有浅色和深色两个值。
- 三套色卡：暖陶 `terracotta`（默认）、松绿 `pine`、梅子 `plum`。
- **状态色只出现在小圆点、细条和数字上，从不大面积铺色。** 状态都同时有文字或 SF Symbol，不只靠颜色区分。
- 底色是带一点温度的灰白，不用米黄。墨色不用纯黑。
- 不用 emoji 当封面或图标。菜品没有照片时用文字封面（`DishArt.swift`）。

## 2. 字体

四个层级（`Font` 扩展）：

| 层级 | 用途 | 写法 |
|---|---|---|
| Display | 页面主标题、菜名 | `.display(.largeTitle)`，heavy，字距收紧 |
| Title | 区块标题 | `.title(.title2)`，bold |
| Data | 数字（剩余天数、数量、计数） | `.data(...)`，SF Rounded、等宽数字 |
| Label | 小号眉题 | `.label` / `Text.eyebrow()`，弱色、字距放开 |

- 字号都用系统文字档位，随 Dynamic Type 缩放。超大数字用 `.bigNumber(_:)`，也通过 `ScaledMetric` 缩放。
- 图标统一用 SF Symbols。

## 3. 间距、圆角、阴影

- **间距只用 `Space`：** `xxs 4`、`xs 8`、`s 12`、`m 16`、`l 20`、`xl 28`。大区块之间用 `section 36`。页面左右边距 `page 20`。
- **圆角只用 `Radius`：** `card 26`（卡片、封面）、`inner 16`（卡片内的块、输入框）、`tile 12`（小方块图标、缩略图）。
- **阴影只有一种**：`softShadow()`，很淡、很散。

## 4. 动效

- **同类动效用同一条曲线**（`Motion`）：
  - `snappy`：状态切换、列表增删。
  - `smooth`：卡片出现、页面内大块变化。
  - `grow`：数据长出来，例如进度条和计数。
- **依次出现**用 `.reveal(index)`：从下方 12pt 淡入，按序号错开 `Motion.stagger`。
- **列表到详情**用缩放转场：`zoomSource` / `zoomDestination`。
- **开启「减弱动态效果」时**，所有位移、缩放和生长都直接显示最终状态。

## 5. 共享组件（`Design/Components.swift`、`DataViz.swift`）

| 组件 | 用途 |
|---|---|
| `Card` | 统一卡片容器 |
| `SectionHeader` | 区块标题 + 计数 + 右侧入口 |
| `EmptyStateView` | 空状态：插画 + 一句话 + 主操作 |
| `LoadGate` | 首次进入一个 Tab 时的骨架屏 |
| `ToastOverlay` / `BannerOverlay` | 操作结果（可带「撤销」）/ 后台任务提醒 |
| `ReasonChips` | 推荐理由标签 |
| `ItemGlyph`、`MemberAvatar` | 物品图标、成员头像 |
| `SegmentBar`、`FreshnessLine`、`CountUp` | 分段进度、保鲜线、数字滚动 |
| `PrimaryButtonStyle`、`SoftButtonStyle`、`SmallPillButtonStyle`、`PressableStyle` | 按钮：一页最多一个主按钮 |
| `AdaptiveStack` | 大字号时自动从横排改成竖排 |

## 6. 页面与交互

- **底部 5 个 Tab：** 首页、库存、购物、菜谱、设置。每个 Tab 有自己的导航栈，路径存在 `AppStore` 里。
- **页头：** 主 Tab 用粗体大标题。菜谱详情用通栏大图，滑过后菜名才出现在导航栏。
- **一屏一个主操作。** 次要操作用 `SoftButtonStyle`。破坏性操作用系统 destructive role，并且要确认。
- **所有写操作走 `AppStore.commit`：** 失败时不丢输入，给人话和重试。
- **文案说人话。** 简体中文、日语、英语都一样，不出现分数、内部编码和原始报错。后端错误码在 `APIErrorText` 里翻译。

## 7. 适配

- iPhone 竖屏，iPad 全方向。宽屏下内容用 `readableWidth()` 限宽。
- 小屏（iPhone SE）检查：首屏不截断、主操作在首屏可见。
- 深色模式下，所有页面都要单独看一遍。
