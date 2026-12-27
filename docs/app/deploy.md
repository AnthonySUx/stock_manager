# Production deployment

This guide runs Stock Manager on a small Ubuntu server. It has been tested
with 2 vCPUs and 2 GB of RAM. MySQL and the API use private Docker networks.
Caddy is the public entry point. The API runs a single Uvicorn worker because
login limits, rolling AI quotas, and background job scheduling use process memory.

## Prepare the server

1. Install Docker Engine and the Docker Compose plugin using the
   [official Ubuntu instructions](https://docs.docker.com/engine/install/ubuntu/).
   Verify the installation with `docker version` and `docker compose version`.
2. Point the domain's DNS A record at the server's public IPv4 address. Add
   an AAAA record only if the server also serves the domain over IPv6.
3. In your cloud provider's firewall, allow inbound TCP 22, 80, and 443. Restrict
   SSH to your administration IP when possible. Apply the same inbound rules
   in Ubuntu. Allow SSH before enabling UFW:

   ```sh
   sudo ufw default deny incoming
   sudo ufw allow 22/tcp
   sudo ufw allow 80/tcp
   sudo ufw allow 443/tcp
   sudo ufw enable
   ```

4. Put the release in a directory such as `$HOME/stock_manager`, either as a
   Git clone or as a copy uploaded from your workstation, described in
   [Routine upgrades](#routine-upgrades). Run the commands below from that
   directory. Create the production `.env` there and limit access to its owner.

   ```sh
   touch .env
   chmod 600 .env
   ```

### Production environment

| Key | What to set |
|---|---|
| `CADDY_DOMAIN` | The public hostname, without a scheme, port, or path. Caddy obtains and renews its HTTPS certificate automatically. |
| `MYSQL_ROOT_PASSWORD` | A strong, unique MySQL administrator password. |
| `MYSQL_PASSWORD` | A different strong password for the application user, `stock_user`. |
| `DATABASE_URL` | A SQLAlchemy URL using `mysql+pymysql`, user `stock_user`, the application password, host `mysql`, port `3306`, and database `stock_manager`. Percent-encode any reserved characters in the password within the URL. |
| `AUTH_SECRET` | A random secret for account sessions. Keep it stable, and make it different from `API_TOKEN`. |
| `PET_MANAGER_CONFIRMATION_KEY` | Optional signing key for Pet Manager password confirmations. Share it only with the Pet Manager backend. Use a separate value of at least 32 bytes. |
| `PET_MANAGER_SERVICE_KEY` | Optional bearer key for Pet Manager account lookups over the private network. Use a separate value of at least 32 bytes. |
| `API_TOKEN` | A random household token. The iOS app connects with it today. Required while `LEGACY_API_TOKEN_ENABLED=true` (the default). |
| `API_DOCS_ENABLED` | Set to `false` in production. |
| `TRUSTED_PROXY_IP_HEADER` | Set to `X-Real-IP`. Caddy overwrites this header with the address of the connecting client. The header is trustworthy because the API has no published port and clients reach it through Caddy. |
| `EMAIL_DELIVERY` | Use `smtp` for account verification and recovery by email, or `disabled` when intentionally running without email. |
| `EMAIL_FROM`, `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD`, `SMTP_STARTTLS` | Sender address and mail server settings for SMTP. Configure the provider's DNS records as described in [Accounts](accounts.md). |
| `AI_RECIPE_ENABLED`, `AI_BASE_URL`, `AI_API_KEY`, `AI_MODEL` and other `AI_*` keys | Optional. Turns on AI intake, Explore and voice input. See [Server configuration](setup.md#ai). |
| `SITE_DOMAIN` | Optional. The hostname for the intro site, such as `www.example.com`. See [Intro site](#intro-site). Leave it unset to keep the site unpublished. |
| `PET_MANAGER_DOMAIN` | Optional. The public Pet Manager hostname, such as `pet.example.com`. See [Pet Manager proxy](#pet-manager-proxy). Defaults to `pet-manager.localhost` when unset. |

`docker-compose.prod.yml` sets `MEDIA_DIR` itself. Data lives in named
volumes: `mysql_data` (database), `media_data` (photos), `caddy_data` and
`caddy_config` (certificates and Caddy state). MySQL applies the passwords
only when it first creates `mysql_data`.

Caddy returns `404` for `/api/internal` and every path below it on both API
hostnames. Keep the lookup on the private network. If you replace Caddy with
Cloudflare Tunnel or another public ingress, block those paths there as well.

## First deployment

1. Build the API image and start only MySQL. Wait for MySQL to become healthy.

   ```sh
   docker compose -f docker-compose.prod.yml build api
   docker compose -f docker-compose.prod.yml up -d --wait mysql
   ```

2. If you have a backup to import, follow [Restore](#restore).
   For an empty installation, run the migration as a one-off container. The API
   checks the schema revision at startup. MySQL DDL cannot be rolled back as a
   transaction.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm api alembic upgrade head
   ```

3. Start the API and Caddy. Once Caddy has obtained the public certificate,
   check that the health endpoint returns HTTP 200.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait api caddy
   curl --fail --show-error https://stock.example.com/api/health
   ```

   Replace `stock.example.com` with your hostname.

4. Import the recipe library and publish its translations. Clone
   [HowToCook](https://github.com/Anduin2017/HowToCook) on the server, then
   run both commands in one-off containers. The import is safe to repeat.

   ```sh
   git clone --depth 1 https://github.com/Anduin2017/HowToCook.git ~/HowToCook
   docker compose -f docker-compose.prod.yml run --rm -e PYTHONPATH=/app \
     -v "$HOME/HowToCook:/howtocook:ro" api python scripts/import_howtocook.py /howtocook
   docker compose -f docker-compose.prod.yml run --rm api python -m scripts.sync_recipe_translations
   ```

## Routine upgrades

Run `./scripts/upgrade_prod.sh` from the production project root for a
routine upgrade. It checks for tracked changes, pulls with `--ff-only`,
builds and backs up while the API is running, then asks before stopping
the API. It records the Alembic revision before and after migration,
starts the API and waits for its container health check to pass (step 6).
It then applies pending Caddy and Compose configuration (step 7) and checks
the public HTTPS health endpoint (step 8). A Compose update can briefly
interrupt changed services.
Review the summary for new migrations, backup location, timings and links
to manual steps. The script never runs feature-specific backfills.

| Option | Effect |
|---|---|
| `--dry-run` | Print the plan, including conditional commands, without running checks, updates or backups. |
| `--no-pull` | Use files already on the server. Required after an archive upload. Configuration checks still run. |
| `--yes` | Skip both the unchanged-revision prompt and the confirmation before downtime. |
| `--dest DIRECTORY`, `--keep COUNT` | Forward the destination and retention count to [Backups](#backups). |
| `--log-dir DIRECTORY` | Use a dedicated directory for private upgrade logs and configuration state. The script sets its permissions to `700`. |
| `--domain HOST` | Override the public health check hostname. By default the script extracts only `CADDY_DOMAIN` from `.env`. |
| `-h`, `--help` | Print usage. |

Each run except `--dry-run` writes a private log such as
`$HOME/stock-manager-upgrade-logs/upgrade-20261215-040000.log` (directory
mode `700`, file mode `600`). The script keeps the latest 20 matching log
files. Logs include step start times and command output. Treat them as
sensitive even with credential filtering. During the build, backup,
migration and API startup, the terminal reports elapsed time every 15
seconds. The summary prints the absolute log path. On failure or
interruption, the terminal shows the last 40 log lines and the path.

On failure or interruption, check the reported step and API state.

- **Failure in steps 1–6.** Configuration changes may still be pending. If the backup
  fails, the script stops before touching the running API. If migration
  fails, the API stays stopped. Investigate before restarting and see
  [Restore](#restore) if necessary. After fixing the failure, rerun with the
  same log directory to apply pending configuration, even if the next pull
  brings in no new commits.
- **Failure in step 7.** The new API passed its container health check.
  Applying configuration failed. Rerun with the same log directory to retry the
  unsuccessful configuration action. Completed actions stay recorded.
- **Failure in step 8.** The API passed its container health check and configuration
  was applied. The public HTTPS check failed. Check the domain, DNS,
  certificate and Caddy logs.

  ```sh
  docker compose -f docker-compose.prod.yml logs --tail 50 caddy
  ```

Step 7 compares the SHA-256 of each local file with its last successfully
applied hash in `$HOME/stock-manager-upgrade-logs/applied-config.sha256`
(mode `600`, under `--log-dir` if specified). A missing record or changed
hash triggers a Caddy restart and container file comparison for `Caddyfile`,
or `up -d --wait` for `docker-compose.prod.yml`. The first run without a
state file applies both. Each successful action updates its own record
atomically. The summary lists what was applied. This also works with
`--no-pull`. A dry run neither reads nor writes the state file.

### Manual upgrade and recovery reference

1. Update the release and build the API image while the current service is
   still running. In a Git clone, pull the update.

   ```sh
   git pull --ff-only
   ```

   For a directory that is not a Git clone, upload a commit from your
   workstation's checkout instead. The archive holds only tracked files, so
   the server's `.env` stays in place. Files deleted from the repository stay
   on the server. Remove them by hand if the release deletes any. Replace
   `<commit>`, the user, and the host with your own.

   ```sh
   git archive <commit> | ssh deploy-user@stock.example.com 'tar -x -C ~/stock_manager'
   ```

   Then build the image on the server.

   ```sh
   docker compose -f docker-compose.prod.yml build api
   ```

2. Run the [backup](#backups) while MySQL and the API are running. After the
   backup succeeds, stop the API to pause writes during the upgrade.

   ```sh
   docker compose -f docker-compose.prod.yml stop api
   ```

3. Run the migration. Continue after it succeeds.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm api alembic upgrade head
   ```

4. Start the API from the new image and wait for its container health
   check to pass.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait --no-deps api
   ```

5. If the release changed the `Caddyfile`, restart Caddy. A running
   container keeps the old file, even after `caddy reload`, because the file
   is mounted on its own. Then check that the container sees the new file.

   ```sh
   docker compose -f docker-compose.prod.yml restart caddy
   docker compose -f docker-compose.prod.yml exec caddy cat /etc/caddy/Caddyfile
   ```

   If the release changed other services in `docker-compose.prod.yml`, such
   as the MySQL image, apply them with
   `docker compose -f docker-compose.prod.yml up -d --wait`. Changing the
   MySQL image recreates its container and briefly stops the database. The
   data stays in the `mysql_data` volume.

6. Verify the public HTTPS health endpoint through Caddy.

   ```sh
   curl --fail --show-error https://stock.example.com/api/health
   ```

7. Run any one-off step that the changed feature's page asks for, such as
   the ingredient backfill in [Ingredients](ingredients.md#migration-and-backfill).
   Run it in a container from the new image, for example
   `docker compose -f docker-compose.prod.yml run --rm api python -m scripts.backfill_ingredient_concepts --dry-run`.

8. To refresh the recipe library, pull `~/HowToCook` and repeat step 4 of
   [First deployment](#first-deployment).

## Pet Manager proxy

Pet Manager uses its own Compose project, MySQL server, volumes and backups.
Its API joins the `stock-manager-prod_proxy` network as `pet-api`. Caddy
forwards the Pet Manager hostname to `pet-api:8001`. Pet Manager calls Stock
Manager directly on the same network at `http://api:8000`.

1. On the server, set `PET_MANAGER_CONFIRMATION_KEY` and
   `PET_MANAGER_SERVICE_KEY` in the Stock Manager production `.env`. Copy the
   matching values privately to Pet Manager as
   `STOCK_MANAGER_CONFIRMATION_KEY` and `STOCK_MANAGER_SERVICE_KEY`. Use two
   different keys and keep both environment files at mode `600`.
2. Recreate the Stock Manager API container to apply both keys. A restart
   alone keeps its previous environment.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait --no-deps --force-recreate api
   ```

3. Deploy Pet Manager. Point a DNS A record for its subdomain at the same
   server and set `PET_MANAGER_DOMAIN=pet.example.com` in the Stock Manager
   production `.env`, substituting your own subdomain.
4. Validate the configuration, recreate Caddy and check both API hostnames.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm --no-deps -T caddy \
     caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
   docker compose -f docker-compose.prod.yml up -d --wait --no-deps --force-recreate caddy
   curl --fail --show-error --retry 10 --retry-all-errors https://stock.example.com/api/health
   curl --fail --show-error --retry 10 --retry-all-errors https://pet.example.com/health
   ```

Caddy starts without Pet Manager. When the Pet Manager API is stopped, its
hostname returns `502` and the Stock Manager hostname continues to work.

## Intro site

The `site/` directory holds the static intro page in English, Japanese and
Chinese. Caddy serves it on its own hostname, separate from the API.

1. Add a DNS A record for the site hostname, such as `www.example.com`, that
   points at this server.
2. Set `SITE_DOMAIN` to that hostname in the production `.env`.
3. Recreate Caddy so it picks up the setting and the `site/` mount. Caddy
   obtains a certificate for the new hostname, then the page is live.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait caddy
   curl --fail --show-error --head https://www.example.com/
   ```

Caddy reads the files on each request, so a site update needs no restart.
New files arrive with a release, or on their own with an upload of only the
`site/` directory:

```sh
git archive <commit> site | ssh deploy-user@stock.example.com 'tar -x -C ~/stock_manager'
```

To change the copy, edit `scripts/build_site.py`, run
`python3 scripts/build_site.py`, and commit the generated pages with it.

## Backups

Run the script from the production checkout as a user with Docker access.
MySQL and the API must be running. The server also needs Python 3 and gzip.

```sh
./scripts/backup_prod.sh
./scripts/backup_prod.sh --dest "$HOME/backups" --keep 14
```

`--dest` overrides `BACKUP_DIR`, which defaults to `$HOME/backups`. Each
completed backup goes into a directory named with the server's local
time, such as `20261202-040000`. It contains `database.sql.gz`,
`media.tar.gz`, and `manifest.json` with the size in bytes and SHA-256 of
each archive. After a successful backup, the script keeps the latest 14
timestamped directories by default. Use a directory dedicated to this stack's
backups. The API container takes the same exclusive media directory lock as
photo writers before the MySQL transaction snapshot and holds it through
completion of the media archive. Photo writes and deletions wait during this
window. Reads can continue. Keep other tools that modify the volume directly
stopped until the snapshot is complete.

`BACKUP_LOCK_WAIT` controls lock acquisition (default 30 seconds).
`BACKUP_LOCK_HOLD` bounds the dump and archive together (default 300 seconds).
Both accept whole seconds from 1 to 86400. For large volumes, schedule during
quiet hours and adjust the hold limit based on measured duration. The guard
inside the API container also enforces the timeout if the host disconnects.
On failure, interruption or lock loss, no new backup is published and older
backups are retained. Investigate before retrying.

Add a daily job to the Docker user's crontab with `crontab -e`, replacing
`$HOME/stock_manager` if the release is elsewhere. This runs daily at 04:00 in
the server's local time and appends output to a log.

```cron
0 4 * * * cd "$HOME/stock_manager" && ./scripts/backup_prod.sh >> "$HOME/stock-manager-backup.log" 2>&1
```

Check that the job is installed, and after its first run, that it wrote a new
backup and logged no errors.

```sh
crontab -l
ls -1t "$HOME/backups" | head -3
tail -n 20 "$HOME/stock-manager-backup.log"
```

The default backup directory and Docker's database volume are on the same
server disk in this deployment. Keep a copy on another machine so the backups
survive a disk failure. Run the pull from that other machine and replace the
user, host, and destination with your own.

```sh
mkdir -p "$HOME/stock-manager-backups"
rsync -a --exclude='/.backup.*' backup-user@stock.example.com:backups/ "$HOME/stock-manager-backups/"
```

## Restore

Run these steps from the production checkout with the intended MySQL and media
volumes attached. Use an empty `stock_manager` database and an empty
`media_data` volume for a full recovery. Importing into populated volumes can
leave tables or photos from outside the backup.

1. Stop the API and make sure MySQL is healthy. Set `backup` to the directory
   you want to restore and check the archive sizes and SHA-256 digests against
   `manifest.json`.

   ```bash
   docker compose -f docker-compose.prod.yml stop api
   docker compose -f docker-compose.prod.yml up -d --wait mysql
   backup="$HOME/backups/20261202-040000"
   wc -c "$backup/database.sql.gz" "$backup/media.tar.gz"
   sha256sum "$backup/database.sql.gz" "$backup/media.tar.gz"
   cat "$backup/manifest.json"
   ```

2. Import the SQL. Run this in Bash so the pipeline reports errors from both
   decompression and MySQL.

   ```bash
   set -o pipefail
   gzip -dc "$backup/database.sql.gz" |
     docker compose -f docker-compose.prod.yml exec -T mysql sh -c \
       'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --user=root "$MYSQL_DATABASE"'
   ```

3. Restore the photos into the `media_data` volume as the API user. The
   archive starts with `media/`, so extract it into `/var/lib/stock-manager`.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm --no-deps -T api \
     tar --no-same-owner --no-same-permissions --no-overwrite-dir \
     -xzf - -C /var/lib/stock-manager < "$backup/media.tar.gz"
   ```

   For an older archive rooted at `photos/`, extract into
   `/var/lib/stock-manager/media` instead. For an uncompressed SQL dump, pass
   it to the same MySQL command with input redirection.

4. Apply migrations, then check the restored media while the API is still stopped.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm --no-deps -T api alembic upgrade head &&
     docker compose -f docker-compose.prod.yml run --rm --no-deps -T api python -m scripts.check_media
   ```

   The read-only check compares full and thumbnail files against recipe,
   product note and dining note references in all spaces, including trash.
   Missing files cause a nonzero exit. Recheck the archive and recover missing
   files before starting the API. Unreferenced files are listed for review and
   left untouched.

5. Start the API after the check succeeds.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait --no-deps api
   ```
