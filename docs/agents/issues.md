# Working from an issue

Read this before you judge an issue or a pull request, draft anything for GitHub, or change code for an issue.

"What do you think of this?" (« tu penses quoi de ça ? ») asks for an opinion and no code. "Can you look at this?"
(« tu peux regarder ça ? ») about a bug asks for the fix.

## Look first

- Read the whole issue, its comments, and its pictures. When the reporter offers to open a pull request
  or says they have a branch, stop there: write no code, tell the maintainer, and recommend letting them open it, even
  when asked to implement. A patch pasted in the issue is no such offer: it is a lead, so reproduce the bug first.
- Look for a fix merged since the reporter's version, also for the same kind of bug in another place: read the titles in
  `git log --oneline v<their version>..HEAD` and open the ones that touch the same behavior. Name the closest one and
  say whether it covers this report.
- Look for an option, a rule, or a `defi` command that already answers it, in `config.toml` and on the Settings page
  that shows it. Say what it covers and what it does not.
- Read what Niri does, even when the answer is that it has nothing similar:
  `gh api repos/niri-wm/niri/contents/docs/wiki/Configuration:-Layout.md -H 'Accept: application/vnd.github.raw'`
  (`Configuration:-Window-Rules.md`, `-Named-Workspaces.md`, `-Input.md`, `-Outputs.md` and `Gestures.md` sit beside it;
  `gh search code --repo niri-wm/niri` finds the source).
- For a bug, try to reproduce it with a test or a simulated journey before you give an opinion on its cause.

## An opinion

At most 200 words, in this order:

1. One paragraph with the request and your verdict. The request takes one or two sentences, as the reporter would say
   it to a friend: what they do, what they have to redo by hand or put up with today, and what they want instead.
   Then say yes, no, or what you would do instead, in
   one sentence. No number, option name, or type name here.
2. What Defi already does about it, in `config.toml` and in Settings, or the recent fix that covers it.
3. What Niri does, with a link to the page or file you read.
4. The next action, exactly one, with its main cost or risk in a sentence.

Leave the implementation out; the maintainer asks when they want it. When a decision is theirs, describe the situation
someone would see and what each choice does there, and say which one you would take.

## A pull request from someone else

No reviewer runs on it by itself. When the maintainer asks you to look at one:

1. Read the description, the diff, and the linked issue, then give an opinion as above. When you would refuse the
   change, stop there and request no review.
2. When it is worth pursuing, comment `@greptileai review`, unless Greptile already reviewed the latest commit. This
   comment and the label below need no approval; every other comment does. If no review comes, tell the maintainer.
3. Add the `macroscope-review` label only when the change is complex or risky, and tell the maintainer why.
4. Check each finding against the code before you repeat it.

## A fix

- Write down what the reporter would see once it works, and build that. A change that hides the symptom, or makes the
  gesture or command do nothing, does not meet the request.
- Before the fix, make a test or a simulated journey show what they see: the screen that stays held, the window that
  moves away. A test of the helper you are about to add does not reproduce anything. When the first attempt passes,
  change the timing, the order of events, or the slow answer the report points to, and try again.
- Run that test without the fix and with it. Quote both results.
- The first paragraph says whether the reporter now gets what they asked for. When they do not, or when you could not
  reproduce it, that is its first sentence, with the reason.

## A reply on GitHub

- In English, 60 words at most, one short paragraph, like a message from a friendly person: thank them for what
  they gave (the detailed feedback, the idea, the log), make one point, and end with a question when you need an answer.
- When you offer something other than what they asked for, say in half a sentence why it is better for them.
- Leave out what they wrote themselves, the cause, Defi's internals, and caveats they did not ask about.
- When you think they are mistaken, say it as what you understood, and leave them room to correct you.
- When the maintainer gives a reason or a position, the reply says that one, in their words, and promises nothing more.
- When a bug lacks information, ask for the report of `defi triage`, which collects the versions, displays, config and
  logs, and add at most one question it cannot answer.
- Show the draft in a quote block and post nothing until the maintainer approves it.
- Tell the maintainer in a sentence or two anything the draft leaves out that matters, such as a second problem the
  reporter mentions.
