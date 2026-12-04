# Household calendar

The server supports this. The iOS app does not use it yet.

`GET /api/calendar?from=YYYY-MM-DD&to=YYYY-MM-DD` returns one entry for
each household date in the inclusive range, ordered earliest first.
Both parameters are required. The range can cover up to 62 days.
Dates outside the UTC conversion range return `calendar_range_invalid`.
The endpoint is read-only.

Each entry has `date`, `events`, and `summary`. Events have a `kind` and
appear in this order within each day.

| Kind | Fields and ordering |
| --- | --- |
| `meal` | `meal_id`, `slot`, `status`, and `entries`. Slots sort as breakfast, lunch, afternoon tea, dinner, and late night, then by meal ID. Entries sort by position and contain `recipe_id` and `title`. Free-text entries have a null recipe ID and use the text as the title. |
| `cooked` | `recipe_id`, current recipe `title`, and nullable `meal_id`. Cook events sort by UTC timestamp, then record ID. |
| `dining` | `note_id`, `title`, nullable `place`, and nullable `rating`. Entries sort by note ID. |
| `purchased` | One event per day with all purchases across stock statuses. |
| `needed_now` | One event per day with pending restock items marked needed now. |
| `expiring` | One event per day with dated expirations. Consumed items and items with infinite expiration are excluded. |

The three inventory events include `count` and up to five `items` in
ascending ID order. Each preview item contains `id`, `name`, and nullable
`label`. For `needed_now`, the ID identifies the restock item.

Cook and needed-now timestamps are stored in UTC and converted to the
household date, using the server's local timezone if no household
timezone is set. Purchase, expiration, meal, and dining dates are
already calendar dates and are compared directly.

`summary` counts `cooked`, `purchased`, `expiring`, `meals_planned`,
and `dining`. Empty days have an empty event list and zero counts.
The response includes range-wide `totals` with the same fields.
`top_recipes` lists up to five recipes cooked most often in the range,
with `recipe_id`, `title`, and `count`. Ties sort by ascending recipe ID.
