#!/bin/bash
# Shared private, timestamped and rotated files for deploy-log.sh and backup-adguard-config.sh. Not meant to be run directly.
# Usage: source this file, then call the functions below.

# shellcheck source=scripts/lib/env.sh
source "$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )/env.sh"

# How many files to keep when .env doesn't say
DEFAULT_FILES_KEPT=50

# Prints <key> from the .env file <env file>, or DEFAULT_FILES_KEPT if unset. Fails unless it's a whole number above 0
read_kept_count() {
    local ENV_FILE="$1" n=""
    [ -f "$ENV_FILE" ] && n=$(read_env "$2")
    n="${n:-$DEFAULT_FILES_KEPT}"
    [[ "$n" =~ ^[1-9][0-9]*$ ]] && printf '%s\n' "$n"
}

# Prints your home even under sudo (the home of whoever ran sudo, not root's). Fails if it can't find it
real_user_home() {
    local home="$HOME"
    if [ "$(id -u)" -eq 0 ] && [ -n "$SUDO_USER" ]; then
        home=$(getent passwd "$SUDO_USER" | cut -d: -f6)
    fi
    [ -n "$home" ] && printf '%s\n' "$home"
}

# Under sudo, hands <path>... (recursively) back to who ran sudo, so they can read it without sudo
give_to_real_user() {
    if [ "$(id -u)" -eq 0 ] && [ -n "$SUDO_USER" ]; then
        chown -R "$SUDO_USER:" "$@"
    fi
}

# Creates <dir> if missing, readable only by you (logs and backups can show IPs, paths...)
make_private_dir() {
    mkdir -p "$1"
    chmod 700 "$1"
}

# Prints a <date>.<ext> name not taken yet in <dir>, so names sort by date
new_timestamped_name() {
    local dir="$1" ext="$2" name
    name="$(date +%F_%H-%M-%S).$ext"
    # Two runs in the same second: wait for the next one, never overwrite
    while [ -e "$dir/$name" ]; do
        sleep 1
        name="$(date +%F_%H-%M-%S).$ext"
    done
    printf '%s\n' "$name"
}

# Keeps only the newest <n> <dir>/<date>.<ext> files (names sort by date), any other name is left alone
keep_newest_files() {
    local dir="$1" ext="$2" n="$3" files
    files=("$dir"/????-??-??_??-??-??."$ext")
    [ "${#files[@]}" -le "$n" ] || rm -- "${files[@]:0:${#files[@]}-n}"
}
