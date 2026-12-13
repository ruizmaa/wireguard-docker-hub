#!/bin/bash
# Changes the admin password (and optionally the username) in the live services/adguard/conf/AdGuardHome.yaml,
# keeping everything else. AdGuard's web UI can't change it. Backs the config up first and closes every open login.
# Usage: ./services/change-adguard-password.sh
# Non-interactive (e.g. CI): set ADGUARD_SETUP_USER and ADGUARD_SETUP_PASSWORD.
set -eo pipefail

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
# shellcheck source=scripts/lib/colors.sh
source "$SCRIPT_DIR/../scripts/lib/colors.sh"
# shellcheck source=scripts/lib/writable-guard.sh
source "$SCRIPT_DIR/../scripts/lib/writable-guard.sh"
# shellcheck source=scripts/lib/restart-guard.sh
source "$SCRIPT_DIR/../scripts/lib/restart-guard.sh"
# shellcheck source=scripts/lib/adguard-users.sh
source "$SCRIPT_DIR/../scripts/lib/adguard-users.sh"
# shellcheck source=scripts/lib/adguard-wizard.sh
source "$SCRIPT_DIR/../scripts/lib/adguard-wizard.sh"

COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"
LIVE_DIR="$SCRIPT_DIR/adguard/conf"
LIVE_FILE="$LIVE_DIR/AdGuardHome.yaml"
# AdGuard's open logins, deleted so nobody stays logged in with the old password
SESSIONS_FILE="$SCRIPT_DIR/adguard/work/data/sessions.db"

# No options on purpose, a typo'd flag must fail, not silently run
if [ "$#" -ne 0 ]; then
    echo -e "${RED}Error: change-adguard-password.sh takes no arguments (got: $*).${NC}"
    exit 1
fi

# Nothing to change yet: the first user and password are set by generate
if [ ! -f "$LIVE_FILE" ]; then
    echo -e "${RED}Error: AdGuard isn't set up yet (no $LIVE_FILE). Run generate-adguard-config.sh instead.${NC}"
    exit 1
fi

# Fails clearly if Docker created the conf dir/file as root before generate-adguard-config.sh ran
guard_writable_dir "$LIVE_DIR"
guard_writable_file "$LIVE_FILE"

# The new file replaces the old one, so it must end up with the same owner AdGuard (user: in compose) runs as
if [ "$(id -u)" -ne 0 ] && [ "$(stat -c %u "$LIVE_FILE")" != "$(id -u)" ]; then
    echo -e "${RED}Error: $LIVE_FILE is owned by UID $(stat -c %u "$LIVE_FILE"), not you. Run this as that user, or with sudo.${NC}"
    exit 1
fi

# With several users there's no telling which one to change
user_count=$(count_admin_accounts < "$LIVE_FILE")
if [ "$user_count" -ne 1 ]; then
    echo -e "${RED}Error: $LIVE_FILE has $user_count users, this script only changes a config with exactly one. Nothing changed.${NC}"
    exit 1
fi
current_name_line=$(users_block < "$LIVE_FILE" | grep '^  - name:')

# Fails clearly here if .env is incomplete, not with a cryptic docker error later
if ! compose_json=$(docker compose -f "$COMPOSE_FILE" config --format json); then
    echo -e "${RED}Error: 'docker compose config' failed. Check .env is fully filled in.${NC}"
    exit 1
fi
IMAGE=$(echo "$compose_json" | jq -r '.services.adguard.image')

# Both env vars set (e.g. CI): use them directly, no prompts
if [ -n "$ADGUARD_SETUP_USER" ] && [ -n "$ADGUARD_SETUP_PASSWORD" ]; then
    new_user="$ADGUARD_SETUP_USER"
    new_password="$ADGUARD_SETUP_PASSWORD"
# Only one set: likely a typo'd var name, not a deliberate non-interactive run
elif [ -n "$ADGUARD_SETUP_USER" ] || [ -n "$ADGUARD_SETUP_PASSWORD" ]; then
    echo -e "${RED}Error: set both ADGUARD_SETUP_USER and ADGUARD_SETUP_PASSWORD, or neither (only one is set).${NC}"
    exit 1
# Neither set: prompts, Enter on the username keeps the current one
else
    read -r -p "AdGuard admin username [${current_name_line#  - name: }]: " new_user
    read -r -s -p "New AdGuard admin password: " new_password
    echo
    read -r -s -p "Confirm password: " new_password_confirm
    echo
    if [ "$new_password" != "$new_password_confirm" ]; then
        echo -e "${RED}Error: passwords didn't match.${NC}"
        exit 1
    fi
