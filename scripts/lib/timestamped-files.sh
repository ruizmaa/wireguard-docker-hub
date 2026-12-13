#!/bin/bash
# Shared private, timestamped and rotated files for deploy-log.sh. Not meant to be run directly.
# Usage: source this file, then call the functions below.

# Creates <dir> if missing, readable only by you (logs can show IPs, paths...)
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

# Keeps only the newest <n> <dir>/*.<ext> files (names sort by date)
keep_newest_files() {
    local dir="$1" ext="$2" n="$3" files
    files=("$dir"/*."$ext")
    [ "${#files[@]}" -le "$n" ] || rm -- "${files[@]:0:${#files[@]}-n}"
}
