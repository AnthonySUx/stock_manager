# Production deployment

This guide runs Stock Manager on an Ubuntu Tencent Cloud Lighthouse instance
with 2 vCPUs and 2 GB of RAM. MySQL and the API use private Docker networks.
Caddy is the public entry point. The API runs a single Uvicorn worker because
login limits, request quotas, and background AI jobs are held in process memory.

## Prepare the server

1. Install Docker Engine and the Docker Compose plugin using the
   [official Ubuntu instructions](https://docs.docker.com/engine/install/ubuntu/).
   Verify the installation with `docker version` and `docker compose version`.
2. Point the domain's DNS A record at the server's public IPv4 address. Add
   an AAAA record only if the server also serves the domain over IPv6.
3. In the Tencent Cloud firewall, allow inbound TCP 22, 80, and 443. Restrict
   SSH to your administration IP when possible. Apply the same inbound rules
   in Ubuntu. Allow SSH before enabling UFW:

   ```sh
   sudo ufw default deny incoming
   sudo ufw allow 22/tcp
   sudo ufw allow 80/tcp
   sudo ufw allow 443/tcp
   sudo ufw enable
   ```

4. Clone the repository and run the commands below from its root. Create
   the production `.env` there and limit access to its owner.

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
| `AUTH_SECRET` | A persistent random secret for account authentication features. Generate it independently of the API token. |
| `API_TOKEN` | A random shared token for legacy clients. Keep it set while legacy authentication is enabled. |
| `API_DOCS_ENABLED` | Set to `false` in production. |
| `TRUSTED_PROXY_IP_HEADER` | Set to `X-Real-IP`. Caddy overwrites this header with the address of the connecting client. The header is trustworthy because the API has no published port and clients reach it through Caddy. |
| `MEDIA_DIR` | Use `/var/lib/stock-manager/media`, the path where the production stack mounts the photo volume. |
| `EMAIL_DELIVERY` | Use `smtp` for account verification and recovery by email, or `disabled` when intentionally running without email. |
| `EMAIL_FROM`, `SMTP_HOST`, `SMTP_PORT`, `SMTP_USER`, `SMTP_PASSWORD`, `SMTP_STARTTLS` | Sender address and mail server settings for SMTP. Configure the provider's DNS records as described in [Accounts](accounts.md). |

The production stack uses the `mysql_data`, `media_data`, and `caddy_data`
named volumes for the database, photos, and certificates. It also persists
Caddy's configuration state in `caddy_config`. MySQL's environment passwords
are applied when the database volume is first initialized.

## First deployment

1. Build the API image and start only MySQL. Wait for MySQL to become healthy.

   ```sh
   docker compose -f docker-compose.prod.yml build api
   docker compose -f docker-compose.prod.yml up -d --wait mysql
   ```

2. Import the MySQL dump into the application database. For an empty
   installation, continue with the migration.

   ```sh
   docker compose -f docker-compose.prod.yml exec -T mysql sh -c \
     'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql --user=root "$MYSQL_DATABASE"' \
     < /path/to/backup.sql
   ```

3. Extract the photo backup if present. The archive paths should be relative
   to the media directory, for example starting with `photos/`. The command
   writes into the named volume as the API user.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm --no-deps -T api sh -c \
     'tar --no-same-owner --no-same-permissions -xzf - -C "$MEDIA_DIR"' \
     < /path/to/media.tar.gz
   ```

4. Run the migration as a one-off container. The API checks the schema revision
   at startup. MySQL DDL cannot be rolled back as a transaction.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm api alembic upgrade head
   ```

5. Start the API and Caddy. Once Caddy has obtained the public certificate,
   check that the health endpoint returns HTTP 200.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait api caddy
   curl --fail --show-error https://stock.example.com/api/health
   ```

   Replace `stock.example.com` with your hostname.

## Routine upgrades

1. Pull the updated release and build the API image while the current service
   is still running.

   ```sh
   git pull --ff-only
   docker compose -f docker-compose.prod.yml build api
   ```

2. Stop the API to pause writes during the upgrade.

   ```sh
   docker compose -f docker-compose.prod.yml stop api
   ```

3. Back up the database and media before running migrations.
4. Run the migration. Continue after it succeeds.

   ```sh
   docker compose -f docker-compose.prod.yml run --rm api alembic upgrade head
   ```

5. Start the API from the new image and verify it through Caddy.

   ```sh
   docker compose -f docker-compose.prod.yml up -d --wait --no-deps api
   curl --fail --show-error https://stock.example.com/api/health
   ```
