# Accounts

Stock Manager and Pet Manager use an independent account service for
registration, email verification, sign-in, password changes, and account
deletion. The phone sends those requests to the account service. Stock Manager
stores a local profile and issues its own device sessions.

**Older iOS app versions lose account sign-in after this upgrade. Use the new
iOS app for account sign-in.** Deployments can leave the account service
settings blank and continue using the shared household token.

## Sign in and manage devices

1. For a self-hosted app, read `GET /api/auth/config` from Stock Manager to
   discover the account service address and UUID.
2. Obtain the 60-second login code from the account service using
   `client_id=stock_manager`. Obtain registration and password reset codes
   from that service as well.
3. Exchange the login code, verifier, and device name using
   `POST /api/auth/session` on Stock Manager. Send the returned token as a
   Bearer token to Stock Manager, and include the appropriate `X-Space-Id`
   for space-scoped business requests.

Local account reads and edits use `GET /api/account` and `PATCH /api/account`.
A patch requires a UUID `Idempotency-Key`. The profile's integer `id` is local
to Stock Manager. Its UUID `account_id` identifies it in the account service.
The app lists its active devices with `GET /api/auth/sessions`. Delete
`/api/auth/session` to sign out this device, delete
`/api/auth/sessions/{session_id}` to sign out one device, or post
`/api/auth/sessions/revoke-others` to sign out other Stock Manager devices.

A session expires after 30 days without use. Existing sessions keep working
when the account service is unavailable. New sign-in and member-removal
confirmations require the account service. Stock Manager normally detects
password changes, cross-app sign-out, or account deletion after receiving a
hint. It also syncs every 60 seconds. Deletion stops sessions before deleting
any data. The nightly cleanup waits at least 20 hours and requires a fresh,
explicit deletion confirmation.

The database migration requires an empty local `accounts` table. Back up the
database and resolve existing local accounts before applying the upgrade. The
legacy household and its data are preserved.

For administration, run `python -m stock_manager.admin deleted-subjects` to
export deleted UUIDs in the format accepted by the account service's
`after-restore --deleted-ids` command.

## Spaces and membership

Every account starts with a personal space and a member profile matching its
display name. List your spaces with `GET /api/spaces`. Each result includes its
kind, active member count, and whether you hold the right to remove members.
Use your session token for these endpoints.

Each space response includes `member_id` (integer), the ID of your active
member profile in that space. The list, create, rename, join, and legacy claim
endpoints all return this field. Accounts in the same space receive their own
member IDs.

- Read linked, active members with `GET /api/spaces/{space_id}/members`. Use a
  session token. The path selects the space. Each member contains only
  `account_id`, `name`, and `color`, ordered by position and then member ID.
  A missing space or membership returns `404 space_not_found`.
- Create a shared space with `POST /api/spaces` and a `name`. Its creator
  becomes the first member and holds the removal right. Members can rename the
  space with `PATCH /api/spaces/{space_id}`.
- Any shared-space member can create an invitation with
  `POST /api/spaces/{space_id}/invites`. Copy the eight-character `code` to
  share it. The recipient uses `POST /api/spaces/join` with that code. An
  invitation expires after seven days or after one successful join. If the
  display name is taken in that space, joining adds a suffix such as （2）.
- Leave a shared space with `POST /api/spaces/{space_id}/leave`. The removal
  right passes to the remaining member with the earliest join time, with
  member ID breaking ties. An ordinary shared space is deleted when its last
  member leaves. The legacy space and its data are preserved. When its last
  linked member leaves, the next member to claim a profile gets the removal right.
- The removal-right holder can remove another member with
  `DELETE /api/spaces/{space_id}/members/{member_id}`. Request a
  `space.remove_member` confirmation from the account service for those
  IDs. Attach the code in `X-Action-Confirmation` and a UUID in
  `Idempotency-Key`. The removed member's profile remains archived for history.
- Account deletion applies the same leaving rules to each shared space and
  deletes the personal space.

Personal spaces prohibit invitations and leaving. To claim an existing member
profile in the legacy space, send a session-authenticated
`POST /api/spaces/claim-legacy` with `api_token` and `member_id` in the body.
The first successful claimant holds the right to remove members. Existing
profile PINs apply to legacy clients during the rollout. Archive unlinked
profiles through the legacy member endpoint. Linked members require
confirmed space removal.

The activity endpoint shows events of the current space. Account activity
is private to the account lifecycle. Deleting an account clears its account
history and keeps one `account.delete` record with the account ID and
timestamp. That record contains no profile data and is excluded from all
space activity lists.

An administrator can run `python -m scripts.bind_legacy_member` to list
unclaimed profiles and active local accounts. Pass the account ID and member
ID to preview a binding, and add `--apply` to commit it.
