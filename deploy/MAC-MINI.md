# Mac mini + Cloudflare Tunnel

This is the deployment path for a Mac mini running Docker Desktop. Tailscale
provides private management access; Cloudflare Tunnel publishes the website.
The domain and tunnel token can be supplied later. Do not put a real token in
chat, source control or a shared release archive.

```text
Visitors -> Cloudflare HTTPS -> outbound tunnel -> private Caddy proxy
                                                |-- frontend:3001
                                                |-- api:3002 -> PostgreSQL / Redis
Your computer -> Tailscale -> Mac Remote Login (SSH)
```

## Prepare the Mac once

1. Install [Docker Desktop for Mac](https://docs.docker.com/desktop/setup/install/mac-install/),
   choosing Apple Silicon or Intel for your Mac. Open Docker Desktop and wait
   until `docker info` works. The containers run in its Linux VM; no host
   networking is used for this production stack.
2. In Docker Desktop settings, enable **Start Docker Desktop when you sign in**.
   Allocate enough memory and disk for both builds and the running stack.
   Existing container restart policies bring services back after Docker starts.
3. In macOS **System Settings -> Energy**, enable **Prevent automatic sleeping
   when the display is off**. If available, enable startup after a power failure.
   Keep the Mac on reliable power and internet. Desktop startup is tied to user
   login; a reboot/FileVault unlock can still require local intervention. This
   setup does not promise recovery before login or change your FileVault settings.
4. Install [Tailscale for macOS](https://tailscale.com/docs/install/mac) and sign
   in on the Mac and the device used to manage it. Enable macOS **General ->
   Sharing -> Remote Login**, allowing only the intended Mac account. Connect
   using the built-in SSH server over the Mac's Tailscale IP:

   ```bash
   ssh shuyaibcloud@MAC_TAILSCALE_IP
   ```

   Use SSH keys for regular access. The GUI Tailscale app does not need to run
   its own SSH server for this. Do not forward the router's SSH port publicly.

The scripts support macOS's bundled Bash as well as Linux Bash. They use an
atomic directory lock, not Linux `flock`, and accept macOS `shasum` for checksums.
Images are built for Docker's native platform; Apple Silicon does not need an
`amd64` emulation override.

## Upload the code

Keep both repositories side by side, outside iCloud/Dropbox-synced folders:

```text
~/ecommerce/
  single-vendor-ecom-frontend/
  single-vendor-ecommerce-api/
```

Extract the release archive into `~/ecommerce`, or clone both repositories
there. If you copy a release archive over Tailscale:

```bash
scp ecommerce-server-release.tar.gz shuyaibcloud@MAC_TAILSCALE_IP:~/
```

Then, on the Mac:

```bash
mkdir -p ~/ecommerce
tar -xzf ~/ecommerce-server-release.tar.gz -C ~/ecommerce
cd ~/ecommerce/single-vendor-ecommerce-api
chmod +x deploy.sh
```

## Configure a real domain and tunnel when ready

The following are future setup steps; replace `shop.example.com` with your
Cloudflare-managed domain/subdomain:

```bash
./deploy.sh init-tunnel https://shop.example.com
```

This creates `deploy/.env` with unique application secrets, `DEPLOY_MODE=tunnel`
and your Mac's UID/GID. It refuses to overwrite an existing `.env`. The public
URL must remain HTTPS; Cloudflare handles the browser certificate, while the
private tunnel connector talks HTTP to the proxy.

In the Cloudflare dashboard, create a **remotely managed Cloudflared tunnel**.
Add a published application route with:

| Setting | Value |
| --- | --- |
| Public hostname | `shop.example.com` |
| Path | Leave empty to cover the whole site |
| Service type | HTTP |
| Service URL | `proxy:80` (equivalently `http://proxy:80` in a URL field) |
| HTTP Host Header | Leave unset; preserve the public hostname |

Use the connector's token with the hidden local prompt:

```bash
./deploy.sh tunnel-token
./deploy.sh up
./deploy.sh admin owner@example.com
```

Paste only the token, not the entire Docker install command. The script saves
it in the ignored `deploy/secrets/cloudflare_tunnel_token` file with mode 600.
The cloudflared container runs with the same UID/GID to read that file without
making it world-readable. It uses `--token-file`; the token is not in command
arguments or the application containers' environment. Do not separately run
the Cloudflare dashboard's Docker command: Compose runs that connector.

Open `https://shop.example.com`. Admin login is at `/login` and the dashboard
at `/admin`. The frontend and `/api/v1` share this one hostname. There is no
public `3000`, `3001`, `3002`, database or Redis host port.

There is no need to point an A record at your home IP, buy a static IP, forward
router ports or issue a Caddy certificate. Cloudflare's published route creates
the tunnel DNS route. Outbound TCP/UDP port 7844 must be allowed for the tunnel.
If UDP is unavailable, set `CLOUDFLARED_PROTOCOL=http2` in `deploy/.env`, then
run `./deploy.sh update`.

Do not enable a Cloudflare "Cache Everything" rule for this app. Session,
admin, cart and API responses must retain the application's cache behavior.
The proxy trusts `CF-Connecting-IP` only in this private tunnel deployment and
forwards HTTPS/host information to avoid login redirects to internal HTTP URLs.

## Checks, local preview and updates

```bash
./deploy.sh check
./deploy.sh status
./deploy.sh logs cloudflared
./deploy.sh backup
```

`up` checks that the token file exists, builds the production images, applies
migrations and waits for the app and the tunnel's `/ready` health check.
The tunnel health reports connector readiness; confirm the public URL too,
because dashboard/DNS configuration is external to the local stack.

For a quick check on the Mac, open `http://127.0.0.1:8088/healthz`. This port is
bound only to loopback. Auth testing should use the public HTTPS domain, where
secure cookies work. For remote diagnostics without a public preview port:

```bash
ssh -L 8088:127.0.0.1:8088 shuyaibcloud@MAC_TAILSCALE_IP
```

Upload changed code without overwriting `deploy/.env` or `deploy/secrets`, then:

```bash
./deploy.sh update
```

Backup/migration behavior is the same as the [general deployment guide](README.md).
Named volumes live in Docker Desktop's Linux disk image. Do not reset Docker
Desktop or delete its data without exported backups. On macOS, verify a manual
snapshot using `shasum -a 256 -c SHA256SUMS` inside its snapshot directory. Copy
backups off the Mac as well.

If an operation is killed without cleanup, inspect the PID in
`deploy/.deploy.lock.d/pid`. Only after confirming no operation is running,
remove that PID file and the empty lock directory, then retry. Normal exits,
interrupts and termination clean up the lock automatically.

Switching an existing deployment from direct/IP mode requires preserving its
secrets and project name while changing the mode and public URL. Stored upload
URLs also need migration when the origin changes; a new empty deployment avoids
that transition. Changing the domain later does not rewrite stored media URLs.

## Validation scope

The configuration and scripts can be checked here without a real domain/token.
Live Cloudflare routing and native Apple Silicon execution require the Mac and
your actual tunnel credentials; no live tunnel is created as part of preparation.

Preparation checks passed: both deployment modes render correctly; only the
tunnel mode's loopback preview port is published; credentials are generated
privately and existing values are preserved; the actual connector can read
the protected token file as a non-root user; readiness returns the correct
exit codes; and the proxy forwards HTTPS, hostname and Cloudflare visitor IP
while replacing a forged forwarded IP. The standalone frontend production
build and runtime rendering were checked too. Cached public backend calls
remain shared, while login requests forward the visitor IP.

For future upload archives, run `python3 scripts/package-release.py` from the
backend repository on your development computer (Python 3.9+ and Git required
for packaging only). It checks required source files, includes `src/storage`,
and excludes root uploads, backups, real `.env` files and tunnel credentials.

References: [Cloudflare tunnel setup](https://developers.cloudflare.com/tunnel/get-started/),
[token file and run parameters](https://developers.cloudflare.com/tunnel/reference/run-parameters/),
[origin parameters](https://developers.cloudflare.com/tunnel/reference/origin-parameters/),
[Docker Desktop settings](https://docs.docker.com/desktop/settings-and-maintenance/settings/),
[Mac Remote Login](https://support.apple.com/guide/mac-help/allow-a-remote-computer-to-access-your-mac-mchlp1066/mac),
[Mac sleep settings](https://support.apple.com/en-md/guide/mac-help/mchle41a6ccd/mac).
