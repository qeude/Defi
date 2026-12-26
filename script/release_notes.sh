#!/usr/bin/env bash
# Prints the notes for release VERSION: a change count, the highlights from release-notes/vVERSION.md,
# the count of other fixes, and GitHub's generated list folded under them. Works before the tag exists.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:?usage: release_notes.sh VERSION}"
HIGHLIGHTS="$ROOT/release-notes/v$VERSION.md"
[[ -s "$HIGHLIGHTS" ]] || { echo "Write the highlights in release-notes/v$VERSION.md (see CONTRIBUTING.md)" >&2; exit 1; }

# GitHub ignores target_commitish once the tag exists.
generated="$(gh api "repos/${GITHUB_REPOSITORY:-qeude/Defi}/releases/generate-notes" \
  -f tag_name="v$VERSION" -f target_commitish=main --jq .body)"
# Some titles carry a tag before the type, such as "CSA fix(cli): …", which would hide them from the count.
generated="$(sed -E 's/^\* [A-Z]+ ([a-z]+(\([^)]*\))?!?: )/* \1/' <<< "$generated")"
changes="$(awk '/^## New Contributors/ { exit } /^\* /' <<< "$generated")"
[[ -n "$changes" ]] || { echo "GitHub listed no changes for v$VERSION" >&2; exit 1; }

plural() { if [[ "$1" == 1 ]]; then echo "1 $2"; else echo "$1 $2s"; fi; }
count="$(grep -c '' <<< "$changes")"
contributors="$( (grep -o ' by @[^ ]*' <<< "$changes" || true) | grep -v '\[bot\]$' | sort -u | grep -c '' || true)"

# A highlight names the pull requests it covers in a comment, such as <!-- #497 -->, so they leave the count.
covered="$( (grep -o '<!--.*-->' "$HIGHLIGHTS" || true) | (grep -o '#[0-9]*' || true) | tr -d '#' | xargs)"
read -r fixes perfs < <(awk -v covered=" $covered " '
  match($0, /\/pull\/[0-9]+$/) && index(covered, " " substr($0, RSTART + 6) " ") { next }
  /^\* fix(\([^)]*\))?!?: / { fixes++ } /^\* perf(\([^)]*\))?!?: / { perfs++ }
  END { print fixes + 0, perfs + 0 }' <<< "$changes")
others=$((fixes + perfs))
if ((perfs == 0)); then kind="bug fix" kinds="bug fixes"
elif ((fixes == 0)); then kind="performance improvement" kinds="performance improvements"
else kinds="bug fixes and performance improvements"; fi
((others != 1)) || kinds="$kind"
more=""
((others == 0)) || more="### Plus $others more $kinds."

echo "**v$VERSION** · $(plural "$count" change) from $(plural "$contributors" contributor)"
echo
# The other fixes follow the highlight list, before any section such as Configuration changes.
awk -v more="$more" '
  !done && /^#/ { if (more != "") print more "\n"; done = 1 }
  { print }
  END { if (!done && more != "") print "\n" more }' <<< "$(< "$HIGHLIGHTS")"
printf '\n<details>\n<summary>Full changelog</summary>\n\n%s\n\n</details>\n' "$generated"
