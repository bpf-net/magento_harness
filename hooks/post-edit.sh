#!/usr/bin/env bash
# PostToolUse (Edit|Write): cheap, per-file checks right after every edit.
#   *.php / *.phtml -> php -l, then phpcs (Magento2 standard) if installed, on lines changed against HEAD
#   *.xml           -> well-formedness
# Exit 2 = the findings are shown to Claude, which fixes them in the same turn.

input=$(cat)
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
harness_init || exit 0
command -v jq >/dev/null 2>&1 || exit 0

file=$(jq -r '.tool_input.file_path // empty' <<<"$input")
[ -n "$file" ] || exit 0

root="$HARNESS_ROOT"
rel="${file#"$root"/}"
case "$rel" in /*) exit 0 ;; esac      # outside the project
[ -f "$rel" ] || exit 0                # deleted
case "$rel" in vendor/*|generated/*|pub/static/*|var/*) exit 0 ;; esac

m2="$HARNESS_M2"
problems=""

case "$rel" in
  *.php|*.phtml)
    if ! out=$("$m2" php -l "$rel" 2>&1); then
      problems="php -l failed:
$out"
    elif [ -f vendor/bin/phpcs ]; then
      # Every error, but only warnings Magento rates 8+ (keeps the noise down).
      out=$("$m2" vendor/bin/phpcs --standard="${M2_PHPCS_STANDARD:-Magento2}" \
            --error-severity=1 --warning-severity=8 -q --report=emacs "$rel" 2>&1)
      rc=$?
      # A missing standard is an environment problem (session-start reports it), not the edit's fault.
      if [ "$rc" != 0 ] && ! harness_phpcs_env_error "$rc" "$out"; then
        # In its own git repo, only violations on lines changed against HEAD count: touching a legacy
        # file must not force fixing all of it.
        harness_git_ok && out=$(harness_phpcs_new_only "$out" "$rel")
        [ -n "$out" ] && problems="phpcs (${M2_PHPCS_STANDARD:-Magento2}):
$(head -n 40 <<<"$out")"
      fi
    fi
    ;;
  *.xml)
    # Exit 3 = this PHP has no ext-dom (cannot check), never reported as an XML error.
    out=$("$m2" php -r '
        if (!class_exists("DOMDocument")) { exit(3); }
        libxml_use_internal_errors(true);
        $d = new DOMDocument();
        if (!$d->load($argv[1])) {
            foreach (libxml_get_errors() as $e) {
                fwrite(STDERR, "line {$e->line}: " . trim($e->message) . PHP_EOL);
            }
            exit(1);
        }' "$rel" 2>&1)
    rc=$?
    if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then
      problems="XML is not well-formed:
$out"
    fi
    ;;
esac

if [ -n "$problems" ]; then
  printf '%s: %s\n' "$rel" "$problems" >&2
  exit 2
fi
exit 0
