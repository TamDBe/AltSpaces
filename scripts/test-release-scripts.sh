#!/usr/bin/env bash
# Tests the scripts that select a release's version, write its notes and update the
# Homebrew cask, in throwaway repositories and with a stand-in for gh.
#
# Usage: scripts/test-release-scripts.sh   (needs git and jq)
set -euo pipefail
SCRIPTS="$(cd "$(dirname "$0")" && pwd)"
TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT
export GITHUB_REPOSITORY=owner/app PULLS="$TEMP/pulls.json"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
unset REQUESTED_VERSION

mkdir "$TEMP/bin"
printf '#!/bin/sh\ncat "$PULLS"\n' > "$TEMP/bin/gh"
chmod +x "$TEMP/bin/gh"
export PATH="$TEMP/bin:$PATH"

COUNT=0 FAILED=0
check() { # name, expected, actual
    COUNT=$((COUNT + 1))
    if [ "$2" = "$3" ]; then echo "ok   $1"; return; fi
    FAILED=$((FAILED + 1))
    printf 'FAIL %s\n  expected: %q\n  got:      %q\n' "$1" "$2" "$3"
}
commit() { git commit -q --allow-empty -m "$1"; git update-ref refs/remotes/origin/main HEAD; }
# A new repository with these tags, a commit each, and one untagged commit on top.
repo() {
    cd "$TEMP"
    rm -rf "$TEMP/repo"
    git init -q "$TEMP/repo"
    cd "$TEMP/repo"
    mkdir -p scripts docs/releases
    cp "$SCRIPTS"/release-*.sh scripts/
    commit start
    for tag in "$@"; do commit "$tag"; git tag "$tag"; done
    commit merge
}
# The checked-out commit's pull request: branch, labels (JSON), title, description.
pull() {
    jq -n --arg commit "$(git rev-parse HEAD)" --arg branch "$1" --argjson labels "${2:-[]}" \
        --arg title "${3:-A change}" --arg body "${4:-}" '
        [{merged_at: "2026-01-01T00:00:00Z", merge_commit_sha: $commit, title: $title, body: $body,
          head: {ref: $branch}, base: {ref: "main", repo: {full_name: "owner/app"}},
          labels: ($labels | map({name: .}))}]' > "$PULLS"
}

# --- Version --------------------------------------------------------------------
# "version previous", "none" or "error"
selected() {
    local out
    out="$(scripts/release-version.sh 2>/dev/null)" || { echo error; return; }
    if [ -z "$out" ]; then echo none; else echo "$out" | sed 's/^[a-z]*=//' | paste -sd ' ' -; fi
}
bump() { pull "$1" "$2"; selected; } # branch, labels

repo v0.1.6
check "patch by default" "v0.1.7 v0.1.6" "$(bump fix '[]')"
check "other labels don't count" "v0.1.7 v0.1.6" "$(bump fix '["bug"]')"
check "minor label" "v0.2.0 v0.1.6" "$(bump fix '["minor"]')"
check "major label" "v1.0.0 v0.1.6" "$(bump fix '["bug","major"]')"
check "minor branch" "v0.2.0 v0.1.6" "$(bump release/minor/x '[]')"
check "major branch" "v1.0.0 v0.1.6" "$(bump release/major/x '[]')"
check "similar branch" "v0.1.7 v0.1.6" "$(bump release/majority '[]')"
check "major label on a minor branch" "v1.0.0 v0.1.6" "$(bump release/minor/x '["major"]')"
check "minor label on a major branch" "v1.0.0 v0.1.6" "$(bump release/major/x '["minor"]')"
check "both labels" "v1.0.0 v0.1.6" "$(bump fix '["minor","major"]')"
check "requested version" "v2.0.0 v0.1.6" "$(REQUESTED_VERSION=v2.0.0 selected)"
check "requested version that isn't one" "error" "$(REQUESTED_VERSION=1.0 selected)"
check "requested version of another commit" "error" "$(REQUESTED_VERSION=v0.1.6 selected)"
echo '[]' > "$PULLS"
check "no pull request" "none" "$(selected)"

repo v0.1.9 v0.1.10 v0.1.11-beta nightly
check "10 comes after 9, other tags don't count" "v0.1.11 v0.1.10" "$(bump fix '[]')"
repo
check "first release" "v0.0.1 " "$(bump fix '[]')"

