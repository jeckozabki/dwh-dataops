#!/usr/bin/env bash
# Local GitLab runner for the manual UAT jobs (M9). See docs/deployment-runbook.md §8.
#
#   scripts/runner.sh up                 start the runner container (compose profile "runner")
#   scripts/runner.sh register           create a project runner on GitLab (locked, protected refs
#                                        only, tag uat-local) and register this container with it
#   scripts/runner.sh register-ci        a second registration in the same container for the CI
#                                        jobs (untagged, any ref): no UAT network, no archive
#                                        volume, only the pinned SQL Server image as a service
#   scripts/runner.sh ci-limit [N]       parallel CI jobs (default 3; each integration job runs
#                                        its own SQL Server, about 2 GB); concurrent = N + 1 UAT
#   scripts/runner.sh shared-runners on|off   gitlab.com instance runners for this project; off
#                                        runs every job locally (no CI minutes used)
#   scripts/runner.sh status             container, local registration and GitLab-side status
#   scripts/runner.sh ci-variables       copy the UAT and RC login passwords from docker/.env into
#                                        protected, masked, hidden CI/CD variables
#   scripts/runner.sh protect-develop    protect the develop branch (Maintainers push/merge)
#   scripts/runner.sh gitlab-settings    the project settings of the release process (ADR 0007),
#                                        idempotent: default branch develop, semi-linear merges,
#                                        pipelines must succeed, protected feature/* hotfix/*
#                                        (Developers, force push) release/* and tags v*
#                                        (Maintainers), main frozen, outdated-deployment
#                                        protection off (compose.py checks commits)
#   scripts/runner.sh migrate-archive    copy a local UAT archive (.data/deployments/uat) into the
#                                        runner's archive volume (existing entries are kept)
#   scripts/runner.sh archive [ENV [REF]]  list the archive volume (all environments, or one:
#                                        uat1|uat2|rc), or export one deployment to
#                                        .data/uat-archive-export/<dir>/<REF> for reading
#   scripts/runner.sh down               stop the runner (registration is kept)
#   scripts/runner.sh unregister --confirm   remove the runner from GitLab and from this container
#   scripts/runner.sh unregister-ci --confirm   the same for the CI registration
#
# Tokens and passwords are never printed or written to the repository. The runner token lives in
# the dwh-runner-config volume only. Needs: docker, glab (logged in to gitlab.com).
source "$(dirname "$0")/lib.sh"

CTR=dwh-gitlab-runner
ARCHIVE_VOLUME=dwh-uat-deployments
RUNNER_TAG=uat-local
RUNNER_DESC="dwh-dataops local UAT runner (docker executor)"
GITLAB_URL=https://gitlab.com
CI_RUNNER_DESC="dwh-dataops local CI runner (docker executor)"
CI_RUNNER_TAG=ci-local
CI_LIMIT_DEFAULT=3

