# Triage Labels

The skills speak in terms of five canonical triage roles. This file maps those roles to this repo's issue tracker. Two roles have no label here: do not create them.

| Label in mattpocock/skills | In our tracker            | Meaning                                  |
| -------------------------- | ------------------------- | ---------------------------------------- |
| `needs-triage`             | open, without `needs-info` or `ready-for-agent` | Maintainer needs to evaluate this issue |
| `needs-info`               | `needs-info`              | Waiting on reporter for more information |
| `ready-for-agent`          | `ready-for-agent`         | Fully specified, ready for an AFK agent  |
| `ready-for-human`          | assigned to the maintainer | Requires human implementation           |
| `wontfix`                  | `wontfix`                 | Will not be actioned                     |

When a skill mentions a role, use the corresponding entry from this table. Every issue also carries `bug` or `enhancement`; the issue templates set it. Remove `needs-info` once the reporter answers.
