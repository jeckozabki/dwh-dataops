#!/usr/bin/env bash
# Create docker/.env with freshly generated SA passwords. Never overwrites an existing file.
source "$(dirname "$0")/lib.sh"

if [[ -f "$ENV_FILE" ]]; then
    log "docker/.env already exists; leaving it unchanged"
    exit 0
fi

command -v openssl >/dev/null || die "openssl is required to generate passwords"

# Upper + lower + digit + symbol guarantees SQL Server complexity rules are met.
gen_pw() { printf 'Dwh_%s9x' "$(openssl rand -hex 16)"; }

umask 077
sed -e "s|^MSSQL_DEV_SA_PASSWORD=.*|MSSQL_DEV_SA_PASSWORD=$(gen_pw)|" \
    -e "s|^MSSQL_UAT_SA_PASSWORD=.*|MSSQL_UAT_SA_PASSWORD=$(gen_pw)|" \
    "$REPO_ROOT/docker/.env.example" > "$ENV_FILE"
log "created docker/.env (mode 600) with generated passwords"