ci_image() {   # single source of truth: the pinned job image in .gitlab-ci.yml
    local img
    img="$(sed -nE 's/^  CI_IMAGE: (.+)$/\1/p' "$REPO_ROOT/.gitlab-ci.yml")"
    [[ -n "$img" ]] || die "CI_IMAGE not found in .gitlab-ci.yml"
    printf '%s\n' "$img"
}
runner_image() { sed -nE 's/^    image: (gitlab\/gitlab-runner:.+)$/\1/p' "$COMPOSE_FILE"; }
project_id() { glab api projects/:id | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'; }
running() { [[ "$(docker inspect -f '{{.State.Running}}' "$CTR" 2>/dev/null)" == "true" ]]; }
# Never use `gitlab-runner list`: it prints the runner token. Read the config without token lines.
registered() {   # [DESCRIPTION]: this container has a registration with that name
    running && docker exec "$CTR" grep -qF "name = \"${1:-$RUNNER_DESC}\"" /etc/gitlab-runner/config.toml 2>/dev/null
}
show_config() {
    docker exec "$CTR" sh -c "grep -E '^\s*(name|id|executor|image|network_mode|volumes|allowed_[a-z_]+|privileged|pull_policy|limit|concurrent) =' /etc/gitlab-runner/config.toml" \
        | grep -viE 'token' | sed 's/^ */  /'
}
runner_id() {   # [DESCRIPTION]: id of this project's runner with that description, if any
    glab api "projects/:id/runners?type=project_type" | python3 -c '
import json, sys
ids = [r["id"] for r in json.load(sys.stdin) if r.get("description") == sys.argv[1]]
print(ids[0] if ids else "")' "${1:-$RUNNER_DESC}"
}
set_ci_limit() {   # N: the CI registration runs N jobs at once; concurrent = N + the UAT job
    [[ "$1" =~ ^[1-9]$ ]] || die "ci-limit: a number from 1 to 9"
    # Edited inside the container: the config holds the runner token and never leaves the volume.
    # Only the CI registration's block changes (limit, request_concurrency), then the global cap.
    docker exec -e N="$1" -e CI="$CI_RUNNER_DESC" "$CTR" sh -c '
        f=/etc/gitlab-runner/config.toml
        awk -v n="$N" -v ci="$CI" "
            /^\\[\\[runners\\]\\]/ { inci = 0 }
            \$0 == \"  name = \\\"\" ci \"\\\"\" { inci = 1 }
            inci && /^  request_concurrency = / { next }
            inci && /^  limit = / { \$0 = \"  limit = \" n \"\\n  request_concurrency = \" n }
            /^concurrent = / { \$0 = \"concurrent = \" (n + 1) }
            { print }" "$f" > "$f.new" && mv "$f.new" "$f"' || die "could not update the runner config"
    log "CI runner: up to $1 jobs at once; concurrent = $(( $1 + 1 )) (one UAT job besides)"
}
gitlab_status() {   # ID: the runner as GitLab sees it
    glab api "runners/$1" | python3 -c '
import json, sys
r = json.load(sys.stdin)
keys = ("id", "status", "locked", "access_level", "run_untagged", "tag_list")
print("  gitlab:", r.get("description"), "|", " ".join(f"{k}={r.get(k)}" for k in keys))'
}

cmd="${1:-}"; shift || true
case "$cmd" in
up)
    docker network inspect dwh-uat >/dev/null 2>&1 || die "network dwh-uat missing: run make up first"
    compose --profile runner up -d gitlab-runner
    log "runner container $CTR started$(registered && echo ' (registered)' || echo '; next: scripts/runner.sh register')"
    ;;

register)
    running || die "runner container not running: scripts/runner.sh up"
    if registered; then log "already registered:"; show_config; exit 0; fi
    [[ -z "$(runner_id)" ]] || die "GitLab already has a runner '$RUNNER_DESC' for this project; run 'scripts/runner.sh unregister --confirm' first"
    image="$(ci_image)"
    log "creating a project runner on GitLab: locked, protected refs only, tag $RUNNER_TAG"
    resp="$(glab api --method POST user/runners \
        -f runner_type=project_type -f project_id="$(project_id)" \
        -f description="$RUNNER_DESC" -f tag_list="$RUNNER_TAG" -f run_untagged=false \
        -f locked=true -f access_level=ref_protected -f maximum_timeout=3600)"
    CI_SERVER_TOKEN="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' <<<"$resp")"
    unset resp
    export CI_SERVER_TOKEN CI_SERVER_URL="$GITLAB_URL"
    # --docker-allowed-services: an allowlist entry that matches nothing, so jobs cannot start
    # service containers on this host (an empty list would allow any).
    docker exec -e CI_SERVER_TOKEN -e CI_SERVER_URL "$CTR" gitlab-runner register --non-interactive \
        --name "$RUNNER_DESC" --executor docker \
        --docker-image "$image" \
        --docker-allowed-images 'mcr.microsoft.com/dotnet/sdk:*' \
        --docker-allowed-services 'no-services.invalid/none' \
        --docker-allowed-pull-policies if-not-present \
        --docker-pull-policy if-not-present \
        --docker-network-mode dwh-uat \
        --docker-volumes "$ARCHIVE_VOLUME:/deployments" \
        --docker-privileged=false \
        --limit 1 >/dev/null 2>&1
    unset CI_SERVER_TOKEN
    docker exec "$CTR" gitlab-runner verify 2>&1 | grep -oE "Verifying runner\.\.\. is (alive|valid)|ERROR.*" | head -1 || true
    log "registered; jobs run in $image on network dwh-uat with $ARCHIVE_VOLUME at /deployments"
    ;;

register-ci)
    running || die "runner container not running: scripts/runner.sh up"
    if registered "$CI_RUNNER_DESC"; then log "CI runner already registered"; exit 0; fi
    [[ -z "$(runner_id "$CI_RUNNER_DESC")" ]] || die "GitLab already has a runner '$CI_RUNNER_DESC'; run 'scripts/runner.sh unregister-ci --confirm' first"
    image="$(ci_image)"
    mssql="$(sed -nE 's/^  MSSQL_IMAGE: ([^:@]+).*$/\1/p' "$REPO_ROOT/.gitlab-ci.yml")"
    [[ -n "$mssql" ]] || die "MSSQL_IMAGE not found in .gitlab-ci.yml"
    log "creating a project runner on GitLab: locked, any ref, untagged jobs (tag $CI_RUNNER_TAG)"
    resp="$(glab api --method POST user/runners \
        -f runner_type=project_type -f project_id="$(project_id)" \
        -f description="$CI_RUNNER_DESC" -f tag_list="$CI_RUNNER_TAG" -f run_untagged=true \
        -f locked=true -f access_level=not_protected -f maximum_timeout=3600)"
    CI_SERVER_TOKEN="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' <<<"$resp")"
    unset resp
    export CI_SERVER_TOKEN CI_SERVER_URL="$GITLAB_URL"
    # Not on network dwh-uat and no archive volume: jobs of any branch run here, so they must not
    # reach UAT or RC. Services: only the SQL Server image of the integration job.
    docker exec -e CI_SERVER_TOKEN -e CI_SERVER_URL "$CTR" gitlab-runner register --non-interactive \
        --name "$CI_RUNNER_DESC" --executor docker \
        --docker-image "$image" \
        --docker-allowed-images 'mcr.microsoft.com/dotnet/sdk:*' \
        --docker-allowed-images 'registry.gitlab.com/security-products/*' \
        --docker-allowed-services "$mssql:*" \
        --docker-allowed-pull-policies if-not-present \
        --docker-pull-policy if-not-present \
        --docker-privileged=false \
        --limit "$CI_LIMIT_DEFAULT" --request-concurrency "$CI_LIMIT_DEFAULT" >/dev/null 2>&1
    unset CI_SERVER_TOKEN
    set_ci_limit "$CI_LIMIT_DEFAULT"
    docker exec "$CTR" gitlab-runner verify 2>&1 | grep -oE "Verifying runner\.\.\. is (alive|valid)|ERROR.*" | sort -u || true
    log "registered; untagged jobs run in $image, services limited to $mssql"
    ;;

