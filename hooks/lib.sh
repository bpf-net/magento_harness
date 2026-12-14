# Shared helpers for magento-harness hooks. Source it, do not run it.
#
# The plugin is installed at user scope, so every hook must be a no-op outside a
# Magento 2 project. Call `harness_init || exit 0` first.

# Magento root: CLAUDE_PROJECT_DIR when it holds bin/magento, otherwise nearest parent of $PWD that does.
harness_find_root() {
  local d
  for d in "${CLAUDE_PROJECT_DIR:-}" "$PWD"; do
    [ -n "$d" ] || continue
    while [ "$d" != "/" ] && [ -n "$d" ]; do
      if [ -f "$d/bin/magento" ] && [ -f "$d/app/etc/di.xml" ]; then
        printf '%s\n' "$d"
        return 0
      fi
      d=$(dirname "$d")
    done
  done
  return 1
}

# Sets HARNESS_ROOT, HARNESS_M2 and cds into the Magento root. Fails when the hook should do nothing.
harness_init() {
  [ "${MAGENTO_HARNESS_DISABLE:-0}" = "1" ] && return 1
  HARNESS_ROOT=$(harness_find_root) || return 1
  HARNESS_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
  HARNESS_M2="$HARNESS_PLUGIN_ROOT/bin/m2"
  export CLAUDE_PROJECT_DIR="$HARNESS_ROOT"
  cd "$HARNESS_ROOT" || return 1
}

# True when the Magento root is the top of its own git repository. End-of-turn verification
# relies on git to find changed files; inside an umbrella repo it would see the whole tree.
harness_git_ok() {
  local top
  top=$(git rev-parse --show-toplevel 2>/dev/null) || return 1
  [ "$(cd "$top" && pwd -P)" = "$(pwd -P)" ]
}

# File types the change set is made of: what the checks read, plus what they cannot check but a commit
# still ships (module composer.json, db_schema_whitelist.json, JS, translations, styles).
HARNESS_WATCH_EXT='php|phtml|xml|graphqls|json|js|csv|less|html'

# Changed files under M2_VERIFY_PATHS (default app/code), relative to the Magento root: differs from
# HEAD (staged or not) + untracked. Deleted files are included: removing a class or a declaration is a
# change that must be verified too (callers check [ -f ] before reading a file). Needs harness_git_ok.
harness_changed_files() {
  local -a paths
  read -ra paths <<<"${M2_VERIFY_PATHS:-app/code}"
  {
    if git rev-parse --verify -q HEAD >/dev/null; then
      git diff --name-only --relative HEAD -- "${paths[@]}"
    else
      git ls-files --cached -- "${paths[@]}"
    fi
    git ls-files --others --exclude-standard -- "${paths[@]}"
  } | grep -E "\.(${HARNESS_WATCH_EXT})\$" | sort -u
}

# Fingerprint of a change set: file names + contents (a deleted file counts as a marker). Same input -> same hash.
harness_state_hash() {
  local f
  {
    printf '%s\n' "$@"
    for f in "$@"; do
      if [ -f "$f" ]; then cat -- "$f"; else printf '\0deleted:%s\0' "$f"; fi
    done
  } | sha1sum | cut -d' ' -f1
}

# Lines added + removed in the given changed files (new files count whole, deleted files by their HEAD size).
harness_change_lines() {
  local f n total=0 head=0
  git rev-parse --verify -q HEAD >/dev/null && head=1
  for f in "$@"; do
    if [ "$head" = 1 ] && git cat-file -e "HEAD:$f" 2>/dev/null; then
      n=$(git diff --numstat HEAD -- "$f" | awk '{s += $1 + $2} END {print s + 0}')
    elif [ -f "$f" ]; then
      n=$(wc -l < "$f")
    else
      n=0
    fi
    total=$((total + n))
  done
  echo "$total"
}

