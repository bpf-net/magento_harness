# Magento harness (plugin magento-harness)

This is a Magento 2 project. Project-specific facts (version, vendor, frontend, gotchas) live in
the project's own CLAUDE.md; the rules below apply to every Magento project.

## Running commands

Everything PHP-side goes through `m2` (on PATH, provided by the plugin). It finds the Magento root
and runs the command in the project's PHP environment (DDEV, Warden, a container, or the host):

    m2 bin/magento <command>
    m2 vendor/bin/phpunit -c dev/tests/unit/phpunit.xml.dist app/code/<Vendor>/<Module>/Test/Unit
    m2 n98-magerun2 <command>        # if installed; check names with `list`

Never call `php`, `bin/magento` or `composer` directly on the host.

## Find out, don't guess

Files do not tell you the effective configuration - the merged runtime does. The plugin's MCP
server `magento` (Bricklayer) reads it from the running application; its tools are named
`mcp__plugin_magento-harness_magento__<tool>`. Only some tools are listed up front; find the
rest with `search-tools`. Write tools, code generators and customer/order data tools are off.

Required, not optional:
- Before adding a plugin, preference or observer: `check-class` on the target class (plugins
  with sortOrder, preferences, DI arguments), and `event-list` for the event.
- Before working on product, category or customer attributes: `eav-attributes`.
- First step of any debugging: `diagnose-error` (recent exceptions, parsed), then `log`.

Also useful: `layout-inspect` (merged layout for a handle), `route-info`, `api-endpoints`,
`graphql-inspect`, `message-queue-inspect`, `ui-component-inspect`, `database-schema`,
`configuration-get`, `system-status`. `code-runner` runs PHP inside Magento (writes rolled back)
and always asks the user first - prefer a specific tool.

Without the MCP server (session-start says so) fall back to the CLI:
- Who intercepts or replaces a class: `m2 bin/magento dev:di:info "Vendor\Module\Model\Foo"`
  (preference, constructor arguments, plugins; GLOBAL area only).
- Effective config value: `m2 bin/magento config:show <path>` (add `--scope/--scope-code`).
- Module state: `module:status`. Schema drift: `setup:db:status`. Indexers: `indexer:status`.
- After reproducing a bug: `tail -n 50 var/log/exception.log` and `var/log/system.log`.
- Tracing a flow through core (`vendor/magento/*`): delegate to the `magento-explorer`
  subagent and work from its summary.

## Rules

- Extend in this order: plugin -> observer -> preference. A preference needs a stated reason.
- No `ObjectManager` in application code; constructor injection only. Depend on service
  contracts (`Api/` interfaces), not on models or resource models of other modules.
- Schema via `etc/db_schema.xml`; regenerate `db_schema_whitelist.json` in the same change.
  Data changes via data patches, idempotent.
- Declare every used module in both `module.xml` `<sequence>` and `composer.json` `require`.
- Area matters: put `di.xml` / `events.xml` in the narrowest area that works
  (`frontend`, `adminhtml`, `webapi_rest`, `graphql`), not global by default.
- No queries or `load()` inside loops; use collections / `getList` with search criteria.
- New public behaviour gets a unit test in `<Module>/Test/Unit`.
- `vendor/`, `generated/`, `pub/static/`, `var/`, `app/etc/env.php` are off limits.
  Need to change core? Plugin, or a composer patch - ask first.

## Workflow

1. Explore first; for anything touching checkout, quote/order, inventory, indexers,
   schema or payment, present a short plan and wait for approval before editing.
   For a ticket that is not a small fix, suggest `/ticket` first: it agrees a spec (facts, decisions,
   acceptance criteria) before code. When a spec of the branch is shown below, it is the definition of done;
   if the work needs to depart from it, say so and update it with `m2-spec save`.
2. Keep changes inside the module the task is about. No drive-by refactoring.
3. Verification runs automatically (per edit: `php -l`, phpcs, XML; end of turn: phpstan,
   `setup:di:compile` when DI changed, unit tests of touched modules). Fix what it
   reports at the cause - no `@phpstan-ignore`, no `phpcs:ignore`, no deleted tests.
   If `setup:di:compile` or a unit test fails in code your change does not touch, stop and tell
   the user; do not fix unrelated code and do not run `m2-verify --baseline` yourself - the user
   decides whether to record it as pre-existing.
4. `m2-verify` also runs the wiring check (`m2-wiring`): plugins, preferences, observers, routes,
   webapi routes, cron jobs, consumers, GraphQL resolvers, tables/columns and patches must be
   loaded by the running Magento. A disabled module or a missing `setup:upgrade` fails it - ask
   the user to approve the command it names.
5. Review: after `m2-verify` passes, run the `magento-reviewer` subagent for any non-trivial
   change, and `magento-security-reviewer` as well when the change touches payments, checkout,
   customer data, controllers, ACL or APIs. Give them the task description only - not your
   reasoning; they read the diff themselves. A reviewer's blockers stop your turn until fixed;
   after a fix, run `m2-verify` and the reviewer again.
6. Commits go through a gate: `git commit` is blocked unless `m2-verify` passed on exactly the
   current change set (any edit after it invalidates the evidence) and, for changes over 20 lines
   or in security-relevant paths, the reviewers said `VERDICT: SHIP` for exactly that change set.
   The commit takes the whole verified change set (`git add -A app/code && git commit`); to split
   work, stash the part that waits and verify what is left.
   Do not commit or push unless asked. Summarise: what changed, how it was verified,
   and which manual steps remain (`setup:upgrade`, reindex, cache types to clean).
7. When something project-specific cost time to discover, propose a line for the
   "Project gotchas" section of the project's CLAUDE.md.