ci-limit)
    registered "$CI_RUNNER_DESC" || die "no local CI runner: scripts/runner.sh register-ci first"
    set_ci_limit "${1:-$CI_LIMIT_DEFAULT}"
    ;;

shared-runners)
    case "${1:-}" in on) v=true ;; off) v=false ;; *) die "usage: scripts/runner.sh shared-runners on|off" ;; esac
    if [[ "$v" == false ]]; then
        [[ -n "$(runner_id "$CI_RUNNER_DESC")" ]] || die "no local CI runner: scripts/runner.sh register-ci first"
    fi
    glab api --method PUT projects/:id -f shared_runners_enabled="$v" >/dev/null
    log "instance (gitlab.com) runners for this project: $1"
    ;;

status)
    if running; then log "container $CTR running"; else log "container $CTR not running"; fi
    running && show_config
    for desc in "$RUNNER_DESC" "$CI_RUNNER_DESC"; do
        id="$(runner_id "$desc")"
        if [[ -n "$id" ]]; then gitlab_status "$id"; else log "no runner '$desc' registered on GitLab"; fi
    done
    glab api projects/:id | python3 -c 'import json,sys; print("  instance runners:", "on" if json.load(sys.stdin)["shared_runners_enabled"] else "off")'
    ;;

ci-variables)
    for pair in UAT_DEPLOYER_PASSWORD:MSSQL_UAT_DEPLOYER_PASSWORD UAT_ETL_PASSWORD:MSSQL_UAT_ETL_PASSWORD \
                RC_DEPLOYER_PASSWORD:MSSQL_RC_DEPLOYER_PASSWORD RC_ETL_PASSWORD:MSSQL_RC_ETL_PASSWORD; do
        var="${pair%%:*}"; key="${pair#*:}"
        value="$(env_value "$key")"
        [[ -n "$value" ]] || die "$key missing in docker/.env (run scripts/init-env.sh)"
        if glab variable get "$var" >/dev/null 2>&1; then
            # A hidden variable cannot be read back; updating its value keeps its flags.
            printf %s "$value" | glab variable update "$var" --masked --protected >/dev/null
            log "updated CI/CD variable $var (protected, masked)"
        else
            printf %s "$value" | glab variable set "$var" --masked --hidden --protected \
                --description "Password of the SQL login for $var (scripts/sql-logins.sh); protected refs only" >/dev/null
            log "created CI/CD variable $var (protected, masked, hidden)"
        fi
    done
    ;;

protect-develop)
    if glab api projects/:id/protected_branches/develop >/dev/null 2>&1; then
        log "develop is already protected"
    else
        glab api --method POST projects/:id/protected_branches -f name=develop \
            -f push_access_level=40 -f merge_access_level=40 -f allow_force_push=false >/dev/null
        log "develop protected: push and merge by Maintainers, no force push"
    fi
    ;;

