#!/usr/bin/env bash
# Prints the bytes an agent reads from this repository: `always` is AGENTS.md plus every skill
# description, loaded in each session; `on_demand` is the skill files, loaded when a skill applies.
# .agents/context-budget.txt holds the same output; CI refuses a pull request that raises either
# number unless it carries the `agent-context-increase` label.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

descriptions=$(awk 'FNR == 1 { front = 0 } /^---$/ { front++; next } front == 1 && /^description:/' \
  .agents/skills/*/SKILL.md | wc -c)
echo "always $(($(wc -c < AGENTS.md) + descriptions))"
echo "on_demand $(find .agents/skills -type f -print0 | xargs -0 cat | wc -c | tr -d ' ')"
