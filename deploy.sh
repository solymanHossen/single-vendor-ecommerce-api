#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
deploy_dir="$project_dir/deploy"
env_file="${DEPLOY_ENV_FILE:-$deploy_dir/.env}"

die() { echo "Error: $*" >&2; exit 1; }
env_value() {
  test -f "$env_file" || return 0
  awk -F= -v key="$1" '$1 == key {
    value = substr($0, index($0, "=") + 1)
    gsub(/^[ \t]+|[ \t\r]+$/, "", value)
    gsub(/^["\047]|["\047]$/, "", value)
    print value; exit
  }' "$env_file"
}
deployment_mode() {
  local mode="${DEPLOY_MODE:-$(env_value DEPLOY_MODE)}"
  case "${mode:-direct}" in
    direct|tunnel) printf '%s' "${mode:-direct}" ;;
    *) die 'DEPLOY_MODE must be direct or tunnel.' ;;
  esac
}
compose() {
  docker compose --env-file "$env_file" --project-directory "$deploy_dir" \
    -f "$deploy_dir/compose.yml" -f "$deploy_dir/compose.$(deployment_mode).yml" "$@"
}
require_docker() {
  command -v docker >/dev/null || die 'Install/start Docker Desktop on macOS, or Docker Engine with Compose on Linux.'
  docker compose version >/dev/null
  docker info >/dev/null
}
require_config() {
  test -f "$env_file" || die 'Run ./deploy.sh init-tunnel https://YOUR_DOMAIN (or init http://YOUR_SERVER_IP) first.'
  if grep -Eq '^[[:space:]]*[^#[:space:]][^=]*=(.*GENERATE_WITH_DEPLOY_SH|.*YOUR_SERVER_IP)' "$env_file"; then
    die 'Replace the example values in deploy/.env or generate it with init.'
  fi
  if [[ "$(deployment_mode)" == tunnel ]]; then
    [[ "$(env_value PUBLIC_URL)" == https://* ]] || die 'Tunnel PUBLIC_URL must use https://.'
    [[ "${PREVIEW_PORT:-$(env_value PREVIEW_PORT)}" != 3000 ]] || die 'Port 3000 is reserved.'
  fi
  compose config --quiet
}
secret() { od -An -N32 -tx1 /dev/urandom | tr -d ' \n'; }
checksum_files() {
  if command -v sha256sum >/dev/null; then sha256sum "$@"
  elif command -v shasum >/dev/null; then shasum -a 256 "$@"
  else die 'Install sha256sum or shasum for backup checksums.'; fi
}
acquire_lock() {
  deploy_lock="$deploy_dir/.deploy.lock.d"
  if ! mkdir "$deploy_lock" 2>/dev/null; then
    die "Another operation is running, or a stale lock remains: $deploy_lock. See the deployment guide."
  fi
  printf '%s\n' "$$" > "$deploy_lock/pid"
  trap 'rm -f "$deploy_lock/pid"; rmdir "$deploy_lock"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
}
require_tunnel_token() {
  if [[ "$(deployment_mode)" == tunnel ]]; then
    test -s "$deploy_dir/secrets/cloudflare_tunnel_token" || die 'Run ./deploy.sh tunnel-token and paste the token privately on this Mac.'
  fi
}
save_tunnel_token() {
  test -f "$env_file" || die 'Run init-tunnel with your domain first.'
  [[ "$(deployment_mode)" == tunnel ]] || die 'The current deployment is not in tunnel mode.'
  local token token_temp
  IFS= read -r -s -p 'Paste Cloudflare tunnel token (hidden): ' token
  echo
  [[ ${#token} -ge 40 && "$token" != *[[:space:]]* ]] || die 'Paste only the tunnel token, without the Docker command or whitespace.'
  mkdir -p "$deploy_dir/secrets"
  token_temp="$(mktemp "$deploy_dir/secrets/.token.XXXXXX")"
  printf '%s' "$token" > "$token_temp"
  chmod 600 "$token_temp"
  mv "$token_temp" "$deploy_dir/secrets/cloudflare_tunnel_token"
  unset token
  echo 'Token saved privately. Next: ./deploy.sh up'
}

initialize() {
  test ! -e "$env_file" || die "$env_file already exists; existing secrets were preserved."
  local public_url="${1:-}" mode="${2:-direct}"
  test -n "$public_url" || die 'Usage: ./deploy.sh init http://YOUR_SERVER_IP (or https://shop.example.com)'
  if [[ "$public_url" != *://* ]]; then public_url="https://$public_url"; fi
  public_url="${public_url%/}"
  [[ "$public_url" =~ ^https?://[a-zA-Z0-9][a-zA-Z0-9.-]*(:[0-9]{1,5})?$ ]] || die 'Use an http(s) origin with a domain or IPv4 address, without a path.'
  local scheme="${public_url%%://*}" authority="${public_url#*://}"
  local hostname="${authority%%:*}" http_port=80 https_port=443
  if [[ "$mode" == tunnel ]]; then
    [[ "$scheme" == https && "$authority" != *:* && "$hostname" == *.* && ! "$hostname" =~ ^[0-9.]+$ ]] \
      || die 'Tunnel mode needs an HTTPS domain, without a custom port.'
  fi
  if [[ "$authority" == *:* ]]; then
    local port="${authority##*:}"
    (( 10#$port >= 1 && 10#$port <= 65535 )) || die 'Invalid port.'
    port="$((10#$port))"
    [[ "$scheme" == http ]] && http_port="$port" || https_port="$port"
  fi
  [[ "$http_port" != 3000 && "$https_port" != 3000 ]] || die 'Port 3000 is reserved; choose another port.'
  local temp
  temp="$(mktemp "${env_file}.tmp.XXXXXX")"
  sed -e "s|^PUBLIC_URL=.*|PUBLIC_URL=$public_url|" \
    -e "s|^DEPLOY_MODE=.*|DEPLOY_MODE=$mode|" \
    -e "s|^DEPLOY_UID=.*|DEPLOY_UID=$(id -u)|" \
    -e "s|^DEPLOY_GID=.*|DEPLOY_GID=$(id -g)|" \
    -e "s|^SITE_ADDRESS=.*|SITE_ADDRESS=$scheme://$hostname|" \
    -e "s|^HTTP_PORT=.*|HTTP_PORT=$http_port|" \
    -e "s|^HTTPS_PORT=.*|HTTPS_PORT=$https_port|" \
    -e "s|^POSTGRES_PASSWORD=.*|POSTGRES_PASSWORD=$(secret)|" \
    -e "s|^REDIS_PASSWORD=.*|REDIS_PASSWORD=$(secret)|" \
    -e "s|^JWT_ACCESS_SECRET=.*|JWT_ACCESS_SECRET=$(secret)|" \
    -e "s|^JWT_REFRESH_SECRET=.*|JWT_REFRESH_SECRET=$(secret)|" \
    -e "s|^AUTH_SECRET=.*|AUTH_SECRET=$(secret)|" \
    "$deploy_dir/.env.example" > "$temp"
  mv "$temp" "$env_file"
  echo "Created $env_file with unique secrets. Public URL: $public_url"
  if [[ "$mode" == tunnel ]]; then echo 'Next: configure the Cloudflare route to http://proxy:80, then run ./deploy.sh tunnel-token.'
  else echo 'Next: ./deploy.sh up'; fi
}

backup() {
  local backup_root="$deploy_dir/backups" partial snapshot
  mkdir -p "$backup_root"
  partial="$(mktemp -d "$backup_root/.partial-XXXXXXXX")"
  snapshot="$backup_root/$(date -u +%Y%m%dT%H%M%SZ)-${partial##*-}"
  compose exec -T postgres sh -ec 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --format=custom --no-owner --no-acl' > "$partial/database.dump"
  compose run --rm --no-deps -T --entrypoint tar api -czf - -C /app/storage . > "$partial/uploads.tar.gz"
  (cd "$partial" && checksum_files database.dump uploads.tar.gz > SHA256SUMS)
  mv "$partial" "$snapshot"
  echo "Backup saved: $snapshot"
}

command="${1:-help}"
if (( $# )); then shift; fi
case "$command" in
  init|init-tunnel|tunnel-token|up|update|backup|admin) acquire_lock ;;
esac

case "$command" in
  init) initialize "${1:-}" ;;
  init-tunnel) initialize "${1:-}" tunnel ;;
  tunnel-token) save_tunnel_token ;;
  up|update)
    require_docker; require_config; require_tunnel_token
    # Build before changing running services. No database or uploaded files
    # are touched if a build fails.
    compose build --pull api frontend migrate
    if [[ "$(deployment_mode)" == tunnel ]]; then compose pull cloudflared; fi
    if [[ -n "$(compose ps --status running --quiet postgres)" ]]; then backup; fi
    compose up -d --wait --wait-timeout 300
    compose ps
    echo 'Deployment healthy. Run ./deploy.sh admin owner@example.com to create the first owner.' ;;
  backup) require_docker; require_config; backup ;;
  admin)
    test -n "${1:-}" || die 'Usage: ./deploy.sh admin owner@example.com'
    require_docker; require_config
    IFS= read -r -s -p 'New admin password (12+ characters): ' password
    echo
    IFS= read -r -s -p 'Confirm password: ' confirmation
    echo
    [[ "$password" == "$confirmation" ]] || die 'Passwords do not match.'
    printf '%s' "$password" | compose exec -T api node scripts/create-admin.cjs "$1"
    unset password confirmation ;;
  status) require_docker; require_config; compose ps --all ;;
  logs) require_docker; require_config; compose logs --tail=100 -f "$@" ;;
  check) require_docker; require_config; echo 'Deployment configuration is valid.' ;;
  compose) require_docker; require_config; compose "$@" ;;
  help|--help|-h)
    cat <<'USAGE'
First deploy: ./deploy.sh init http://YOUR_SERVER_IP && ./deploy.sh up
With HTTPS:   ./deploy.sh init https://shop.example.com && ./deploy.sh up
Mac + Tunnel: ./deploy.sh init-tunnel https://shop.example.com
Tunnel token: ./deploy.sh tunnel-token (paste privately at the hidden prompt)
Then start:   ./deploy.sh up
After upload: ./deploy.sh update
Owner login:  ./deploy.sh admin owner@example.com
Operations:   ./deploy.sh status | logs [service] | backup | check
Advanced:     ./deploy.sh compose <docker compose arguments>
USAGE
    ;;
  *) die "Unknown command: $command. Run ./deploy.sh --help." ;;
esac
