# magento-harness

A Claude Code plugin for interactive Magento 2 backend work. It provides an `m2` wrapper that runs
commands in the project's PHP environment (DDEV, Warden, a container or the host), automatic
verification after every edit and at the end of each turn, standing work rules in the context, and
four subagents: a flow tracer, a plan critic, a reviewer and a security reviewer. Outside a Magento 2
project the plugin does nothing.

## Installation

From a clone of the repository:

    git clone https://github.com/bpf-net/magento_harness.git ~/magento-harness
    claude --plugin-dir ~/magento-harness

Requirements on the machine running Claude Code: `git`, `jq`, `bash`. In the project: `ddev` or
`warden` (or your own prefix in `M2_EXEC`).

## Bricklayer (the `magento` MCP server, once per machine)

    scripts/install-bricklayer.sh      # version pinned in the script (1.18.0); --php 8.2 when the oldest container runs PHP 8.2
    ddev restart                       # in every running DDEV project

The script installs Bricklayer with the host's composer into `~/.ddev/homeadditions/.bricklayer`
(16 MB). DDEV copies that directory into the home directory of every project's container on start,
so Bricklayer is "global" and does not change the project's `composer.json`. A project with its own
`vendor/bin/bricklayer` (require-dev) takes precedence.

`bin/m2-mcp` runs `bricklayer mcp` through `m2` (stdio over `docker exec -i`). It switches write
tools off with `BRICKLAYER_TOOLS_<TOOL>_ENABLED=false`, gives `code-runner` `allow_write=false` and
limits `database-query` to 100 rows. The plugin creates no `.bricklayer.json` or `.mcp.json` in the
project. Note: `bricklayer verify`/`init`/`install`/`update` write files into the project
(`.bricklayer.json`, `CLAUDE.md`, `.mcp.json`); the harness does not use them.

Outside a Magento project (or without Bricklayer) `m2-mcp` acts as an empty MCP server, so sessions
outside Magento do not show a broken server.

## Project setup (once per project)

1. `templates/CLAUDE.md` → the project's `CLAUDE.md` (or add its sections to an existing one).
   Only facts about the project and "Project gotchas"; the plugin supplies the general rules.
2. `templates/settings.local.json` → the project's `.claude/settings.local.json`. A plugin cannot
   ship permission rules, so allow / ask live in the template. The guards (below) enforce the bans.
3. End-of-turn verification works only when the Magento directory is the root of its own git
   repository. If it is not, the SessionStart hook says so in the session context.

## What's inside

| File | Role |
|---|---|
| `bin/m2` | Wrapper (on PATH through the plugin): finds the Magento directory, then `M2_EXEC` → container → DDEV (`docker exec -i ddev-<name>-web`, falling back to `ddev exec --raw`) → `warden env exec -T php-fpm` → host |
| `bin/m2-mcp`, `.mcp.json` | The `magento` MCP server: Bricklayer in the project's environment, write tools disabled |
| `scripts/install-bricklayer.sh` | Installs Bricklayer into DDEV's global homeadditions. One copy serves all projects, so dependencies are resolved for the oldest PHP (`--php`, default 8.1, Bricklayer's minimum) |
| `hooks/guard.sh` | PreToolUse: the guards (below); every decision is logged |
| `hooks/session-start.sh` | Puts `context/rules.md` into the context and warns about anything that disables verification |
| `hooks/post-edit.sh` | After an edit: `php -l`, phpcs (Magento2), XML well-formedness. Exit 2 → fixed in the same turn. phpcs (here and in `m2-verify`) reports only violations on lines added or changed against `HEAD`, so touching an old file does not force fixing all of it |
| `bin/m2-verify` | Full verification of the changed files: `php -l`, phpcs, XML, phpstan, `setup:di:compile` (when DI or a constructor changed), the wiring check, unit tests of the affected modules. `di:compile`/phpunit failures recorded earlier with `m2-verify --baseline` do not block. On success it records evidence for the commit gate; on failure it invalidates it |
| `bin/m2-wiring`, `scripts/wiring-check.php` | Wiring check in the running Magento (below) |
| `hooks/review-record.sh` | SubagentStop of the reviewers: records the verdict for the current changes |
| `hooks/stop-verify.sh` | Runs `m2-verify` at the end of a turn; on failure the model keeps working; at most 3 rounds per turn (the counter resets with every new turn). A run longer than `M2_VERIFY_STOP_BUDGET` (540 s) is stopped with a message instead of being killed silently by the hook timeout. When `m2-verify` cannot run (exit 2), the turn ends and you get a message with the reason |
| `hooks/lib.sh` | Shared code: Magento project detection, git repository test, state directory in `.git/magento-harness/` |
| `context/rules.md` | Rules and workflow (the general part of a typical project `CLAUDE.md`) |
| `agents/magento-explorer.md` | `magento-harness:magento-explorer`: flow tracer, read-only |
| `agents/magento-plan-critic.md` | `magento-harness:magento-plan-critic`: critic of the spec before implementation (larger and risky changes) |
| `agents/magento-reviewer.md` | `magento-harness:magento-reviewer`: reviewer with a fresh context |
| `agents/magento-security-reviewer.md` | `magento-harness:magento-security-reviewer`: security reviewer (payments, customer data, APIs) |
| `templates/` | `CLAUDE.md` and `settings.local.json` for the project; `spec.md`, `incident.md` |
| `bin/m2-doctor`, `commands/harness-doctor.md` | `/harness-doctor`: diagnoses the harness in a project (read-only) |
| `bin/m2-guard-report` | Monthly summary of the guard log |
| `commands/ticket.md`, `templates/spec.md`, `bin/m2-spec` | `/ticket`: a ticket spec before code, stored per branch in `.git/magento-harness/specs/` |
| `commands/incident.md`, `templates/incident.md` | `/incident`: records an incident with a proposed rule and an eval task |
| `eval/` | A/B evaluation runner for harness changes (see `eval/README.md`) |
| `tests/` | Test suites for the hooks, guards, gates and tools (fake project, host PHP) |

