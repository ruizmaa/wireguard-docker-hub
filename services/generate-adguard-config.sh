#!/bin/bash
# Installs AdGuard without its web wizard: writes services/adguard/conf/AdGuardHome.yaml with the defaults of the
# compose's image, your admin user and the *.home.arpa rules (if nginx is used). Any existing config is backed up first.
# Usage: ./services/generate-adguard-config.sh [--force]
# Non-interactive (e.g. CI): set ADGUARD_SETUP_USER and ADGUARD_SETUP_PASSWORD.
set -eo pipefail

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
# shellcheck source=scripts/lib/colors.sh
source "$SCRIPT_DIR/../scripts/lib/colors.sh"
# shellcheck source=scripts/lib/writable-guard.sh
source "$SCRIPT_DIR/../scripts/lib/writable-guard.sh"
# shellcheck source=scripts/lib/force-flag.sh
source "$SCRIPT_DIR/../scripts/lib/force-flag.sh"
# shellcheck source=scripts/lib/restart-guard.sh
source "$SCRIPT_DIR/../scripts/lib/restart-guard.sh"
# shellcheck source=scripts/lib/adguard-rewrites.sh
source "$SCRIPT_DIR/../scripts/lib/adguard-rewrites.sh"
# shellcheck source=scripts/lib/adguard-wizard.sh
source "$SCRIPT_DIR/../scripts/lib/adguard-wizard.sh"

COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"

# Fails clearly here if .env is incomplete, not with a cryptic docker error later
if ! compose_json=$(docker compose -f "$COMPOSE_FILE" config --format json); then
    echo -e "${RED}Error: 'docker compose config' failed. Check .env is fully filled in.${NC}"
    exit 1
fi
IMAGE=$(echo "$compose_json" | jq -r '.services.adguard.image')

OUT_DIR="$SCRIPT_DIR/adguard/conf"
OUT_FILE="$OUT_DIR/AdGuardHome.yaml"
# Also created so docker compose up doesn't create it as root first
WORK_DIR="$SCRIPT_DIR/adguard/work"
# AdGuard's open logins, deleted so nobody stays logged in to the old config
SESSIONS_FILE="$WORK_DIR/data/sessions.db"

parse_force_flag "$@"

guard_writable_dir "$OUT_DIR"
guard_writable_dir "$WORK_DIR"
guard_writable_file "$OUT_FILE"

# Refuse to overwrite an existing config unless the caller explicitly opted in
refuse_overwrite_without_force "$OUT_FILE"

# Both env vars set (e.g. CI): use them directly, no prompts
if [ -n "$ADGUARD_SETUP_USER" ] && [ -n "$ADGUARD_SETUP_PASSWORD" ]; then
    admin_user="$ADGUARD_SETUP_USER"
    admin_password="$ADGUARD_SETUP_PASSWORD"
# Only one set: likely a typo'd var name, not a deliberate non-interactive run
elif [ -n "$ADGUARD_SETUP_USER" ] || [ -n "$ADGUARD_SETUP_PASSWORD" ]; then
    echo -e "${RED}Error: set both ADGUARD_SETUP_USER and ADGUARD_SETUP_PASSWORD, or neither (only one is set).${NC}"
    exit 1
# Neither set: fall back to interactive prompts
else
    read -r -p "AdGuard admin username: " admin_user
    read -r -s -p "AdGuard admin password: " admin_password
    echo
    read -r -s -p "Confirm password: " admin_password_confirm
    echo
    if [ "$admin_password" != "$admin_password_confirm" ]; then
        echo -e "${RED}Error: passwords didn't match.${NC}"
        exit 1
    fi
fi

# Empty username or password not allowed (AdGuard itself accepts an empty username)
# Any other rule is AdGuard's own, its install API below rejects what it doesn't accept
if [ -z "$admin_user" ] || [ -z "$admin_password" ]; then
    echo "Error: username and password can't be empty."
    exit 1
fi

# Split-horizon DNS for *.home.arpa (see SERVICES.md), only if nginx is in this deployment
load_rewrite_subnets "$compose_json"
# LAN_SUBNET is only set on nginx's environment block, so its presence means nginx is deployed
if [ -n "$LAN_SUBNET" ]; then
    # One <name>.home.arpa per conf.d/ template, pointed at this host's LAN and VPN IPs. Before the wizard, so a missing IP fails fast
    load_service_hosts "$SCRIPT_DIR/nginx/templates/conf.d"
    detect_rewrite_ips
