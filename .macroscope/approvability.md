<!--
Repository settings that live only in the Macroscope dashboard (Settings → Repos):
- Review Cross-Repo PRs: on
- Correctness: Manual invocation only
- Always Review PR Labels: macroscope-review
.github/workflows/macroscope-label.yml applies macroscope-review to this repository's PRs above 50
changed lines, tests and documents aside, and every hour to the forks' PRs that are ready for review. Apply it
by hand to a smaller PR that deserves a second opinion after Greptile, or to review a fork's PR earlier.
The Greptile dashboard repeats the list below as its risk definitions; change both.
-->

Use Macroscope's default approvability criteria.

Additionally, these pull requests are not auto-approvable and require human review:

- A pull request from a fork, or authored by anyone other than @qeude.
- A pull request that changes a default configuration value or a default shortcut.
- A pull request that adds or broadens use of a private macOS API, or moves one outside `DefiMacOS`.
- A pull request that adds or broadens a directive that disables a lint, type-checker, or
  other diagnostic, or that skips, disables, or removes a test.
