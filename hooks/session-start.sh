#!/usr/bin/env bash
# SessionStart: in a Magento 2 project, put the harness rules into Claude's context
# (a plugin cannot ship CLAUDE.md) and report anything that disables verification.
# Plain stdout of a SessionStart hook is added to the context.

[ -t 0 ] || cat >/dev/null
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
harness_init || exit 0

cat "$HARNESS_PLUGIN_ROOT/context/rules.md"

notes=()
command -v jq >/dev/null 2>&1 || notes+=("jq is not installed on the host: the guards block every tool call (they cannot read it), and the per-edit checks and reviewer verdicts do nothing. Ask the user to install jq.")
if ! harness_git_ok; then
  notes+=("This Magento root is not the top of its own git repository: end-of-turn verification (phpstan, di:compile, unit tests) is OFF. Run the checks yourself with m2 before calling a change done.")
fi
# shellcheck disable=SC2016
if ! "$HARNESS_M2" sh -c 'for b in vendor/bin/bricklayer "$HOME/.bricklayer/vendor/bin/bricklayer"; do [ -x "$b" ] && exit 0; done; exit 1' </dev/null >/dev/null 2>&1; then
  notes+=("The MCP server magento (Bricklayer) is not available here: it is not installed in the project environment, or the container is not running. Use the CLI fallbacks (dev:di:info, config:show). Install: scripts/install-bricklayer.sh in the plugin, then ddev restart.")
fi
if [ -f vendor/bin/phpcs ] && ! "$HARNESS_M2" vendor/bin/phpcs -i </dev/null 2>/dev/null | grep -q "${M2_PHPCS_STANDARD:-Magento2}"; then
  notes+=("phpcs has no ${M2_PHPCS_STANDARD:-Magento2} coding standard installed: coding-standard checks are SKIPPED (per edit and in m2-verify, recorded as phpcs-unavailable). Fix, with the user's approval: m2 composer require --dev magento/magento-coding-standard (it registers the standard).")
fi
[ "${M2_SKIP_DI_COMPILE:-0}" = "1" ] && notes+=("M2_SKIP_DI_COMPILE=1: setup:di:compile is not run automatically.")

if harness_git_ok && spec=$("$HARNESS_PLUGIN_ROOT/bin/m2-spec" show 2>/dev/null); then
  printf '\n## Spec of this branch (agreed with /ticket; the acceptance criteria are the definition of done)\n\n%s\n' "$spec"
fi

if [ "${#notes[@]}" -gt 0 ]; then
  printf '\n## Harness status for this project\n\n'
  printf -- '- %s\n' "${notes[@]}"
fi
exit 0
