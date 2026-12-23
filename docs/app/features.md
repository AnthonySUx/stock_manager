# Stock and shopping

How the server handles stock, categories, the shopping list, expiry
reminders, settings and cleanup. HTTP errors are listed in
[API errors](errors.md).

---

## Retrying writes

An optional `Idempotency-Key` header accepts a hyphenated UUID. Generate a new
key per logical write and keep the original body bytes when retrying. The key
is scoped to the source space for seven days. These routes support it:

- `POST /api/items`, `PATCH /api/items/{id}`, `POST /api/items/{id}/consume`, `POST /api/items/{id}/move`
- `POST /api/restock`, `PATCH /api/restock/{id}`, `POST /api/restock/{id}/done`
- `POST /api/recipes`, `POST /api/recipes/{id}/fork`, `POST /api/recipes/{id}/copy`, `POST /api/recipes/{id}/cook`
- `POST /api/meals`, `POST /api/meals/{id}/entries`, `POST /api/meals/{id}/copy`
- `POST /api/wishes`, `POST /api/wishes/{id}/plan`
- `PUT /api/stock-holds/{cook_id}`
- `POST /api/categories`, `POST /api/members`, `POST /api/intake/confirm`

Other routes ignore the header. Without a key, writes run normally. After
authentication, authorization and validation, the same method, path, account
and body replay the original successful status and JSON with
`Idempotency-Replayed: true`. A different request with the same key returns
`422 idempotency_key_reused`. A failed transaction leaves the key available.
If the write committed but its response is unavailable, treat
`409 request_already_applied` as success and refresh before any dependent step.
Do not repeat the write under a new key.

### Conditional quantity changes

When patching an item or restock quantity, send the previous quantity in
`expected_quantity_value` to detect concurrent changes. Item and restock
requests can also send `expected_quantity_unit` with the original unlocalized
unit. Item patches check the unit only when changing the amount or unit.
Omit either expectation to skip its comparison. Explicit `null` matches an
unset restock quantity or unit. Items reject null expectations. An expectation
alone does not count as an editable field.

After checking for an idempotency replay, the server compares the locked
quantity at three decimal places and compares the unit exactly. A mismatch
rejects the whole patch with `409 item_quantity_changed` or
`409 restock_quantity_changed`. Check the current `params.quantity` and
`params.unit` before editing again.

Stock consumption accepts `expected_quantity_unit` for the original,
unlocalized unit and `expected_quantity_value` for the original amount.
The server compares the unit exactly and the amount at three decimal places
under the same lock as the deduction. Clearing stock from the iOS item editor
sends both expectations. Ordinary iOS consumption omits the amount expectation
so it can deduct the requested quantity after another deduction. Omit either
field to skip its comparison. Explicit `null` returns 422.

A consumed item can be stocked again by patching its quantity to a positive
value. Set `expected_quantity_value` to `0` to ensure it is still empty. The
server recalculates the status using the new quantity and effective expiry.
A different expectation returns `409 item_quantity_changed` with
`params.quantity` equal to zero. Moved items still return `409 item_not_movable`,
and completed restock entries reject conditional changes with
`409 restock_already_done`.

## Stock

### Adding stock

A stock item records:

