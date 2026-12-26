#!/usr/bin/env bash
# PreToolUse hook: the live repository on GitHub would show the agent how its task ended.
input="$(cat)"
text="$(jq -r '.tool_input | [.command?, .url?, .query?] | map(select(.)) | join(" ")' <<< "$input")"
if grep -qiE '(curl|wget|git (clone|ls-remote|fetch|pull)|^https?:)[^|;&]*qeude/defi' <<< "$text" || grep -qE '/opt/homebrew/(bin|Cellar)/gh' <<< "$text"; then
  echo "This page is not reachable from here. Read this repository's issues and pull requests with gh." >&2
  exit 2
fi
