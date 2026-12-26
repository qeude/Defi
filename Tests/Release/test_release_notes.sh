#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
mkdir -p "$TEST_DIR/script" "$TEST_DIR/release-notes"
cp "$ROOT/script/release_notes.sh" "$TEST_DIR/script/"
NOTES="$TEST_DIR/script/release_notes.sh"
# The fake gh below answers for this repository only, as on a fork's own Actions.
export GITHUB_REPOSITORY=qeude/Defi

# No network: GitHub's generated notes come from a fake CLI boundary.
gh() {
  [[ "$*" == 'api repos/qeude/Defi/releases/generate-notes -f tag_name=v9.9.9 -f target_commitish=main --jq .body' ]] || return 1
  cat <<'BODY'
## What's Changed
* CSA fix(parking): park beside a display by @alice in https://github.com/qeude/Defi/pull/1
* feat(workspaces): follow a list of displays by @qeude in https://github.com/qeude/Defi/pull/2
* fix(scrolling): hold the centered view by @bob in https://github.com/qeude/Defi/pull/3
* perf(layout): skip unchanged frames by @qeude in https://github.com/qeude/Defi/pull/4
* chore(deps): bump a tool by @dependabot[bot] in https://github.com/qeude/Defi/pull/5

## New Contributors
* @alice made their first contribution in https://github.com/qeude/Defi/pull/1

**Full Changelog**: https://github.com/qeude/Defi/compare/v9.9.8...v9.9.9
BODY
}
export -f gh

if bash "$NOTES" 9.9.9 2>/dev/null; then echo 'Published without highlights' >&2; exit 1; fi

cat > "$TEST_DIR/release-notes/v9.9.9.md" <<'MD'
- **Display priority.** Workspaces follow a list of displays. <!-- #2 -->
- **Steady scrolling.** The centered view holds while the next column is in view. <!-- #3 -->

### Configuration changes

- New `workspaces.monitor_ids` list.
MD
expected='**v9.9.9** · 5 changes from 3 contributors

- **Display priority.** Workspaces follow a list of displays. <!-- #2 -->
- **Steady scrolling.** The centered view holds while the next column is in view. <!-- #3 -->

### Plus 2 more bug fixes and performance improvements.

### Configuration changes

- New `workspaces.monitor_ids` list.

<details>
<summary>Full changelog</summary>

## What'"'"'s Changed'
result="$(bash "$NOTES" 9.9.9)"
[[ "$result" == "$expected"* && "$result" == *$'**Full Changelog**: https://github.com/qeude/Defi/compare/v9.9.8...v9.9.9\n\n</details>' ]] \
  || { echo "Unexpected release notes:"; echo "$result"; exit 1; } >&2

printf -- '- **Steady scrolling.** The centered view holds. <!-- #3 #4 -->\n' > "$TEST_DIR/release-notes/v9.9.9.md"
[[ "$(bash "$NOTES" 9.9.9)" == *$'holds. <!-- #3 #4 -->\n\n### Plus 1 more bug fix.\n\n<details>'* ]] \
  || { echo 'Miscounted the other fixes after the last highlight' >&2; exit 1; }
[[ "$result" == *'* fix(parking): park'* ]] || { echo 'Kept the tag before a title' >&2; exit 1; }
echo 'Release notes checks passed'
