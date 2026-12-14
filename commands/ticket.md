---
description: Turn a Magento ticket into an agreed spec before coding - facts from the running Magento, a few targeted questions, acceptance criteria as test names
argument-hint: <ticket text, id or file>
---

The user starts work on a ticket. Before any code is written, agree on what "done" means. Ticket: $ARGUMENTS

Do not edit project files in this command. Its only output is the spec, saved with `m2-spec save`.

## 1. Facts first

- Read the ticket. If it names a module, read that module's README / docs and the files the ticket mentions.
- Establish the facts from the running Magento with the `magento` MCP tools, not from guesses:
  `check-class` on classes the change would intercept, `event-list`, `layout-inspect` for the handle,
  `configuration-get` for config paths, `database-schema` / `eav-attributes` for data, `route-info`,
  `api-endpoints` / `graphql-inspect` for APIs. For a flow through core, delegate to the
  `magento-explorer` subagent and use its summary.
- Write down "asked vs found": where the ticket assumes something the code does differently.

## 2. Quick scope check

If the ticket already fixes everything in the checklist below that applies to it, ask nothing and go to step 4.
Small fixes (a typo, one obvious condition) need no spec at all: say so and stop.

## 3. Ambiguity check (Magento)

Go through the checklist. For each item that applies, mark it clear, partial or missing. Each item comes from
a real mistake: an agent that guessed here produced code that worked but was not what was wanted.

- **Config:** path, label, default, and scope (default / website / store view) - where it is shown in the admin
  and in which scope it is read.
- **Exact texts:** messages, labels, emails - the en_US source string; translations (`i18n/*.csv`).
- **Hook point:** can a declaration do it (layout `ifconfig`, `di.xml` argument, `events.xml`), or does it need
  PHP? Prefer the declaration. Plugin over observer over preference; a preference needs a reason.
- **Existing data:** do existing stores keep working - renamed config paths or columns need a data patch,
  new columns need defaults, old records need migration?
- **Area and theme:** frontend / adminhtml / webapi_rest / graphql; Luma or Hyva (templates, JS).
- **Cache and indexes:** which cache tags or types must be cleaned, which indexers react, FPC on the page.
- **Access:** ACL resource for admin, customer ownership of data, API authorization.
- **Concurrency and edge cases:** two admins editing, empty collections, deleted store views, mass actions.
- **Done:** how a test proves it - every acceptance criterion must be checkable.

Ask only about items that are missing or partial **and** would change the code or the tests if guessed wrong.
Split them:
- **Must answer** - a wrong guess means rework. Ask these, **at most 5, one at a time** with the AskUserQuestion
  tool, each with your recommended answer first (marked "(Recommended)") and why. Stop early when the rest
  no longer matters.
  Always must-answer, never a default: user-visible texts (messages, labels, emails - the en_US source string)
  and config paths that the ticket does not state word for word. Code and tests depend on them literally.
  Ask about all such texts and paths together in one question (list your proposals, ask to confirm or change),
  so they take one of the 5.
- **Will default** - safe to assume. Do not ask; list them in the spec as `Default: ... (why)` so the user sees
  and can override them.

If you cannot ask (no AskUserQuestion, non-interactive run), do not guess silently: put each must-answer
question in the spec under Decisions as `Open: <question> - recommended: <answer>` and set Status to draft.

## 4. Write the spec

Follow the template from `m2-spec template`. Keep it short:
a reviewer reads it in two minutes. Acceptance criteria are test names with exact strings, config paths and
scopes written out. Save it for the current branch:

    m2-spec save <<'EOF'
    ...spec...
    EOF

If the current branch is a protected one (main, master, release/*), suggest a feature branch first
(`git switch -c feature/<ticket>`), because the spec is stored per branch.

## 5. Plan critic (larger changes only)

If the change touches checkout, payment, customer data, APIs, schema or more than one module, run the
`magento-plan-critic` subagent with the spec path (`m2-spec path`). Apply its Critical and Important points
to the spec (`m2-spec save` again) and list its questions for the user.

## 6. Hand over

Show the user: the goal, the decisions (answered and defaulted), the acceptance criteria, the hook points.
Ask for approval or changes. On approval set Status to approved and save. Then suggest starting the
implementation in a fresh context (`/clear`): the spec of the branch is loaded automatically at session start,
and the reviewers check the diff against it.
