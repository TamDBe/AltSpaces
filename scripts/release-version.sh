#!/usr/bin/env bash
# Selects the version to release from the checked-out commit of main, and the one
# before it. Prints "version=v1.2.3" and "previous=v1.2.2" for the release workflow,
# or nothing if there is nothing to release.
#
# A merged pull request goes to the next major version if it has the "major" label or
# comes from release/major/<name>, to the next minor one with "minor" or
# release/minor/<name>, and raises the last number otherwise. If its label and branch
# disagree, the bigger step counts. Run again for a commit that has its tag already,
# it keeps that version.
#
# REQUESTED_VERSION   releases this version instead, e.g. v1.0.0
#
# Needs jq, gh, signed in, and GITHUB_REPOSITORY, unless a version is requested.
set -euo pipefail

VERSION="${REQUESTED_VERSION:-}"
COMMIT="$(git rev-parse HEAD)"
PATTERN='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
say() { echo "$*" >&2; }
fail() { say "::error::$*"; exit 1; }
versions() { { grep -E "$PATTERN" || true; } | sort -t. -k1.2,1n -k2,2n -k3,3n; } # oldest first

git merge-base --is-ancestor HEAD origin/main || fail "This commit is not on main."

if [ -z "$VERSION" ]; then
    # The pull request's label and source branch count for squash and rebase merges too.
    PULL="$(gh api --paginate "repos/${GITHUB_REPOSITORY:?}/commits/$COMMIT/pulls" |
        jq -s --arg commit "$COMMIT" --arg repo "$GITHUB_REPOSITORY" '
            add | map(select(.merged_at != null and .merge_commit_sha == $commit
                and .base.ref == "main" and .base.repo.full_name == $repo)) | first // empty')"
    if [ -z "$PULL" ]; then
        say "This update to main does not match a merged pull request."
        exit 0
    fi
    VERSION="$(git tag --points-at HEAD | versions | tail -1)"
fi

if [ -z "$VERSION" ]; then
    LATEST="$(git tag | versions | tail -1)"
    if [ -n "$LATEST" ] && ! git merge-base --is-ancestor "$LATEST^{commit}" HEAD; then
        fail "The latest release is not an ancestor of this merge."
    fi
    IFS=. read -r MAJOR MINOR PATCH <<< "${LATEST#v}"
    MAJOR="${MAJOR:-0}" MINOR="${MINOR:-0}" PATCH="${PATCH:-0}"
    BUMP="$(jq -r '
        [.labels[].name] as $labels | .head.ref as $branch
        | if ($labels | index("major")) or ($branch | test("^release/major(/|$)")) then "major"
          elif ($labels | index("minor")) or ($branch | test("^release/minor(/|$)")) then "minor"
          else "patch" end' <<< "$PULL")"
    case "$BUMP" in
        major) VERSION="v$((MAJOR + 1)).0.0" ;;
        minor) VERSION="v$MAJOR.$((MINOR + 1)).0" ;;
        *) VERSION="v$MAJOR.$MINOR.$((PATCH + 1))" ;;
    esac
fi

[[ "$VERSION" =~ $PATTERN ]] || fail "$VERSION is not a version like v1.2.3."
if TAGGED="$(git rev-parse -q --verify "refs/tags/$VERSION^{commit}")" && [ "$TAGGED" != "$COMMIT" ]; then
    fail "$VERSION already points to another commit."
fi

# The one before this version, though newer ones may be out by now.
PREVIOUS="$({ git tag; echo "$VERSION"; } | versions | uniq |
    awk -v version="$VERSION" '$0 == version { print before } { before = $0 }')"
echo "version=$VERSION"
echo "previous=$PREVIOUS"
