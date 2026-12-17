#!/bin/bash
# Copies the live services/adguard/conf/AdGuardHome.yaml into ~/adguard-backups, with every
# user's name/password censored. Never writes anything tracked by git.
# Usage: ./services/backup-adguard-config.sh
set -eo pipefail

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
# shellcheck source=scripts/lib/colors.sh
source "$SCRIPT_DIR/../scripts/lib/colors.sh"
# shellcheck source=scripts/lib/timestamped-files.sh
source "$SCRIPT_DIR/../scripts/lib/timestamped-files.sh"

LIVE_FILE="$SCRIPT_DIR/adguard/conf/AdGuardHome.yaml"
ENV_FILE="$SCRIPT_DIR/.env"
SAME_CONTENT_PREFIX="# Same content as "

# Older backups are deleted on each run
if ! ADGUARD_BACKUPS_KEPT=$(read_kept_count "$ENV_FILE" ADGUARD_BACKUPS_KEPT); then
    echo -e "${RED}Error: ADGUARD_BACKUPS_KEPT in $ENV_FILE must be a whole number above 0.${NC}"
    exit 1
fi

# Your home even under sudo, so the backups never end up in root's
if ! BACKUP_HOME=$(real_user_home); then
    echo -e "${RED}Error: couldn't find $SUDO_USER's home directory.${NC}"
    exit 1
fi
BACKUP_DIR="$BACKUP_HOME/adguard-backups"

# No config yet (fresh install): nothing to back up, not an error
if [ ! -f "$LIVE_FILE" ]; then
    echo -e "${YELLOW}-> No $LIVE_FILE yet, nothing to back up.${NC}"
    exit 0
fi
# Owned by AdGuard's user with mode 600, so another user can't read it without sudo
if [ ! -r "$LIVE_FILE" ]; then
    echo -e "${RED}Error: can't read $LIVE_FILE. Run this script with sudo.${NC}"
    exit 1
fi

# Under sudo, handed back to you even if this fails halfway, or the next run without sudo couldn't write
new_file=""
trap 'rm -f "$new_file"; [ ! -d "$BACKUP_DIR" ] || give_to_real_user "$BACKUP_DIR"' EXIT
# Backups readable only by their owner
umask 077
make_private_dir "$BACKUP_DIR"
new_file=$(mktemp "$BACKUP_DIR/.new.XXXXXX")

# Every name/password in the users: block censored, the rest copied as-is
awk '
/^users:/ { f = 1 }
f && !/^users:/ && /^[^ -]/ { f = 0 }
f && /^[ -]*(name|password):/ { sub(/:.*/, ": CENSORED") }
{ print }
' "$LIVE_FILE" > "$new_file"

# Newest backup, if any (names sort by date). Only dated names, a copy you named by hand isn't one
newest=""
backups=("$BACKUP_DIR"/????-??-??_??-??-??.yaml)
[ -e "${backups[-1]}" ] && newest="${backups[-1]}"
name=$(new_timestamped_name "$BACKUP_DIR" yaml)

# Same content as the newest one (ignoring its own "Same content as" lines on top): renamed, not duplicated
if [ -n "$newest" ] && cmp -s <(awk -v p="$SAME_CONTENT_PREFIX" '!body && index($0, p) == 1 { next } { body = 1; print }' "$newest") "$new_file"; then
    # Newest first: this run's line on top of the ones it already had
    { echo "$SAME_CONTENT_PREFIX$(basename "$newest" .yaml)"; cat "$newest"; } > "$new_file"
    mv "$new_file" "$BACKUP_DIR/$name"
    rm "$newest"
    message="No changes since $(basename "$newest"), renamed it to $BACKUP_DIR/$name."
else
    # First backup, or something changed: a new file, the older ones left alone
    mv "$new_file" "$BACKUP_DIR/$name"
    message="Wrote $BACKUP_DIR/$name, with the usernames/passwords censored."
fi

keep_newest_files "$BACKUP_DIR" yaml "$ADGUARD_BACKUPS_KEPT"

echo -e "${GREEN}-> $message${NC}"
