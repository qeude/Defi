<!--
Repository settings that live only in the Greptile dashboard (Settings → Code Review):
- Default review tier: Auto, limited to Base and Plus. A fixed tier there overrides `effort` in config.json.
- Run on: PR opened. Every push would spend the 500 monthly credits in about a week.
- Risk definitions: the change types listed in .macroscope/approvability.md. Greptile ignores them in this folder.
-->

# Defi review rules

Hold changed code to these sections of `AGENTS.md`: Golden rule, Architecture
boundaries, Private platform API policy, Runtime rules, and Navigation, focus,
and parking invariants. Skip its Verification, Git, and Agent skills sections.

Trace a suspected violation to the code that proves it before reporting it. Name
the rule it breaks, the sequence that triggers it, and one fix.
