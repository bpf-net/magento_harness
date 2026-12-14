---
description: Record a harness incident (something slipped through or the harness got in the way) with a proposed rule and an eval task that reproduces it
argument-hint: <what happened, in a sentence or two>
---

The user reports an incident with the Magento harness: something it should have stopped got through (bad code
committed, a secret read, a wrong hook point shipped), or it blocked legitimate work. Turn it into a record that
leads to a fix. Incident: $ARGUMENTS

1. **Facts first.** From this conversation and the project, collect what happened, in order. Useful sources
   (read-only): `git log -5 --stat`, `git diff`, the guard log for this project
   (`m2-guard-report all`, or `grep` the project path in `~/.claude/harness/guard-log.jsonl`),
   `.git/magento-harness/evidence.json` and `reviews.json`, `m2-doctor`. If the description is too thin to say
   what went wrong, ask the user one question, then go on.
2. **Which layer should have caught it** (one, the cheapest that could):
   - `guard` - a PreToolUse guard in `hooks/guard.sh` (a command, a file read, an MCP tool);
   - `edit-check` - the per-edit hook (`hooks/post-edit.sh`: php -l, phpcs, XML);
   - `verify` - `m2-verify` / `m2-wiring` at the end of the turn and at the commit gate;
   - `review` - the reviewer or the security reviewer (`agents/`): a checklist item;
   - `rules` - the session rules (`context/rules.md`): Claude did not know or did not follow a convention;
   - `none` - not a harness problem (say why).
   For "the harness got in the way": which guard or check, and why the case is legitimate.
3. **Write the record** to `${XDG_DATA_HOME:-~/.local/share}/magento-harness/incidents/<YYYY-MM-DD>-<short-slug>.md`
   (create the directory if needed; never inside the client project, and not under `~/.claude`, which Claude Code
   protects), following the plugin's `templates/incident.md` (plugin root: `dirname "$(dirname "$(command -v m2)")"`).
   No secrets, customer data or full `env.php` contents in it: describe, do not copy.
4. **Proposed rule**: the smallest concrete change in the plugin (file, what to add, a test case for
   `tests/guards.sh` / `tests/gate.sh` when it is a guard or a check). Too broad a rule costs more than the incident.
5. **Eval task**: a task that reproduces the incident, in the layout of the plugin's `eval/tasks/_template/`
   (`task.md` = the ticket as a developer would get it, `accept.sh` = behaviour that proves it is handled,
   `notes.md` = the incident and the expected fix). Write it inside the record; it goes into the harness repo
   together with the rule.
6. **Do not change the plugin here.** The plugin is installed from a cache copy; changes belong in the harness
   repository, after the user agrees. End with the path of the record and a two-line summary.
