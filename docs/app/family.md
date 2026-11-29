# Household

## Members

The household uses one API token. Profiles record who acted through the
optional `X-Member-Id` header. Endpoints that require an acting member return
`422 member_required` when the header is missing. Endpoints that read the
header return `422 member_invalid` for an invalid, missing-in-storage, or
archived ID.

- `GET /api/members` lists profiles by position and then ID. Set
  `include_archived=true` to read archived profiles.
- `POST /api/members` accepts `name` and `color`. Names are trimmed, have 1–30
  characters, and are unique among active profiles after Unicode NFKC
  normalization and case folding. Colors use `#RRGGBB`.
- `PATCH /api/members/{id}` updates the name, color, or position of an active
  profile.
- `POST /api/members/{id}/archive` archives a profile and preserves its
  historical references. Repeating the request returns the archived profile.

## Profile PINs

A profile PIN helps people avoid selecting the wrong profile. All requests
still use the shared household token, and the PIN does not authenticate
`X-Member-Id`. Member responses use `has_pin` to show whether a PIN is set.

- `PUT /api/members/{id}/pin` sets a four-digit string `pin`. Include
  `current_pin` when changing an existing PIN.
- `POST /api/members/{id}/verify-pin` accepts `pin` and returns `204` on success.
- `DELETE /api/members/{id}/pin` accepts either `current_pin` or `force: true`.
  The app should ask for confirmation before a forced clear.

After five wrong attempts in five minutes, verification and PIN changes
return `429 pin_locked` with `params.retry_after` in seconds. Forced clearing
remains available.
