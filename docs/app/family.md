# Family

Members, meal plans, wishes, the activity log, copying between spaces and
Recently deleted.

The iOS app uses members, meal plans with votes (#115), meal copy, spaces
and Recently deleted. Today's menu on the home screen is the part of the meal
plan dated today; a calendar button opens the plan for earlier and later
days. Wishes and the activity log are available on the server, but the app
does not use them yet.

## Members

With the household token, profiles record who acted through the optional
`X-Member-Id` header. Endpoints that require an acting member return
`422 member_required` when the header is missing. Endpoints that read the
header return `422 member_invalid` for an invalid, missing-in-storage, or
archived ID.

- `GET /api/members` lists profiles by position and then ID. Set
  `include_archived=true` to read archived profiles.
- `POST /api/members` accepts `name` and `color`. Names are trimmed, have 1–30
  characters, and are unique among active profiles after Unicode NFKC
  normalization and case folding. Colors use `#RRGGBB`.
- `PATCH /api/members/{id}` updates the name, color, or position of an active
  profile. Position accepts signed 32-bit integers, including negative values
  for sorting a profile ahead of zero.
- `POST /api/members/{id}/archive` archives a profile and preserves its
  historical references. Repeating the request returns the archived profile.

## Profile PINs

A profile PIN helps people avoid selecting the wrong profile. It is not a
security boundary. Requests still use the household token, and the PIN does
not authenticate `X-Member-Id`. Member responses use `has_pin` to show whether a PIN is set.

- `PUT /api/members/{id}/pin` sets a four-digit string `pin`. Include
  `current_pin` when changing an existing PIN.
- `POST /api/members/{id}/verify-pin` accepts `pin` and returns `204` on success.
- `DELETE /api/members/{id}/pin` accepts either `current_pin` or `force: true`.
  The app should ask for confirmation before a forced clear.

After five wrong attempts in five minutes, verification and PIN changes
return `429 pin_locked` with `params.retry_after` in seconds. Forced clearing
remains available.

## Meal plans

List household meals with `GET /api/meals?from=YYYY-MM-DD&to=YYYY-MM-DD`.
With no bounds, the list includes today through seven days ahead and earlier
meals still marked `planned`. Explicit ranges include both dates and cover
up to 62 days. A single bound opens a 62-day window in the corresponding
direction. Results are sorted by date, slot, and ID. Several meals can share
one date and slot.

- `POST /api/meals` accepts a date, slot, optional note, and up to 20 initial
  entries. Set `status` to `done` to record a meal that already happened.
  The default is `planned`. Slots are `breakfast`, `lunch`, `afternoon_tea`, `dinner`, and
  `late_night`. A supplied `X-Member-Id` records the creator.
- `GET /api/meals/{id}` returns the meal with its ordered entries.
- `PATCH /api/meals/{id}` moves the meal or edits its note (up to 200 characters).
  `DELETE /api/meals/{id}` deletes it.
- `POST /api/meals/{id}/entries` appends either a `recipe_id` or free `text`
  (1–100 characters). `DELETE /api/meals/{id}/entries/{entry_id}` removes it
  and returns 204. The optional query parameter `delete_empty_meal=true`
  also moves the meal to Recently Deleted if it has no remaining entries
  and its note is missing or blank. This check and the deletion happen in
  the same transaction, so a dish or note someone else already saved keeps
  the meal. The default is `false` and leaves the meal in place. The iOS app
  requests cleanup when removing its last dish and refreshes the meal. Older
  servers ignore the flag and can leave an empty meal.
  `PUT /api/meals/{id}/entries/order` accepts all `entry_ids` in the new order,
  once each.
- `POST /api/meals/{id}/status` accepts `planned`, `done`, or `skipped`.

Meal entries include `last_cooked_on`, the linked recipe's most recent
cook date in the household timezone. It is null for a recipe that has
never been cooked and for free-text entries. It belongs to the recipe, not
to the meal: rice cooked at lunch also has today's date in a planned dinner.
`cooked` says whether the entry was cooked as part of this meal (a cook
recorded with this meal's `meal_id`). When a meal lists the same recipe more
than once, its cooks mark those entries in order.

Send `meal_id` when [recording a cook](recipes.md#consume-preview-and-cook)
for a recipe in a planned meal. The meal becomes `done` once each recipe
entry has a linked cook. Repeated recipes count separately, and text entries
have no cook requirement. A meal containing only text entries uses manual
status changes.

When a recipe is deleted, its entries are removed from planned meals.
Historical entries keep the recipe title as text, truncated to 100 characters.

## Wishes and votes

- `GET /api/wishes` lists open wishes. Set `status=planned` or
  `status=dismissed` for the other lists. Open wishes with earlier target dates
  remain visible with `past_target: true`.
- `POST /api/wishes` requires `X-Member-Id` and accepts either `recipe_id` or
  free `text` (1–100 characters). Both `target_date` and `target_slot` are optional.
- `POST /api/wishes/{id}/plan` accepts either `meal_id` for an existing meal or
  `date` and `slot` for a new one. It requires an open wish, adds an entry and
  copies the wish's votes. If the meal is done, the same transaction changes it
  back to planned and records the status change in the activity log. Skipped
  meals return `409 meal_not_planned`.
- `POST /api/wishes/{id}/dismiss` dismisses an open wish.

Creating and planning wishes support [retries with `Idempotency-Key`](features.md#retrying-writes).

Each wish response includes a `title` with the linked recipe's current title
or the wish's own text.
It also includes `last_cooked_on`, the linked recipe's most recent
household cook date, or null for an uncooked recipe or a text wish.

Use `PUT` with `{"value": "want"}` to set or replace a vote, or `DELETE` to
remove it, on either of these paths. Both operations require `X-Member-Id`.

- `/api/wishes/{id}/vote` for an open wish
- `/api/meals/{meal_id}/entries/{entry_id}/vote` for an entry in a planned meal

The other vote values are `neutral` and `not_want`. Every wish and meal entry
includes its votes with each member's archive flag, and `vote_counts` for all
three values. Votes from archived members still count. Closing a wish or meal
keeps its votes readable. Deleting a meal or entry removes the affected entry
votes. Deleting a recipe turns a linked wish into a text wish with its title,
truncated to 100 characters.

## Activity log

`GET /api/activity` lists household changes newest first. The response has
`items` and a nullable `next_cursor`. Send that cursor with the same filters
to get the next page. `limit` defaults to 50 and accepts 1–100. Filter by
`from` and `to` in household dates, or by `member_id`, `entity_type`,
`entity_id`, `action`, and `operation_id`.

Each entry includes its acting member and a UTC timestamp. Rows from the
same request share an operation ID, including a cook and each stock
deduction. Updates show changed fields as pairs of old and new values.
Member references use IDs and responses show the current member profile,
including its archive flag. Free-text notes are shortened to 200 characters.
Photos are represented by ID and hash. PINs, tokens, and AI input and output
are excluded.

Recipe creation and deletion entries include nonempty ingredient, step,
and equipment lists. Updates show only the lists that changed, with the
full before and after values.

Stock, restock items, recipes, and recipe photos expose
`created_by_member_id` and `created_by`. Cook responses and history expose
`cooked_by_member_id` and `cooked_by`. The objects show the member's current
name, color, and archive flag. Existing records and writes without a member
header have null attribution.

Activity is household information. The household token does not verify
which member supplied `X-Member-Id`, so the log is not a tamper-proof audit
trail. Reads, previews, unsaved AI requests, PIN checks, automatic
stock status refreshes, recommendations, and built-in HowToCook imports
are excluded. Activity has no automatic retention limit.

## Copying and moving between spaces

Use a session with `X-Space-Id` set to the source space. Supply
`target_space_id` for a different space you also belong to. Each request
returns the new record in the target space.

- `POST /api/recipes/{id}/copy` copies the recipe, ingredients, steps,
  equipment, and gallery and step photos. It carries over the chosen cover
  and hidden photos. The two records can be edited independently. A copy of
  a built-in recipe is an editable fork.
- `POST /api/meals/{id}/copy` copies the date, slot, note, and entries.
  Built-in recipe links carry over. Other recipe entries become text.
  The copy starts as `done` unless you supply a different `status`.
- `POST /api/items/{id}/move` requires the destination `location` and accepts
  `quantity_value`, `category_id`, and `owner_member_id`. Omitting quantity
  moves all available stock. If no category is specified, the server matches
  the source category slug or uses the destination's uncategorized category.
  A full move leaves a `moved` purchase record in the source space's calendar.

## Recently deleted

Stock items, restock items, user and AI-saved recipes, meals, and dining
notes go to **Recently deleted**. `GET /api/trash` lists the current space's
deleted records newest first, with their title, deletion time, and the
deleting member's name when a member was recorded. Use
`POST /api/trash/{type}/{id}/restore` to recover a record. The supported types
are `item`, `restock`, `recipe`, `meal`, and `dining_note`. Any member of the
space can restore its records.

Deleting a record immediately hides it from regular lists, searches,
recommendations, and the calendar. Recipes and dining notes keep their
photos while in trash. The hourly cleanup permanently removes records
deleted more than 30 days ago and removes photo files once their last
reference is gone. Deleting an entire space removes its trash immediately.

Some changes happen at deletion time and stay in effect after restoration.
For example, deleting stock clears the corresponding restock links.
Deleting a meal clears links from wishes and cook history. Deleting a
recipe removes its favorite, clears its links from dining notes and
forks, and detaches it from wishes and meals. Live planned meals lose
their affected entries. Historical meals and meals already in trash keep
the recipe title as text. Restored stock and restock items use the space's
default category if theirs was deleted. Restored stock becomes unassigned
if the owner is no longer an active member.
