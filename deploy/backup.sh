#!/bin/sh
set -eu
umask 077

backup_once() {
  stamp="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  partial="/backups/.partial-$stamp"
  mkdir -p "$partial" \
    && pg_dump --format=custom --no-owner --no-acl > "$partial/database.dump" \
    && tar -czf "$partial/uploads.tar.gz" -C /uploads . \
    && (cd "$partial" && sha256sum database.dump uploads.tar.gz > SHA256SUMS) \
    && mv "$partial" "/backups/$stamp" \
    && touch /backups/.last-success || return 1
  find /backups -mindepth 1 -maxdepth 1 -type d -name '20??????T??????Z-*' \
    -mtime "+${BACKUP_KEEP_DAYS:-14}" -exec rm -rf '{}' \;
  echo "Backup complete: $stamp"
}

case "${1:-schedule}" in
  once) backup_once ;;
  schedule)
    case "${BACKUP_INTERVAL_SECONDS:-86400}:${BACKUP_KEEP_DAYS:-14}" in
      *[!0-9:]*|:*|*:) echo 'Backup interval and retention must be positive integers.' >&2; exit 1 ;;
    esac
    test "${BACKUP_INTERVAL_SECONDS:-86400}" -ge 60
    test "${BACKUP_KEEP_DAYS:-14}" -ge 1
    while :; do
      if ! backup_once; then echo 'Backup failed; previous completed backups are retained.' >&2; fi
      sleep "${BACKUP_INTERVAL_SECONDS:-86400}"
    done ;;
  health)
    test -f /backups/.last-success
    age=$(( $(date +%s) - $(stat -c %Y /backups/.last-success) ))
    test "$age" -lt "$(( ${BACKUP_INTERVAL_SECONDS:-86400} * 2 + 300 ))" ;;
  *) echo 'Usage: backup.sh [schedule|once|health]' >&2; exit 1 ;;
esac
