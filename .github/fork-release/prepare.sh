#!/usr/bin/env bash
# Synchronize the fork without rewriting history, and select the exact source for a published upstream release.
set -euo pipefail

upstream=deepseek-ai/deepseek-harness
fork=gaboolic/deepseek-harness
branch=${FORK_DEFAULT_BRANCH:?}
requested=${REQUESTED_TAG:-}
valid_tag='^dsh-v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9]+([.-][A-Za-z0-9]+)*)?$'
test "${GITHUB_REPOSITORY:?}" = "$fork"
git check-ref-format --branch "$branch" >/dev/null
if [[ -n "$requested" && ! "$requested" =~ $valid_tag ]]; then
  echo '::error::Expected a published upstream dsh-v version tag.'
  exit 1
fi

push_ref() {
  local commit=$1 ref=$2
  if git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push origin "$commit:$ref"; then return; fi
  if [[ -z ${FORK_SYNC_SSH_KEY:-} ]]; then
    echo '::error::Push failed. If GitHub rejected workflow-file changes, configure FORK_SYNC_SSH_KEY for this fork.'
    return 1
  fi
  # A repository-scoped deploy key can also push upstream workflow-file changes.
  (
    umask 077
    ssh_dir=$(mktemp -d "${RUNNER_TEMP:?}/fork-sync.XXXXXXXX")
    trap 'rm -f -- "$ssh_dir/key" "$ssh_dir/known_hosts"; rmdir -- "$ssh_dir"' EXIT
    printf '%s\n' "$FORK_SYNC_SSH_KEY" > "$ssh_dir/key"
    gh api meta --jq '.ssh_keys[] | "github.com " + .' > "$ssh_dir/known_hosts"
    unset FORK_SYNC_SSH_KEY
    GIT_SSH_COMMAND="ssh -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$ssh_dir/known_hosts -i $ssh_dir/key" \
      git push "git@github.com:$fork.git" "$commit:$ref"
  )
}

git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git fetch --no-tags origin "refs/heads/$branch:refs/remotes/origin/$branch"
git fetch --no-tags "https://github.com/$upstream.git" 'refs/heads/master:refs/remotes/upstream/master'
git switch --detach "refs/remotes/origin/$branch"
if ! git merge-base --is-ancestor refs/remotes/upstream/master HEAD; then
  if ! git merge --no-edit refs/remotes/upstream/master; then
    echo '::error::Upstream merge conflicts with fork changes. Resolve the merge manually; no history was rewritten.'
    exit 1
  fi
  push_ref HEAD "refs/heads/$branch"
fi
fork_head=$(git rev-parse HEAD)
upstream_head=$(git rev-parse refs/remotes/upstream/master)

fork_releases=$(gh api --paginate --slurp "repos/$fork/releases?per_page=100")
if [[ -n "$requested" ]]; then
  release=$(gh api "repos/$upstream/releases/tags/$requested")
  jq -e --arg tag "$requested" '.tag_name == $tag and .draft == false and .published_at != null' <<< "$release" >/dev/null
  tag=$requested
else
  # Start at the release this fork was based on. Process newer pending releases in publication order.
  tag=$(gh api --paginate --slurp "repos/$upstream/releases?per_page=100" |
    jq -r --arg pattern "$valid_tag" --slurpfile fork <(printf '%s\n' "$fork_releases") '
      ($fork | flatten | map(select((.draft != true) or ((.body // "") | contains("<!-- fork-linux-deb -->") | not)) | .tag_name)) as $existing |
      [flatten[] | select(.draft == false and .published_at != null and .published_at >= "2026-12-26T16:14:27Z") |
        select(.tag_name | test($pattern)) | select(.tag_name as $tag | $existing | index($tag) | not)] |
      sort_by(.published_at, .id) | first | .tag_name // empty')
fi
if [[ -z "$tag" ]]; then
  echo 'No unpublished upstream release needs a DEB.'
  exit 0
fi
if jq -e --arg tag "$tag" 'flatten | any(.tag_name == $tag and ((.draft != true) or ((.body // "") | contains("<!-- fork-linux-deb -->") | not)))' <<< "$fork_releases" >/dev/null; then
  echo "Fork release $tag already exists and is not a draft owned by this workflow; not replacing it."
  exit 0
fi
[[ "$tag" =~ $valid_tag ]]
ref="refs/fork-release-input/$tag"
git fetch --no-tags "https://github.com/$upstream.git" "refs/tags/$tag:$ref"
release_commit=$(git rev-parse "$ref^{commit}")
if ! git merge-base --is-ancestor "$release_commit" "$upstream_head"; then
  echo "::error::Upstream release $tag is not an ancestor of upstream master; its source must be prepared manually."
  exit 1
fi
version=$(git show "$release_commit:package.json" | jq -er '.version')
test "$version" = "${tag#dsh-v}"

# A candidate is write-once. A retry after master advances must keep the already selected build.
candidate="refs/heads/fork-release/$tag"
if [[ -n "$(git ls-remote origin "$candidate")" ]]; then
  git fetch --no-tags origin "$candidate"
  commit=$(git rev-parse FETCH_HEAD)
  if ! git merge-base --is-ancestor "$release_commit" "$commit"; then
    echo '::error::Pending fork release does not contain the current upstream release tag; not replacing it.'
    exit 1
  fi
  test "$(git show "$commit:package.json" | jq -er '.version')" = "$version"
  printf 'tag=%s\ncommit=%s\n' "$tag" "$commit" >> "${GITHUB_OUTPUT:?}"
  exit 0
fi

# Apply only the fork delta to the released tree, even when upstream master has advanced past the tag.
if ! release_tree=$(git merge-tree --write-tree --merge-base="$upstream_head" "$release_commit" "$fork_head"); then
  printf '%s\n' "$release_tree"
  echo '::error::The fork changes cannot be applied cleanly to the upstream release; no release was published.'
  exit 1
fi
if [[ "$release_tree" == "$(git rev-parse "$fork_head^{tree}")" ]]; then
  commit=$fork_head
else
  date=$(git show -s --format=%cI "$fork_head")
  commit=$(GIT_AUTHOR_DATE="$date" GIT_COMMITTER_DATE="$date" git commit-tree "$release_tree" -p "$release_commit" -p "$fork_head" -m "Build fork release $tag")
fi
push_ref "$commit" "$candidate"
printf 'tag=%s\ncommit=%s\n' "$tag" "$commit" >> "${GITHUB_OUTPUT:?}"
