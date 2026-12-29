#!/usr/bin/env bash
# Exercise the release selection and exact-source preparation using local Git repositories.
set -euo pipefail
prepare=$(realpath "$(dirname "$0")/prepare.sh")
fixture=$(mktemp -d)
[[ "$fixture" == */tmp.* ]]
trap 'rm -rf -- "$fixture"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=Fixture GIT_AUTHOR_EMAIL=fixture@example.test GIT_COMMITTER_NAME=Fixture GIT_COMMITTER_EMAIL=fixture@example.test
export FORK_DEFAULT_BRANCH=master GITHUB_REPOSITORY=gaboolic/deepseek-harness GITHUB_OUTPUT="$fixture/output"
export FORK_SYNC_SSH_KEY= REQUESTED_TAG=
export FIXTURE="$fixture"
mkdir "$fixture/bin"
printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in' \
  '*gaboolic*/releases*) printf "[%s]\n" "$(<"$FIXTURE/fork-releases")";;' \
  '*deepseek-ai*/releases\?*) printf "[%s]\n" "$(<"$FIXTURE/upstream-releases")";;' \
  '*deepseek-ai*/releases/tags/*) jq --arg tag "${*: -1}" '\''map(select(.tag_name == ($tag | split("/") | last))) | first'\'' "$FIXTURE/upstream-releases";;' \
  '*) exit 8;;' 'esac' > "$fixture/bin/gh"
chmod +x "$fixture/bin/gh"
export PATH="$fixture/bin:$PATH"

git init -q -b master "$fixture/upstream"
cd "$fixture/upstream"
printf '%s\n' '{"version":"0.4.0-rc.1"}' > package.json
printf '%s\n' base > upstream.txt
git add . && git commit -qm base
git tag dsh-v0.4.0-rc.1
released=$(git rev-parse HEAD)
git clone -q --bare . "$fixture/origin"
git clone -q "$fixture/origin" "$fixture/fork"
printf '%s\n' patch > "$fixture/fork/linux.txt"
git -C "$fixture/fork" add .
git -C "$fixture/fork" commit -qm 'fork Linux patch'
git -C "$fixture/fork" push -q origin HEAD:master
printf '%s\n' '{"version":"0.4.0"}' > package.json
printf '%s\n' future > upstream.txt
git add . && git commit -qm 'unreleased upstream updates'
future=$(git rev-parse HEAD)

cd "$fixture/fork"
git config --local "url.file://$fixture/upstream.insteadOf" https://github.com/deepseek-ai/deepseek-harness.git
printf '%s\n' '[]' > "$fixture/fork-releases"
printf '%s\n' '[{"tag_name":"dsh-v0.2.3-alpha.2","draft":false,"published_at":"2026-11-22T11:00:39Z","id":0},{"tag_name":"dsh-v0.4.0-rc.1","draft":false,"prerelease":true,"published_at":"2026-12-26T16:14:27Z","id":1},{"tag_name":"dsh-v0.4.0","draft":true,"published_at":null,"id":2}]' > "$fixture/upstream-releases"
bash "$prepare"
commit=$(awk -F= '$1=="commit" {print $2}' "$GITHUB_OUTPUT")
test -n "$commit"
test "$(git show "$commit:upstream.txt")" = base
test "$(git show "$commit:linux.txt")" = patch
test "$(git show "$commit:package.json" | jq -r .version)" = 0.4.0-rc.1
git merge-base --is-ancestor "$released" "$commit"
git merge-base --is-ancestor "$future" refs/remotes/origin/master
test "$(git show refs/remotes/origin/master:upstream.txt)" = future
test "$(git ls-remote origin 'refs/heads/fork-release/dsh-v0.4.0-rc.1' | cut -f1)" = "$commit"

printf '%s\n' 'more upstream changes' > "$fixture/upstream/upstream.txt"
git -C "$fixture/upstream" commit -qam 'advance master during release retry'
printf '%s\n' '[{"tag_name":"dsh-v0.4.0-rc.1","draft":true,"body":"<!-- fork-linux-deb -->"}]' > "$fixture/fork-releases"
: > "$GITHUB_OUTPUT"
bash "$prepare"
test "$(awk -F= '$1=="commit" {print $2}' "$GITHUB_OUTPUT")" = "$commit"

printf '%s\n' '[{"tag_name":"dsh-v0.4.0-rc.1"}]' > "$fixture/fork-releases"
: > "$GITHUB_OUTPUT"
bash "$prepare"
test ! -s "$GITHUB_OUTPUT"
if REQUESTED_TAG='invalid/tag' bash "$prepare"; then exit 1; fi
printf '%s\n' 'Fork sync and exact release source checks passed.'