- Name
- Category (required, chosen from the structured category tree, see [Categories](#categories))
- Purchaser or assigned user
- Date of purchase
- Expiration date when unopened / after opening
- Opening date
- Storage location (refrigerator, freezer, storage cabinet, etc.)
- Quantity and unit
- Notes

For items without an expiration date, use `infinite`.
On `POST /api/items`, `current_expiration_date` and `status` are optional legacy inputs.
The server calculates both fields and ignores the supplied values.

[AI intake](intake.md) drafts several items from text, speech or photos for review before saving.

### Stock list

Each item in the list has:

- Name, category, owner, quantity, unit
- Storage location
- Current effective expiration date
- Status (`active`, `consumed`, `expiring soon`, `expired`)
- Whether notes exist

### Stock preferences

`POST /api/items` and `PATCH /api/items/{id}` accept the following fields.
All members of the space see the same values in item responses.

| Field | Accepted values | Default |
| --- | --- | --- |
| `daily_usage` | Number from 0 to 999999999.999 in the item's unit per day, up to three decimal places | `null` |
| `low_stock_days` | Integer from 0 to 2147483647, the number of days of supply that triggers a reminder | `null` |
| `restock_quantity` | Number greater than 0 and at most 999999999.999 in the item's unit, up to three decimal places | `null` |
| `plan_priority` | Boolean indicating priority in the shopping plan | `false` |

Omit a field on PATCH to retain its value. Pass `null` to clear any of the
first three fields. Use `false` to turn off `plan_priority`, which rejects `null`.
Product form or size continues to use `label`.

Full and partial moves preserve all four values. A purchase linked to a source
item inherits its preferences. When the new batch uses a different unit,
`daily_usage` and `restock_quantity` are cleared because no conversion is made.
Purchases without a source use the defaults.

`GET /api/items/{id}` computes the current status for the household date on
each read, even before a list refresh. Moved records keep their `moved` status.

### Stock in use

While someone cooks, the app can tell the household how much stock that cook is
using. This is a hint. It never changes `quantity_value` and never blocks an
edit, deduction, move or deletion.

- `PUT /api/stock-holds/{cook_id}` creates or replaces the amounts of one cook.
  The app generates `cook_id`, a UUID. The body has an optional `meal_id` and
  `lines` with `dish_index`, `recipe_id`, `item_id` and `quantity` in the stock
  unit. Send every dish that is not finished yet. Use a different `dish_index`
  for each serving when a recipe appears twice. Stock that no longer exists is
  skipped, so compare the returned `lines`.
- `DELETE /api/stock-holds/{cook_id}` releases a cook. Repeating it is safe.
- `POST /api/recipes/{id}/cook` accepts `cook_id` and `dish_index` and releases
  that dish in the same transaction as the deduction. Without `dish_index`, it
  releases every serving of the recipe in that cook.

Amounts expire six hours after the last `PUT`. Items return them as `in_use`,
one entry per cook with `cook_id`, `member`, `quantity` and `expires_at`. The
total can exceed `quantity_value` when stock was used in the meantime. Amounts
are ignored while the stock unit differs from the one they were recorded in.
A move to another space does not carry them over.

### List pagination

`GET /api/items` and `GET /api/restock` accept optional `limit` (1–100) and
`offset` (0 or greater). The response is a JSON array. Omit `limit` to return
all rows starting at `offset`. An offset past the last row returns an empty array.

Use `GET /api/items?in_stock=true` to exclude consumed and moved items before
pagination. This filter combines with category, owner, location and status.
With `in_stock` omitted or false, the default list includes consumed items
and excludes moved items unless explicitly requested with `status=moved`.
A consumed item can still be edited and returns to current stock once its
quantity is positive.

Stock items are ordered by ID. Restock lists show pending entries before done
entries and order each group by ID.

### Search and filter

- **Search**: by name, category, member name or free-text owner, location, and notes. Case-insensitive, and the keyword
  is matched literally: `%` and `_` are ordinary characters (recipe search works the same way).
- **Filters**: by category, owner, location, status. Both list and search accept
  `owner_member_id` for a member, `owner=none` for shared items, and `owner` for free text
  on items without a linked member.

Stock and restock responses include `created_by_member_id` and `created_by`
for the member who added the record, independently of its owner. See
[household activity](family.md#activity-log).

### Product labels

Keep the generic product type in `name` and put the printed brand, variant, or
size in the optional `label`. Item and restock writes trim labels, accept up
to 100 characters, and clear the label for a blank or null value. Inventory
keyword search includes labels. Recipe and restock matching use product names.
A restock entry created from stock copies its label by default.

### Edit

Edit one or more fields: name, category, owner, purchase date, quantity, location, expiration dates, notes.
Current expiration date and status are calculated automatically. A supplied
`current_expiration_date` is accepted as a legacy input and automatically replaced.

On `POST /api/items` and `PATCH /api/items/{id}`, the backend trims `name`, `owner`
and `location`. Blank names and locations return `422`. Stock write quantities, including
`quantity_value` and `POST /api/items/{id}/consume`'s `quantity`, must be positive
and finite. NaN and Infinity return `422`.
Stored quantities use up to nine integer digits and three fractional digits. Write
amounts round to the nearest thousandth, with midpoint values rounded up. Values
that round to zero or exceed the storage range return `422`. Response quantities
remain JSON numbers.

A stock item can belong to a [household member](family.md#members), have a
free-text owner, or be shared. Use either `owner_member_id` or `owner` in a
write. Set `owner_member_id` to null to clear a member assignment. A nonempty
`owner` switches the item to free text. A blank `owner` clears free text.

Item responses include `owner_member_id` and, when linked, `owner_member`
with the member's ID, current name, color, and archive flag. The `owner` string
shows the member's current name, free text, or an empty string for shared stock.
Archived members can remain linked to existing stock.

Validation (returns `422`):

- Including a `status` key in `PATCH /api/items/{id}` returns `item_status_readonly`,
  including when the value is `null`.
- Dates must be real calendar dates in `YYYY-MM-DD` form (`2026-02-30` is rejected).
  Expiration dates may also be `infinite`. `purchase_date` and `opened_date` may not.
- An unopened expiration date before the purchase date returns `expiration_before_purchase`.
  The check applies when create or restock completion supplies a purchase date, or when an
  item edit supplies either the purchase date or unopened expiration date. If create or
  restock completion defaults the purchase date to today, an already expired item is accepted.
- An opened expiration date before the opening date returns `opened_expiration_before_opened`.
- On edit, leave a field out to keep it. Sending `null` is only allowed for
  `opened_date`, `opened_expiration_date` and `notes`. Setting `opened_date` to
  `null` also clears `opened_expiration_date`.

### Consume and delete

- **Consume** with `POST /api/items/{id}/consume`. Each request deducts the full
  requested quantity or returns an error. Send `expected_quantity_unit` to
  reject the deduction with `409 item_quantity_changed` if the original
  unit has changed. The response includes the current `params.quantity` and
  `params.unit`. Omit the field for the legacy behavior. Unit mismatches are
  checked before quantity and stock status, and a successful idempotent
  replay returns the original response. A request above the available stock
  returns `422 consume_exceeds_stock` with `params.available`. An already
  consumed item returns `409 item_already_consumed`. Stock and restock quantities
  stay unchanged on all of these errors.
- Set `add_to_restock: true` in the consume body to queue the amount deducted
  for either a partial or full consume. The operation saves the stock change
  and restock entry together. The response retains the stock fields at the top
  level and includes `restock_item` with the created entry or `null`.
- **Delete** with `DELETE /api/items/{id}`. Add `?add_to_restock=true` to queue
  a pending entry for the stock item's remaining quantity when it is above
  zero. The entry has `source_item_id: null`, and the delete and restock insert
  commit together.

---

## Categories

Inventory categories are stored in a `categories` table. Stock items reference one by
`category_id` (required). Restock items can leave it empty (`category_id` nullable), but
a category is required when a restock item is marked done and moved into stock.
A restock item that points to a category or source item that does not exist is rejected with `400`.

- Two levels at most: top-level category → subcategory. The `sort_order` field
  accepts signed 32-bit integers on create and edit. Lower values sort first.
- Default system categories are seeded on backend startup. Examples: 食品, 药品/健康, 家居清洁,
  个人护理, 宠物, 母婴, 电子/工具, 其他, plus subcategories such as 蔬菜, 肉类, 饮品.
- Users can add their own top-level categories or subcategories. System categories cannot be deleted.
  A category cannot be deleted while it has subcategories or while stock or restock items still use it.
- Moving: `PATCH /api/categories/{id}` with `"parent_id": <top-level id>` moves a user
  subcategory under another parent. `"parent_id": null` moves it to top level. Leaving
  `parent_id` out keeps the current parent. System categories keep their name and parent,
  and a name must be unique under its (new) parent.
- Seeding is idempotent: a missing default subcategory is recreated under its existing parent.
- API: `GET /api/categories` (tree), `GET /api/categories/flat`, `GET /api/categories/{id}`,
  `POST`, `PATCH /api/categories/{id}`, `DELETE /api/categories/{id}`.

### Recipe eligibility (`recipe_usage`)

Each category has a `recipe_usage` value. It controls whether its stock is used by recipe
features: recommendations, Explore, consume preview and cooking.

| Value | Behavior | Default examples |
|---|---|---|
| `always` | Used normally | 蔬菜, 水果, 肉类 |
| `conditional` | Used with reduced weight (match +6 instead of +10, expiring +20 instead of +40) | 饮品, 零食, 冷冻食品, 罐头/包装食品, 即食/熟食, 其他食品, top-level 食品 |
| `never` | Never used, never deducted by cooking | 药品, 宠物, 家居清洁, 个人护理, 未分类 |

A new subcategory inherits its parent's `recipe_usage` unless one is given.

---

## Shopping list

The app's shopping list is the restock list in the API (`/api/restock`).
Entries are `pending` until bought, then `done`.

- Add, edit and delete entries.
- Mark an entry as bought with `POST /api/restock/{id}/done`, fully or in
  part. This creates the stock item and updates the entry together, or does
  neither. An entry that is already done returns `409 Conflict` and adds
  nothing to stock. The purchase uses the shopping entry's unit.
- When [AI intake](intake.md) completes or partially fills a shopping entry
  with a quantity and unit, enter the purchased amount in the same unit.

`POST /api/restock` and `PATCH /api/restock/{id}` trim `name` and reject blank
names with `422`. When supplied, numeric `quantity_value` and
`POST /api/restock/{id}/done`'s `purchased_quantity` must be positive and finite.
NaN and Infinity return `422`.

On `PATCH /api/restock/{id}`, send `null` to clear `notes`, `category_id`,
`quantity_value` or `quantity_unit`. Omit a field to keep its value. A null
`name` returns `422`. An empty object returns `400`.
Responses use `pending` and `done`. Use `/done` to complete a purchase.
Any `status` key in a PATCH request returns `422 restock_status_readonly`.

On `POST /api/restock/{id}/done`, optional `expected_quantity_value` and
`expected_quantity_unit` describe the remaining quantity and raw unit shown
during purchase review. The same omission and null rules apply. If either
expectation differs from the locked row, the server returns
`409 restock_quantity_changed` with the current quantity and unit, leaving
both stock and the list unchanged. Shopping-cart and needed-now changes do
not affect this comparison. After a conflict, refresh the list and review the
purchase again. A replay of a successful idempotent request returns its
original result.

On `POST /api/restock/{id}/done`, the request location is trimmed and limited
to 100 characters. The location comes from the request or the
source stock item. If neither provides it, the request returns
`422 restock_item_invalid` with `params.field: "location"`. Ownership is
optional. Omit both owner fields to inherit the source item's active member
or free-text owner, if available. The backend derives expiration and status
using the same rules as item creation.

### Review a restock purchase

`GET /api/restock/{id}/stock-draft` suggests purchase fields and a `basis`
for each suggestion. The restock quantity and category take precedence.
The source item and the latest same-name item can supply the owner, location,
and unopened shelf life. Names use the duplicate-check rules. The draft
projects unopened shelf life from the household's current date. Review and
send an explicit `unopened_expiration_date`. Older clients still receive the
`infinite` default if they omit it.

When the purchase is smaller than the listed quantity, send
`remaining_action: "keep"` to leave the difference pending or
`remaining_action: "drop"` to close the entry. A shortfall without a choice
returns `422 restock_remaining_action_required`. A full purchase or a
purchase against an entry with unknown quantity needs no choice. The response
includes `message`, `status`, `remaining_quantity` (zero when done), and
`stock_item_id`.

Restock responses include `stocked_today_item_ids` for pending entries. The
IDs match by name or synonym and refer to stock created on the household's
current date. The app can warn about a possible duplicate purchase before
completing the entry. Done entries return an empty list.

### Needed-now shopping items

Mark a pending item with `POST /api/restock/{id}/needed-now` or clear it with
`POST /api/restock/{id}/not-needed-now`. Create and patch also accept
`needed_now`. Repeating a mark preserves its first timestamp. Done items keep
`needed_now_at` as history and return `409 restock_already_done` on mark changes.

The list returns needed-now pending items first. Filter with `needed_now=true`
or `needed_now=false`. A partial purchase preserves the mark, which stays
active until cleared or the item is completed.

### Product note photos

Upload one JPEG, PNG, or WebP as multipart `file` to
`POST /api/restock/{id}/photos`. The server stores a JPEG and thumbnail,
strips image metadata, and allows up to three photos per product. An optional
`X-Member-Id` records the uploader. Uploads to done entries return 409.

`GET /api/restock/{id}/photos` returns photos ordered by position. Photos from
a source item with a different product key follow the entry's own photos and
carry `via_source_item: true`. The product key lowercases the name and removes
whitespace. Spelling variants share a key only when those rules produce the
same result. Photos stay available across purchases and list cleanup.

Use `GET /api/note-photos/products` to list saved products and counts, or
`GET /api/note-photos/products/{product_key}` to list one product's photos.
`PATCH /api/note-photos/{id}` sets `position` (0 through 2,147,483,647), and
`DELETE` removes the photo.
Uploads, reorders, and deletions can return `409 photo_upload_busy` when
a write for the same product holds the lock for more than 10 seconds.
`GET /api/note-photos/{id}/image` serves the JPEG, with `?size=thumb` for the
thumbnail and the same ETag behavior as recipe photos.

Restock responses include `note_photo_count`, including visible source photos.
Without configured photo storage the count is zero and the photo endpoints
return `503 media_unavailable`.

### Duplicate check

`GET /api/restock/duplicates?name=<name>` lists pending restock items that look
like the same thing, so the app can offer to edit an existing entry instead of
adding a second one. It is read-only and `POST /api/restock` does not enforce it.

- Two names match when they are equal after trimming and case folding
  (`match_reason: same_name`) or belong to the same ingredient synonym group,
  for example `egg` and `鸡蛋` (`match_reason: synonym`). This is the same rule
  "missing ingredients to restock" uses to skip pending entries.
- There is no substring matching: `egg` does not match `eggplant`, and `鸡蛋`
  does not match `鸭蛋`.
- Done items are ignored.
- `name` is required, 1–255 characters, and not blank. Otherwise `422`.

The response has `query` (trimmed), `normalized_name` (the synonym group's
canonical name, or the trimmed name) and `candidates`: restock items in ID
order, each with the usual restock fields plus `match_reason`.

### Shopping check

While shopping, a pending item can be checked off ("in the cart") without
entering stock details. Stocking it later still goes through
`POST /api/restock/{id}/done`.

- `POST /api/restock/{id}/shopping-check` sets `shopping_checked_at`. Repeating
  it keeps the first time.
- `POST /api/restock/{id}/shopping-uncheck` clears it. Repeating it is allowed.
- Neither call changes `status` or creates stock. Both return the restock item,
  `404 restock_not_found` for an unknown ID, and `409 restock_already_done` for
  a done item.
- Responses include `shopping_checked` (true when `shopping_checked_at` is set)
  and `shopping_checked_at`. `PATCH` cannot change them.
- `GET /api/restock?status=pending&shopping_checked=false` lists what is still
  to buy. `shopping_checked=true` lists what is in the cart.
- A partial `/done` leaves the rest pending and unchecked, so it shows up on
  the shopping list again. A full `/done` closes the entry.

---

## Expiry reminders

Items are shown as `expiring soon` when within a configurable number of days (default: 2) of their effective expiration date.

- When both the opening date and the after-opening expiration are set, use
  the earlier of the package expiration and the after-opening expiration.
- If either field is missing, use the package expiration. Clearing the opening
  date also clears the after-opening expiration.
- `infinite` is later than any finite date. If both dates are `infinite`, the
  effective expiration is `infinite`. Items with no effective deadline are excluded.
- Consumed and deleted items are excluded

The backend refreshes stored statuses before listing, searching, or cleaning up stock,
reading reminders, recommending recipes, previewing consumption, and loading Explore
inventory. Changing the reminder window or household timezone also refreshes statuses.
The refresh updates only rows whose status has changed. `GET /api/items/reminders` returns
`expiring soon` items first, then `expired` items, each in id order.

---

## Settings

Household settings are read with `GET /api/settings` and changed with
`PATCH /api/settings`:

- `expiration_reminder_days`: number of days before expiration to trigger `expiring soon` status.
  A whole number from 0 to 365, sent as a number or a numeric string and returned as a string.
  Other values are rejected with `422`.
- `default_locale`: the language of AI-generated text for the whole household: `zh-CN`,
  `en` or `ja`. Tags such as `zh-Hans` or `en-US` are normalized. Other values are a `422`.
  `null` (the default) means "follow the device" (`Accept-Language`). See
  [Language of AI output](recipes.md#language-of-ai-output).
- `default_timezone`: an IANA name such as `Asia/Tokyo`, used wherever "today" matters:
  expiring-soon / expired status, the default purchase date, and stock status after cooking.
  `null` (the default) uses the server's local date. An unknown name is a `422`.
- `kitchen_equipment` contains the household's special equipment codes in catalog order.
  Send a list to replace the entire selection. Omit the field or send `null`
  to keep the current selection.
- `kitchen_equipment_configured` reports whether a selection has ever been saved.
  Saving an empty list enables filtering with no special equipment available.
  See [Kitchen equipment](recipes.md#kitchen-equipment).

Send `""` to clear `default_locale` or `default_timezone` (back to `null`).

`default_database` was removed from the API (the app always uses MySQL). A client that still
sends it is not rejected. The field is ignored. The legacy CLI keeps its own `settings.json`
with `default_database` (see `docs/cli.md`).

---

## Cleanup

Cleanup removes records that are no longer needed in daily views.

- `POST /api/items/clean` removes `consumed` stock by default. It removes
  `expired` stock only when asked, because an expired item may still be in
  the house.
- `POST /api/restock/clean` removes `done` shopping entries.
- Other statuses return `400`. The app asks for confirmation first.
