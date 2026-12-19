#!/usr/bin/env bash
# Create docker/.env with freshly generated SA passwords.
# Never overwrites existing values: if docker/.env exists, only keys that are missing
# (e.g. added by a later milestone) are appended, with newly generated passwords.
source "$(dirname "$0")/lib.sh"

command -v openssl >/dev/null || die "openssl is required to generate passwords"

# Upper + lower + digit + symbol guarantees SQL Server complexity rules are met.
gen_pw() { printf 'Dwh_%s9x' "$(openssl rand -hex 16)"; }

umask 077
if [[ ! -f "$ENV_FILE" ]]; then
    : > "$ENV_FILE"
    created=1
fi

added=()
while IFS= read -r line; do
    [[ "$line" =~ ^([A-Z_]+)=(.*)$ ]] || continue
    key="${BASH_REMATCH[1]}" value="${BASH_REMATCH[2]}"
    grep -q "^${key}=" "$ENV_FILE" && continue
    [[ "$value" == "<generated>" ]] && value="$(gen_pw)"
    printf '%s=%s\n' "$key" "$value" >> "$ENV_FILE"
    added+=("$key")
done < "$REPO_ROOT/docker/.env.example"

if [[ -n "${created:-}" ]]; then
    log "created docker/.env (mode 600) with generated passwords"
elif (( ${#added[@]} )); then
    log "docker/.env: added missing keys: ${added[*]} (existing values unchanged)"
else
    log "docker/.env already complete; leaving it unchanged"
fi