fi

# Runs on every exit path: removes the throwaway container and a half-written file, restarts adguard if this script stopped it
ADGUARD_WAS_RUNNING="false"
OUT_TMP=""
cleanup() {
    docker rm -f "$ADGUARD_WIZARD_CONTAINER" > /dev/null 2>&1 || true
    [ -z "$OUT_TMP" ] || rm -f "$OUT_TMP"
    # AdGuard left down means no DNS on the LAN: fail even if the config was generated
    restart_service_if_was_running "$COMPOSE_FILE" adguard "$ADGUARD_WAS_RUNNING" || exit 1
}
trap cleanup EXIT

# The whole file a real AdGuard writes: this image's defaults plus your user and its password hash. Its errors are already printed
wizard_config=$(run_adguard_wizard "$IMAGE" "$admin_user" "$admin_password")

# Create the config and working (blocklists/query log/stats) directories with your user
mkdir -p "$OUT_DIR" "$WORK_DIR"

# Built next to the live file, then mv for an atomic swap: a failure before that leaves the live config alone
OUT_TMP=$(mktemp "$OUT_FILE.XXXXXX")
printf '%s\n' "$wizard_config" > "$OUT_TMP"

# Only with nginx: its *.home.arpa rules added to the wizard's file, once you confirm them
if [ -n "$LAN_SUBNET" ]; then
    # The wizard's user_rules: (empty) with nginx's rules added
    compute_user_rules "$OUT_TMP" || exit 1

    # Shows every nginx rule before writing anything
    echo "DNS rewrites for *.home.arpa (managed by nginx, split by zone):"
    printf '%s\n' "${REWRITE_REPORT[@]}"

    # Ask for confirmation unless running non-interactively (CI sets both env vars)
    if [ -z "$ADGUARD_SETUP_USER" ] || [ -z "$ADGUARD_SETUP_PASSWORD" ]; then
        read -r -p "Apply these DNS rewrites? [y/N] " confirm_rewrites
        if [ "$confirm_rewrites" != "y" ] && [ "$confirm_rewrites" != "Y" ]; then
            echo "Aborted, nothing changed."
            exit 1
        fi
    fi

    # Swaps the user_rules: block for the one computed above
    if ! printf '%s\n' "$wizard_config" | USER_RULES_BLOCK="$USER_RULES_BLOCK" awk "$USER_RULES_SUBST_AWK"'{ print }' > "$OUT_TMP"; then
        echo -e "${RED}Error: couldn't add the *.home.arpa rules to the wizard's user_rules:. Its format may have changed.${NC}"
        exit 1
    fi
fi

# Read/write for your user only, owned by you even under sudo (e.g. --force)
chmod 600 "$OUT_TMP"
chown "${SUDO_UID:-$(id -u)}:${SUDO_GID:-$(id -g)}" "$OUT_TMP"

# AdGuard is stopped and its logins closed first
# AdGuard rewrites its own config while running, and only reads it at startup
ADGUARD_WAS_RUNNING=$(stop_service_if_running "$COMPOSE_FILE" adguard "new config")
# Once stopped, so the backup is exactly the file replaced. No backup means nothing changes
if [ -f "$OUT_FILE" ] && ! "$SCRIPT_DIR/backup-adguard-config.sh"; then
    echo -e "${RED}Error: couldn't back up $OUT_FILE, nothing changed.${NC}"
    exit 1
fi
# Closes every open login. Before the swap, so a failure here leaves the old config in place
if ! rm -f "$SESSIONS_FILE"; then
    echo -e "${RED}Error: couldn't delete $SESSIONS_FILE, nothing changed. Run this script with sudo.${NC}"
    exit 1
fi

# The new config replaces the old one in a single step. Emptied so the cleanup trap doesn't try to delete it
mv "$OUT_TMP" "$OUT_FILE"
OUT_TMP=""
echo -e "${GREEN}-> Generated $OUT_FILE with $IMAGE's defaults and your admin user.${NC}"

# Restarting adguard (if this script stopped it) is handled by the cleanup trap above
echo "   Upstream DNS and blocklists (see SERVICES.md) are still set from AdGuard's own web UI after it's up."
if [ -n "$LAN_SUBNET" ]; then
    echo "   DNS for *.home.arpa was set automatically above, for both LAN and VPN clients (nginx is in use)."
fi