fi

# Empty password not allowed. Any other rule is AdGuard's own, its install API below rejects what it doesn't accept
if [ -z "$new_password" ]; then
    echo -e "${RED}Error: the password can't be empty.${NC}"
    exit 1
fi

# Runs on every exit path: removes the throwaway container and a half-written file, restarts adguard if this script stopped it
ADGUARD_WAS_RUNNING="false"
OUT_TMP=""
cleanup() {
    docker rm -f "$ADGUARD_WIZARD_CONTAINER" > /dev/null 2>&1 || true
    [ -z "$OUT_TMP" ] || rm -f "$OUT_TMP"
    # AdGuard left down means no DNS on the LAN: fail even if the password was changed
    restart_service_if_was_running "$COMPOSE_FILE" adguard "$ADGUARD_WAS_RUNNING" || exit 1
}
trap cleanup EXIT

# A real AdGuard writes the password hash. Keeping the username: any name does, only its password line is used
wizard_config=$(run_adguard_wizard "$IMAGE" "${new_user:-admin}" "$new_password")
wizard_users=$(printf '%s\n' "$wizard_config" | users_block)
password_line=$(printf '%s\n' "$wizard_users" | grep '^    password:') || true
name_line="$current_name_line"
# A new username: its line as AdGuard wrote it, quoted if needed
if [ -n "$new_user" ]; then
    name_line=$(printf '%s\n' "$wizard_users" | grep '^  - name:') || true
fi
if [ -z "$password_line" ] || [ -z "$name_line" ]; then
    echo -e "${RED}Error: couldn't find the user and password in the throwaway container's config. Its format may have changed.${NC}"
    exit 1
fi

# AdGuard rewrites its own config while running, and only reads it at startup
ADGUARD_WAS_RUNNING=$(stop_service_if_running "$COMPOSE_FILE" adguard "new password")

# Once stopped, so the backup is exactly the file replaced. No backup means nothing changes
if ! "$SCRIPT_DIR/backup-adguard-config.sh"; then
    echo -e "${RED}Error: couldn't back up $LIVE_FILE, nothing changed.${NC}"
    exit 1
fi

# Read again now it's stopped, so a UI change saved since the checks above isn't lost
user_count=$(count_admin_accounts < "$LIVE_FILE")
if [ "$user_count" -ne 1 ]; then
    echo -e "${RED}Error: $LIVE_FILE now has $user_count users, this script only changes a config with exactly one. Nothing changed.${NC}"
    exit 1
fi

# Written to a temp file first, then mv for an atomic swap: a failure here leaves the live config alone
OUT_TMP=$(mktemp "$LIVE_FILE.XXXXXX")
# Only the 2 lines of the users: block swapped, the rest copied as-is. Fails if either isn't found exactly once
if ! NAME_LINE="$name_line" PASSWORD_LINE="$password_line" awk '
/^users:/ { f = 1 }
f && !/^users:/ && /^[^ ]/ { f = 0 }
f && /^  - name:/ { print ENVIRON["NAME_LINE"]; names++; next }
f && /^    password:/ { print ENVIRON["PASSWORD_LINE"]; passwords++; next }
{ print }
END { if (names != 1 || passwords != 1) exit 1 }
' "$LIVE_FILE" > "$OUT_TMP"; then
    echo -e "${RED}Error: couldn't change the users: block of $LIVE_FILE. Its format may have changed. Nothing changed.${NC}"
    exit 1
fi
# Same mode as the file it replaces
chmod --reference="$LIVE_FILE" "$OUT_TMP"
# Under sudo the temp file is root's, hand it back to the live file's owner
[ "$(id -u)" -ne 0 ] || chown --reference="$LIVE_FILE" "$OUT_TMP"

# Closes every open login. Before the swap, so a failure here leaves the old password in place
if ! rm -f "$SESSIONS_FILE"; then
    echo -e "${RED}Error: couldn't delete $SESSIONS_FILE, nothing changed. Run this script with sudo.${NC}"
    exit 1
fi

# The new password replaces the old one in a single step. Emptied so the cleanup trap doesn't try to delete it
mv "$OUT_TMP" "$LIVE_FILE"
OUT_TMP=""

# AdGuard itself is restarted by the cleanup trap, if it was running
echo -e "${GREEN}-> Changed the AdGuard admin password in $LIVE_FILE, every open login was closed.${NC}"
# Already stopped beforehand: not restarted, the new password works from its next start
if [ "$ADGUARD_WAS_RUNNING" != "true" ]; then
    echo "   AdGuard wasn't running, the new password works once it starts."
fi
