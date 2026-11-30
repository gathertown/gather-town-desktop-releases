#!/usr/bin/env bash
# Writes Copilot release notes for TAG to OUT_FILE, comparing against the
# highest published version below it of the same type (beta vs beta, normal
# vs normal).
#
# Env:
#   TAG             tag being published, e.g. v1.43.3 or v1.43.3-beta
#   RELEASES_REPO   owner/name of this releases repo
#   SOURCE_REPO     owner/name of the private source repo
#   RELEASES_TOKEN  token that can read RELEASES_REPO releases
#   GH_TOKEN        read-only token for SOURCE_REPO, used by gh here and by Copilot
#   COPILOT_GITHUB_TOKEN  token for Copilot model requests
#   OUT_FILE        where to write the notes
#
# Never print notes, commit data or Copilot output: the V1 releases repo and its
# logs are public, and the source repos are private.
set -euo pipefail

prerelease=false
if [[ "$TAG" == *-beta ]]; then prerelease=true; fi

prev=$(GH_TOKEN="$RELEASES_TOKEN" gh api "repos/$RELEASES_REPO/releases?per_page=100" --paginate \
  | jq -rs --arg tag "$TAG" --argjson pre "$prerelease" '
      def ver: ltrimstr("v") | sub("-beta$"; "") | split(".") | map(tonumber);
      add
      | map(select(.draft | not) | select(.prerelease == $pre))
      | map(select(.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+(-beta)?$")))
      | map(select((.tag_name | ver) < ($tag | ver)))
      | sort_by(.tag_name | ver) | last | .tag_name // empty')
if [ -z "$prev" ]; then
  echo "No earlier published release of the same type, skipping notes"
  exit 0
fi
echo "Comparing $prev..$TAG"

# Betas build from the same branch as their version.
base="release/desktop/${prev%-beta}"
head="release/desktop/${TAG%-beta}"

commits_file="$RUNNER_TEMP/commits.txt"
gh api "repos/$SOURCE_REPO/compare/$base...$head?per_page=100" --paginate \
  -q '.commits[] | "\(.sha[0:10]) \(.commit.message | split("\n")[0])"' >"$commits_file"
echo "$(wc -l <"$commits_file" | tr -d ' ') commits"

prompt="Write release notes for the Gather desktop app, version ${TAG#v}, compared with ${prev#v}.

The source repo is $SOURCE_REPO. The changes are the commits on branch $head that are not on $base, one per line as '<short sha> <subject>'. Most subjects end with the pull request number, like (#1234).

$(cat "$commits_file")

Use gh to look at commits or pull requests when a subject is unclear, for example:
  gh pr view 1234 --repo $SOURCE_REPO
  gh api repos/$SOURCE_REPO/commits/<sha>
Keep the investigation short.

Output only a markdown bulleted list, nothing before or after it:
- One bullet per user-facing or notable change, in plain words a teammate would understand.
- End each bullet with links to its pull requests, like [#1234](https://github.com/$SOURCE_REPO/pull/1234).
- Merge related commits into one bullet. Skip version bumps and other noise.
- No headings, no bold, no nested bullets."

# stderr carries Copilot's progress and tool calls, so it goes nowhere.
copilot -p "$prompt" -s --no-ask-user --no-auto-update \
  --allow-tool='shell(gh:*)' \
  >"$OUT_FILE" 2>/dev/null

# Keep only bullet lines in case anything else slipped into stdout.
grep -E '^- ' "$OUT_FILE" >"$OUT_FILE.tmp" || true
mv "$OUT_FILE.tmp" "$OUT_FILE"
echo "$(wc -l <"$OUT_FILE" | tr -d ' ') bullets"
