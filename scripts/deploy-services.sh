#!/bin/bash
# Run on the home server after a checkout of main (by the deploy-services
# workflow's self-hosted runner). Applies any pinned version bump to the
# services (adguard/syncthing/jellyfin) compose stack after backing up
# AdGuard's config, then reconciles any other compose drift (cap_add, ports,
# env, etc.) and AdGuard's *.home.arpa rewrites with nginx's conf.d/ templates.

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
# shellcheck source=scripts/lib/deploy-log.sh
source "$SCRIPT_DIR/lib/deploy-log.sh"
start_deploy_log "home server" "$SCRIPT_DIR/../services/.env"
cd "$SCRIPT_DIR/.." || exit
status=0

# Before anything changes, so the config is backed up even if an image bump migrates it. No backup, no deploy
./services/backup-adguard-config.sh || exit 1

./services/update.sh --yes || status=1

docker compose -f services/docker-compose.yml up -d --remove-orphans || status=1

# Syncs AdGuard's *.home.arpa rewrites with nginx's conf.d/ templates
./services/update-services-in-adguard.sh || status=1

# up -d won't pick up bind-mounted config edits (e.g. homepage's YAML, nginx's templates) on its own
docker compose -f services/docker-compose.yml restart homepage || status=1
docker compose -f services/docker-compose.yml restart nginx || status=1

# Delete old image versions, only if the deploy worked (if not, they're kept to go back to them)
if [ "$status" -eq 0 ]; then
    docker image prune -af
fi

exit $status
