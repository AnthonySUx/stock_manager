# Recipes

How the server stores, recommends and cooks recipes, and how the AI features
Explore and Expand work. Every recipe is scored against the household's
stock.

---

## Recipe library

Users can:

- Browse recipes sorted by relevance
- Search recipes by title or description
- View recipe details (categories, difficulty, servings, cook time, ingredients, steps)
- Filter by source type (`howtocook`, `user`, `ai_saved`).
- Filter by category
- Show only favorites
- Create personal recipes
- Fork imported recipes as personal editable copies
- Edit personal and AI-saved recipes
- Delete personal and AI-saved recipes. This removes their favorites and cooking history.
  Forks remain available.

Recipe and recipe photo responses include `created_by_member_id` and
`created_by`. The cook response and cook history include `cooked_by_member_id`
and `cooked_by`. See [household activity](family.md#activity-log).

### Create and edit limits

Create and edit accept up to 200 ingredients and 200 steps per recipe. Cook time and ingredient sort order accept integers from 0 through 2,147,483,647.
Step numbering starts at 1 and has the same upper limit. The ingredient name
is trimmed and must contain 1–255 characters. Quantity and unit text can contain
up to 100 and 50 characters, respectively. Description, raw Markdown, and
step instructions each have a 65,535 UTF-8 byte limit. Invalid requests return
`422 validation_error`. Old recipes can still be read, and adding recipe gaps
to the shopping list skips any ingredient whose stored name is blank.

### List responses and detail caching

`GET /api/recipes` includes each recipe's `ingredients`, ordered by
`sort_order`, and its `updated_at` timestamp. The ingredient fields match
`GET /api/recipes/{id}`, so clients can score recipes against inventory
directly from the paginated list. Request details when opening a recipe
to see its steps.

Compare the summary's `updated_at` with the timestamp in the cached
detail. If they differ, fetch the detail again when needed. Editing only
ingredients or only steps advances the recipe timestamp as well.

### Step timers

Recipe detail, create, update, and fork responses include a `timers` array on
every step. A step can suggest up to three countdowns in instruction order,
from 10 seconds through 12 hours. A step without a recognized duration has
`timers: []`. Recipe lists return summaries without steps.

Each timer has `seconds` (rounded to a whole second), `min_seconds` (the lower
bound for a range, otherwise null), and `text` (the exact matching substring).
For example, `焖 20～30分钟` yields
`{"seconds": 1800, "min_seconds": 1200, "text": "20～30分钟"}`.
A compound duration such as `1 小时 20 分钟` gives one timer. Timers are
computed from the instruction when serving the response.

### Sources

Recipes come from:

- **HowToCook** (imported from [Anduin2017/HowToCook](https://github.com/Anduin2017/HowToCook), The Unlicense)
- **User-created** (created in the app or through the API)
- **AI-saved** (saved from an Explore draft)

`is_user_created` indicates that a recipe belongs to the household and can be
edited or deleted. It is true for both `user` and `ai_saved` recipes.
Use `source_type` to distinguish their origins. Both sources receive the same
household-recipe priority in lists and search.

### Favorites

Users can favorite and unfavorite recipes. Favorites rank higher in search results and recommendations.

---

## Kitchen equipment

`GET /api/equipment` returns the ordered catalog of special equipment codes.
Households choose the equipment they own in [Settings](features.md#settings).
Basic cookware and utensils are assumed to be available. Clay pots are special
equipment and use the code `clay_pot`.

Recipe details and list entries include `equipment` and `missing_equipment`.
Each inner list is a group of alternatives. For example,
`[["oven", "air_fryer"], ["kitchen_scale"]]` requires either an oven or an air fryer,
plus a kitchen scale. `missing_equipment` contains the groups for which the
household owns none of the alternatives. Until the household saves its equipment
settings, `missing_equipment` is always empty and every recipe remains eligible
for equipment-based filtering.

Once equipment is configured, Today Recommendations excludes recipes with
missing equipment. The recipe library and search keep those recipes visible
and show their missing groups. Send `cookable_only=true` to `GET /api/recipes`
to exclude them from the library or search results. Explore keeps its usual
results regardless of equipment settings.

Recipe creation and updates accept up to 10 groups of 1–5 codes each. Duplicate
codes and duplicate groups are collapsed. To keep the current requirements,
omit `equipment` when updating a recipe. Send `[]` to clear them. Forking a recipe
copies its groups.

The HowToCook importer reads the ingredient and tool list, cooking steps, and
title. It keeps required special tools, treats explicit substitutes as
alternatives, and drops a group if it has a basic cookware alternative. Tips
and supplemental sections are skipped. Importing again refreshes the
requirements of the imported recipe.

Expand returns required special equipment in `recipe_draft.equipment`, with
each recognized code in its own group and the groups in catalog order.
Unrecognized codes are dropped with a warning.

## Today's recommendations

`GET /api/recipes/recommendations?scene=<scene>&limit=<n>`

Generates a daily list of recipes to cook based on current inventory. The backend refreshes
inventory statuses before scoring recipes using inventory, favorites, and cooking history.

### Scenes (`scene`, default `all`)

| `scene` | Recipe `category` (HowToCook `dishes/` directory) |
|---|---|
| `breakfast` | `breakfast` |
| `meal` (lunch / dinner) | `meat_dish`, `vegetable_dish`, `aquatic`, `soup`, `staple`, `semi-finished` |
| `dessert_drink` | `dessert`, `drink` |
| `all` | everything |

New user recipes must have a `category` from this list (plus `condiment`): `POST /api/recipes`
without it, or with another value, returns `422`. `PATCH` cannot set it to `null`. AI drafts from
`explore/expand` suggest a category. An invalid suggestion becomes `null` so the user picks one.
Older user recipes saved before this rule keep working: free-text categories such as 早餐 / 甜品 /
饮品 are mapped, and ones with no or an unknown category count as `meal`.

Nothing is excluded for good: desserts and drinks are recommended under `dessert_drink` and `all`.
`condiment` only appears under `all`. An unknown `scene` returns `422`. HowToCook rows that are
not dishes (`tips/`, `.github/`, `dishes/template/`, imported by older importer versions) are never
recommended.

For HowToCook recipes the directory is read from `source_path` (`dishes/<dir>/...`), because
many recipes are nested one level deeper (`dishes/meat_dish/口水鸡/口水鸡.md`).

### How it works

1. Gathers all `active` and `expiring soon` inventory items whose category is recipe-eligible (`recipe_usage` is `always` or `conditional`, see [Categories](features.md#categories))
2. Resolves item names through the [ingredient lexicon](#ingredient-matching)
3. Scores recipes with a matching ingredient, favorites, and recipes with at most one required ingredient
4. Returns the top-ranked recipes

### Scoring rules

| Condition | Score |
|---|---|
| Per matched inventory ingredient | +10 |
| Per expiring-soon inventory ingredient | +40 (additional) |
| Per missing required ingredient | −5 |
| Recipe is favorited | +15 |
| Cooked in the last 7 days | −10 (give other dishes a turn) |
| Not cooked in the last 7 days | +5 |

Ingredients matched from `conditional` categories (drinks, snacks, frozen, canned, etc.) get reduced weight: +6 instead of +10, and +20 instead of +40 when expiring. Whether an ingredient counts as `always` is checked after synonym resolution, so `西红柿` in a vegetables category keeps full weight when it matches a recipe's `番茄`.

### Ingredient matching

Stock and recipe names often differ (`西红柿` and `番茄`, `potato`, `土豆` and
`じゃがいも`). The server resolves both through the three-language
[ingredient lexicon](ingredients.md), so stock named `tomato` matches a recipe
that says `番茄`.

Matching is **deterministic**, not AI-based, and deliberately conservative.
For example, 人参 means ginseng in Chinese and carrot in Japanese, so it
follows the household language.

### Recommendation history

History comes from cooking, not from viewing. `POST /api/recipes/{id}/cook` writes a `cooked`
event. Recipes cooked in the last 7 days (`RECENT_COOKED_DAYS`) get −10 instead of +5, so a dish
you just made is pushed down for a week. `GET /api/recipes/recommendations` writes nothing.
`is_new_suggestion` is `true` when the recipe was not cooked in that window. Older `recommended`
events (written before this change) are ignored.

Ties in score are ordered by recipe id, so the list order is stable.

### Consume preview and cook

After choosing a recipe:

- **Consume preview** (`GET /api/recipes/{id}/consume-preview`): Suggests which inventory items match the recipe's ingredients and could be consumed. The preview refreshes statuses without deducting stock. Names are matched through the lexicon, like recommendations: stock named 西红柿 matches a recipe that says 番茄 (also 土豆 / 马铃薯, Tomato / 番茄). A name with a qualifier (土鸡蛋 vs 鸡蛋) does not match.
- **Cook** (`POST /api/recipes/{id}/cook`): Marks the recipe as cooked. The user confirms which items to consume, and inventory quantities are updated accordingly.
  Each `consume_items[].quantity` must be positive and finite. NaN and Infinity return `422`.
  The response can report a `remaining_quantity` of zero when cooking uses up an item.
  Set `add_depleted_to_restock: true` to queue the amount deducted from each batch that reaches
  zero. These pending restock entries reference the original batches and commit with the cook.

Cook rejects a repeated `item_id` with `422 duplicate_item` and `params.item_id`.
Each request line has one outcome in `lines`, in request order:

| `result` | Additional fields | Inventory change |
|---|---|---|
| `consumed` | `consumed_quantity` | Deducts the requested quantity |
| `skipped` | `reason` is `item_not_found` or `not_recipe_usable` | None |
| `insufficient` | `requested`, `available` | None |

If at least one line is consumed, the deductions and cook history commit together, and the
response includes every line alongside the existing `consumed_items` list. If every requested
line fails, the endpoint returns `409 cook_nothing_consumed` with the outcomes in
`params.lines`. It leaves stock and cook history unchanged. Send an empty `consume_items`
list to record a cook without deducting any stock.

Optionally send `meal_id` to link the cook to a [planned meal](family.md#meal-plans)
that contains the recipe. The meal becomes done when all its recipe entries
have linked cooks.

#### Suggested amounts and units

Each suggestion includes `allocations`, a list of `{item_id, quantity}` entries for matching
batches. The preview uses expiring-soon stock first, then the earliest expiration date.
It allocates only from batches with compatible units. Existing single-item fields, including
`suggested_quantity`, describe the first batch. Amounts use the corresponding stock unit.

| Recipe amount | Stock unit | `suggested_quantity` | `needs_user_input` |
| --- | --- | --- | --- |
| `2 个` | `个` | `2` | `false` |
| `500克` | `g` | `500` (aliases: 克/g, 千克/公斤/kg, 毫升/ml, 升/l, 个/pcs) | `false` |
| `3 个` | `个`, only 1 in stock | `1` (capped at stock) | `true` |
| `4 个` | Two batches of 2 `个` | `2` (first batch) | `false` |
| `500 g` | `个` | `null` | `true` |
| `适量`, `1/2`, `2` (no unit), none | any | `null` | `true` |

When `needs_user_input` is `true`, the app must ask the user how much to deduct (in `unit`).
`recipe_quantity` is the recipe amount as written (e.g. `500克`), for display. `confidence` is
`high` when an amount is suggested and `low` otherwise.


#### Combined cook preview

Send `POST /api/recipes/cook-preview` with `{"recipe_ids": [12, 34]}` and 1–10
unique positive IDs. `recipes` returns a consume preview per recipe in request
order. A batch can supply later recipes from its remaining quantity and can
appear only once per recipe. The preview refreshes derived stock statuses.
Inventory quantities and cook history stay unchanged.

`shortages` groups required ingredients by normalized name and unit in order
of first occurrence. Each entry includes `name`, `unit`, `total_needed`,
`total_available` (matching stock at the start), `total_missing` (required
quantity left after allocation), and `recipe_ids`. When a required quantity
is unknown and there is no name match in stock, both `total_needed` and
`total_missing` are null. If stock matches the name but only in different
units, the ingredient is omitted from `shortages` and the per-recipe
suggestion can request user input.

Amounts that other cooks are using (see [Stock in use](features.md#stock-in-use))
do not count as available. When they affect a shortage, `total_in_use` gives the
amount and `total_available` excludes it. Send the optional `cook_id` so a
cook's own amounts still count as available.

An unknown recipe returns `404 recipe_not_found` with the first missing ID in
`params.recipe_id`. Invalid ID lists return `422 validation_error`.

#### Add missing ingredients to restock

`POST /api/recipes/{id}/missing-to-restock` returns `{created, skipped}`. It uses the same
missing-ingredient rules as recommendations, based on ingredient names in eligible stock.
Each missing required ingredient becomes a pending restock item. The recipe supplies the
name and unit and, when it specifies a positive numeric quantity, the amount. The source
item and category are unset. Choose a category when completing the purchase.

If a pending entry already matches the name after synonym normalization, the response
lists `{name, reason: "already_pending"}` in `skipped`. A missing recipe returns `404`.

`POST /api/recipes/{id}/missing-to-restock` also accepts
`{"needed_now": true}` to mark new entries and duplicates already pending.
Each affected skipped entry includes `marked_needed_now: true`.

---

## Explore

`POST /api/recipes/explore` (all ideas at once) · `POST /api/recipes/explore/stream` (one idea
at a time, see [Streamed Explore](#streamed-explore))

Explore asks the AI for cooking ideas based on current stock. Unlike
recommendations, it is **AI-powered** and meant for open-ended ideas.

### How it works

1. Sends up to 300 recipe-eligible inventory items (active or expiring soon) to the AI provider
2. Uses **one** input, chosen by `mode`:
   - `structured`: preferences (flavors, cuisine, cooking methods, max time, …)
   - `natural_language`: a free-text prompt (e.g., "I want something light for dinner")
3. Returns a list of creative cooking ideas with reasoning

### Request rules

| `mode` | Required | Must be empty / null |
|---|---|---|
| `structured` | `structured` (object, `{}` is fine) | `natural_language` |
| `natural_language` | `natural_language` (non-blank text) | `structured` |

A mismatch or a field over its limit returns `422 validation_error` before calling AI.
Validation errors omit the submitted values on Explore, streamed Explore, and Expand.

| Field | Maximum |
|---|---|
| `natural_language` | 2,000 characters |
| `inventory_item_ids` | 300 IDs |
| `extra_ingredients` | 50 entries of 255 characters each |
| `flavors`, `textures`, `cooking_methods` | 20 entries each, 100 characters per entry |
| `cuisine_group`, `cuisine`, `difficulty` | 100 characters each |

`structured.inventory_item_ids` (optional): when non-empty, only those stock items are sent
to the AI. Each id must be an active / expiring-soon item in a category with
`recipe_usage` `always` or `conditional`. Otherwise the request returns `400` and lists the bad ids.
Empty or omitted selects up to 300 eligible items, with expiring-soon items first
and stable ordering within each group. Explicit selections are kept. Expand
and screenshot import use the same default inventory limit.

```json
{"mode": "structured", "structured": {"inventory_item_ids": [12, 15], "flavors": ["spicy"]}}
```

Both Explore and Expand accept an optional `locale` field (see below).

Explore returns up to ten ideas across the first and repair rounds combined.
Titles are limited to 255 characters, descriptions and reasons to 500 each,
and cuisine to 100. Each string list contains up to 50 entries of 255
characters each. Matched stock names are preserved in full. Truncation adds
`field_value_truncated` with the affected `params.field`.

When the provider identifies an unrelated request and produces no usable ideas,
Explore returns 200 with an empty `ideas` list and `request_not_cooking`.
The streamed endpoint sends `done` with `count: 0` and the same warning.
A mood, weather, occasion, health goal, or taste preference can still guide
the cooking suggestions.

### Ideas that are local recipes

Each idea title is compared with the titles of all local recipes (HowToCook, user recipes and
forks). When the idea is a dish the library already has, the idea is linked to it:

| Field | Not linked | Linked |
|---|---|---|
| `source_type` | `ai_idea` | `existing_recipe` |
| `recipe_id` | `null` | the local recipe |
| `can_expand_to_recipe` | `true` | `false`: open `GET /api/recipes/{recipe_id}` instead of Expand |

Matching (`TitleMatcher` in `text_search.py`):

1. Both titles are normalized: the HowToCook suffix "的做法", bracketed notes, spaces and
   punctuation are removed, letters are lower-cased, and Chinese ingredient synonyms of two or
   more characters are mapped to one name (西红柿 → 番茄, 包菜 → 卷心菜), plus 鸡蛋 → 蛋.
2. A title matches a recipe when it is
   - The same after normalization: 番茄炒蛋 = 西红柿炒鸡蛋.
   - Very similar, character-bigram Dice ≥ 0.8: 番茄鸡蛋面 → 西红柿鸡蛋挂面.
   - Contained in it or containing it, the shorter at least 3 Chinese characters and Dice
     ≥ 0.5: 红烧肉 → 简易红烧肉, 黄焖鸡米饭 → 黄焖鸡, 蛋花汤 → 紫菜蛋花汤.
3. The best score wins. On a tie, the older recipe.

The thresholds were tuned on the 373 HowToCook titles. They keep different dishes apart:
青椒炒肉 is not 辣椒炒肉, 黄瓜炒蛋 is not 黄瓜炒肉, 炒饭 (2 characters) is not 蛋炒饭. The
"contains" rule is not used for Latin text.

A second idea for a recipe that is already linked (番茄炒蛋 and 西红柿炒鸡蛋 in one reply) is not
sent, like a repeated title. Linking works the same on `/explore` and `/explore/stream`.

### Language of AI output

AI text is generated in one locale: `zh-CN`, `en` or `ja`. It is chosen in this order:

1. `locale` in the request body.
2. The household setting `default_locale` (`PATCH /api/settings`).
3. The `Accept-Language` header.
4. `zh-CN`.

The setting comes before the header because iOS sends the device language with every request.
Otherwise the household setting could never apply. An unsupported `locale` in the body falls
back and adds the warning `locale_fallback`. An unsupported header is ignored silently. The
response carries the locale that was used (`"locale": "zh-CN"`).

HowToCook recipes are shown in Japanese or English when a current translation exists. See
[Recipe translations](recipe-translations.md).

### AI output validation

The prompt states the rules, and the backend checks every reply. Nothing from the model reaches
the app unchecked.

**Language.** Titles, descriptions, reasons, steps, ingredient names, flavors, textures and
cuisine must be in the locale. Inventory names are exempt: they are copied verbatim, in any
language.

| Locale | Rule |
|---|---|
| `zh-CN` | Contains Chinese characters. No Japanese kana. Latin words only for units (`g`, `ml`, `°C`) |
| `ja` | Contains Japanese characters. Latin words only for units |
| `en` | No Chinese or Japanese characters |

Text with no letters at all (for example `2`) passes. `zh-CN` and `ja` are not told apart
beyond the kana rule, so a kanji-only Japanese title passes as Chinese.

**Machine fields** are fixed English values. The app translates them for display. An unknown
value becomes `null` and adds `field_value_dropped`. Case and `-` / space are tolerated
(`Stir-Fry` → `stir_fry`).

| Field | Values |
|---|---|
| `cooking_method` (ideas) | `stir_fry`, `steam`, `boil`, `braise`, `stew`, `pan_fry`, `deep_fry`, `roast`, `bake`, `grill`, `cold_mix`, `raw`, `other` |
| `cuisine_group` (ideas) | `chinese`, `japanese`, `korean`, `western`, `southeast_asian`, `other` |
| `difficulty` (drafts) | `easy`, `medium`, `hard` |
| `category` (drafts) | the recipe categories (`meat_dish`, …) |

`source_type` / `recipe_id` from the model are always discarded. Only the backend links an
idea to a local recipe (see [Ideas that are local recipes](#ideas-that-are-local-recipes)).

**Ingredient lists in ideas** are recomputed from the inventory that was sent, through the
ingredient lexicon. A name the model lists that matches stock goes to `matched_ingredients` under
the stock item's exact name (and to `expiring_ingredients` when that item is expiring soon).
Any other name goes to `missing_ingredients`.

**Quantities and units in drafts.** `quantity` is a positive number (`"2"`, `"0.5"`) or a
"to taste" word. Ranges and fractions (`2-3`, `1/2`) are rejected. `unit` must be one of the
locale's units, or the unit of the matching stock item. Spelling variants are mapped to the
locale's spelling (`g` → `克`, `大勺` → `汤匙`, `pieces` → `pcs`). There is still no conversion
between units.

| Locale | Units | "To taste" |
|---|---|---|
| `zh-CN` | 克, 千克, 毫升, 升, 个, 只, 颗, 根, 片, 瓣, 块, 把, 汤匙, 茶匙, 杯 | 适量, 少许 |
| `en` | g, kg, ml, l, pcs, tbsp, tsp, cup, clove, slice | to taste |
| `ja` | g, kg, ml, l, 個, 本, 枚, かけ, 大さじ, 小さじ, カップ, 束, パック | 適量, 少々 |

An invalid quantity or unit clears both (the ingredient is kept) and adds `quantity_dropped`.
For a "to taste" quantity the unit is cleared.

The prompt states these rules up front (the same lists and the same language rules the
backend checks), so most replies pass the first time.

**Repair round with feedback.** When a reply fails, the backend does not just ask again: it
sends the model its previous reply plus a list of exactly what is wrong, for example
`steps[2].instruction "Cut the tomatoes" is not in Simplified Chinese.` or
`ingredients[3] "糖": quantity "1/2" with unit "茶匙" is not allowed. Use one number and one
of: 克, 千克, …`. There is at most **one** repair round. Each round has its own time limits (see
[Timing](#timing)).

| Where | When a repair round is sent | Result |
|---|---|---|
| Explore | Fewer than 3 ideas passed and some were dropped | Only the dropped ideas are sent back. Repaired ideas are added (duplicate titles skipped) |
| Expand | The draft is unusable (wrong language anywhere, no usable step, not an object) or a quantity / unit had to be cleared | The better draft is used: fewer problems, the repaired one on a tie |

Wrong enum values, servings or a wrong `category` alone do not trigger a repair: they are only
cleared (`null`) with `field_value_dropped`, which costs no extra tokens.

If the repair call fails or runs out of time, the first round's result is used when it is
usable (for Explore: the ideas already validated, including any the repair round finished before
it failed). A first Explore round that fails partway (time limit, cut off at `max_tokens`) keeps
the ideas it completed and is not repaired. Only when nothing is usable: `502 ai_upstream_error`.

| Where | Failure (after the repair round) | Result |
|---|---|---|
| Explore | An idea's title / description / reason is in the wrong language | Idea dropped, `idea_dropped_wrong_language` |
| Explore | An idea has no title or a list field is not a list | Idea dropped, `idea_dropped_malformed` |
| Explore | A flavor, texture, cuisine or missing ingredient is in the wrong language | That value dropped, `field_value_dropped` |
| Explore | No usable idea left | `502 ai_upstream_error` |
| Expand | No usable draft | `502 ai_upstream_error` |
| Expand | An ingredient without a name / a step without text | Dropped, `ingredient_dropped_malformed` / `step_dropped_malformed` |

Warnings describe the result that is returned: problems fixed by the repair round leave no
warning.

### Warnings

`warnings` is a list of `{"code": "...", "params": {...}}`. The app shows its own text for each
code. Identical warnings are merged. Parameter values are strings.

| Code | Params | Meaning |
|---|---|---|
| `locale_fallback` | `requested` | The requested locale is not supported |
| `draft_ai_generated` | — | Always on Expand: review before saving |
| `idea_dropped_malformed` | — | An idea was unusable |
| `idea_dropped_wrong_language` | `title` | An idea was not in the locale |
| `field_value_dropped` | `field`, `value` | A value was invalid and removed |
| `quantity_dropped` | `ingredient` | A quantity / unit was invalid and cleared |
| `ingredient_dropped_malformed` | `index` | Ingredient at this 1-based position in the AI reply was unusable |
| `step_dropped_malformed` | `index` | Step at this 1-based position was unusable |

### Streamed Explore

`POST /api/recipes/explore/stream` takes the same body as `/explore` and returns
`text/event-stream`. Each idea is sent **as soon as the AI has finished writing it and it has
passed validation**. Nothing unvalidated is ever sent (no partial idea, no rejected idea, no
reasoning text).

```
event: idea
data: {"idea_id": "3f2a9c1b", "title": "番茄炒蛋", ...}

: ping

event: idea
data: {"idea_id": "8d0e4b77", "title": "红烧豆腐", ...}

event: done
data: {"mode": "ai", "input_mode": "natural_language", "locale": "zh-CN", "warnings": [], "count": 2}
```

| Event | Data | Notes |
|---|---|---|
| `idea` | One idea, exactly as in `ideas[]` of `/explore` | Validated. Duplicate titles are not sent again |
| `done` | `mode`, `input_mode`, `locale`, `warnings`, `count` | Last event on success. `warnings` is final only here |
| `error` | `{"code": "ai_upstream_error"}` (or `internal_error`) | Last event when no idea could be produced |
| `: ping` | — | A comment every 10 s while the AI works. Ignore it |

- Ideas from the repair round (if any) follow the first round's ideas in the same stream.
- Errors known before the AI is called keep their status codes: `400` (bad
  `inventory_item_ids`), `422` (bad body), `503 ai_unavailable`. After the stream has started,
  the status is `200` and failures arrive as an `error` event.
- If the client disconnects, the backend stops the AI call.
- `POST /api/recipes/explore` returns the same validated ideas, all at once.

#### Check streaming through Caddy locally

In a disposable Compose project with a fresh database and fake credentials,
use `CADDY_DOMAIN=localhost` and publish Caddy's HTTPS port on loopback.
Attach a service named `fake-ai` to the `proxy` network with
`python:3.11-slim` and run [the streaming fixture](../../tests/fixtures/explore_sse_stub.py)
mounted as `/fixture.py`. Set the test API's `AI_BASE_URL` to
`http://fake-ai:9000`, enable `AI_RECIPE_ENABLED`, and supply a dummy
`AI_API_KEY`. Use Caddy's local CA certificate for curl.

With a disposable API token in `TEST_API_TOKEN`, run this against the local
HTTPS port (18444 in this example):

```sh
curl -N --cacert local-ca.crt -i https://localhost:18444/api/recipes/explore/stream \
  -H "Authorization: Bearer $TEST_API_TOKEN" \
  -H 'Accept-Encoding: gzip' -H 'Content-Type: application/json' \
  -d '{"mode":"natural_language","natural_language":"Suggest dinner","locale":"en"}'
```

The response has `Content-Type: text/event-stream` and no `Content-Encoding`.
Once the first `idea` appears, release the second from another terminal
using the same Compose project and file options:

```sh
docker compose exec -T fake-ai python -c \
  "import urllib.request; urllib.request.urlopen('http://127.0.0.1:9000/release')"
```

The second `idea` and `done` should then arrive. A populated
`GET /api/recipes` response accepts `gzip` or `zstd` compression.

Expand is not streamed to the client: a draft can only be validated as a whole (a step in the
wrong language or a missing step makes the whole draft unusable).

### Timing

The backend streams every text reply from the AI provider (`AI_STREAM=true`), so a slow but
progressing reply is not cut off. Limits **per round** (the repair round gets its own):

| Limit | Default | Meaning |
|---|---|---|
| First data | 20 s | Something (text or reasoning) must arrive within this time |
| Idle | 15 s | The stream may not stall longer than this |
| Round | 50 s | One round, retry included |

Worst case for a request with a repair round is about 100 s. A client calling the non-streamed
`/explore` or `/explore/expand` should wait at least **120 s**. On `/explore/stream` the 10 s
ping keeps an idle-based client timeout (such as `URLRequest.timeoutInterval`) from firing.

### AI errors

The AI may answer Explore with `{"ideas": [...]}` or a bare list of ideas. Both work. As long
as one idea passes validation the response is `200`.

Explore and Expand HTTP errors use the standard envelope. See [API errors](errors.md).

| Status | `code` | When | What the app should do |
|---|---|---|---|
| `503` | `ai_unavailable` | AI is not configured or is disabled | Hide or disable AI features (see `GET /api/capabilities`). Retrying does not help |
| `502` | `ai_upstream_error` | The provider timed out, failed, or returned nothing usable | Offer "retry" |

The client receives a public detail message. The backend keeps provider diagnostics in its
log, with one line per AI call and one per failed request.

```
INFO:     stock_manager.api.ai_client: AI explore/first ok model=deepseek-flash stream 12.4s first_data=1.1s reasoning=3.2s chars=1830 tokens=812/1430 finish=stop
WARNING:  stock_manager.api.ai_client: AI explore/repair fail timeout_idle model=deepseek-flash stream 31.0s first_data=1.0s reasoning=- chars=620 tokens=?/? finish=-: AI stream stalled for 15s
WARNING:  stock_manager.api.ai_client: POST /api/recipes/explore -> ai_upstream_error [no_usable_ideas]: AI reply contained no usable ideas: Idea #1 title "Tomato soup" is not in Simplified Chinese. | ...
```

Image calls do not log reply text. Their log line shows the time, `finish`, `tokens` (prompt/completion), `reasoning_chars` and `attempts`.

| Reason | Meaning |
|---|---|
| `timeout_first_token` | Nothing arrived within the first-data limit |
| `timeout_idle` | The stream stalled |
| `timeout_round` | The round took longer than the round limit |
| `timeout` | A non-streamed request timed out |
| `connection` | The provider could not be reached (or the connection broke mid-reply) |
| `http_error` | The provider returned an HTTP error. Its message is logged (401 / 403: "check AI_API_KEY") |
| `stream_error` | The stream carried an error or a broken chunk |
| `no_content` | The reply was empty or only whitespace. DeepSeek documents that JSON mode occasionally does this. The call is retried once when another attempt of the same length fits in the round limit. The log then shows `rounds=2` |
| `truncated` | The reply hit `max_tokens` (`finish=length`) and is not complete JSON, or reasoning used the whole budget before any content. Not retried |
| `not_json` | The reply is not JSON (its start is logged) |
| `no_usable_ideas` | Explore: no idea passed validation (the first problems are logged) |
| `draft_unusable` | Expand: no draft passed validation (the first problems are logged) |

`LOG_LEVEL` (default `INFO`) sets the level of the backend's own log lines.

### Expand an idea into a draft

`POST /api/recipes/explore/expand`

Expand turns one Explore idea into a full recipe draft with ingredients and steps. The draft
is **not saved automatically**. The app lets the user review it and save it with
`POST /api/recipes`.

Request: `{"idea": <an idea from Explore>, "locale": "zh-CN"}` (`locale` optional).
Extra fields such as `title_original` and `translation` are ignored so clients
can send the full Explore idea. The title can contain up to 255 characters,
description and reason up to 1,000 each, and short text fields up to 100 each.
Each string list accepts up to 50 entries of 255 characters each. The existing
enum fields still accept their defined values. An unrelated idea returns
`422 idea_not_cooking` without a repair call.

Response:

```json
{
  "locale": "zh-CN",
  "draft_hash": "b0fa3b67f65723b9a747c484e95727c8894a7b6d487ffb1b41892006b2b24e4d",
  "recipe_draft": {
    "title": "番茄炒蛋", "category": "vegetable_dish", "description": "…",
    "difficulty": "easy", "servings": "2", "cook_time_minutes": 15, "raw_markdown": null,
    "ingredients": [{"ingredient_name": "番茄", "normalized_name": null, "quantity": "2",
                     "unit": "个", "is_optional": false, "is_seasoning": false, "sort_order": 0}],
    "steps": [{"step_number": 1, "instruction": "…"}],
    "equipment": []
  },
  "warnings": [{"code": "draft_ai_generated", "params": {}}]
}
```

- `recipe_draft` has the fields of `POST /api/recipes`. `category` may be `null`: the user picks
  one before saving. Missing `difficulty`, `servings` and `cook_time_minutes` stay `null`
  (`cook_time_minutes` falls back to the idea's estimate). There are no invented defaults.
- The prompt lists recipe-eligible inventory with units. An ingredient that matches stock
  (synonyms included) uses the stock item's exact name, so cooking the saved recipe finds it.
- Steps are renumbered 1, 2, 3, ….
- AI drafts allow 255 characters for the title, 1,000 for the description,
  60 ingredients with names up to 255 characters, and 50 steps of up to
  2,000 characters each. Screenshot import allows up to 4,000 characters per
  step. Dining-note guesses use the same draft limits and retain the 300-character
  limit on guess notes. Truncation adds `field_value_truncated` with
  `params.field`. The server hashes the resulting draft for `ai_saved`
  recognition.

When the AI fails, Expand returns `502` / `503` like Explore. There is no fallback draft. The
user can retry or create the recipe by hand.

To save an Expand draft, send its `draft_hash` as `ai_draft_hash` in `POST /api/recipes`.
The hash excludes `category` and `equipment`. An unchanged draft saves as
`ai_saved` with source name `AI`. Missing or mismatched hashes save as `user`.
An edit converts an `ai_saved` recipe to `user`. Favoriting preserves its source.
Earlier saved recipes keep their existing source.

### AI Boundary

AI powers Explore, Expand, AI intake and speech transcription. Today Recommendations use local scoring, not AI.

- `GET /api/capabilities` (needs the API token) tells the app what is available:
  `{"ai": {"text": true, "vision": false, "asr": false}}`. `text` is true when AI is enabled and
  configured. Use it to decide whether to show Explore and text intake. `vision` enables photo
  and receipt intake, and `asr` enables speech transcription.
- If AI is disabled or fails, Explore and Expand return `503` / `502` (see above).
- All AI calls go through one client (`stock_manager/api/ai_client.py`). It asks for JSON output
  (`response_format: json_object`), also accepts JSON in a code fence, streams text replies, and
  logs every call (see [AI errors](#ai-errors)).
- AI configuration uses the following environment variables. They are read once at startup:
  restart the backend after changing them. An invalid value is logged and turns AI off.

| Variable | Default | Description |
|---|---|---|
| `AI_RECIPE_ENABLED` | `false` | Enable AI features |
| `AI_BASE_URL` | `https://api.deepseek.com` | AI provider base URL |
| `AI_API_KEY` | — | API key |
| `AI_MODEL` | `deepseek-flash` | Model name (`deepseek-chat` is retired) |
| `AI_TEMPERATURE` | `0.2` | Response temperature |
| `AI_IMAGE_THINKING` | `false` | `false`: image intake sends `thinking: {"type": "disabled"}`. `true`: no thinking setting is sent (the provider default) |
| `AI_STREAM` | `true` | Stream text replies from the provider (`false`: one JSON body per request) |
| `AI_MAX_TOKENS` | `8192` | `max_tokens` per request (reasoning counts toward it on thinking models) |
| `AI_FIRST_TOKEN_TIMEOUT_SECONDS` | `20` | Streamed: first data must arrive within this time |
| `AI_IDLE_TIMEOUT_SECONDS` | `15` | Streamed: longest allowed gap between chunks |
| `AI_TIMEOUT_SECONDS` | `30` | Timeout per non-streamed text request (`AI_STREAM=false`) |
| `AI_IMAGE_TIMEOUT_SECONDS` | `60` | Timeout per image request (images are not streamed) |
| `AI_TOTAL_TIMEOUT_SECONDS` | `50` | Upper bound for one text round, retry included. The repair round gets its own |
| `AI_IMAGE_TOTAL_TIMEOUT_SECONDS` | `110` | Upper bound for one image call, including retries and one retry after an empty reply |
| `AI_MAX_RETRIES` | `1` | Retries after a connection error, `429` or `5xx`, before any content arrived. Timeouts are not retried |

## Photos

Recipes can have imported HowToCook photos and user photos. HowToCook
photos can be hidden or unhidden. User photos can be deleted. List photos
to manage hidden originals.

| Group | Association | User photo limit |
| --- | --- | --- |
| `gallery` | Recipe | 12 per recipe |
| `step` | Stored `step_number` | 3 per step |
| `cooked` | Cooked `usage_history_id` | 6 per record |

Imported photos are excluded from each limit. If a recipe edit removes a
step number, its photos move to the end of the gallery. A fork shares the
files for visible gallery and step photos and gets its own photo records.

Recipe detail, recipe lists, and recommendations return `cover` and
`cover_mode`. The server uses the manually chosen visible photo
(`chosen`), then the most recently uploaded user photo across all groups
(`auto`), then the first visible HowToCook photo by position (`auto`).
With no eligible photo, `cover` is null and `cover_mode` is `none`.

| Method and path | Behavior |
| --- | --- |
| `GET /api/recipes/{id}/photos` | Returns `cover`, `cover_mode` and all photo records, including hidden originals, sorted by group, step number, position and ID. |
| `POST /api/recipes/{id}/photos` | Sends one multipart `file` and optionally one of `step_number` or `usage_history_id`. Returns the new photo with status 201. |
| `PATCH /api/recipes/{id}/photos/{photo_id}` | Updates `position` (0 through 2,147,483,647), `caption`, or `step_number` for user photos. Set a user step photo's `step_number` to null to move it to the gallery. An imported photo accepts only `hidden`. Any other field causes the entire update to return 409. |
| `DELETE /api/recipes/{id}/photos/{photo_id}` | Deletes a user photo. |
| `PUT /api/recipes/{id}/cover` | Selects a visible photo with `{"photo_id": 12}`. |
| `DELETE /api/recipes/{id}/cover` | Restores automatic cover selection. |
| `GET /api/photos/{photo_id}/image?size=thumb` | Fetches JPEG bytes. Omit `size` or use `full` for the full image. Send the bearer token and optionally `If-None-Match`. |
| `GET /api/recipes/{id}/cook-history` | Lists cooked records newest first with their notes and photos. Supports `limit` (1–100) and `offset`. With `MEDIA_DIR` unset, each record has an empty `photos` list. |

A successful `POST /api/recipes/{id}/cook` returns the
`usage_history_id` for that cook. Pass it when uploading photos for the
record.

Upload JPEG, PNG or WebP files up to 5 MiB. The server stores a JPEG up to
1600 pixels on the longest side and a 400-pixel JPEG thumbnail. JPEG
re-encoding strips EXIF metadata, including GPS coordinates.

Pass `--with-photos` when importing HowToCook to add local images. The
first image goes into the gallery. Subsequent images following an
operation step belong to that step, except preview and finished-dish
images, which go into the gallery. Other images also go into the gallery.
Remote references and missing files are skipped. Re-import matches photos
by source path and preserves each space’s hidden and manual cover settings.

## Importing recipes from screenshot text

The server supports this. The iOS app does not use it yet.

Send `POST /api/recipes/parse-text-jobs` with `pages` in screenshot order,
an optional `source_url`, and an optional `locale`. Each page is an object
with a `text` field. Send 1–9 pages, up to 4,000 characters each and
12,000 characters total. The recognized text is sent to the household's
AI provider. The screenshots stay on the device. The server stores the
source URL as metadata and never fetches it.

HTTP 202 returns the job ID. Use the AI job endpoints to read, wait for, or
cancel the job. A successful result contains `recipe_draft`, `draft_hash`,
`locale`, and `warnings`, like Explore expand. Warnings can flag missing
quantities, incomplete steps, or uncertain text recognition. The job and
its input expire 24 hours after it finishes.

Review the draft before saving via `POST /api/recipes` with its
`ai_draft_hash`. The draft itself does not create a recipe. A source URL
may be edited or removed without changing the draft hash. Recipe create
and update accept HTTP and HTTPS URLs up to 500 characters. In an update,
omit `source_url` to keep it or send `null` to clear it.

## Exporting and importing recipes

The server supports this. The iOS app does not use it yet.

`GET /api/recipes/export` downloads a version 1 ZIP of user-created and
AI-saved recipes. Use `ids=1,2,3` to select recipes and
`include_photos=false` to omit images. The archive contains UTF-8
`recipes.json` and, when included, full-size user gallery and step
photos. Its manifest includes `source_url` and lists photos in the order
they were added, with each photo's display `position` preserved.
`is_cover` marks the manually selected cover in the current space. If every flag is false,
the imported recipe keeps automatic cover selection.
HowToCook photos, including those carried by a fork, and cook-history
photos are excluded. Without media storage the manifest includes a
`media_unavailable` warning when photos were requested.

`POST /api/recipes/import` accepts that ZIP as multipart field `file` or
the manifest as an `application/json` body. The limits are 200 recipes,
2 MiB of JSON, and 100 MiB of ZIP data. Each recipe can contain up to 200
ingredients and 200 steps. Import reports violations as `422 import_invalid`
with the recipe index and field. Imported recipes and photos are
created together. A validation failure leaves no recipes or photos
from the upload.
Each photo group that exceeds its limit returns one `photo_limit_reached`
error pointing to the first photo over the limit. Other photo errors
are reported on the affected photos.

Use `on_duplicate=skip` (default) to skip titles that are already in
the household's user or AI-saved recipes. Matching ignores whitespace
and case. Both titles in the same file can be imported if neither
already existed. Use `on_duplicate=create` to keep all titles.
`dry_run=true` runs the same validation and returns a preview with null
`recipe_id` values. Results include `created` and `skipped` lists with
zero-based indices into the uploaded recipes.
