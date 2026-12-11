#!/bin/bash
# Generates services/glances/glances.env, loaded by the glances service: the password hash
# Glances checks Basic Auth against, plus the 0.0.0.0 bind that only makes sense with it.
# Reads GLANCES_PASSWORD (and validates GLANCES_USERNAME) from .env, same as Homepage's widget.
# Set them in .env before running this.
# Usage: ./services/generate-glances-config.sh [--force]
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
# shellcheck source=scripts/lib/env.sh
source "$SCRIPT_DIR/../scripts/lib/env.sh"

ENV_FILE="$SCRIPT_DIR/.env"
COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"

# Fails clearly here if .env is incomplete, not with a cryptic docker error later
if ! compose_json=$(docker compose -f "$COMPOSE_FILE" config --format json); then
    echo -e "${RED}Error: 'docker compose config' failed. Check .env is fully filled in.${NC}"
    exit 1
fi

IMAGE=$(echo "$compose_json" | jq -r '.services.glances.image')
USERNAME=$(read_env GLANCES_USERNAME glances)
PASSWORD=$(read_env GLANCES_PASSWORD)

# The password has no default (unlike username), so it must be set
if [ -z "$PASSWORD" ]; then
    echo -e "${RED}Error: GLANCES_PASSWORD is empty in .env. Set it, then re-run this script.${NC}"
    exit 1
fi

# Homepage substitutes this into a quoted YAML string in widgets.yaml, either would break it
if [[ "$PASSWORD" == *'"'* || "$PASSWORD" == *"\\"* ]]; then
    echo -e "${RED}Error: GLANCES_PASSWORD can't contain a double quote or backslash (breaks services/homepage/widgets.yaml).${NC}"
    exit 1
fi

# Rejects invalid characters that would break Homepage's quoted YAML or the compose env var
if [[ ! "$USERNAME" =~ ^[A-Za-z0-9_.-]+$ ]]; then
    echo -e "${RED}Error: GLANCES_USERNAME ('$USERNAME') must contain only letters, digits, '.', '_' or '-'.${NC}"
    exit 1
fi

OUT_DIR="$SCRIPT_DIR/glances"
OUT_FILE="$OUT_DIR/glances.env"  # loaded by the glances service's env_file

parse_force_flag "$@"

guard_writable_dir "$OUT_DIR"
guard_writable_file "$OUT_FILE"

# Refuse to overwrite an existing password unless the caller explicitly opted in
refuse_overwrite_without_force "$OUT_FILE"

GLANCES_WAS_RUNNING="false"
trap 'restart_service_if_was_running "$COMPOSE_FILE" glances "$GLANCES_WAS_RUNNING"' EXIT
# Not only on --force: Glances may already run without this file (e.g. started before this script)
GLANCES_WAS_RUNNING=$(stop_service_if_running "$COMPOSE_FILE" glances "new password")

echo -e "${YELLOW}-> Hashing the password with Glances' own binary (not a reimplementation)...${NC}"
# Uses Glances' own hashing code, password via stdin so it never shows up in `ps`
hashed_password=$(printf '%s\n' "$PASSWORD" | docker run --rm -i "$IMAGE" python3 -c "
import sys
from glances.security import hash_password
print(hash_password(sys.stdin.readline().rstrip('\n')))
")

# Don't write an empty/corrupt hash if docker run "succeeded" but printed something else
if [[ ! "$hashed_password" =~ ^pbkdf2_sha256\$[0-9]+\$[0-9a-f]+\$[0-9a-f]+$ ]]; then
    echo -e "${RED}Error: couldn't compute the password hash.${NC}"
    exit 1
fi

# Write it to disk, single-quoted so compose doesn't expand the hash's '$' separators
mkdir -p "$OUT_DIR"
OUT_TMP="$OUT_FILE.tmp"
# Created as 600 from the start (a stale tmp would keep its old mode), never readable by others
rm -f "$OUT_TMP"
(umask 077 && printf "GLANCES_OUTPUTS__PASSWORD='%s'\nGLANCES_OUTPUTS__BIND_ADDRESS=0.0.0.0\n" "$hashed_password" > "$OUT_TMP")
mv "$OUT_TMP" "$OUT_FILE"

echo -e "${GREEN}-> Generated $OUT_FILE.${NC}"
echo "   Username is '$USERNAME'. Restarting (handled above if it was running) picks up the new password."

# Homepage's widget reads these same .env values, baked in at container creation, so it needs recreating too.
echo -e "${YELLOW}-> Recreating homepage so its widget picks up the current .env values...${NC}"
docker compose -f "$COMPOSE_FILE" up -d --force-recreate homepage || echo -e "${RED}Error: failed to recreate homepage. Run 'docker compose up -d --force-recreate homepage' manually.${NC}"
