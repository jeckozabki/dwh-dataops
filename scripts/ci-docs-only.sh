#!/usr/bin/env bash
# CI: exit 0 if this pipeline changes documentation only, so that unit and integration can skip
# their tests; exit 1 to run them. Any doubt (unknown file, missing history, tag, release or hotfix
# branch, deletion) means exit 1. Plain bash and git: it runs before the toolchain is installed.
#
# What is compared, always the whole change and never just the last push:
#   feature/* branch    everything since it left develop, whose tree was tested
#   merge request       the same, against its target branch (release/* targets always run the tests)
#   develop             the merge commit against its first parent. Merges are semi-linear, so this
#                       tree is the one the merged branch's pipeline has tested
# Documentation: docs/, site/, Markdown in the root and the skills, and feature records
# (changes/*.toml, validated by the lint job). Everything else is code, new directories included.
set -euo pipefail
run_tests() { echo "tests needed: $*"; exit 1; }

[[ -z "${CI_COMMIT_TAG:-}" ]] || run_tests "tag $CI_COMMIT_TAG"
if [[ "${CI_PIPELINE_SOURCE:-}" == "merge_request_event" ]]; then
    [[ "${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-}" == "develop" ]] || run_tests "merge request into ${CI_MERGE_REQUEST_TARGET_BRANCH_NAME:-?}"
fi
if [[ "${CI_COMMIT_BRANCH:-}" == "develop" ]]; then
    base="$(git rev-parse --verify --quiet 'HEAD^1')" && git rev-parse --verify --quiet 'HEAD^2' >/dev/null \
        || run_tests "not a merge commit"
    [[ "${CI_COMMIT_BEFORE_SHA:-}" == "$base" ]] || run_tests "more than one merge in this push"
    [[ "$(git rev-parse 'HEAD^{tree}')" == "$(git rev-parse 'HEAD^2^{tree}')" ]] \
        || run_tests "the merged branch was not up to date with develop"
elif [[ "${CI_COMMIT_BRANCH:-}" == feature/* || "${CI_PIPELINE_SOURCE:-}" == "merge_request_event" ]]; then
    git fetch --quiet origin '+refs/heads/develop:refs/remotes/origin/develop' || run_tests "cannot fetch develop"
    base="$(git merge-base origin/develop HEAD)" || run_tests "no common history with develop"
else
    run_tests "branch ${CI_COMMIT_BRANCH:-?}"
fi

files="$(git diff --no-renames --name-only "$base" HEAD)" || run_tests "cannot compare with $base"
[[ -n "$files" ]] || run_tests "no changed files"
deleted="$(git diff --no-renames --name-only --diff-filter=D "$base" HEAD)"
[[ -z "$deleted" ]] || run_tests "deleted: ${deleted%%$'\n'*}"
while IFS= read -r file; do
    # In [[ == ]] a * also matches /, so the root and changes/ patterns are regular expressions.
    [[ "$file" == docs/* || "$file" == site/* || "$file" == .claude/skills/*.md \
        || "$file" =~ ^[^/]+\.md$ || "$file" =~ ^changes/[^/]+\.toml$ ]] || run_tests "$file"
done <<<"$files"
echo "documentation only, compared with ${base:0:8}: tests skipped"
printf '%s\n' "$files" | sed 's/^/  /'