## Working on a ticket (`/ticket`)

Before writing code, agree on what "done" means. `/ticket <ticket text>`:

1. Facts from the running Magento (the `magento` MCP; for flows through core, `magento-explorer`):
   "what you ask for vs. what is there".
2. A quick scope check: a precise ticket gets no questions; a small fix gets no spec.
3. A list of ambiguities typical for Magento (config scope, exact texts, hook point, data of existing
   stores, area and theme, cache and indexes, permissions, edge cases, testability). Questions only
   about what would change the code: at most 5, one at a time, each with a recommended answer. The
   rest become explicit `Default:` entries.
4. A spec following `templates/spec.md`: acceptance criteria as test names, with exact texts, paths and
   scopes. Saved with `m2-spec save` to `.git/magento-harness/specs/<branch>.md`, outside the
   project's working tree.
5. For checkout, payments, customer data, APIs, schema or several modules: `magento-plan-critic`
   (VERDICT: READY | GAPS).
6. Approval, `/clear`, implementation. The SessionStart hook loads the branch's spec; the reviewer
   checks the diff against the criteria.

`m2-spec path|show|save|list|template`. The spec does not block edits (by design: no ceremony for
small fixes). Inspired by `plan-create` and `devils-advocate` from
[markshust/hcf](https://github.com/markshust/hcf), `/clarify` from
[Spec Kit](https://github.com/github/spec-kit), and the interview + fresh session pattern from Claude
Code best practices.

## Guards (PreToolUse)

Rules whose violation is costly are enforced by a hook, not by a sentence in the context. The message
tells the model what to do instead.

| Guard | Blocks | Decision |
|---|---|---|
| `runtime` | bare `bin/magento`, `php`, `composer`, `vendor/bin/*`, magerun, also with a full path, behind `env`/`xargs`/`timeout`/`sudo` and inside `bash -c` | deny → `m2 …` |
| `secrets` | `app/etc/env.php`, `auth.json`, `.env`, `*.sql`, `*.sql.gz`, `var/backups/` (Read, Grep, edits, Bash) | deny → `config:show` |
| `core` | edits in `vendor/`, `generated/`, `pub/static/`, `var/`; `sed -i`, `>`, `cp` into `vendor/`; `rm` in `vendor/` and `app/etc/` | deny → plugin / patch |
| `git` | push to protected branches (including the current branch), `--force`, `+refspec`, `--all`, `--mirror`, `--delete`; `reset --hard`; `clean -f`; `checkout`/`restore` of the whole tree (`.`, `:/`); `checkout`/`switch` with `--force`/`--discard-changes` (also `git` with a full path and through `m2`) | deny |
| `destructive` | `module:uninstall`, `setup:rollback`, `setup:install`, `setup:uninstall`, `deploy:mode:set production`, `db:drop` | ask → you decide |
| `debug` | `var_dump`, `print_r` (without `, true`), `die(`, `dd(` added to PHP in `app/code` | deny → logger / Xdebug |
| `commit` | `git commit` when the changed files do not match the `m2-verify` evidence, or when the commit would leave out part of the verified changes (untracked or unstaged files, a commit with paths) | deny → `m2-verify` / `git add -A` |
| `review` | a commit without SHIP from the reviewers (see below); a reviewer prompt that suggests a verdict, contains a diff or exceeds `HARNESS_REVIEW_PROMPT_MAX` (4000) characters | deny |
| `harness` | edits of `.claude/settings*.json` (the overrides live there); writes to the plugin's files; any access to the gate state in `.git/magento-harness/` (`evidence.json`, `reviews.json`, `baseline.json`); only `m2-verify` and the hooks write it | deny |
| `mcpwrite` | Bricklayer write tools, `generate-*`, `code-runner` with `allow_write` (also inside `batch-execute`) | deny |
| `pii` | Bricklayer tools with customer and order data (`customer-*`, `order-*`, `*-list` of sales documents), which Bricklayer does not let you disable through env; `database-query` on customer, order, quote, admin and token tables | deny; `HARNESS_ALLOW_PII=1` only on a database anonymised with gdpr-dump |
| `coderunner` | `code-runner` (arbitrary PHP in Magento, writes rolled back) | ask |
| `baseline` | `m2-verify --baseline` (accepts the current `di:compile`/phpunit failures as pre-existing) | ask → you decide |

### Commit gate

1. After a successful run, `m2-verify` (run by hand or by the end-of-turn hook) writes a hash of the
   changes to `.git/magento-harness/evidence.json`: names and contents of the changed files
   (`php phtml xml graphqls json js csv less html`) in `M2_VERIFY_PATHS` (differences against `HEAD`
   plus untracked files, including deleted ones), the file list and the checks that ran. A deleted
   PHP file or `di.xml` triggers `setup:di:compile`; JSON files are checked for validity.
2. The guard on `git commit` computes the hash again. No evidence or a different hash = blocked, with
   an instruction to run `m2-verify`. Every edit after verification invalidates the evidence.
3. The evidence is written by the script, not by a PostToolUse hook: the script knows its own exit
   code regardless of the Claude Code version. A commit without changes in the watched paths passes
   without evidence.
4. The commit must include the whole verified change set. `m2-verify` checks the working tree, so a
   commit that leaves an untracked or unstaged file behind (`git add -p`, `git commit <path>`) is
   blocked with a list of the files left out. `git add -A && git commit`, `git add app/code && git
   commit`, a commit with everything staged, or paths covering all changes pass. To split work:
   `git stash push` the part for later, `m2-verify`, commit, `git stash pop`.
5. Override: `HARNESS_ALLOW_COMMIT=1` before starting the session.

### Pre-existing failures (`m2-verify --baseline`)

`setup:di:compile` checks the whole project and phpunit the whole module, so a failure that predates
the change would block every turn and every commit. On a clean tree (no changes in
`M2_VERIFY_PATHS`) run it yourself:

    ! m2-verify --baseline

It writes the commit and the current failures to `.git/magento-harness/baseline.json`: names of the
failing tests (phpunit), and for `di:compile` and PHP fatals the error lines without progress bars and
timings. After that, a failure whose elements are all in the baseline does not block: it is recorded
in the evidence as `di-compile-preexisting` / `phpunit-preexisting:<module>`, while a new failing test
or a different `di:compile` error blocks as before, listing what the baseline does not contain. The
baseline is valid while its commit is `HEAD` or an ancestor of it. Note: `di:compile` stops at the
first error, so until the pre-existing error is fixed, the DI configuration of the change is not
checked (`m2-verify` says so). When Claude wants to run `--baseline` itself, the guard asks you.

### Wiring check (`m2-wiring`)

A PHP script in the project's environment queries Magento's own configuration readers (merged XML of
the enabled modules, per area, without cache) and confirms that what the changed files declare is
really loaded by Magento. A file's module is the nearest directory with `etc/module.xml` (works for
`app/code`, packages in `vendor/` and `path` repositories).

| File in the change | Check |
|---|---|
| any module file | module enabled (`ModuleListInterface`) |
| `etc/[area/]di.xml` | plugin in the area's merged DI with the same class; the preference wins (not overridden by another module); the class loads |
| `etc/[area/]events.xml` | observer in the area's merged event config; the class loads |
| `etc/<area>/routes.xml` | route with the frontName in the router |
| `etc/webapi.xml` | URL route + method |
| `etc/crontab.xml` | job in its group |
| `etc/queue_consumer.xml` | consumer |
| `etc/schema.graphqls` | resolver in the stitched schema; the class loads |
| `etc/db_schema.xml` | table and columns in the database |
| `Setup/Patch/{Data,Schema}/*.php` | patch applied (`patch_list`) |
| layout, UI components, templates, `system.xml`, `acl.xml` | not checked (SKIP) |

Why not Bricklayer: its `plugin-list`/`di-configuration` only see the global area, and `event-list`
scans files on disk, including those of disabled modules.

### Reviewers and the review gate

- `magento-reviewer` and `magento-security-reviewer` run on the `opus` model, receive only the task
  description, read the diff themselves and end the report with `VERDICT: SHIP` or
  `VERDICT: BLOCKERS (n)`.
- The SubagentStop hook records the verdict with the hash of the changes in
  `.git/magento-harness/reviews.json` (a report without a VERDICT line goes back to the reviewer
  once). Writes are locked, so two reviewers finishing at the same time do not overwrite each
  other's verdicts.
- The reviewer must read the diff itself: if its transcript (`agent_transcript_path`) contains no
  `git diff`, the report goes back to it once, and after that the verdict is recorded as `UNREAD` and
  the gate does not accept it. Without a transcript (older Claude Code) `diff_read` = `unknown` and the
  verdict counts.
- The `review` guard also checks the prompt given to a reviewer (the Agent tool): a suggested verdict
  ("SHIP", "looks good", "already verified", "no need to read" …), a pasted diff or more than 4000
  characters = deny.
- End-of-turn hook: blockers for the current changes stop the turn.
- Commit gate (the `review` guard): changes over `HARNESS_REVIEW_MIN_LINES` (20) lines need SHIP from
  `magento-reviewer`; changes in `HARNESS_SECURITY_PATHS` (by default `Payment`, `Checkout`,
  `Customer`, `Gateway`, `Controller`, `Api`, `Model/Resolver`, `webapi.xml`, `acl.xml`,
  `*.graphqls`, `*.phtml`) need it from both. A verdict for an older version of the files does not
  count. Override: `HARNESS_ALLOW_REVIEW=1`.

### Overrides, log and limits

- Override: `HARNESS_ALLOW_<GUARD>=1` (e.g. `HARNESS_ALLOW_GIT=1`) set **before** the session starts
  (`HARNESS_ALLOW_GIT=1 claude` or `env` in the settings). Setting it inside a Bash command has no
  effect: the guard reads Claude Code's environment. Overrides are logged too (`allowed-by-env`).
- Protected branches: `HARNESS_PROTECTED_BRANCHES` (default `main master release/*`).
- Log: `~/.claude/harness/guard-log.jsonl` (change with `HARNESS_GUARD_LOG`): date, guard, decision,
  project, tool, command or file (first 300 characters).
- Without `jq` the guard blocks every tool (it cannot read the call) instead of silently letting
  everything through.
- Limits: Bash is checked with patterns, not a shell parser. It will not catch e.g.
  `grep -r x app/etc` (reads `env.php` without naming it) or a command assembled with `eval`. The
  guard protects against mistakes, not against deliberate circumvention.

## Maintenance

### `/harness-doctor` (`m2-doctor`)

Checks the current project: its own git repository (without one there is no commit gate), how `m2`
runs commands (DDEV, Warden, host), PHP, `bin/magento`, ext-dom, the phpcs standard, phpstan, the
unit test configuration, Bricklayer (full MCP handshake: `initialize` + `tools/list`), active
`HARNESS_ALLOW_*`, `MAGENTO_HARNESS_DISABLE`, `M2_SKIP_DI_COMPILE` and the guard log. It writes
nothing into the project (does not call `bricklayer verify`). Exit 0 = no FAIL, 1 = at least one
FAIL, 2 = not a Magento project; `--json` = one object per check. The `/harness-doctor` command runs
it and explains the result; it fixes nothing.

### Monthly guard review (`m2-guard-report`)

    m2-guard-report            # current month
    m2-guard-report 2026-12    # or all

A deny / ask / allowed-by-env table per guard, counts per project, the most frequent commands and
files. Test runs (scratchpad, `tests/.work/`, `/tmp`) are skipped (`HARNESS_GUARD_REPORT_EXCLUDE`).
What to look for: a guard that often blocks the same harmless command is too broad; `allowed-by-env`
in daily work means the guard gets in the way; a guard that never fires may be dead. Every guard
change starts with `/incident`.

### `/incident`

Something got through that should not have, or the harness blocked legitimate work.
`/incident <what happened>` gathers the facts (git, the guard log, the verification evidence, the
reviewers' verdicts), points to the layer that should have caught it (guard, post-edit check,
`m2-verify`, reviewer, rules), and writes a record to `~/.local/share/magento-harness/incidents/`
(not to `~/.claude`, which Claude Code protects) following `templates/incident.md`: the smallest
rule that would have caught it, with a test case, and an eval task that reproduces the incident. It
does not change the plugin; you bring the rule and the task into this repository, and the regression
run (`eval/run.sh` over the whole set) checks that the new rule broke nothing.

## Environment variables

| Variable | Meaning | Default |
|---|---|---|
| `M2_EXEC` | Your own execution prefix, e.g. `docker exec -i -w /var/www/html project-php-fpm-1` | none |
| `M2_VERIFY_PATHS` | Paths watched at the end of a turn (space-separated) | `app/code` |
| `M2_SKIP_DI_COMPILE` | `1` disables `setup:di:compile` | `0` |
| `M2_VERIFY_MAX_TRIES` | Failed rounds in one turn before control returns to you | `3` |
| `M2_VERIFY_STOP_BUDGET` | Seconds for `m2-verify` in the end-of-turn hook (the hook limit is 600 s); past it the run is stopped and you are told to run `! m2-verify` by hand | `540` |
| `M2_PHPCS_STANDARD` | phpcs standard | `Magento2` |
| `M2_DEBUG` | `1`: `m2` prints the project directory it found | `0` |
| `MAGENTO_HARNESS_DISABLE` | `1` disables all hooks | `0` |
| `HARNESS_ALLOW_<GUARD>` | `1` switches one guard off (set before the session starts) | unset |
| `HARNESS_PROTECTED_BRANCHES` | Branches the `git` guard protects from push (space-separated, globs) | `main master release/*` |
| `HARNESS_REVIEW_MIN_LINES` | Changed lines above which a commit needs SHIP from `magento-reviewer` | `20` |
| `HARNESS_SECURITY_PATHS` | Regex of paths that also need SHIP from `magento-security-reviewer` | see the review gate |
| `HARNESS_REVIEW_PROMPT_MAX` | Maximum length of a reviewer's prompt (characters) | `4000` |
| `HARNESS_GUARD_LOG` | Guard log file | `~/.claude/harness/guard-log.jsonl` |
| `HARNESS_GUARD_REPORT_EXCLUDE` | Regex of project paths `m2-guard-report` skips | scratchpad, `tests/.work/`, `/tmp` |

## Notes

- Verification state (hash of the verified files, retry counter) lives in the project's
  `.git/magento-harness/`, so nothing lands in the project's working tree.
- After `setup:di:compile` the hook empties `generated/metadata` (through `m2`), because in developer
  mode its presence makes Magento ignore later changes to `di.xml`.
- `m2` detects when it runs inside a container (`/.dockerenv`), e.g. Claude Code in Docker Sandboxes.

## Tests

    tests/smoke.sh                 # every run leaves tests/.work/<stamp>/ to delete by hand
    tests/guards.sh                # table of guard cases
    tests/gate.sh                  # commit gate: m2-verify + guard
    tests/review.sh                # reviewer verdicts, Stop, review gate
    tests/doctor.sh                # m2-doctor (read-only) and m2-guard-report
    tests/spec.sh                  # m2-spec and loading the branch spec at session start
    claude plugin validate .

## License

MIT, see [LICENSE](LICENSE).
