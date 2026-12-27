# Server configuration

Reference for running the API yourself. For a first install, follow the
[Mac quick start](mac-quickstart.md). For an internet-facing server, follow
[Production deployment](deploy.md). HTTP errors are listed in
[API errors](errors.md).

## Environment variables

The API reads `.env` in the repository root once at startup. Restart it after
any change. [`.env.example`](../../.env.example) lists every option with its
default. The important ones:

| Variable | Notes |
|---|---|
| `DATABASE_URL` | Required. There is no localhost fallback. If `MYSQL_HOST_PORT` is set, the URL must use the same port. |
| `MYSQL_HOST_PORT`, `MYSQL_PASSWORD`, `MYSQL_ROOT_PASSWORD` | Used by `docker-compose.yml`. Docker applies the passwords only when it creates the volume. |
| `API_TOKEN` | Shared household token for the legacy sign-in. Required while `LEGACY_API_TOKEN_ENABLED=true` (the default). |
| `AUTH_SECRET` | Required, also in development. Keep it stable across restarts. |
| `PET_MANAGER_CONFIRMATION_KEY` | Optional signing key for `POST /api/account/confirmations`. Use at least 32 bytes and keep it distinct from `AUTH_SECRET` and `API_TOKEN`. A blank value disables the endpoint. |
| `PET_MANAGER_SERVICE_KEY` | Optional bearer key for `POST /api/internal/accounts/exists`. Use at least 32 bytes and keep it distinct from the confirmation key, `AUTH_SECRET`, and `API_TOKEN`. A blank value disables the endpoint. |
| `API_HOST`, `API_PORT` | `127.0.0.1:8000` by default. Use `0.0.0.0` only on a trusted LAN. |
| `TRUSTED_PROXY_IP_HEADER` | Client IP header for rate limits. Set it only when a trusted proxy is the only route to the API, for example `CF-Connecting-IP` behind Cloudflare Tunnel. |
| `EMAIL_DELIVERY`, `SMTP_*` | Account email. See [Accounts](accounts.md). |
| `MEDIA_DIR` | Writable directory for photos. Without it, photo endpoints are off and recipe covers are null. |
| `API_DOCS_ENABLED` | `true` turns on `/docs`, `/redoc` and `/openapi.json`. They are public when enabled, so use this only locally. |
| `API_AUTH_DISABLED` | `true` skips token checks. Local development only, never with `API_HOST=0.0.0.0`. |
| `LOG_LEVEL` | Level of the server's own log lines. |

Run one API worker. Sign-in limits, rolling AI quotas, and background job
scheduling use process memory. Daily AI usage and accepted jobs persist in the database.

### AI

AI is optional. Without it, the app hides AI intake, Explore and voice input.
`GET /api/capabilities` tells the app what is available.

| Variable | Notes |
|---|---|
| `AI_RECIPE_ENABLED`, `AI_BASE_URL`, `AI_API_KEY`, `AI_MODEL` | Text features: intake, Explore and Expand. Any OpenAI-compatible chat API. The examples use DeepSeek. |
| `AI_VISION_ENABLED` | Photo and receipt intake. Off by default. Turn it on only if the model accepts images with JSON output. `AI_IMAGE_DETAIL` is `low`, `high` (default) or `auto`. |
| `AI_IMAGE_THINKING` | `false` (default) sends `thinking: {"type": "disabled"}` with image requests, so the model does not spend its whole token budget reasoning. |
| `AI_ASR_PROVIDER` | Speech transcription. `none` (default) or `deepseek`, which calls `AI_BASE_URL` + `/v1/tools/asr`. |
| `AI_RATE_LIMIT_PER_WINDOW`, `AI_RATE_LIMIT_WINDOW_SECONDS` | Shared rolling quota for intake, Explore, Expand and speech, per household token or account. Default 30 requests per 600 seconds. Over the limit, the API returns `429 rate_limited` with `params.retry_after`. |
| `AI_DAILY_LIMIT_PER_ACCOUNT` | Daily AI requests per account. Default 100. Legacy household tokens and auth-disabled development share one legacy bucket. |
| `AI_DAILY_LIMIT_TOTAL` | Daily AI requests across the entire service. Default 500. |

The API reads both daily limits at startup. Each must be a positive integer.
Daily budgets reset at 00:00 UTC and apply after the 10-minute rolling limit.
A daily limit rejection releases the rolling slot. Daily usage is shared
across an account's devices and spaces, and survives API restarts.

One admitted synchronous intake, Explore, streamed Explore, Expand, or speech
request costs one use, including validation failures after admission. Body
rejections that occur before admission, such as an oversized body or a
framework JSON decoding error, do not count.
An intake, screenshot import, or dining-note guess background job costs
one use when the job is saved. Internal retries, repairs, multiple images,
and resumed jobs add no charge. Provider failures, cancellations, and non-cooking
results retain their charge. See [API errors](errors.md) for the daily 429 codes.

