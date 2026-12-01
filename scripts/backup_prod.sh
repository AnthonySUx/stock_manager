#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077
export LC_ALL=C

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

dest=${BACKUP_DIR:-"$HOME/backups"}
keep=14
while (( $# )); do
    case "$1" in
        --dest)
            (( $# >= 2 )) && [[ -n $2 ]] || fail 'Usage: backup_prod.sh [--dest DIRECTORY] [--keep COUNT]'
            dest=$2
            ;;
        --keep)
            (( $# >= 2 )) && [[ $2 =~ ^[1-9][0-9]*$ ]] || fail '--keep requires a positive integer.'
            keep=$2
            ;;
        *) fail 'Usage: backup_prod.sh [--dest DIRECTORY] [--keep COUNT]' ;;
    esac
    shift 2
done

mkdir -p -- "$dest" 2>/dev/null || fail 'Could not create the backup destination.'
dest=$(CDPATH='' cd -- "$dest" 2>/dev/null && pwd -P) || fail 'Could not open the backup destination.'
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." || exit 1
compose=(docker compose -f docker-compose.prod.yml)

temp_dir=$(mktemp -d -- "$dest/.backup.XXXXXXXX" 2>/dev/null) || fail 'Could not create a temporary backup directory.'
trap 'rm -rf -- "$temp_dir" 2>/dev/null' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Expand credentials inside the MySQL container. Errors from mysqldump, tar and
# Python go to stderr; they name the failure but never contain the credentials.
if ! {
    "${compose[@]}" exec -T mysql sh -c '
        export MYSQL_PWD="${MYSQL_PASSWORD:?}"
        exec mysqldump --user="${MYSQL_USER:?}" --single-transaction --no-tablespaces stock_manager
    ' | gzip -c > "$temp_dir/database.sql.gz"
}; then
    fail 'Database backup failed.'
fi

if ! "${compose[@]}" exec -T api tar -czf - -C /var/lib/stock-manager media \
    > "$temp_dir/media.tar.gz"; then
    fail 'Media backup failed.'
fi

backup_name=$(date +%Y%m%d-%H%M%S)
# Hash both payloads before atomically publishing the completed directory.
if ! sizes=$(python3 - "$temp_dir" "$dest/$backup_name" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

temporary, final = map(Path, sys.argv[1:])
manifest = {}
for name in ("database.sql.gz", "media.tar.gz"):
    path = temporary / name
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    manifest[name] = {"size_bytes": path.stat().st_size, "sha256": digest.hexdigest()}

manifest_path = temporary / "manifest.json"
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
for name, metadata in manifest.items():
    print(f"{name} {metadata['size_bytes']}")
print(f"manifest.json {manifest_path.stat().st_size}")

if final.exists() or final.is_symlink():
    raise FileExistsError(final)
temporary.rename(final)
PY
); then
    fail 'Could not publish the backup. Check the destination, free space, and Python 3.'
fi
trap - EXIT

# The glob sorts timestamps oldest first. Ignore unrelated paths and symlinks.
backups=("$dest"/[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9])
retained=0
for (( index = ${#backups[@]} - 1; index >= 0; index-- )); do
    backup=${backups[index]}
    [[ -d $backup && ! -L $backup ]] || continue
    if [[ $retained == "$keep" ]]; then
        rm -rf -- "$backup" 2>/dev/null || fail 'Could not remove an expired backup.'
    else
        retained=$((retained + 1))
    fi
done

printf '%s\n%s\n' "$backup_name" "$sizes"
