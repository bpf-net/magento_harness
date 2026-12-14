# Harness evaluation

Every change to the harness or to Bricklayer goes through the same tasks before it reaches daily
work. The `flows` variant compares the harness with a separate `magento-core` skill (flows, recipes,
patterns), which is not part of this repository.

A custom runner instead of `claude plugin eval`: that one runs each case in an empty, isolated
directory (no Docker, no real project), and its comparison is "with the plugin / without", not
variant A / variant B ([documentation](https://code.claude.com/docs/en/plugin-evals.md)).

## Preparing the eval project (once per project)

1. A separate copy of the project, not the directory you work in: the runner switches branches and
   restores the database. The copy must be the root of its own git repository with a clean tree
   (`vendor/`, `generated/`, `var/`, `pub/static/`, `app/etc/env.php` in `.gitignore`).
2. DDEV running, database after `bin/magento setup:upgrade` at the base commit. Take a snapshot:
   `ddev snapshot --name eval-base` (the name goes into the tasks' `meta.json`).
3. Consent to evaluation: `touch .git/magento-harness/eval-allowed` in the copy. Without it the
   runner refuses.
4. A database anonymised with gdpr-dump if it is a copy of real customer data.

## Example eval project setup

The project path goes into the task's `meta.json` (`project`); `build-commit-task.sh` and
`probe/probe.sh` take it from the `EVAL_PROJECT` variable. A tested layout: a clean Magento 2.4.7
install in its own repository (`main` = installed Magento), DDEV, developer mode, the `eval-allowed`
marker. Integration tests: a separate `magento_integration_tests` database and
`dev/tests/integration/phpunit.xml`; acceptance with reinstallation if tasks have different module
sets and schemas. phpcs: the `Magento2` standard from `magento/magento-coding-standard` in
`require-dev`. If the image's MariaDB client requires TLS that the server does not have, add
`--skip-ssl` in `.ddev/web-build/` (otherwise the test framework's `mariadb-dump` fails).

## Tasks from commit history (`build-commit-task.sh`, `validate-task.sh`)

A closed ticket = a commit with the merged fix in the module's history. Source repositories are only
read.

    eval/build-commit-task.sh --id ID --source REPO --solution COMMIT --dest app/code/Vendor/Module --module Vendor_Module
    # write task.md yourself (the ticket text, without the solution); then:
    eval/validate-task.sh ID       # hidden tests MUST fail on the base state and MUST pass with the real fix

- Base state: branch `eval-base/<id>` with the module as it was before the fix (without `tasks/`),
  module enabled, `setup:upgrade`, DDEV snapshot `<id>`.
- Hidden tests: the `Test/` directory from the fix commit (`hidden/Test`); the files listed in
  `hidden/tests.txt` judge the task (by default the tests changed in the fix). The agent does not see
  them; acceptance copies them into the module after the run.
- No tests in the fix: `--custom-accept` and your own `accept.sh` that checks the behaviour.
- `lib/phpunit9-shim.php`: tests written for PHPUnit 10 / Magento 2.4.8+ run on 2.4.7
  (`#[DataProvider]` → `@dataProvider`; typed test properties → nullable, because the 2.4.7 framework
  resets them in `tearDown`). Applied to the base-state tests and to the hidden tests; it does not
  change what the tests check.
- Validation applies only the changes outside `Test/` from `solution.patch` (the tests come from the
  hidden set).

Tasks built from client code contain that code and the ticket text, so `.gitignore` skips everything
in `eval/tasks/` except `_template/`.

## Flow knowledge probe (`probe/`)

The cheapest comparison of the `harness` and `flows` variants. 12 "where do I hook in" questions
(`probe/questions.json`), reference answers checked against `vendor/magento` 2.4.7-p10; scoring: the
answer contains the required symbols (regex). No edit tools.

    eval/probe/probe.sh --variant harness --runs 2
    eval/probe/probe.sh --variant flows --runs 2

## Task

`eval/tasks/<id>/` (template: `eval/tasks/_template/`):

| File | Contents |
|---|---|
| `task.md` | The ticket text as the developer received it. No known solution. |
| `meta.json` | `project`, `base` (the commit the ticket started from), `ddev_snapshot`, `timeout_s`, `tags`, `source` |
| `accept.sh` | Acceptance check run in the project directory after the run, exit 0 = solved. Prefer behaviour over code shape: a hidden unit test, a service call, `dev:di:info`. Receives `$M2`, `$BASE`, `$HARNESS`. |
| `notes.md` | The known solution and pitfalls, for you when rating; Claude does not see it. |

Selection (aim: 15 tickets from at least 3 projects): plugins, observers, payment or shipping,
GraphQL, admin UI, a production bug. Closed, with a merged solution, solvable in one session.

## Running

    eval/run.sh <task> --variant harness --runs 3 --model opus
    eval/run.sh <task> --variant flows   --runs 3 --model opus
    eval/report.sh                       # markdown table from eval/results/
    eval/rate.sh eval/results/<run> 2 "right direction, missing test"   # after reading diff.patch
    eval/selftest.sh                     # tests the eval pipeline itself on a fake project (cents)

Each run: branch `eval/<task>/<variant>/<time>` from `base`, DDEV snapshot restored, `claude -p` with
the plugin (`--permission-mode acceptEdits`, a tool list for an unattended run, guards active, push
blocked), then measurement and a return to the previous branch. The `eval/*` branches stay for
inspection; delete them yourself. Results: `eval/results/<time>-<task>-<variant>/` (`result.json`,
`claude.json`, `diff.patch`, `accept.log`, `wiring.jsonl`; the directory is in `.gitignore`).

## Variants

| Variant | What | How |
|---|---|---|
| `harness` | the harness alone, `magento-core` hidden | `--settings {"skillOverrides": {"magento-core": "off"}}` (checked: the skill disappears from the list) |
| `flows` | harness + `magento-core` (flows, recipes, patterns) | `skillOverrides` `on` |

A new variant = a file in `eval/variants/` with `claude_args` and `env`.

## Metrics (`result.json`)

| Field | Meaning |
|---|---|
| `accepted` | `accept.sh` passed |
| `committed` | the agent committed (i.e. passed the gate: verification, wiring, review) |
| `left_uncommitted` | files left uncommitted at the end (the runner commits them on the eval branch as a separate commit) |
| `wiring` | `m2-wiring` on the files changed since `base` |
| `reviews` | reviewer verdicts recorded during the run |
| `turns`, `cost_usd`, `tokens`, `duration_ms`, `wall_s` | from the `claude -p --output-format json` result |
| `rating` | your rating of the diff: 1 unusable, 2 needs work, 3 ready to merge |

Caveats: Claude Code's `num_turns` counts turns differently from tool calls (self-test: 2 turns for a
dozen or so calls), so compare variants with each other, not with intuition. `tokens` (`usage`) does
not include subagents; `cost_usd` does. The cost is the client's estimate, not billing.

## Decision rule for flows

Run both variants, at least 3 runs per task (model results vary). Flows stay if they improve
`accepted` or the rating, or cut turns / cost by at least 20%. Otherwise flows do not join the
harness.

## Regression

After every change to the harness or to Bricklayer (`scripts/install-bricklayer.sh`):
`--variant harness` on the whole set, compared with the last report. Every new rule from an incident
gets a task that reproduces that incident.
