# Dining notes

The server supports this. The iOS app does not use it yet.

Use `/api/dining-notes` to track a dish someone ate outside the household.
Create a note with a title and optional place, taste notes, rating from 1
to 5, linked `recipe_id`, and `eaten_on` in YYYY-MM-DD. The date defaults to
today in the household time zone. A valid `X-Member-Id` identifies who
created the note. Lists sort newest dining date first, then newest ID.
Filter by inclusive `from` and `to` dates or search title and place with
`q`. Get, patch, and delete individual notes by ID.

The response includes `photo_count` and `photo_ids`. Upload up to six photos
per note with multipart field `file` at `/{id}/photos`. Fetch a photo from
`/{id}/photos/{photo_id}/image?size=thumb|full`, or remove it with
`DELETE /{id}/photos/{photo_id}`. Deleting a note removes its photos. Files
shared by other records are retained.

## Guessing a recipe

`POST /api/dining-notes/{id}/guess-recipe` returns a background job ID.
A photo or nonempty taste notes are required. The optional body accepts
`locale`. The job uses the current note and up to three full-size photos
in position order. Removing a photo while the job is queued leaves the
remaining photos available for the guess. The worker skips unreadable
files. If the note still has photo records but no images can be sent, the
worker uses the note text and returns `photos_not_used`. A deleted note
fails with `dining_note_not_found`. A note with neither photo records nor
nonblank taste notes when the job starts fails with `dining_note_empty`.

Read the result at `GET /api/ai-jobs/{id}`. It contains `recipe_draft`,
`draft_hash`, `locale`, `warnings`, `guess: true`, and `guess_notes`. These
notes describe the evidence and uncertainty. Save a reviewed draft using
the recipe create endpoint with its `ai_draft_hash`, then patch
the dining note to link the saved recipe. Deleting the linked recipe
clears the link and leaves the dining note available.
