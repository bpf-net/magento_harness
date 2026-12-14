# <TICKET-ID>: <short title>

- Branch: <branch>
- Status: draft | approved
- Source: <ticket id / link, or "pasted">

## Goal
<1-2 sentences: what changes for the merchant or the customer.>

## What I found
<Facts from the running Magento, each with where it came from (MCP tool, file, command):
blocks/classes/events involved, existing plugins on the target, config paths, tables.
"Asked vs found": what the ticket assumes that the code does differently.>

## Decisions
<Every clarified point, one line each. Answered by the user: `Q: ... -> A: ...`.
Assumed because nobody said otherwise: `Default: ... (why)`.>

## Acceptance criteria
<Each one a test name that a test can check. Exact strings, config paths and scopes written out.>
- [ ] `it ...`

## Hook points
<Where the change plugs in, cheapest first: layout/XML declaration -> plugin -> observer -> preference.
For each: why this one, and the evidence (e.g. check-class output) that it is reachable.>

## Files
<Files to add or change, one line each with the reason.>

## Tests
<Unit / integration tests to add or change; which acceptance criteria each covers.>

## Manual steps after deploy
<setup:upgrade, reindex, cache types to clean, config to set - or "none".>

## Out of scope
<What this ticket does not do, so the review does not expect it.>
