# Troubleshooting

Problems when running the server and app yourself. HTTP error codes are listed
in [API errors](errors.md).

## Server

### The server stops at startup

It prints the reason. The common ones:

- **`API_TOKEN is not set`** or **`AUTH_SECRET is required`**: generate the
  value with `python3 -c "import secrets; print(secrets.token_urlsafe(32))"`,
  put it in `.env` in the repository root, and start again.
- **`Run alembic upgrade head`**: the database is behind the code. Run
  `.venv/bin/python -m alembic upgrade head`. Existing data is kept.
- **`DATABASE_URL port must match MYSQL_HOST_PORT`**: make the two ports in
  `.env` the same.
- **Module not found**: run `./scripts/setup.sh`, or
  `.venv/bin/python -m pip install -e ".[dev]"`.

### Docker cannot connect to the daemon

Start Docker Desktop, wait until the engine is running, then run
`docker compose up -d` again. If Compose says `MYSQL_HOST_PORT` is not set,
copy the missing lines from `.env.example`.

### MySQL reports access denied

`MYSQL_PASSWORD` must match the password in `DATABASE_URL`. Docker applies
the password only when it creates the volume, so changing `.env` later does
not change it. Restore the old value, or change the MySQL user by hand. Do not
delete the volume unless you have a backup.

### Port 8000 is already in use

Stop the other server, or set another `API_PORT` in `.env` and use that port
in the app.

### The recipe library or recommendations are empty

Import the recipes. See [Mac quick start, step 6](mac-quickstart.md#6-import-the-recipe-library).
Migrations create empty tables.

### AI features do not appear in the app

The app shows AI intake, Explore and voice input only when
`GET /api/capabilities` reports them. Check the `AI_*` settings in
[Server configuration](setup.md#ai) and restart the server.

## App

### The app cannot connect

1. On the Mac, check `curl http://127.0.0.1:8000/api/health`.
2. In the Simulator, use `http://localhost:8000`.
3. On a real device, use the Mac's LAN address, start the server with
   `API_HOST=0.0.0.0 ./scripts/start_backend.sh`, keep both devices on the
   same Wi-Fi, and allow the connection if the macOS firewall asks. Guest
   networks often block devices from reaching each other.

### The app reports an invalid token or HTTP 401

Enter the exact `API_TOKEN` from `.env`. It is case-sensitive. If you changed
`.env`, restart the server, then reconnect in **Settings → Server connection**.

### Xcode cannot find a Simulator, or reports a CoreSimulator mismatch

Install an iOS 17 or later Simulator runtime in Xcode settings, and keep
macOS, Xcode and CoreSimulator compatible. Do not lower the app's deployment
target to work around it.

### Xcode asks for a development team

Simulator builds do not need one. For a device, copy
`ios/Config/Local.xcconfig.example` to `ios/Config/Local.xcconfig` and set
your Team ID there. Git ignores that file, so your team stays out of the
shared project.

### The iOS app does not build

Run `./ios/scripts/build.sh build` and read the first compiler error, not the
ones that follow from it.

### Account sign-in or account sync is unavailable

Verify the shared account service settings, including the configured UUID
and the caller key. Use `GET /api/health/account-sync` for monitoring and
keep `GET /api/health` for container health. An upstream outage blocks new
sign-ins. Existing local sessions and legacy household access continue.
