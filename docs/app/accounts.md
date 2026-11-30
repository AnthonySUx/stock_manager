# Personal accounts and device sessions

Account sessions authorize `/api/auth/*` and `/api/account*`. Business endpoints
still use the installation's shared bearer credential and `X-Member-Id`.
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
Both return a new bearer credential in `token`. Store each account's token in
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
