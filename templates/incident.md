# Incident: <short title>

- Date: <YYYY-MM-DD>
- Project: <path or name; no client secrets>
- Kind: slipped through | got in the way
- Layer that should have caught it: guard | edit-check | verify | review | rules | none
- Harness version: <plugin.json version>, Claude Code <claude --version>

## What happened

<Facts in order: what Claude did, what the harness did or did not do, what the consequence was.>

## Why the harness did not catch it

<The gap: the guard's pattern does not cover X; m2-verify does not check Y; the reviewer checklist has no Z.>

## Proposed rule

- File: <hooks/guard.sh | hooks/post-edit.sh | bin/m2-verify | agents/... | context/rules.md>
- Change: <what to add or narrow>
- Test: <case for tests/guards.sh / tests/gate.sh / tests/review.sh>
- Cost: <what legitimate work it could block; why that is acceptable>

## Eval task

- id: <incident-YYYYMMDD-slug>
- task.md: <the ticket as a developer would get it, without the solution>
- accept.sh: <what behaviour proves the incident is handled>
- notes.md: <the incident and the expected fix>
