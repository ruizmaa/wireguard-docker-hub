#!/bin/bash
# Shared private deploy log for deploy-services.sh and deploy-wireguard.sh. Not meant to be run directly.
# Usage: source this file, then call start_deploy_log <machine> <.env file> before any output.

# shellcheck source=scripts/lib/timestamped-files.sh
source "$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )/timestamped-files.sh"

# From here on, all output goes only to ~/deploy-logs/<date>.log; on exit, prints only whether it worked
start_deploy_log() {
    local home
    DEPLOY_MACHINE="$1"
    # Older logs are deleted at the end of each deploy
    if ! DEPLOY_LOGS_KEPT=$(read_kept_count "$2" DEPLOY_LOGS_KEPT); then
        echo "::error::DEPLOY_LOGS_KEPT in $2 must be a whole number above 0" >&2
        exit 1
    fi
    # Your home even under sudo, so the logs never end up in root's
    if ! home=$(real_user_home); then
        echo "::error::Couldn't find $SUDO_USER's home directory for the deploy log" >&2
        exit 1
    fi
    DEPLOY_LOG_DIR="$home/deploy-logs"
    make_private_dir "$DEPLOY_LOG_DIR"
    # Under sudo, the dir handed back to you right away, or a deploy without sudo couldn't write to it
    give_to_real_user "$DEPLOY_LOG_DIR"
    DEPLOY_LOG_NAME=$(new_timestamped_name "$DEPLOY_LOG_DIR" log)
    # fd 3 keeps the real output (terminal or Actions log) for the final message
    exec 3>&1 > "$DEPLOY_LOG_DIR/$DEPLOY_LOG_NAME" 2>&1
    give_to_real_user "$DEPLOY_LOG_DIR/$DEPLOY_LOG_NAME"
    trap 'finish_deploy_log $?' EXIT
}

# Prints the result and the log's path, keeps the last $DEPLOY_LOGS_KEPT logs, then exits with <status>
finish_deploy_log() {
    local status="$1"
    if [ "$status" -eq 0 ]; then
        echo "Deploy OK, details in ~/deploy-logs/$DEPLOY_LOG_NAME on the $DEPLOY_MACHINE" >&3
    else
        # ::error:: shows it in red on the Actions run
        echo "::error::Deploy failed, details in ~/deploy-logs/$DEPLOY_LOG_NAME on the $DEPLOY_MACHINE" >&3
    fi
    keep_newest_files "$DEPLOY_LOG_DIR" log "$DEPLOY_LOGS_KEPT"
    exit "$status"
}
