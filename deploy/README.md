# Full-stack server deployment

For a **Mac mini with Tailscale and Cloudflare Tunnel**, follow
[the Mac mini guide](MAC-MINI.md). That mode needs no inbound router ports.
The direct VPS steps below remain available.

Upload or clone both repositories side by side on a Linux server:

```text
ecommerce/
  single-vendor-ecom-frontend/
  single-vendor-ecommerce-api/
    deploy.sh
    deploy/
```

Install [Docker Engine with the Compose plugin](https://docs.docker.com/engine/install/).
Use Compose v2.20+ and Bash. A 2 vCPU / 4 GB RAM server is a practical starting
point when building on the server; large catalogs and traffic need measurement
and different resource limits. Ports 80 and 443 must be available. This stack
does not use port 3000.

## First deployment with a server IP

From the backend directory, replace `YOUR_SERVER_IP` with the real IPv4 address:

```bash
chmod +x deploy.sh
./deploy.sh init http://YOUR_SERVER_IP && ./deploy.sh up
./deploy.sh admin owner@example.com
```

The site opens at `http://YOUR_SERVER_IP`; the API is under
`http://YOUR_SERVER_IP/api/v1`. Admin login is at `/login`, with the dashboard
at `/admin`. The admin command asks for a password without displaying it and
creates one new owner account. It does not reset or promote existing accounts.

`init` generates unique database, Redis, JWT and session secrets in
`deploy/.env` with permissions 600. It refuses to overwrite an existing file.
Keep that file across uploads and updates. Do not copy the development `.env`
onto a live server. A fresh deployment starts with an empty store; it never
runs the development seed that deletes existing tables.

HTTP IP mode is for setup/preview. Use HTTPS before accepting customer logins
or orders, because HTTP does not encrypt their traffic.

## HTTPS with a domain

For a fresh install, point the domain's A record to this server, then use:

```bash
./deploy.sh init https://shop.example.com && ./deploy.sh up
```

Caddy obtains and renews the certificate automatically. The frontend and API
share the same origin, so an API subdomain is unnecessary. Both ports 80 and
443 must be publicly reachable and any AAAA record must also point to a working
IPv6 address on the server.

To move an existing IP deployment to a domain, change just these lines in
`deploy/.env`, keeping all secrets and `COMPOSE_PROJECT_NAME`:

```dotenv
PUBLIC_URL=https://shop.example.com
SITE_ADDRESS=https://shop.example.com
HTTP_PORT=80
HTTPS_PORT=443
```

Then run `./deploy.sh update`. The frontend image is rebuilt with that public
media origin. Uploaded URLs already stored in the database are absolute; if
you change the public origin after uploading media, back up and migrate those
old URL prefixes, or keep the old origin reachable. Changing `.env` alone does
not rewrite stored URLs.

## Uploading an update

Upload the new code for both repositories, preserving `deploy/.env`, then run:

```bash
./deploy.sh update
```

The script builds images before changing running services, saves a database
and uploads backup when an existing database is running, applies committed
Prisma migrations, and waits up to five minutes for service health checks.
A build failure leaves running services in place; a migration failure stops
the new API from starting. This is a single-server deployment with brief
container replacement during updates, not a zero-downtime deployment.

Production uses `deploy/compose.yml` plus `compose.direct.yml` or
`compose.tunnel.yml`, selected from `DEPLOY_MODE` in `deploy/.env`. The development Compose
override, host networking and local security compatibility settings are not
loaded. Application images run as non-root users, with read-only root filesystems
and all Linux capabilities dropped. The only published ports belong to Caddy.
Database, uploads, certificates and backups persist in named volumes. Never run
`down --volumes` on a server whose data you want to keep.

## Backups and recovery

```bash
./deploy.sh backup
./deploy.sh status
./deploy.sh logs api
```

Manual/pre-update backups go in `deploy/backups/<UTC-timestamp>/`, with a
compressed PostgreSQL dump, uploads archive and SHA256 checksums. Daily automatic
backups include the same files and stay in the `backup_data` Docker volume for
14 days by default. Change `BACKUP_INTERVAL_SECONDS` and `BACKUP_KEEP_DAYS` in
`deploy/.env` to tune the scheduled backups. Manual/pre-update backups are not
automatically deleted; monitor their disk usage. Copy backups and the protected
`.env` to another machine so server or disk loss does not destroy every copy.
Database dumps are consistent PostgreSQL snapshots; the following file archive
can include concurrent upload changes. Pause writes for a coordinated recovery
point when that matters.

To export all scheduled snapshots to a local directory:

```bash
./deploy.sh compose cp backups:/backups ./scheduled-backups
```

To restore a selected manual snapshot **over an existing database**, first
verify its checksums, take a fresh backup, and stop incoming traffic and writers:

```bash
(cd deploy/backups/SELECTED_SNAPSHOT && sha256sum -c SHA256SUMS)
./deploy.sh backup
./deploy.sh compose stop proxy frontend api backups
./deploy.sh compose exec -T postgres sh -ec \
  'pg_restore -U "$POSTGRES_USER" -d "$POSTGRES_DB" --clean --if-exists --no-owner --no-acl --exit-on-error' \
  < deploy/backups/SELECTED_SNAPSHOT/database.dump
```

Restore `uploads.tar.gz` into `storage_data` and use an application release
compatible with the restored schema before starting services. Do not merge an
old archive into current uploads without deciding how to handle newer files.
`./deploy.sh compose run --rm --no-deps -T --entrypoint tar api -xzf - -C /app/storage`
can extract the selected archive from stdin into the mounted storage volume.

## Existing database and future schema changes

New empty databases apply `20261204000000_init` automatically. An existing
database created with `prisma db push` needs a one-time baseline. After a backup,
confirm that its schema matches `prisma/schema.prisma`, then mark the initial
migration applied with:

```bash
./deploy.sh compose run --rm --no-deps migrate \
  ./node_modules/.bin/prisma migrate resolve --applied 20261204000000_init
```

Do not baseline a different schema or an unrelated database. For each future
schema change, generate and review a migration in development, commit it under
`prisma/migrations/`, then upload and run `./deploy.sh update`. Production uses
`prisma migrate deploy`; it does not run `db push`, reset, or seed.

## Email and configuration

Configure `MAIL_PROVIDER=smtp`, `MAIL_FROM` and `SMTP_*` in `deploy/.env` for real
password-reset emails, then deploy again. The console provider is the default
for initial setup. Optional Google OAuth requires `GOOGLE_CLIENT_ID`,
`GOOGLE_CLIENT_SECRET` and `GOOGLE_CALLBACK_URL` in that file. Container memory
limits and the DB pool can be adjusted there too.

`./deploy.sh check` validates the configuration; `./deploy.sh compose ...` exposes
the underlying Compose command without mixing development settings. A server
with broken Docker bridge networking or an incompatible security policy must
have that host issue fixed; the production setup does not disable those controls.

References: [Next.js standalone output](https://nextjs.org/docs/app/api-reference/config/next-config-js/output),
[Docker Compose in production](https://docs.docker.com/compose/how-tos/production/),
[Caddy automatic HTTPS](https://caddyserver.com/docs/automatic-https),
[Prisma baselining](https://www.prisma.io/docs/orm/v7/prisma-migrate/workflows/baselining).

## Validation performed

Both final production images were built successfully, including the frontend
build with no API running in its build container. An isolated empty database
accepted the initial migration and a repeat run reported no pending migrations.
Through the production proxy, homepage/catalog/admin pages, owner creation,
NextAuth login, refresh cookies and stored uploads were exercised. Real database
and uploads archives passed checksum checks and the dump restored into a second
test database. A failed backup returned an error without changing the last
successful snapshot marker. All 15 AuthController tests passed.

This workstation's Docker bridge and `no-new-privileges` policy were already
incompatible with container startup, so the isolated image smoke tests used
host networking with the normal local container execution policy. The hardened
production network/policy combination has been configuration-validated and
must also pass `./deploy.sh up` on the target server. Live certificate issuance
requires the actual domain and reachable server and was not attempted locally.
