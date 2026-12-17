#!/bin/bash
# Shared throwaway AdGuard setup wizard for generate-adguard-config.sh and change-adguard-password.sh. Not meant to be run directly.
# Usage: source this file (after colors.sh, uses $YELLOW/$RED/$NC), then: config=$(run_adguard_wizard <image> <user> <password>)

# Unique per PID, so two runs at once don't collide. Also removed by the caller's cleanup, in case it's interrupted
ADGUARD_WIZARD_CONTAINER="adguard-wizard-$$"

# Prints the whole AdGuardHome.yaml a throwaway <image> writes for <user>/<password>, so AdGuard itself makes the hash
# A subshell: its trap never replaces the caller's. set -e is off inside $(...), so every step is checked by hand
run_adguard_wizard() (
    local image="$1" user="$2" password="$3" port ready payload response status config
    # Removed on every exit path, as soon as the wizard is done
    trap 'docker rm -f "$ADGUARD_WIZARD_CONTAINER" > /dev/null 2>&1' EXIT
    # An SSH drop would kill this before the container is removed
    trap '' HUP

    echo -e "${YELLOW}-> Starting a throwaway AdGuard container to run its setup wizard...${NC}" >&2
    # Wizard published on loopback only, Docker picks a free port
    if ! docker run -d --name "$ADGUARD_WIZARD_CONTAINER" -p 127.0.0.1::3000 "$image" > /dev/null; then
        echo -e "${RED}Error: couldn't start a throwaway $image container.${NC}" >&2
        exit 1
    fi
    if ! port=$(docker port "$ADGUARD_WIZARD_CONTAINER" 3000/tcp | head -n1) || [ -z "$port" ]; then
        echo -e "${RED}Error: couldn't find the throwaway container's wizard port.${NC}" >&2
        exit 1
    fi

    # Polling until the container is ready
    ready="false"
    for _ in $(seq 1 12); do
        if docker exec "$ADGUARD_WIZARD_CONTAINER" wget -qO /dev/null http://127.0.0.1:3000/ 2>/dev/null; then
            ready="true"
            break
        fi
        sleep 1
    done
    if [ "$ready" != "true" ]; then
        echo -e "${RED}Error: the throwaway container never became ready.${NC}" >&2
        exit 1
    fi

    # Sets the admin account, via AdGuard's own setup-wizard API
    if ! payload=$(PASSWORD="$password" jq -n --arg u "$user" \
        '{web: {ip: "0.0.0.0", port: 80}, dns: {ip: "0.0.0.0", port: 53}, username: $u, password: env.PASSWORD}'); then
        echo -e "${RED}Error: couldn't build the setup wizard's request.${NC}" >&2
        exit 1
    fi
    # AdGuard explains a rejection (e.g. a too short password) in the body, --fail-with-body keeps it
    status=0
    response=$(printf '%s' "$payload" | curl -sS --fail-with-body \
        -H 'Content-Type: application/json' --data @- \
        "http://$port/control/install/configure") || status=$?
    # 22: AdGuard answered with an HTTP error
    if [ "$status" -eq 22 ]; then
        echo -e "${RED}Error: AdGuard rejected the admin username/password: $response${NC}" >&2
        exit 1
    # Anything else: curl never got an answer, its own error is above
    elif [ "$status" -ne 0 ]; then
        echo -e "${RED}Error: couldn't reach the throwaway container's setup wizard.${NC}" >&2
        exit 1
    fi
    if [ "$response" != "OK" ]; then
        echo -e "${RED}Error: the throwaway container's install API didn't confirm success (got: $response).${NC}" >&2
        exit 1
    fi

    # The file the wizard just wrote
    if ! config=$(docker exec "$ADGUARD_WIZARD_CONTAINER" cat /opt/adguardhome/conf/AdGuardHome.yaml) || [ -z "$config" ]; then
        echo -e "${RED}Error: couldn't read the config back from the throwaway container.${NC}" >&2
        exit 1
    fi
    printf '%s\n' "$config"
)
