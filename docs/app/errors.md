# API errors

Handled HTTP errors return three fields:

| Field | Meaning |
|---|---|
| `code` | Stable identifier for client handling and translation |
| `params` | Structured values for that code, or an empty object |
| `detail` | Human-readable detail in the original response format |

Request validation returns `422 validation_error`. Its `detail` remains the
FastAPI array of issues with fields such as `loc`, `msg`, and `type`.
`params.errors` contains the same array. Non-finite values in validation
diagnostics are represented as strings so the response is valid JSON.

AI errors include a public detail message and an empty `params` object. Provider
diagnostics remain in the backend log. Explore's streamed `error` events retain their
code-only payload. See [Streamed Explore](recipes.md#streamed-explore).

## General HTTP errors

The backend uses these codes when a route or the HTTP framework has no more specific
code. Authentication errors retain the `WWW-Authenticate` header.

| HTTP | Code |
|---|---|
| 400 | `bad_request` |
| 401 | `unauthorized` |
| 403 | `forbidden` |
| 404 | `not_found` |
| 405 | `method_not_allowed` |
| 409 | `conflict` |
| 413 | `payload_too_large` |
| 415 | `unsupported_media_type` |
| 422 | `unprocessable_entity` |
| 429 | `too_many_requests` |
| 500 | `internal_error` |
| 502 | `bad_gateway` |
| 503 | `service_unavailable` |
| Other | `http_error` |

## Stock, restock, and categories

| HTTP | Code | When | Parameters |
|---|---|---|---|
| 400 | `no_fields_to_update` | A stock or restock PATCH contains no editable fields | |
| 400 or 422 | `invalid_category` | A category or category reference is invalid (422 for a move destination) | |
| 400 | `category_required` | Completing restock needs a category | |
| 400 | `source_item_not_found` | A restock request refers to a missing stock item | |
| 400 | `invalid_item_clean_status` | Stock cleanup received an unsupported status | |
| 400 | `invalid_restock_clean_status` | Restock cleanup received a status other than done | |
| 404 | `item_not_found` | Stock item is missing | |
| 404 | `restock_not_found` | Restock item is missing | |
| 404 | `category_not_found` | Category is missing | |
| 409 | `request_already_applied` | Write committed but response unavailable, refresh instead of retrying | |
| 409 | `item_quantity_changed` | An item edit or consumption request has an expected amount or unit that differs from current stock. The response includes the current amount, including zero for consumed items, and unit. | `quantity`, `unit` |
| 409 | `restock_quantity_changed` | Restock quantity differs from the expected amount | `quantity`, `unit` (nullable) |
| 422 | `idempotency_key_invalid` | Idempotency key is not a hyphenated UUID | |
| 422 | `idempotency_key_reused` | Request differs from the one recorded for this key | |
| 409 | `category_delete_conflict` | Category cannot be deleted | |
| 409 | `restock_already_done` | Restock was completed or changed concurrently | |
| 409 | `stock_hold_conflict` | The same cook's in-use amounts were changed at the same time, send them again | |
| 409 | `item_already_consumed` | A consume request targets stock that was used up or moved | |
| 409 | `item_not_movable` | Stock has already been consumed or moved | |
| 422 | `move_quantity_invalid` | The move quantity is nonpositive or greater than available stock | |
| 422 | `target_space_invalid` | A copy or move targets the current space | |
| 422 | `item_status_readonly` | Stock PATCH included a status key | |
| 422 | `item_owner_conflict` | Stock write supplies both owner fields | |
| 422 | `restock_status_readonly` | Restock PATCH included a status key | |
| 422 | `restock_remaining_action_required` | A short restock purchase needs a decision | `restock_quantity`, `purchased_quantity` |
| 422 | `restock_item_invalid` | Completing restock needs a location | `field` |
| 422 | `expiration_before_purchase` | Unopened expiration precedes purchase | |
| 422 | `opened_expiration_before_opened` | Opened expiration precedes opening | |
| 422 | `consume_exceeds_stock` | Consumption exceeds available stock | `available` |

## Recipes and AI

| HTTP | Code | When | Parameters |
|---|---|---|---|
| 400 | `recipe_inventory_invalid` | Explore referenced unknown or unusable stock | |
| 404 | `recipe_not_found` | Recipe is missing | `recipe_id` (combined cook preview) |
| 404 | `recipe_not_editable` | Recipe is missing or cannot be edited directly | |
| 404 | `recipe_not_deletable` | Recipe is missing or cannot be deleted directly | |
| 404 | `favorite_not_found` | Favorite is missing | |
| 409 | `cook_nothing_consumed` | Every requested deduction failed | `lines` |
| 422 | `duplicate_item` | Cook request repeats a stock item | `item_id` |
| 422 | `equipment_unknown` | Settings or recipe request contains unknown equipment codes | `codes` |
| 422 | `archive_invalid` | Recipe import received a ZIP that cannot be read | |
| 422 | `photo_file_missing` | A recipe import lists a photo that is not in the ZIP | |
| 429 | `rate_limited` | The rolling AI quota for the household token or account has been reached | `retry_after` (seconds) |
| 429 | `ai_daily_limit` | The account or legacy bucket has used today's AI requests | `retry_after` (seconds until 00:00 UTC) |
| 429 | `ai_service_daily_limit` | The service has used today's AI requests | `retry_after` (seconds until 00:00 UTC) |
| 500 | `ai_error` | General AI failure | |
| 502 | `ai_upstream_error` | AI provider failed or returned unusable output | |
| 503 | `ai_unavailable` | AI is disabled or unconfigured | |
| 503 | `ai_vision_unavailable` | AI image input is unconfigured | |

Daily AI quotas default to 100 requests per account or legacy bucket and
500 across the service. The rolling quota is checked first. Daily quota
errors have a user-readable `detail` and a whole-second `retry_after`
rounded up from the time remaining until midnight UTC. Streamed Explore returns the HTTP error before opening
the stream. See [Server configuration](setup.md#ai) for what counts.

## Intake and speech

| HTTP | Code | Parameters |
|---|---|---|
| 413 | `intake_request_too_large` | `max_bytes` |
| 413 | `audio_too_large` | `max_bytes` |
| 422 | `intake_draft_too_large` | `max` |
| 422 | `intake_duplicate_temporary_id` | `id` |
| 422 | `intake_text_empty` | |
| 422 | `intake_text_too_long` | `max` |
| 422 | `intake_timezone_invalid` | |
| 422 | `restock_action_required` | `index`, `temporary_id`, `field`, `restock_quantity`, `purchased_quantity` |
| 422 | `restock_unit_mismatch` | `index`, `temporary_id`, `field` (`restock_action`), `restock_quantity`, `restock_unit`, `purchased_quantity`, `purchased_unit` |
| 422 | `intake_item_invalid` | `index`, `temporary_id`, `field` |
| 422 | `intake_image_type_unsupported` | `index` |
| 422 | `intake_multipart_invalid` | |
| 422 | `intake_images_missing` | |
| 422 | `intake_images_too_many` | `max` |
| 422 | `intake_image_too_large` | `index`, `max_bytes` |
| 422 | `audio_upload_invalid` | |
| 422 | `audio_format_unsupported` | `accepted` |
| 422 | `audio_too_long` | `max_seconds` |
| 502 | `asr_upstream_error` | |
| 503 | `asr_unavailable` | |

## Recipe photos

| Code | HTTP status | Parameters | Meaning |
| --- | --- | --- | --- |
| `media_unavailable` | 503 | — | `MEDIA_DIR` is unset. |
| `photo_not_found` | 404 | — | The photo does not exist, is outside the requested recipe, or its JPEG is missing. |
| `photo_type_unsupported` | 422 | — | The file signature is outside JPEG, PNG and WebP. |
| `photo_too_large` | 413 | — | The file is larger than 5 MiB. |
| `photo_invalid` | 422 | — | The server could not decode the photo or it exceeded the pixel limit. |
| `photo_upload_invalid` | 422 | — | The multipart request has missing, duplicate, or invalid fields. |
| `photo_group_invalid` | 422 | — | The request combines a step and a cook record for one photo. |
| `photo_step_invalid` | 422 | `step_numbers` | The recipe has no step with that number. The parameter lists valid step numbers in ascending order. |
| `photo_cook_record_invalid` | 422 | — | The cook record does not belong to the recipe or is not a cooked event. |
| `photo_limit_reached` | 422 | `group`, `limit` | The group already has the maximum number of user photos. Shopping note photos use `group: restock_note` and a limit of 3. |
| `photo_upload_busy` | 409 | — | A shopping note photo write could not acquire the lock for that product within 10 seconds. |
| `photo_hidden_source_only` | 422 | — | Only an imported photo supports the `hidden` field. |
| `photo_source_readonly` | 409 | — | An imported photo cannot be deleted. Updates to it accept only the `hidden` field. |
| `photo_cover_invalid` | 422 | — | The selected photo is hidden or is outside the recipe. |

## Household members

| HTTP | Code | When | Parameters |
|---|---|---|---|
| 422 | `member_invalid` | Member ID is invalid, unknown, or archived | |
| 422 | `member_required` | A required `X-Member-Id` header is missing | |
| 422 | `member_name_taken` | An active member already uses the name | |
| 422 | `pin_incorrect` | PIN is incorrect or the current PIN is missing on a change | |
| 409 | `pin_not_set` | The member has no PIN to verify or clear | |
| 429 | `pin_locked` | The member has reached the failed PIN attempt limit | `retry_after` (seconds) |

## Meals

| HTTP | Code | When | Parameters |
|---|---|---|---|
| 404 | `meal_not_found` | Meal is missing | |
| 404 | `meal_entry_not_found` | Entry is missing from the specified meal | |
| 409 | `meal_not_planned` | The requested action requires a planned meal | |
| 422 | `meal_date_range_invalid` | Date range is reversed or exceeds 62 days | |
| 422 | `meal_entry_invalid` | Entry content is invalid or its recipe is missing | `recipe_id` (when missing) |
| 422 | `meal_entry_order_invalid` | Entry ordering does not include each meal entry once | |
| 422 | `meal_recipe_mismatch` | Recipe being cooked is absent from the meal | |

## Wishes and votes

| HTTP | Code | When | Parameters |
|---|---|---|---|
| 404 | `wish_not_found` | Wish is missing | |
| 409 | `wish_not_open` | The requested action requires an open wish | |
| 422 | `wish_entry_invalid` | Wish content is invalid or its recipe is missing | `recipe_id` (when missing) |

## Household activity

| HTTP | Code | When |
|---|---|---|
| 422 | `activity_cursor_invalid` | Cursor is malformed |
| 422 | `activity_date_range_invalid` | Household date range is reversed or out of range |

### Background AI jobs

- `ai_job_not_found` (404) indicates an unknown, deleted, or expired job.
- `job_interrupted` indicates a job was running when the server stopped.
  It is returned in the failed job's `error_code` field.
- A failed job can also report `internal_error` or the AI error code that
  the equivalent synchronous request would return.
- `recipe_text_not_recipe` indicates that the screenshot text did not contain
  a recipe. It appears in the failed job's `error_code` field.

### Recipe archives

- `recipe_export_not_allowed` (422) identifies the built-in recipe ID that
  cannot be exported.
- `import_version_unsupported` (422) reports an unsupported archive version.
- `import_too_large` (413 or 422) reports an upload, unpacked data, or recipe count limit.
- `import_invalid` (422) includes `params.errors` with `index`, `field`,
  and `code` for each validation problem. An archive-level problem has a
  null `index`.

### Dining notes

- `dining_note_not_found` (404) indicates a missing note, including a note
  deleted while a background guess was queued.
- `dining_note_empty` (422) indicates the note has neither photo records
  nor nonblank taste notes at submission or when the background guess starts.
- `photo_limit_reached` (422) uses group `dining_note` when a note already
  has six photos.

### Household calendar

- `calendar_range_invalid` (422) indicates an inverted range or a range
  longer than 62 inclusive days. The response includes `params.max_days`.
- Missing or malformed date parameters return `validation_error`.

## Accounts and device sessions

| Code | HTTP | Meaning |
| --- | --- | --- |
| `email_taken` | 409 | The email address is already in use. |
| `login_invalid` | 401 | The login credentials could not be verified. |
| `login_locked` | 429 | Too many login or password confirmation attempts. Wait for `params.retry_after` seconds. |
| `session_invalid` | 401 | The device session is missing, invalid, revoked, or expired. |
| `auth_key_invalid` | 422 | The key or salt is malformed, or re-authentication failed. |

`POST /api/account/confirmations` returns `404 not_found` when its signing key
is unset. Invalid request fields return `422 validation_error` with empty
`params` and no submitted values.

`POST /api/internal/accounts/exists` returns `404 not_found` if the service
key is unset and `401 service_key_invalid` for a missing or incorrect service
key. Invalid ID lists return `422 validation_error` with empty `params` and
no submitted values. A lookup failure returns `500 internal_error`.

## Email verification

Accepted verification-code requests return HTTP 202 with an empty body.

| Code | HTTP | Meaning |
| --- | --- | --- |
| `email_code_invalid` | 422 | The verification code is missing, wrong, used, or expired. |
| `email_code_locked` | 429 | Too many send or verification attempts. Wait for `params.retry_after` seconds. |

## Spaces and membership

| Code | HTTP | Meaning |
| --- | --- | --- |
| `space_not_found` | 404 | The space is unavailable to the current account, or the requested member is absent from it. |
| `invite_invalid` | 422 | The invitation is unknown, expired, or already used. |
| `already_member` | 409 | The account is already a member of the space. |
| `personal_space_locked` | 409 | The action requires a shared space. |
| `removal_not_allowed` | 403 | The caller lacks the removal right or selected their own member profile. |

## Space-scoped business requests

| Code | HTTP | Meaning |
| --- | --- | --- |
| `space_required` | 422 | A device session must select a space using `X-Space-Id`. |
| `legacy_claim_invalid` | 422 | The household token or member claim is invalid. |
| `member_managed_by_space` | 409 | Use space operations to manage membership. Profile PINs apply to legacy mode. |
| `member_not_self` | 403 | Only the member can edit their profile name and color. |

## Recently deleted

| HTTP | Code | When |
|---|---|---|
| 404 | `trash_not_found` | The record is missing, already restored or purged, or belongs to another space |
| 422 | `trash_type_invalid` | The path contains an unsupported trash type |
