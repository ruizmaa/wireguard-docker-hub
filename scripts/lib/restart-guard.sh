#!/bin/bash
# Shared "stop the real service now, restart it on exit if it was running" logic for generate-*-config.sh,
# change-adguard-password.sh and update-services-in-adguard.sh. Not meant to be run directly.
# Usage: source this file (after colors.sh, uses $YELLOW/$RED/$NC), then:
#   trap 'restart_service_if_was_running "$COMPOSE_FILE" <service> || exit 1' EXIT
#   stop_service_if_running "$COMPOSE_FILE" <service> "<reason, e.g. 'new config'>"

# "true" once stop_service_if_running has stopped the service
SERVICE_WAS_RUNNING="false"

# Stops <service> now if it's running. Never call it inside $(...), SERVICE_WAS_RUNNING would be lost
stop_service_if_running() {
    local compose_file="$1" service="$2" reason="$3" id
    # Get the container's ID, if it's currently running, to know whether to stop/restart it below
    if ! id=$(docker compose -f "$compose_file" ps -q "$service"); then
        echo -e "${RED}Error: 'docker compose ps' failed. Check .env is fully filled in.${NC}"
        exit 1
    fi
    # It's running, stop it now
    if [ -n "$id" ]; then
        echo -e "${YELLOW}-> Stopping the running $service container so the $reason takes effect...${NC}"
        # From here on, an SSH drop or a Ctrl+C can't kill the script before it restarts the service
        trap '' HUP INT
        # Set before stopping it: a stop cut halfway still needs the restart
        SERVICE_WAS_RUNNING="true"
        if ! docker compose -f "$compose_file" stop "$service"; then
            echo -e "${RED}Error: failed to stop $service. Aborting before its config is touched.${NC}"
            exit 1
        fi
    fi
}

# Restarts <service> if stop_service_if_running stopped it.
# `up -d --force-recreate`, not `start` because would keep old baked-in env vars (e.g. GLANCES_USERNAME).
# Returns 1 if the restart failed, so the caller's exit code shows the service is down
restart_service_if_was_running() {
    local compose_file="$1" service="$2"
    if [ "$SERVICE_WAS_RUNNING" = "true" ]; then
        echo -e "${YELLOW}-> Restarting $service...${NC}"
        # setsid: docker compose handles Ctrl+C itself, even if the script ignores it
        # Recreate it, if that fails, tell how to start it by hand and return 1
        if ! setsid -w docker compose -f "$compose_file" up -d --force-recreate "$service"; then
            echo -e "${RED}Error: failed to restart $service. Start it manually with 'docker compose up -d --force-recreate $service'.${NC}"
            return 1
        fi
    fi
}
