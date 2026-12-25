# Accounts

Email accounts, device sessions, spaces and invitations. The server supports
all of this. The iOS app signs in with accounts and no longer uses the
household token (#208). It switches spaces, creates and joins shared spaces,
and leaves or removes members. It copies recipes and meals and moves stock to
another space, and restores records from Recently deleted.

Use a session bearer token for account and space endpoints. Other requests
made with a session also include `X-Space-Id`. The server checks membership
and uses the account’s member profile. Requests with the household token
(called legacy below) use `X-Member-Id` and always act in the legacy space.
`GET /api/health` is public.

## Derive keys on the client

1. For sign-in, send the email address in the JSON body of
   `POST /api/auth/prelogin`. Decode the returned `salt` from unpadded base64url
   to 16 bytes and use the returned `iterations`. For registration, generate
   16 random bytes and use the server's configured `AUTH_CLIENT_ITERATIONS`
   (600,000 by default). A password change uses a fresh random salt and the
   existing account's iteration count.
2. Encode the password as UTF-8. Compute the 32-byte master key using
   PBKDF2-HMAC-SHA256 with the raw salt and the selected iteration count.
3. Use HKDF-SHA256 with its default zero salt and the master key as input.
   Derive a 32-byte authentication key with the UTF-8 info
   `stock-manager auth`. Derive a separate 32-byte encryption key with the
   UTF-8 info `stock-manager enc`. Keep the encryption key on the device.
4. Send the authentication key as `auth_key`, encoded as unpadded base64url.
   Send the encoded salt with registration and password changes. Keep the
   password and encryption key on the client. The Python reference is
   `stock_manager/api/auth_kdf.py`.

## Use a session

Registration accepts `email`, `display_name`, `salt`, `auth_key`, and
`device_name`. Login accepts `email`, `auth_key`, and `device_name`.
Registration and `PATCH /api/account` accept a `display_name` of 1–30
characters after trimming whitespace, matching the member-name limit.
Device names can contain up to 100 characters.
Registration and login return a new bearer credential in `token`. Store each account's token in
device-only secure storage. Sessions expire after 90 days of inactivity.
The server refreshes the stored activity time at most hourly.

Use `GET /api/account` to read the account ID, display name, and interface
language. Use `PATCH /api/account` to change `display_name` or `ui_locale`
(`zh-CN` or `en`). Use `POST /api/auth/logout` to end the current session.
`POST /api/account/password` requires `current_auth_key`, a new `auth_key`,
and a fresh `salt`. `POST /api/account/sessions/revoke-others` and
`DELETE /api/account` require `auth_key`. Both password change and
revoke-others keep the current session. Deleting the account revokes every
session.

Login limits are shared within one server worker. After five failures for an
email within 15 minutes or 50 failures from an IP within 15 minutes, the
server returns `login_locked` with `params.retry_after` in seconds.

Password confirmation has a separate limit of five failures per account in
15 minutes, shared across actions that require the current key. Successful
confirmations do not count toward the limit. Once the limit is reached, the
server returns `login_locked` even if the supplied key is correct. Wait for
`params.retry_after` seconds before retrying.

For Pet Manager member removal, send `POST /api/account/confirmations` with
your session token, `auth_key`, `action: pet_manager.remove_member`, and the
Pet Manager `space_id` and `member_id`. The response is `201` with an HS256
`confirmation` and UTC `expires_at`. It expires after five minutes. Pet Manager
checks that the credential matches the operation, space, member, and account.
Discard it after use and never log it. This action shares the password
confirmation limit above and requires `PET_MANAGER_CONFIRMATION_KEY`.

The Pet Manager backend uses `POST /api/internal/accounts/exists` over the
private network. It sends its dedicated service bearer key and 1 to 500
distinct `account_ids`. A successful response lists existing IDs in ascending
order. A database error fails the request, so callers must only act on omitted
IDs after a successful response.

## Verify an email address

- **Sign up.** Send `email` and `purpose: "register"` to
  `POST /api/auth/email-code`. Include the received `email_code` when you
  register. An existing account receives a sign-up notice.
- **Reset a password.** Send `email` and `purpose: "reset"` to the same
  endpoint. Submit `email`, `email_code`, a fresh `salt`, and the new
  `auth_key` to `POST /api/auth/reset-password`. Use the iteration count from
  prelogin to derive the new keys. You can include `device_name` to label the
  new session. The reset revokes every previous session and returns a new
  `token`. A password reset restores login. End-to-end encryption is planned. Once
  it exists, encrypted data will also need another signed-in device or a
  recovery code.
- **Change email.** With your current session, send the new `email` and
  `auth_key` to `POST /api/account/email`. Submit the received `email_code`
  to `POST /api/account/email/confirm` with the current session. The server
  sends a notice to the previous address when the change is complete.

Accepted code requests return an empty `202` response. The server commits the
request before scheduling delivery in a background worker. A password reset
request returns the same response for every valid address within the rate
limits. The server attempts delivery only for accounts it finds.

Codes have six digits and expire after ten minutes, five incorrect attempts,
successful use, or replacement. Sending is limited to one request per minute
and five per hour per address, and 20 per hour per client IP. Checking is
limited to ten requests per ten minutes per address and 60 per ten minutes
per client IP. You can request a fresh code once the sending window permits it.

## Configure email delivery

Set `EMAIL_DELIVERY` before starting the API. The delivery modes are:

| Mode | Behavior |
| --- | --- |
| `smtp` | Sends via an SMTP relay. Set `EMAIL_FROM`, `SMTP_HOST`, and the relay's `SMTP_PORT`. Set `SMTP_USER` and `SMTP_PASSWORD` together if the relay requires credentials. Port 587 and STARTTLS are the defaults. For implicit TLS on port 465, set `SMTP_STARTTLS` to false. |
| `log` | Default for development. Writes verification codes to the local server log. Restrict access to that log. |
| `disabled` | Disables delivery. Registration skips email verification. Email change and email-based recovery require delivery to be enabled. A server operator can reset a password using the command below. |

Messages include plain text and HTML, using the account's interface language
when available. Every successful login opens a new device session and triggers
a security notice. Password changes and resets also trigger security notices.
Delivery failures are recorded as a generic log entry. Request a replacement
code when the sending limit permits it.

From the server checkout, run `.venv/bin/python -m scripts.reset_password` in
an interactive terminal. The script prompts for the account email and new
password, derives new credentials locally, and revokes every active session.

## Publish sender DNS records

Use the records supplied by your SMTP relay and verify domain alignment with
the address in `EMAIL_FROM`.

- **SPF (Sender Policy Framework).** Publish a single SPF TXT record for the
  envelope-sender domain. Authorize each legitimate relay in that record.
- **DKIM (DomainKeys Identified Mail).** Enable DKIM signing in the relay.
  Publish the provider's public-key TXT record or delegated CNAME at
  `<selector>._domainkey.<signing-domain>`.
- **DMARC (Domain-based Message Authentication, Reporting, and Conformance).**
  Publish a TXT record at `_dmarc.<from-domain>`. Review delivery reports and
  verify that SPF or DKIM passes with a domain aligned to `EMAIL_FROM` before
  applying a quarantine or reject policy.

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
  `DELETE /api/spaces/{space_id}/members/{member_id}` and their current
  `auth_key`. The removed member's profile remains archived for history.
- Account deletion applies the same leaving rules to each shared space and
  deletes the personal space.

Personal spaces prohibit invitations and leaving. To claim an existing member
profile in the legacy space, send a session-authenticated
`POST /api/spaces/claim-legacy` with `api_token` and `member_id` in the body.
The first successful claimant holds the right to remove members. Existing
profile PINs apply to legacy clients during the rollout.

The activity endpoint shows events of the current space. Account activity
is private to the account lifecycle. Deleting an account clears its account
history and keeps one `account.delete` record with the account ID and
timestamp. That record contains no profile data and is excluded from all
space activity lists.
