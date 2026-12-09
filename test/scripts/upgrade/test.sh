#!/usr/bin/env bash

# Offline regression tests: no release downloads or cluster deployments.
set -e -o pipefail

repo=$(cd "$(dirname "$0")/../../.." && pwd)
scripts="$repo/scripts/shared"
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin"
export FIXTURE="$fixture"
export VERSION_CHECK_TIMEOUT=0
export LS_REMOTE_RETRY_DELAY=0
export SUBCTL_IMAGE_VERSION=
export PATH="$fixture/bin:$PATH"

cat > "$fixture/bin/git" <<'EOF'
#!/usr/bin/env bash
set -e
[ "$1" = "ls-remote" ] || exit 0
[ "$2" = "--tags" ] || exit 0
[[ ! -f "$FIXTURE/git-error" ]] || exit 22
[[ ! -f "$FIXTURE/git-error-once" ]] || { rm "$FIXTURE/git-error-once"; exit 22; }
cat "$FIXTURE/tags"
EOF
chmod +x "$fixture/bin/"*

expect_baseline() {
    local expected=$1 branch=$2 actual
    actual=$("$scripts/resolve-upgrade-baseline.sh" "$branch" "${3:-}")
    [[ "$actual" == "$expected" ]] || { echo "Expected $expected for $branch, got $actual" >&2; exit 1; }
}

expect_failure() {
    if "$@" > "$fixture/error.log" 2>&1; then
        echo "Expected failure: $*" >&2
        exit 1
    fi
}

cat > "$fixture/tags" <<'EOF'
foo refs/tags/v0.24.2
foo refs/tags/v0.22.9
foo refs/tags/v0.22.10
foo refs/tags/v0.22.13-rc1
foo refs/tags/subctl-release-0.22
EOF
expect_baseline v0.22.10 release-0.22
expect_baseline v0.24.2 devel
expect_baseline v0.24.2 release-0.25
expect_baseline v0.22.2 release-0.22 0.22.2
expect_baseline v0.22.2 custom-branch v0.22.2
expect_failure "$scripts/resolve-upgrade-baseline.sh" feature-unrecognized
expect_failure "$scripts/resolve-upgrade-baseline.sh" release-0.30
expect_failure "$scripts/resolve-upgrade-baseline.sh" release-0.22 latest
expect_failure "$scripts/resolve-upgrade-baseline.sh" release-0.22 v0.22.2-rc1

# A similar minor prefix must not match; do not fall back to a newer stream.
echo 'foo refs/tags/v0.220.1' > "$fixture/tags"
expect_failure "$scripts/resolve-upgrade-baseline.sh" release-0.22

echo 'foo refs/tags/v0.22.2' > "$fixture/tags"
touch "$fixture/git-error"
expect_failure "$scripts/resolve-upgrade-baseline.sh" release-0.22
# An exact override must work without network access.
expect_baseline v0.22.2 release-0.22 v0.22.2
rm "$fixture/git-error"
# A transient failure is retried.
touch "$fixture/git-error-once"
expect_baseline v0.22.2 release-0.22
echo '' > "$fixture/tags"
expect_failure "$scripts/resolve-upgrade-baseline.sh" devel

# Exercise the actual baseline recipe: a target-phase image setting must not leak.
echo 'foo refs/tags/v0.22.2' > "$fixture/tags"
cat > "$fixture/bin/recursive-make" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FIXTURE/baseline-make-args"
EOF
chmod +x "$fixture/bin/recursive-make"
make --no-print-directory --file "$repo/Makefile.inc" SHIPYARD_DIR="$repo" SCRIPTS_DIR="$scripts" \
    BASE_BRANCH=release-0.22 SUBCTL_IMAGE_VERSION=release-0.22 MAKE="$fixture/bin/recursive-make" deploy-latest
grep -qx 'SUBCTL_VERSION=v0.22.2' "$fixture/baseline-make-args"
grep -qx 'RELEASED_SUBCTL=true' "$fixture/baseline-make-args"
grep -qx 'SUBCTL_IMAGE_VERSION=' "$fixture/baseline-make-args"

echo 'Upgrade baseline regression tests passed'
