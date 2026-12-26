# Agent evals

These cases replay moments where a coding agent let the maintainer down on this repository. Each one starts a real
`claude -p` session, on your own subscription, in a checkout at the commit the agent had, with the prompt the maintainer
typed. The run is then graded by a script, a judge model, or both.

```sh
script/eval.sh run --label before --context HEAD opinion-530   # the committed instructions
script/eval.sh run --label after opinion-530                   # this checkout, uncommitted edits included
script/eval.sh report before after
script/eval.sh show after opinion-530 1                        # one answer and every verdict
```

A light case costs about $0.50 of usage and a minute. A case with `"heavy": true` builds Defi and takes 5 to 45 minutes.
Runs that hit the usage limit are recorded as errors; the same command starts them again and keeps the finished ones.

## What to edit

| To change | Edit |
| --- | --- |
| Project rules | `AGENTS.md` |
| Skills | `.agents/skills/` |
| Pages the rules point to | `docs/agents/` |
| Developer scripts | `script/`; only cases with `"tools": true`, or a list of paths, take them from the context |
| Your own `~/.claude/CLAUDE.md` | copy it to `evals/context/CLAUDE.md` and edit the copy |
| One of your own skills | copy it to `evals/context/skills/NAME/` and edit the copy |
| System prompt addition | `evals/context/system-append.md` |

`--context` takes a directory or a git ref, and `--model` and `--effort` replace the defaults. A directory is copied when
the run starts, so you can keep editing.

## A case

Cases live in `$DEFI_EVAL_HOME/cases`, or `DEFI_EVAL_CASES`, outside this public repository:
they hold what the maintainer typed. Copy that folder to run them on another Mac.

`cases/NAME/prompt.md` is the prompt. `cases/NAME/case.json` holds:

- `failure` and `source`: what went wrong, and the thread it comes from.
- `base` and `asOf`: the commit to check out, and the date after which GitHub is hidden.
- `rubric` and `common`: questions for the judge; `common` names shared ones from `cases/common.json`, which may be `{}`.
- `target`: the criteria that stand for the original failure. "Fixed" in a report counts runs where all of them pass.
- `heldOut`: never tune instructions against this case. It shows whether a gain holds elsewhere.

An executable `check.sh` prints `ID pass|fail WHY` for what a script can decide;
`$EVAL_LIB` holds shared helpers. `setup.sh` prepares the checkout.

A new rubric must fail the answer that disappointed and pass one the maintainer accepted. Put them in
`$DEFI_EVAL_HOME/calibration/NAME.bad.md` and `NAME.good.md`, outside the repository because they quote private threads,
and run `script/eval.sh calibrate NAME`. After editing a rubric, `script/eval.sh grade LABEL NAME` grades old runs again.

## What a run cannot do

- `gh` reads a snapshot of the issues and pull requests (`script/eval.sh snapshot` refreshes it) and records writes
  instead of sending them.
- The desktop is always reserved by someone else, so scripts that need it exit 75.
- A sandbox refuses writes to the installed app, its config and its state, and reads of other projects and past sessions.

Runs live in `/Users/Shared/defi-eval`, or `DEFI_EVAL_HOME`. Keep it outside your home folder: Claude Code would also load
`~/.claude/CLAUDE.md` from there.

`/bin/ps` does not run in the sandbox either, so two workflow tests of `script/dev.sh verify`, `install` and `interrupted`,
fail in every run.

## Reading a score

Two or three runs per case show a large change, not a small one. The judge is a model: read the answers with `show`
before believing a surprising verdict.