repo v0.1.6
git tag v1.0.0
check "again, tagged already" "v1.0.0 v0.1.6" "$(bump fix '["major"]')"
commit next
git tag v1.0.1
git checkout -q v1.0.0
check "again, after a newer release" "v1.0.0 v0.1.6" "$(bump fix '["major"]')"
check "requested again, after a newer release" "v1.0.0 v0.1.6" "$(REQUESTED_VERSION=v1.0.0 selected)"

repo v0.1.6
OLD="$(git rev-parse HEAD)"
commit next
git tag v0.1.7
git checkout -q "$OLD"
check "untagged, after a newer release" "error" "$(bump fix '[]')"

git checkout -q --detach
git commit -q --allow-empty -m elsewhere
check "not on main" "error" "$(REQUESTED_VERSION=v3.0.0 selected)"

# --- Notes ----------------------------------------------------------------------
notes() { scripts/release-notes.sh v1.0.0; }
body() { pull fix '[]' "The title" "$1"; notes; }

repo v0.1.6
check "notes section" $'- One\n- Two' "$(body $'## Summary\nWhy\n\n## Release notes\n\n- One\n- Two\n\n## Testing\nHow')"
check "notes section at the end" "- One" "$(body $'## Release notes\n- One\n')"
check "CRLF line endings" $'- One\n- Two' "$(body $'## Release notes\r\n\r\n- One\r\n- Two\r\n\r\n## Testing\r\nHow\r\n')"
check "comments are left out" "- One" "$(body $'## Release notes\n<!-- What\nchanged? -->\n- One\n<!-- more -->\n')"
check "smaller headings stay" $'### New\n- One' "$(body $'## Release notes\n### New\n- One\n# Next\nNo')"
check "empty section" "- The title" "$(body $'## Release notes\n\n## Testing\nHow')"
check "section with only a comment" "- The title" "$(body $'## Release notes\r\n<!-- What changed? -->\r\n\r\n## Testing\r\nHow')"
check "no section" "- The title" "$(body $'## Summary\nWhy')"
check "no description" "- The title" "$(body '')"
echo "From the file" > docs/releases/v1.0.0.md
check "the version's own notes come first" "From the file" "$(body $'## Release notes\n- One')"
rm docs/releases/v1.0.0.md
echo "Another" > docs/releases/v1.0.1.md
check "not another version's" "- One" "$(body $'## Release notes\n- One')"
echo '[]' > "$PULLS"
check "no pull request" "AltSpaces 1.0.0" "$(notes)"

# --- Homebrew cask --------------------------------------------------------------
cd "$TEMP"
printf 'published' > app.dmg
SHA="$(shasum -a 256 app.dmg | cut -d' ' -f1)"
cask() { printf 'cask "altspaces" do\n  version "%s"\n  sha256 "%s"\nend\n' "$1" "$2"; }
update() { # version in the tap (none if empty), version to publish; prints the tap's cask
    rm -rf tap
    mkdir -p tap/Casks
    if [ -n "$1" ]; then cask "$1" old > tap/Casks/altspaces.rb; fi
    cask "$2" rebuilt > new.rb
    "$SCRIPTS/update-cask.sh" new.rb app.dmg tap > /dev/null || { echo error; return; }
    cat tap/Casks/altspaces.rb
}
check "first cask" "$(cask 1.0.0 "$SHA")" "$(update '' 1.0.0)"
check "newer version" "$(cask 1.0.0 "$SHA")" "$(update 0.1.6 1.0.0)"
check "10 is newer than 9" "$(cask 1.0.10 "$SHA")" "$(update 1.0.9 1.0.10)"
check "older version leaves the tap alone" "$(cask 1.0.1 old)" "$(update 1.0.1 1.0.0)"
check "9 is older than 10" "$(cask 1.10.0 old)" "$(update 1.10.0 1.9.0)"
check "same version, the published checksum" "$(cask 1.0.0 "$SHA")" "$(update 1.0.0 1.0.0)"
"$SCRIPTS/update-cask.sh" new.rb app.dmg tap > /dev/null
check "same version again" "$(cask 1.0.0 "$SHA")" "$(cat tap/Casks/altspaces.rb)"

echo
echo "$COUNT checks, $FAILED failed"
[ "$FAILED" = 0 ]
