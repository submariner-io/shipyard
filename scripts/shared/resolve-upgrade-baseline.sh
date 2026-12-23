#!/usr/bin/env bash

set -e -o pipefail

branch=${1:-${BASE_BRANCH:-devel}}
override_version=${2:-${UPGRADE_BASELINE_VERSION:-}}

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

if [[ -n "$override_version" ]]; then
    [[ "$override_version" =~ ^v?(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] ||
        fail "Upgrade baseline must be an exact stable version, got '$override_version'"
    tag="v${override_version#v}"
    echo "Upgrade baseline for $branch: $tag (explicit override)" >&2
    echo "$tag"
    exit
fi

# Only release-X.Y branches track a minor; devel and any other branch (e.g. a feature branch) use the latest release.
release_branch=false
if [[ "$branch" =~ ^release-(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]]; then
    release_branch=true
    major=${BASH_REMATCH[1]}
    minor=${BASH_REMATCH[2]}
fi

# Retry like the subctl download does, so a transient GitHub error doesn't fail the job.
for attempt in 1 2 3; do
    tags=$(git ls-remote --tags https://github.com/submariner-io/releases.git | awk -F/ '{print $NF}') && break
    [[ "$attempt" -lt 3 ]] || fail "Could not list the tags of submariner-io/releases; set UPGRADE_BASELINE_VERSION explicitly"
    sleep $((attempt * ${LS_REMOTE_RETRY_DELAY:-3}))
done

# Compare version components numerically, so v0.22.10 sorts above v0.22.9.
versions=$(jq -Rn '[inputs | select(test("^v(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)\\.(0|[1-9][0-9]*)$")) |
    {tag: ., version: (ltrimstr("v") | split(".") | map(tonumber))}]' <<< "$tags")

if [[ "$release_branch" == false ]]; then
    tag=$(jq -r 'max_by(.version).tag // empty' <<< "$versions")
else
    tag=$(jq -r --argjson major "$major" --argjson minor "$minor" \
        'map(select(.version[0] == $major and .version[1] == $minor)) | max_by(.version).tag // empty' <<< "$versions")
    if [[ -z "$tag" && "$minor" -gt 0 ]]; then
        # Before the first stable release, exercise an upgrade from the previous minor.
        tag=$(jq -r --argjson major "$major" --argjson minor "$((minor - 1))" \
            'map(select(.version[0] == $major and .version[1] == $minor)) | max_by(.version).tag // empty' <<< "$versions")
        [[ -z "$tag" ]] || echo "No stable release for $branch; using the preceding minor" >&2
    fi
fi

[[ -n "$tag" ]] || fail "No stable upgrade baseline for '$branch'; set UPGRADE_BASELINE_VERSION explicitly"
echo "Upgrade baseline for $branch: $tag" >&2
echo "$tag"