# Line ranges the change added or modified, "file<TAB>start<TAB>end" per range, against HEAD; a file
# new to HEAD counts whole. Every existing file also gets an empty range "file<TAB>0<TAB>-1", so a file
# whose change only removed lines is still known.
harness_changed_ranges() {
  local f head=0
  git rev-parse --verify -q HEAD >/dev/null && head=1
  for f in "$@"; do
    [ -f "$f" ] || continue
    printf '%s\t0\t-1\n' "$f"
    if [ "$head" = 1 ] && git cat-file -e "HEAD:$f" 2>/dev/null; then
      git diff -U0 HEAD -- "$f" | awk -v f="$f" '/^@@ / {
        split($3, a, ","); s = substr(a[1], 2) + 0; n = (a[2] == "" ? 1 : a[2] + 0)
        if (n > 0) printf "%s\t%d\t%d\n", f, s, s + n - 1 }'
    else
      printf '%s\t1\t999999999\n' "$f"
    fi
  done
}

# phpcs output (emacs report) reduced to what the change introduced: a violation is dropped only when it
# is in one of the given files on a line the change did not add or modify. Anything else (other paths,
# phpcs's own errors) is kept. Touching a legacy file must not force fixing all of it (no drive-by
# refactoring). Limit: a violation the change causes on an untouched line (e.g. a `use` left unused) is
# not reported. $1 = phpcs output, the rest = the checked files.
harness_phpcs_new_only() {
  local out=$1; shift
  awk -F'\t' '
    NR == FNR { r[$1] = r[$1] " " $2 ":" $3; next }
    $0 == "" { next }
    {
      if (match($0, /^[^:]+:[0-9]+:[0-9]+: /)) {
        split(substr($0, 1, RLENGTH - 2), p, ":"); path = p[1]; line = p[2] + 0
        for (f in r) {
          if (path == f || substr(path, length(path) - length(f)) == "/" f) {
            keep = 0; m = split(r[f], rs, " ")
            for (i = 1; i <= m; i++) { split(rs[i], b, ":"); if (line >= b[1] + 0 && line <= b[2] + 0) keep = 1 }
            if (!keep) next
          }
        }
      }
      print
    }' <(harness_changed_ranges "$@") <(printf '%s\n' "$out")
}

# Changed files that need the security reviewer (payments, customer data, checkout, controllers, APIs,
# templates: .phtml output is where XSS happens).
HARNESS_SECURITY_PATHS_DEFAULT='/(Payment|Checkout|Customer|Gateway|Controller|Api)/|/Model/Resolver/|etc/(webapi|acl)\.xml$|\.graphqls$|\.phtml$'
harness_security_files() {
  printf '%s\n' "$@" | grep -E "${HARNESS_SECURITY_PATHS:-$HARNESS_SECURITY_PATHS_DEFAULT}"
}

# True when phpcs failed because the coding standard is not installed (exit 3 + phpcs's own message),
# as opposed to finding violations (exit 1/2). $1 = exit code, $2 = output.
harness_phpcs_env_error() {
  [ "$1" = 3 ] && grep -q 'coding standard is not installed' <<<"$2"
}

# Bricklayer tools that write data or generate code. One list for both layers that switch them off:
# bin/m2-mcp (Bricklayer's own *_ENABLED=false) and hooks/guard.sh (mcpwrite).
HARNESS_BRICKLAYER_WRITE_TOOLS='product-create product-update product-delete product-stock-update product-media-add
  product-link-set category-create category-update category-delete category-assign-products
  order-create order-cancel order-hold order-unhold order-add-comment invoice-create shipment-create
  shipment-track-add creditmemo-create customer-create customer-update customer-delete
  customer-address-create customer-address-update customer-address-delete
  generate-module generate-model generate-controller generate-api'

# Per-project state kept inside .git, so nothing lands in the client's working tree.
# Runs a command while holding a lock directory: mkdir is atomic everywhere, flock is not on macOS.
# A lock older than a minute is a leftover of a killed process and is taken over. Fails after ~10 s.
harness_locked() { # lockdir command...
  local lock=$1 i rc; shift
  for ((i = 0; i < 100; i++)); do
    if mkdir "$lock" 2>/dev/null; then
      "$@"; rc=$?
      rmdir "$lock" 2>/dev/null
      return $rc
    fi
    if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
      rmdir "$lock" 2>/dev/null; continue
    fi
    sleep 0.1
  done
  return 1
}

harness_state_dir() {
  local gd
  gd=$(git rev-parse --absolute-git-dir 2>/dev/null) || return 1
  mkdir -p "$gd/magento-harness" && printf '%s\n' "$gd/magento-harness"
}
