#!/bin/bash
# Run on the VPS after a checkout of main (by the deploy-wireguard workflow's
# self-hosted runner). Applies any pinned version bump to the root
# (WireGuard) compose stack, then reconciles any other compose drift
# (cap_add, volumes, env, etc.).

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
# shellcheck source=scripts/lib/deploy-log.sh
source "$SCRIPT_DIR/lib/deploy-log.sh"
start_deploy_log "VPS" "$SCRIPT_DIR/../.env"
cd "$SCRIPT_DIR/.." || exit

./wireguard.sh update --yes
status=$?

docker compose up -d --remove-orphans || status=1

# Delete old image versions, only if the deploy worked (if not, they're kept to go back to them)
if [ "$status" -eq 0 ]; then
    docker image prune -af
fi

exit $status
