# Run Stock Manager on a Mac

This guide runs the whole stack on one Mac: MySQL in Docker, the FastAPI server
on the Mac, and the iOS app built from source in Xcode. Use it to develop, or
to self-host for your own household.

- The App Store version of the app does not connect to self-hosted servers.
  To use your own server, build the app from this repository.
- Self-hosting is allowed for personal, noncommercial use under the
  [license](../../LICENSE.md).
- This setup is for one Mac on a trusted network. To keep the server running
  for the family away from home, use [Production deployment](deploy.md).

## 1. Install the prerequisites

- **Xcode** that can build for iOS 17 or later. Open it once so it installs its
  extra components.
- **Python 3.10 or later**: check with `python3 --version`.
- **Docker Desktop**. Start it and wait until the engine is running, then check:

  ```bash
  docker compose version
  docker info
  ```

- **Git**, which comes with the Xcode Command Line Tools (`xcode-select --install`).

## 2. Get the code

```bash
git clone https://github.com/AnthonySUx/stock_manager.git
cd stock_manager
```

Run all later commands from this directory.

## 3. Create `.env`

```bash
cp .env.example .env
```

Generate two different secrets, one for `API_TOKEN` and one for `AUTH_SECRET`:

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(32))"
```

Paste them into `.env`. The template already has working local values for the
database. The server refuses to start while either secret is empty.

- `MYSQL_HOST_PORT` and the port in `DATABASE_URL` must match (3307 by
  default). `MYSQL_PASSWORD` and the password in `DATABASE_URL` must match too.
- Docker sets the MySQL passwords only when it creates the data volume.
  Changing them in `.env` later does not change an existing database.
- Keep `API_TOKEN` private. You enter it in the app once.

AI is optional. Without it, everything except AI intake, Explore and voice
input works. To turn it on, set `AI_RECIPE_ENABLED=true`, `AI_BASE_URL`,
`AI_API_KEY` and `AI_MODEL` for any OpenAI-compatible provider, then restart
the server. Image intake (`AI_VISION_ENABLED`) and speech
(`AI_ASR_PROVIDER`) are switched on separately. All options are described in
[`.env.example`](../../.env.example). You pay your provider for what you use.

## 4. Start MySQL

```bash
docker compose up -d
docker compose ps        # stock_manager_mysql should be "Up"
```

MySQL listens only on `127.0.0.1:3307`. If it does not start, read
`docker compose logs mysql`.

## 5. Install the server and create the tables

```bash
python3 -m venv .venv
.venv/bin/python -m pip install --upgrade pip
.venv/bin/python -m pip install -e ".[dev]"
.venv/bin/python -m alembic upgrade head
```

`alembic upgrade head` keeps existing data. Run it again after every update.

## 6. Import the recipe library

The tables start empty. Import the [HowToCook](https://github.com/Anduin2017/HowToCook)
recipes, then publish the Japanese and English translations that ship with
this repository:

```bash
git clone --depth 1 https://github.com/Anduin2017/HowToCook.git ../HowToCook
.venv/bin/python scripts/import_howtocook.py ../HowToCook
.venv/bin/python -m scripts.sync_recipe_translations
```

Both commands are safe to run again. They do not overwrite recipes you
created in the app. See [Recipe translations](recipe-translations.md) for
details.

## 7. Start the server

```bash
./scripts/start_backend.sh
```

Leave this Terminal open. The server listens on `127.0.0.1:8000`. In a second
Terminal, check it:

```bash
curl http://127.0.0.1:8000/api/health
```

The response looks like `{"status":"ok","version":"…"}`. If the server stops
at startup, it prints what is missing, such as a secret or a database
migration.

## 8. Build and run the iOS app

```bash
open ios/StockManager.xcodeproj
```

1. Choose the **StockManager** scheme and an iPhone Simulator with iOS 17 or later.
2. Press **Run** (`Command-R`).
3. On the welcome screen, tap **Connect to the home server** and enter:
   - Server address: `http://localhost:8000`
   - Household token: the `API_TOKEN` from `.env`
4. Choose who you are. If the server has no members yet, add one.

The token is stored in the iOS Keychain. Later launches reconnect by
themselves. **Settings → Server connection** refreshes or disconnects.

From Terminal, `./ios/scripts/build.sh build` and `./ios/scripts/build.sh test`
build and test the app. See [ios/README.md](../../ios/README.md).

## 9. Use a real iPhone or iPad

`localhost` on a phone means the phone itself, so use the Mac's address on
the same Wi-Fi network.

1. Find the address with `ipconfig getifaddr en0`.
2. Restart the server so other devices can reach it:

   ```bash
   API_HOST=0.0.0.0 ./scripts/start_backend.sh
   ```

3. Copy `ios/Config/Local.xcconfig.example` to `ios/Config/Local.xcconfig`
   and put your Team ID in it (see [ios/README.md](../../ios/README.md)). The
   file is ignored by Git. Select the device as the run destination in Xcode,
   and turn on Developer Mode on the device when asked.
4. In the app, enter `http://<Mac address>:8000` and the same token.

With a free Apple ID (a Personal Team), the app installed on a device stops
opening after 7 days. Run it from Xcode again to reinstall it. A paid Apple
Developer Program membership signs it for a year.

Only do this on a trusted network, and stop the server when you do not need
it. Do not expose this setup to the internet. Use
[Production deployment](deploy.md) for that.

## 10. Daily use and updates

Start:

```bash
docker compose up -d
./scripts/start_backend.sh
```

Stop the server with `Control-C`, and MySQL with `docker compose stop`. Never
run `docker compose down -v`: `-v` deletes the database volume.

Update:

```bash
git pull --ff-only
.venv/bin/python -m pip install -e ".[dev]"
docker compose up -d
.venv/bin/python -m alembic upgrade head
git -C ../HowToCook pull --ff-only
.venv/bin/python scripts/import_howtocook.py ../HowToCook
.venv/bin/python -m scripts.sync_recipe_translations
```

Then restart the server and run the app again from Xcode.

If something goes wrong, see [Troubleshooting](troubleshooting.md).