Timeouts, streaming and retries (`AI_STREAM`, `AI_*_TIMEOUT_SECONDS`,
`AI_MAX_RETRIES`, `AI_MAX_TOKENS`, `AI_TEMPERATURE`) have working defaults.
They are listed in [Recipes → AI Boundary](recipes.md#ai-boundary).

## Request body limits

The API rejects bodies over 1 MiB before parsing or authentication, including
requests without a Content-Length header. It returns `413 payload_too_large`
with `params.max_bytes`. The POST upload routes listed below use their existing
upload limits in the API. The archive exception covers JSON and multipart ZIP.
The other exceptions apply only to multipart requests. Non-multipart intake
requests use the 1 MiB API limit.

| Production Caddy path | Maximum request body |
|---|---:|
| `/api/recipes/import` | 101 MiB |
| `/api/intake/parse`, `/api/intake/parse-jobs` | 41 MiB |
| `/api/speech/transcribe` | 9 MiB |
| `/api/recipes/{id}/photos`, `/api/dining-notes/{id}/photos`, `/api/restock/{id}/photos` | 6 MiB |
| Other routes | 2 MiB |

Caddy can return 413 directly. The production upgrade script validates a changed
Caddyfile with the Compose Caddy image before restarting the proxy. A validation
failure stops the upgrade and leaves the previous applied-config record in place.
See [Recipes](recipes.md#request-rules) for AI field limits, `validation_error`,
`request_not_cooking`, `idea_not_cooking`, and `field_value_truncated`.

## Authentication

`GET /api/health` is public. Everything else under `/api` needs a bearer token:

- **Household token**: `Authorization: Bearer <API_TOKEN>`, with `X-Member-Id`
  to say which member acts. This is how the iOS app connects to a
  self-hosted server today.
- **Account sessions**: email and password accounts, each with a session
  token and a space. See [Accounts](accounts.md).

A missing or wrong token returns `401` with `WWW-Authenticate: Bearer`.

The private Pet Manager account lookup requires its dedicated service bearer
key even with `API_AUTH_DISABLED=true`. Its public ingress must block
`/api/internal` and its descendants. See [Production deployment](deploy.md).

## Database migrations

Alembic migrations in `migrations/versions/` create and change all tables.
The API never changes the schema itself. At startup it refuses to run if the
database is not at the newest revision.

```bash
.venv/bin/python -m pip install -e .          # first, so new dependencies are installed
.venv/bin/python -m alembic upgrade head
.venv/bin/python -m alembic current           # shows "<revision> (head)"
```

Migrations keep existing data. A few changes also need a one-off script after
the migration, such as the ingredient backfill in [Ingredients](ingredients.md).
The page for that feature says so.

To change the schema, edit `stock_manager/api/models.py`, then generate and
review a migration and commit both:

```bash
.venv/bin/python -m alembic revision --autogenerate -m "add items.barcode"
.venv/bin/python -m alembic upgrade head
```

`tests/test_migrations.py` fails if the migrations and `models.py` disagree.
`alembic upgrade head --sql` previews the SQL.

Before rolling back migration `0027`, the Recently deleted list must be empty.
The downgrade reports what is left in each table.

To start over, which deletes all household data:

```bash
docker exec -it stock_manager_mysql mysql -u root -p \
  -e "DROP DATABASE stock_manager; CREATE DATABASE stock_manager CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;"
.venv/bin/python -m alembic upgrade head
```

Then import the recipes again.

## Recipe library

```bash
.venv/bin/python scripts/import_howtocook.py /path/to/HowToCook
.venv/bin/python -m scripts.sync_recipe_translations
```

- The importer reads only `dishes/**/*.md` and skips `dishes/template/`.
- Running it again is safe. It updates imported recipes from their Markdown
  and never touches recipes created in the app.
- `--with-photos` also imports the HowToCook images. It needs `MEDIA_DIR` and
  a checkout that contains the image files.
- `--prune-non-recipes` deletes old imported rows that are not dishes, with
  their favorites and history. Run it only after reading what it lists.
- Parsing rules and recipe fields are described in [Recipes](recipes.md).
  Translations are described in [Recipe translations](recipe-translations.md).

## Photos

Set `MEDIA_DIR` to a writable directory outside the repository. The API
creates it if needed. It holds recipe photos and shopping note photos. Back it
up together with the database.

## MySQL without Docker

Homebrew MySQL also works:

```bash
brew install mysql
brew services start mysql
mysql -u root
```

```sql
CREATE DATABASE stock_manager CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'stock_user'@'localhost' IDENTIFIED BY 'stock_password';
GRANT ALL PRIVILEGES ON stock_manager.* TO 'stock_user'@'localhost';
FLUSH PRIVILEGES;
```

Homebrew MySQL listens on port 3306. Set `DATABASE_URL` to that port and
remove `MYSQL_HOST_PORT` from `.env`.

## Tests and checks

CI runs these on every pull request:

```bash
.venv/bin/python -m ruff check stock_manager scripts tests
.venv/bin/python -m pytest -q --cov --cov-report=term-missing
```

Tests use in-memory SQLite. They never read `.env`, never touch your MySQL
data, and fail if code tries to call an AI provider that the test did not mock.
To run them on MySQL, point `TEST_DATABASE_URL` at an empty, throwaway
database. Every table in it is dropped after each test.

iOS builds and tests are described in [ios/README.md](../../ios/README.md).