gitlab-settings)
    glab api --method PUT projects/:id -f default_branch=develop -f merge_method=rebase_merge \
        -f only_allow_merge_if_pipeline_succeeds=true -f allow_merge_on_skipped_pipeline=false \
        -f ci_forward_deployment_enabled=false >/dev/null
    log "default branch develop; semi-linear merges; pipelines must succeed"
    # Off: GitLab would refuse any job of a pipeline older than the last one that deployed to the
    # environment, across all branches, so a feature deployment blocks develop's refresh-uatN and
    # rollback-uatN. compose.py refuses an outdated feature commit instead.
    log "prevent outdated deployment jobs: off (compose.py checks the feature's commit)"
    protect() {  # name push merge force
        if glab api "projects/:id/protected_branches/${1//\//%2F}" >/dev/null 2>&1; then
            log "$1 already protected"
        else
            glab api --method POST projects/:id/protected_branches -f "name=$1" -f "push_access_level=$2" \
                -f "merge_access_level=$3" -f "allow_force_push=$4" >/dev/null
            log "$1 protected (push $2, merge $3, force push $4)"
        fi
    }
    protect develop 40 40 false
    protect 'feature/*' 30 30 true      # rebased before merge: force push allowed
    protect 'hotfix/*' 30 30 true
    protect 'release/*' 40 40 false
    if glab api "projects/:id/protected_tags/v%2A" >/dev/null 2>&1; then
        log "tags v* already protected"
    else
        glab api --method POST projects/:id/protected_tags -f 'name=v*' -f create_access_level=40 >/dev/null
        log "tags v* protected (Maintainers)"
    fi
    # Freeze main in place (never unprotected on the way): push and merge by no one.
    glab api projects/:id/protected_branches/main | python3 -c '
import json, sys
b = json.load(sys.stdin)
print(json.dumps({k: [{"id": a["id"], "_destroy": True} for a in b[src]] + [{"access_level": 0}]
                  for k, src in (("allowed_to_push", "push_access_levels"), ("allowed_to_merge", "merge_access_levels"))}))' \
        | glab api --method PATCH projects/:id/protected_branches/main -H "Content-Type: application/json" --input - >/dev/null
    log "main frozen (push and merge: no one)"
    ;;

migrate-archive)
    src="$REPO_ROOT/.data/deployments/uat"
    [[ -d "$src" ]] || die "no local UAT archive in ${src#"$REPO_ROOT"/}"
    docker volume inspect "$ARCHIVE_VOLUME" >/dev/null 2>&1 || die "volume $ARCHIVE_VOLUME missing: scripts/runner.sh up"
    docker run --rm --entrypoint sh -v "$ARCHIVE_VOLUME:/deployments" -v "$src:/src:ro" "$(runner_image)" \
        -c 'mkdir -p /deployments/uat
            for d in /src/*/; do n="$(basename "$d")"
                if [ -e "/deployments/uat/$n" ]; then echo "  kept   $n"; else cp -a "$d" "/deployments/uat/$n" && echo "  copied $n"; fi
            done'
    log "local UAT archive copied into $ARCHIVE_VOLUME (existing entries untouched)"
    ;;

archive)
    # One directory per environment, named as in deploy.DeploymentHistory (uat1 -> uat).
    envdir=""; [[ -z "${1:-}" ]] || envdir="$(env_history_name "$1")"
    ref="${2:-}"
    if [[ -z "$ref" ]]; then
        docker run --rm --entrypoint sh -v "$ARCHIVE_VOLUME:/deployments:ro" "$(runner_image)" \
            -c 'for d in /deployments/${1:-*}/; do [ -d "$d" ] || continue; echo "$(basename "$d"):"; ls -1 "$d" | sed "s/^/  /"; done' \
            sh "$envdir"
    else
        [[ "$ref" =~ ^[A-Za-z0-9._-]+$ ]] || die "invalid ref: $ref"
        out="$REPO_ROOT/.data/uat-archive-export/$envdir"; mkdir -p "$out"
        docker run --rm --entrypoint sh -v "$ARCHIVE_VOLUME:/deployments:ro" -v "$out:/out" "$(runner_image)" \
            -c "test -d /deployments/$envdir/$ref && cp -a /deployments/$envdir/$ref /out/ && chown -R $(id -u):$(id -g) /out/$ref"
        log "exported to ${out#"$REPO_ROOT"/}/$ref"
    fi
    ;;

down)
    compose --profile runner stop gitlab-runner
    ;;

unregister|unregister-ci)
    [[ "${1:-}" == "--confirm" ]] || die "this deletes the runner on GitLab; re-run with --confirm"
    desc="$RUNNER_DESC"; [[ "$cmd" == unregister ]] || desc="$CI_RUNNER_DESC"
    id="$(runner_id "$desc")"
    if [[ -n "$id" ]]; then glab api --method DELETE "runners/$id" >/dev/null; log "runner $id deleted on GitLab"; fi
    if running; then
        # Drops every configured runner that GitLab no longer knows (the one just deleted).
        docker exec "$CTR" gitlab-runner verify --delete >/dev/null 2>&1 || true
        registered "$desc" && die "local registration still present in the runner's config.toml"
    fi
    log "local registration removed"
    ;;

*)
    sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
