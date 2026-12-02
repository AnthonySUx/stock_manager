# 食材概念词库

服务端用概念 ID 匹配中、日、英三种语言的库存与菜谱食材。例如「鸡蛋」「卵」「たまご」和 `eggs` 都解析为 `egg`。「五花肉」「豚バラ」和 `pork belly` 都解析为概念 `pork` 和形态 `belly`。

## 接口

`GET /api/ingredients/lexicon` 返回随 API 一起打包的完整 JSON。使用与菜谱接口相同的 Bearer 鉴权，账号会话还需要当前空间的 `X-Space-Id`。令牌无效返回 `401`。

成功响应包含 `ETag`，值为弱版本标记，例如 `W/"20261202"`。把上次的值放进 `If-None-Match` 就能在版本相同时收到无响应体的 `304`。部署时 Caddy 对 `application/json` 协商 gzip 或 zstd，客户端可以发送 `Accept-Encoding: gzip`。直接调用本地 FastAPI 时返回普通 JSON。

以下响应新增食材元数据，原有字段与含义保持原样。

| 接口 | 新增字段 |
| --- | --- |
| `GET /api/recipes` | `ingredients[].concept_id`、`ingredients[].form_id` |
| `GET /api/recipes/{id}` | `ingredients[].concept_id`、`ingredients[].form_id` |
| `GET /api/recipes/recommendations` | `recommendations[].ingredients[]`，每项包含原食材结构和上述两个 ID |

`concept_id` 为 `null` 代表名称未解析。已识别概念但形态未明确时，`form_id` 为 `null`。创建和更新等使用菜谱详情结构的响应也带这两个字段。请求体、菜谱归档、审计日志仍使用原有结构。

## 数据结构与匹配

- `concepts[].id` 是发布后保持稳定的英文 snake_case ID。`kind` 区分食材和调料。原菜谱的 `is_seasoning` 可结合具体菜谱标记。
- `names` 包含 `zh-CN`、`ja`、`en` 的首选名称和别名。`forms` 可为同一概念添加形态 ID，以及各语言的完整可匹配名称。
- `no_substring` 中的名称只接受精确匹配。仅一个字符的别名也只接受精确匹配。`unresolved` 列出明确禁止自动猜测的输入，例如从原文解析出的器具名。
- `substitutes` 与 `form_fit` 为有方向的适配规则，包含 `fit` 和三语说明。目前随接口下发，服务端按概念评分。
- `recipe_aliases` 限定于对应 HowToCook 源路径，可在该菜谱覆盖全局词义。`legacy_ios_aliases` 保留旧客户端的分组与形态，`legacy_server_aliases` 保留旧服务端的字面规范名，以兼容历史字段和调用方。
- 归一化使用 Unicode NFKC、大小写折叠、去空白及括注，统一日文平假名和片假名，并对英文尾部单词做简单单复数转换。适用的单菜别名始终最先查。
- 每种语言有自己的精确索引，按名称的文字决定查哪个：含假名查日文，纯拉丁字母查英文，其余汉字名称按家庭语言查。因此拉丁字母别名必须写在 `en` 下，测试会检查这一点。
- 英文只做精确匹配。未命中时去掉 `affixes.en_modifiers` 中的修饰词（如 `fresh`、`boneless`）再精确查一次，不做子串匹配，避免 `juice` 命中 `ice`。
- 日文先精确匹配，再剥掉 `affixes.ja_prefixes` / `ja_suffixes` 中的前后缀（如「冷凍」「減塩」「切り落とし」「缶」）后精确查剩余部分；剩余部分不含假名时也查中文索引。不做子串匹配。
- 汉字名称先按家庭语言（设置 `default_locale`）的顺序查：日语家庭先查日文再查中文，其他先查中文。中日含义不同的写法记录在 `Lexicon.ambiguous`，例如「人参」「酒」「米粉」「柚子」。之后按长度降序尝试中文别名子串，至少两个字；若子串后面紧跟 `affixes.zh_derived_suffixes` 中的字（如「汁」「奶」「酱」），视为另一种制品而跳过，例如「苹果汁」不会解析为苹果。
- 推荐优先使用菜谱食材已保存的概念 ID。未回填的菜谱使用现场解析，两侧都无概念时延用原有字面对比。使用库存数量时仍执行原有单位和数量校验。

维护词库时，编辑 `stock_manager/data/ingredient_lexicon.json`，添加三个语言的首选名称和常见变体。给有歧义的别名加精确匹配限制。别名冲突只在同一语言内检查，中日同形异义的写法分别写在各自语言下即可。两个概念确实需要共享别名时，在 `alias_priority` 中指定归属。修改后提高整数 `version`，并运行 `pytest tests/test_ingredient_lexicon.py`。服务启动时会校验重复 ID、别名冲突及无效规则引用。

## 数据库迁移及回填

先使用部署环境既有流程执行 `alembic upgrade head`。修订 `0029` 添加可空的 `concept_id`、`form_id`、`lexicon_version`，并索引 `concept_id`。迁移只改结构，已有数据可按批次补齐。

维护者在有正确 `DATABASE_URL` 的环境中运行以下命令。也可以显式传入 `--db-url`。先预览行数、命中数和最多 20 个未命中的名称，再执行写入。

```sh
python -m scripts.backfill_ingredient_concepts --dry-run
python -m scripts.backfill_ingredient_concepts
```

脚本处理缺少概念 ID、缺少词库版本或版本不同的食材行，按主键分批提交，可以重跑。仍未识别的行保留空 ID。
