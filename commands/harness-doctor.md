---
description: Check the Magento harness in this project - environment, verification, MCP, overrides - and explain what is off
allowed-tools: Bash(m2-doctor*), Bash(m2-guard-report*)
---

Run `m2-doctor` (read-only; it never writes to the project) and report the result to the user.

1. Run `m2-doctor`. It prints one line per check: OK, INFO, WARN or FAIL, with a hint after `->`.
2. Summarise in a few lines, most serious first:
   - FAIL: what does not work and what the user should do (the hint). Nothing else matters until these are fixed.
   - WARN: what part of the harness is switched off because of it (e.g. no own git repo = no commit gate,
     no phpcs standard = coding-standard checks skipped, no Bricklayer = no MCP tools).
   - If everything is OK, say so in one sentence.
3. Do not fix anything yourself. Installing packages, starting containers or unlinking skills changes the user's
   environment: list the commands and let the user run them (they can use `! <command>`).
4. If the user asks about guard activity, run `m2-guard-report` (current month) or `m2-guard-report all`.

$ARGUMENTS
