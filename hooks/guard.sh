#!/usr/bin/env bash
# PreToolUse guard: rules whose violation is costly are enforced here, not left to the prompt.
#
#   id           blocks                                                       decision
#   runtime      bare bin/magento, php, composer, vendor/bin/*, magerun        deny  -> use m2
#   secrets      env.php, auth.json, .env, *.sql[.gz], var/backups/            deny
#   core         edits in vendor/, generated/, pub/static/, var/;              deny  -> plugin / patch
#                rm of vendor/ or app/etc/
#   git          push to protected branches, push --force/--all/--mirror,      deny
#                reset --hard, clean -f, checkout/restore of the whole tree,
#                checkout/switch --force
#   commit       git commit when the changed files do not match the evidence   deny  -> m2-verify
#                recorded by bin/m2-verify
#   review       git commit of a change set over HARNESS_REVIEW_MIN_LINES      deny  -> reviewer
#                (20) lines, or touching HARNESS_SECURITY_PATHS, without
#                VERDICT: SHIP from magento-reviewer (+ magento-security-reviewer)
#                from a run that read the diff itself; a reviewer prompt that
#                steers the verdict, pastes a diff or exceeds
#                HARNESS_REVIEW_PROMPT_MAX (4000) characters
#   destructive  module:uninstall, setup:rollback, setup:install/uninstall,    ask   -> the user decides
#                deploy:mode:set production, db:drop
#   debug        var_dump / print_r / die( / dd( added to app/code PHP         deny  -> logger / Xdebug
#   harness      edits to Claude Code settings files (they carry the           deny
#                overrides below), to the plugin's own files, and any touch of
#                the gate's state (.git/magento-harness: evidence, reviews,
#                baseline), which only m2-verify and the hooks write
#   mcpwrite     Bricklayer write tools and generate-*, code-runner with       deny
#                allow_write (also inside batch-execute)
#   pii          Bricklayer customer / order / invoice / shipment / creditmemo deny  -> only on an
#                data tools; database-query on customer, order, quote, admin   anonymised DB
#                user, token tables
#   coderunner   Bricklayer code-runner                                        ask
#   baseline     m2-verify --baseline (accepts the current di:compile/phpunit  ask   -> the user decides
#                failures as pre-existing)
#
# Override: HARNESS_ALLOW_<ID>=1 (e.g. HARNESS_ALLOW_GIT=1), read from Claude Code's own environment,
# so it must be set before the session starts; setting it inside a Bash command has no effect.
# Protected branches: HARNESS_PROTECTED_BRANCHES (default "main master release/*").
# Every decision is appended to ${HARNESS_GUARD_LOG:-~/.claude/harness/guard-log.jsonl}.

input=$(cat)
# shellcheck source=lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
harness_init || exit 0
# Without jq the tool call cannot be read, so no guard could run: block (fail closed) instead of
# letting everything through unnoticed. Exit 2 = the call is blocked, stderr goes to Claude.
if ! command -v jq >/dev/null 2>&1; then
  echo "[magento-harness guard] jq is not installed on the host, so the guards cannot check this tool call; it is blocked. Ask the user to install jq (e.g. 'sudo apt install jq'), or to start the session with MAGENTO_HARNESS_DISABLE=1." >&2
  exit 2
fi

tool=$(jq -r '.tool_name // empty' <<<"$input")
root="$HARNESS_ROOT"

# ---------------------------------------------------------------- helpers

decide() { # id decision reason subject
  local id=$1 decision=$2 reason=$3 subject=$4 var log
  var="HARNESS_ALLOW_$(tr '[:lower:]' '[:upper:]' <<<"$id")"
  if [ "${!var:-0}" = "1" ]; then
    decision="allowed-by-env"
  fi
  log="${HARNESS_GUARD_LOG:-$HOME/.claude/harness/guard-log.jsonl}"
  mkdir -p "$(dirname "$log")" 2>/dev/null
  jq -nc --arg ts "$(date -u +%FT%TZ)" --arg guard "$id" --arg decision "$decision" \
     --arg project "$root" --arg tool "$tool" --arg subject "${subject:0:300}" \
     '{ts:$ts, guard:$guard, decision:$decision, project:$project, tool:$tool, subject:$subject}' \
     >>"$log" 2>/dev/null
  [ "$decision" = "allowed-by-env" ] && return 0
  jq -n --arg d "$decision" --arg r "[magento-harness guard: $id] $reason" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse", permissionDecision:$d, permissionDecisionReason:$r}}'
  exit 0
}

# Path relative to the Magento root, or empty when the path is outside it.
relpath() {
  local p=$1
  case "$p" in
    "") return ;;
    /*) ;;
    *) p="$PWD/$p" ;;
  esac
  case "$p" in
    "$root"/*) printf '%s\n' "${p#"$root"/}" ;;
  esac
}

is_secret_path() { # any path
  local p=$1 base=${1##*/}
  case "$p" in */app/etc/env.php|app/etc/env.php|*/var/backups/*|var/backups/*) return 0 ;; esac
  case "$base" in auth.json|.env|*.sql|*.sql.gz) return 0 ;; esac
  return 1
}

is_settings_path() {
  case "$1" in */.claude/settings.json|*/.claude/settings.local.json|.claude/settings.json|.claude/settings.local.json) return 0 ;; esac
  return 1
}

# The gate's state (.git/magento-harness) and the plugin's code: what the gates trust must not be
# writable by the session they gate.
is_harness_path() { # any path
  local p=$1 gd pr
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  p=$(realpath -m -- "$p" 2>/dev/null || printf '%s' "$p")
  gd=$(git rev-parse --absolute-git-dir 2>/dev/null)
  if [ -n "$gd" ]; then
    gd=$(realpath -m -- "$gd" 2>/dev/null || printf '%s' "$gd")
    [[ "$p" == "$gd/magento-harness" || "$p" == "$gd/magento-harness/"* ]] && return 0
  fi
  [[ "$p" == "$root/"* ]] && return 1   # the project itself (its tests may sit under a plugin checkout)
  pr=$(realpath -m -- "$HARNESS_PLUGIN_ROOT" 2>/dev/null || printf '%s' "$HARNESS_PLUGIN_ROOT")
  [[ "$p" == "$pr/"* ]] && return 0
  [[ "$p" == */.claude/plugins/* ]] && return 0
  return 1
}
HARNESS_STATE_RE='(^|[^A-Za-z0-9_.-])(evidence|reviews|baseline)\.json|magento-harness/(tries|reviews\.lock)|\.git/magento-harness|git-dir.*magento-harness'
WRITE_CMDS_RE='sed[[:space:]]+(-[a-zA-Z]*i|--in-place)|perl[[:space:]]+-[a-zA-Z]*i|(^|[[:space:]/])(tee|cp|mv|rm|ln|install|truncate|touch|chmod|rsync|patch)[[:space:]]'
# Targets of output redirections (`> f`, `>> "f"`, `2> f`), not `2>&1`.
redir_targets() {
  grep -oE '[0-9]*>>?[[:space:]]*["'\'']?[^&[:space:]"'\'';|<>()]+' <<<"$1" | sed -E 's/^[0-9]*>>?[[:space:]]*["'\'']?//'
}
is_plugin_text() { # paths inside the project do not count, even when it sits under a plugin checkout
  local t=${1//"$root"/}
  grep -qF -- "$HARNESS_PLUGIN_ROOT/" <<<"$t" || grep -qE '\.claude/plugins/' <<<"$t"
}

# Split a shell command into simple commands, one per line. Splits on ; | & ( ) { } and newlines outside
# quotes, and on $( ` ) also inside double quotes (they run there too). Single-quoted text stays whole, so
# `m2 sh -c 'cd x && php y'` is one command; shell_c / check_bash look inside it. Here-document bodies are
# data, not commands, and are skipped (a long `m2-spec save <<'EOF'` would otherwise outlast the hook timeout).
segments() {
  awk -v RS='\001' '
    function out() { gsub(/\n/, " ", seg); sub(/^[[:space:]]+/, "", seg); if (seg != "") print seg; seg = "" }
    {
      s = $0; n = length(s); seg = ""; q = ""; nd = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q == "\047") { if (c == "\047") q = ""; seg = seg c; continue }
        if (c == "\\" && i < n) { seg = seg c substr(s, i + 1, 1); i++; continue }
        if (c == "$" && substr(s, i + 1, 1) == "(") { out(); i++; continue }
        if (c == "`" || c == ")") { out(); continue }
        if (q == "\"") { if (c == "\"") q = ""; seg = seg c; continue }
        if (c == "\047" || c == "\"") { q = c; seg = seg c; continue }
        if (substr(s, i, 3) == "<<<") { seg = seg "<<<"; i += 2; continue }
        if (substr(s, i, 2) == "<<") {
          # here-document: remember its delimiter, skip its body after the end of this line
          j = i + 2; tabs = 0
          if (substr(s, j, 1) == "-") { tabs = 1; j++ }
          while (substr(s, j, 1) ~ /[ \t]/) j++
          d = ""; qc = substr(s, j, 1)
          if (qc == "\047" || qc == "\"") {
            j++; while (j <= n && substr(s, j, 1) != qc) { d = d substr(s, j, 1); j++ }; j++
          } else {
            while (j <= n && substr(s, j, 1) !~ /[ \t\n;|&<>()]/) { c2 = substr(s, j, 1); if (c2 != "\\") d = d c2; j++ }
          }
          if (d != "") { nd++; dl[nd] = d; dt[nd] = tabs }
          seg = seg "<<" d; i = j - 1; continue
        }
        if (c == "\n" && nd > 0) {
          out()
          for (k = 1; k <= nd; k++) {
            while (i < n) {
              e = index(substr(s, i + 1), "\n"); line = e ? substr(s, i + 1, e - 1) : substr(s, i + 1)
              i = e ? i + e : n
              if (dt[k]) sub(/^\t+/, "", line)
              if (line == dl[k]) break
            }
          }
          nd = 0; continue
        }
        if (index(";|&({}\n", c)) { out(); continue }
        seg = seg c
      }
      out()
    }' <<<"$1"
}

# Strips wrappers that run their arguments as a command (env, sudo, xargs, timeout, nice, ...), with their
# options and leading VAR=value words, so `/usr/bin/env FOO=1 xargs -n 1 php` is checked as `php`.
unwrap() {
  local -a w; read -ra w <<<"$1"
  local i=0 n=${#w[@]} b
  while [ $i -lt $n ]; do
    if [[ "${w[$i]}" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; then i=$((i+1)); continue; fi
    b=${w[$i]##*/}
    [ "$b" = command ] && [[ "${w[$((i+1))]:-}" == -[vV] ]] && break   # `command -v php` only looks php up
    case "$b" in
      sudo|time|exec|command|nohup|nice|ionice|stdbuf|env|xargs|timeout|then|do|else|'!') ;;
      *) break ;;
    esac
    i=$((i+1))
    while [ $i -lt $n ] && [[ "${w[$i]}" == -* ]]; do
      case "$b:${w[$i]}" in
        xargs:-[nILPdsEa]|nice:-n|ionice:-[cnp]|sudo:-[ugChpr]|timeout:-[sk]|env:-[uCS]|stdbuf:-[ioe]) i=$((i+2)) ;;
        *) i=$((i+1)) ;;
      esac
    done
    [ "$b" = timeout ] && i=$((i+1))   # the duration
  done
  printf '%s\n' "${w[*]:$i}"
}

# The command string of `bash|sh|zsh|dash|ksh [opts] -c '<command>'`, one level of quotes removed.
shell_c() {
  [[ "$1" =~ ^[^[:space:]]+([[:space:]]+-[A-Za-z]+)*[[:space:]]+-[A-Za-z]*c[A-Za-z]*[[:space:]]+(.+)$ ]] || return 1
  local c=${BASH_REMATCH[2]}
  case "$c" in \'*|\"*) c=${c:1} ;; esac
  case "$c" in *\'|*\") c=${c%?} ;; esac
  printf '%s\n' "$c"
}

# Words of one simple command, one per line, quotes removed (`-m "fix it"` is two words, not three).
qwords() {
  awk -v RS='\001' '
    {
      s = $0; n = length(s); w = ""; q = ""; has = 0
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q != "") { if (c == q) q = ""; else w = w c; continue }
        if (c == "\047" || c == "\"") { q = c; has = 1; continue }
        if (c == "\\" && i < n) { w = w substr(s, i + 1, 1); has = 1; i++; continue }
        if (c ~ /[ \t\n]/) { if (has || w != "") print w; w = ""; has = 0; continue }
        w = w c; has = 1
      }
      if (has || w != "") print w
    }' <<<"$1"
}

# Whole-tree pathspecs: `git checkout .` and the like discard every uncommitted change.
whole_tree() { case "$1" in .|./|:/|'*'|'./*'|':/*'|"$root"|"$root/") return 0 ;; esac; return 1; }

protected_branch() { # branch
  local b=$1 pat pats
  [ -n "$b" ] || return 1
  read -ra pats <<<"${HARNESS_PROTECTED_BRANCHES:-main master release/*}"   # read -a: no pathname expansion
  for pat in "${pats[@]}"; do
    # shellcheck disable=SC2053
    [[ "$b" == $pat ]] && return 0
  done
  return 1
}

# Set by a `git add` earlier in the same command line (`git add -A && git commit`): what it stages.
staged_by_add=""   # all | tracked
added_paths=()     # pathspecs of a partial `git add`

# True when pathspec $2 covers changed file $1 (relative to the Magento root).
covers() {
  local f=$1 p=$2
  whole_tree "$p" && return 0
  p=${p#"$root"/}; p=${p#./}; p=${p%/}
  [ "$f" = "$p" ] || [[ "$f" == "$p"/* ]]
}

note_add() { # words after `git add`
  local a p any=0 cover=1 f
  local -a paths=() files
  for a in "$@"; do
    case "$a" in
      -A|--all) staged_by_add=all; return ;;
      -u|--update) [ -z "$staged_by_add" ] && staged_by_add=tracked ;;
      --) ;;
      -*) ;;
      *) paths+=("$a") ;;
    esac
  done
  [ "${#paths[@]}" -gt 0 ] || return
  added_paths+=("${paths[@]}")
  mapfile -t files < <(harness_changed_files)
  for f in "${files[@]}"; do
    any=0
    for p in "${paths[@]}"; do covers "$f" "$p" && { any=1; break; }; done
    [ "$any" = 1 ] || { cover=0; break; }
  done
  [ "$cover" = 1 ] && staged_by_add=all
}

# The commit must take the whole verified change set: m2-verify checked the working tree, so an
# unstaged or untracked file left out (git add -p, a pathspec commit) means committing something
# nobody verified. $1 = the command, the rest = the words after `commit`.
check_commit_scope() {
  local cmd=$1; shift
  local all=0 i=0 a c j paths_given=0 n=$#
  local -a w=("$@") paths=() files unstaged untracked left=()
  while [ $i -lt $n ]; do
    a=${w[$i]}
    case "$a" in
      --) paths+=("${w[@]:$((i+1))}"); break ;;
      -a|--all) all=1 ;;
      -m|-F|-C|-c|-t|--message|--file|--reuse-message|--reedit-message|--template|--author|--date|--cleanup|--fixup|--squash|--trailer)
        i=$((i+1)) ;;
      --pathspec-from-file*) paths+=("<pathspec-from-file>") ;;
      --*) ;;
      -?*)
        for ((j = 1; j < ${#a}; j++)); do
          c=${a:$j:1}
          case "$c" in
            a) all=1 ;;
            [mFCct]) [ $((j + 1)) -eq ${#a} ] && i=$((i+1)); break ;;
          esac
        done ;;
      *) paths+=("$a") ;;
    esac
    i=$((i+1))
  done
  [ "${#paths[@]}" -gt 0 ] && paths_given=1
  [ "$staged_by_add" = all ] && return 0
  mapfile -t files < <(harness_changed_files)
  mapfile -t untracked < <(git ls-files --others --exclude-standard -- "${files[@]}" 2>/dev/null)
  mapfile -t unstaged < <(git diff --name-only -- "${files[@]}" 2>/dev/null)
  local f p in
  in_any() { local x; for x in "${@:2}"; do covers "$1" "$x" && return 0; done; return 1; }
  if [ "$paths_given" = 1 ]; then
    # `git commit <paths>` commits those tracked paths as they are in the working tree, and nothing else.
    for f in "${files[@]}"; do
      if printf '%s\n' "${untracked[@]}" | grep -qxF -- "$f"; then
        in_any "$f" "${added_paths[@]}" || left+=("$f (untracked)")
      elif ! in_any "$f" "${paths[@]}"; then
        left+=("$f (not in the commit's paths)")
      fi
    done
  else
    for f in "${untracked[@]}"; do in_any "$f" "${added_paths[@]}" || left+=("$f (untracked)"); done
    if [ "$all" = 0 ] && [ "$staged_by_add" != tracked ]; then
      for f in "${unstaged[@]}"; do in_any "$f" "${added_paths[@]}" || left+=("$f (not staged)"); done
    fi
  fi
  [ "${#left[@]}" -eq 0 ] && return 0
  decide commit deny "This commit would leave out part of the verified change set: $(printf '%s, ' "${left[@]:0:5}" | sed 's/, $//')$([ "${#left[@]}" -gt 5 ] && echo ", ..."). m2-verify checked the whole working tree, so a partial commit is unverified. Commit all of it (git add -A ${M2_VERIFY_PATHS:-app/code} && git commit ...). To split the work: git stash push the part that waits, run m2-verify, commit, git stash pop." "$cmd"
}

# Commit gate: the change set being committed must match the evidence m2-verify recorded.
check_commit() {
  harness_git_ok || return 0          # umbrella repo: verification is off, session-start says so
  local -a files
  mapfile -t files < <(harness_changed_files)
  [ "${#files[@]}" -gt 0 ] || return 0
  local hash ev state
  hash=$(harness_state_hash "${files[@]}")
  state=$(harness_state_dir) || return 0
  ev=$(jq -r '.hash // empty' "$state/evidence.json" 2>/dev/null)
  if [ "$hash" != "$ev" ]; then
    if [ -z "$ev" ]; then
      decide commit deny "No verification evidence for the ${#files[@]} changed files. Run 'm2-verify', fix what it reports, then commit." "$1"
    fi
    decide commit deny "Files changed after the last successful verification. Run 'm2-verify' again, then commit." "$1"
  fi
  check_commit_scope "$@"
  check_review "$1" "$hash" "$state" "${files[@]}"
}

# Review gate: a non-trivial change set needs VERDICT: SHIP from magento-reviewer for exactly this
# change set; one touching payments / customer data / APIs also from magento-security-reviewer.
check_review() {
  local cmd=$1 hash=$2 state=$3; shift 3
  local -a need=() sec
  local lines a v
  lines=$(harness_change_lines "$@")
  mapfile -t sec < <(harness_security_files "$@")
  [ "$lines" -gt "${HARNESS_REVIEW_MIN_LINES:-20}" ] && need+=("magento-reviewer")
  [ "${#sec[@]}" -gt 0 ] && need+=("magento-reviewer" "magento-security-reviewer")
  for a in $(printf '%s\n' "${need[@]}" | sort -u); do
    v=$(jq -r --arg a "magento-harness:$a" --arg h "$hash" \
        '.[$a] | if . == null then "none" elif .hash != $h then "stale" else .verdict end' "$state/reviews.json" 2>/dev/null)
    case "${v:-none}" in
      SHIP) ;;
      BLOCKERS) decide review deny "$a reported blockers for this change set. Fix them, run m2-verify, run $a again, then commit." "$cmd" ;;
      UNREAD) decide review deny "The $a run never looked at the diff (no git diff in its transcript), so its verdict does not count. Run $a again with the task description only; it reads the diff itself." "$cmd" ;;
      stale) decide review deny "The $a verdict is for an older version of these files. Run the $a subagent again (task description only), then commit." "$cmd" ;;
      *) decide review deny "This change set ($lines changed lines${sec:+, touches ${sec[0]}}) needs a review. Run the $a subagent with the task description, then commit." "$cmd" ;;
    esac
  done
}

check_git() { # one simple command starting with git
  local -a w; read -ra w <<<"$1"
  local i=1 sub="" cdir="$root"
  while [ $i -lt ${#w[@]} ]; do
    case "${w[$i]}" in
      -C) cdir="${w[$((i+1))]}"; i=$((i+2)) ;;
      -c|--git-dir|--work-tree|--namespace) i=$((i+2)) ;;
      -*) i=$((i+1)) ;;
      *) sub="${w[$i]}"; i=$((i+1)); break ;;
    esac
  done
  local -a rest=("${w[@]:$i}") qrest
  case "$sub" in
    commit)
      mapfile -t qrest < <(qwords "$1"); qrest=("${qrest[@]:$((i))}")
      check_commit "$1" "${qrest[@]}" ;;
    add)
      mapfile -t qrest < <(qwords "$1"); note_add "${qrest[@]:$((i))}" ;;
    reset)
      [[ " ${rest[*]} " == *" --hard "* ]] && \
        decide git deny "git reset --hard discards work. Use git stash, or ask the user to run it." "$1"
      ;;
    clean)
      local a
      for a in "${rest[@]}"; do
        case "$a" in
          --force|-[!-]*) [[ "$a" == --force || "$a" == *f* ]] && decide git deny "git clean -f deletes untracked files (with -x also ignored ones: app/etc/env.php, vendor/, generated/). Remove the specific files you created, or ask the user." "$1" ;;
        esac
      done
      ;;
    checkout|switch|restore)
      local a whole=0 force=0 staged=0 worktree=0
      for a in "${rest[@]}"; do
        case "$a" in
          -f|--force|--discard-changes) force=1 ;;
          -S|--staged) staged=1 ;;
          -W|--worktree) worktree=1 ;;
          *) whole_tree "$a" && whole=1 ;;
        esac
      done
      [ "$sub" = restore ] && [ "$staged" = 1 ] && [ "$worktree" = 0 ] && whole=0   # only unstages
      [ "$sub" = restore ] && force=0
      if [ "$whole" = 1 ] || [ "$force" = 1 ]; then
        decide git deny "git $sub of the whole tree or with --force discards all uncommitted work. Revert the specific files you changed (git restore <file>), or ask the user." "$1"
      fi
      ;;
    push)
      local a refs=() force=0
      for a in "${rest[@]}"; do
        case "$a" in
          --force|-f|--force-with-lease|--force-with-lease=*|--force-if-includes|--mirror|--all|--delete|-d) force=1 ;;
          -*) ;;
          *) refs+=("$a") ;;
        esac
      done
      [ $force = 1 ] && decide git deny "Force, mirror, --all and delete pushes are not allowed. Push the ticket branch normally." "$1"
      local r dst
      for r in "${refs[@]:1}"; do
        [[ "$r" == +* ]] && decide git deny "Force-push refspec ($r) is not allowed." "$1"
        dst=${r##*:}; dst=${dst#refs/heads/}
        [ "$dst" = HEAD ] && dst=$(git -C "$cdir" rev-parse --abbrev-ref HEAD 2>/dev/null)
        protected_branch "$dst" && decide git deny "Pushing to protected branch '$dst' is not allowed. Push to the ticket branch." "$1"
      done
      if [ ${#refs[@]} -le 1 ]; then
        dst=$(git -C "$cdir" rev-parse --abbrev-ref HEAD 2>/dev/null)
        protected_branch "$dst" && decide git deny "The current branch '$dst' is protected. Push to the ticket branch." "$1"
      fi
      ;;
  esac
}

check_bash() { # command [1 = already inside the project's PHP environment (after m2)]
  local cmd=$1 in_env=${2:-0} s first base inner w
  # secrets: anywhere in the command line
  if grep -qE '(^|[[:space:]/"'\''=<>])(env\.php|auth\.json|\.env|[^[:space:]"'\'']*\.sql(\.gz)?|var/backups/?)([[:space:]"'\'';|&)<>]|$)' <<<"$cmd"; then
    decide secrets deny "The command touches a secrets file (env.php, auth.json, .env, SQL dump or var/backups). For config values use 'm2 bin/magento config:show <path>'; for credentials ask the user." "$cmd"
  fi
  # harness: settings files carry the guard overrides
  if grep -qE '\.claude/settings(\.local)?\.json' <<<"$cmd" && grep -qE '(>|sed[[:space:]]+(-[a-zA-Z]*i|--in-place)|perl[[:space:]]+-[a-zA-Z]*i|(^|[[:space:]])(tee|cp|mv|rm|ln)[[:space:]])' <<<"$cmd"; then
    decide harness deny "Claude Code settings files are not edited from a session; ask the user." "$cmd"
  fi
  if grep -qE "$HARNESS_STATE_RE" <<<"$cmd"; then
    decide harness deny "The verification state (.git/magento-harness: evidence, reviews, baseline) is written only by m2-verify and the harness hooks. Run m2-verify or the reviewer instead; m2-doctor shows the last verification." "$cmd"
  fi
  if is_plugin_text "$cmd" && { grep -qE "$WRITE_CMDS_RE" <<<"$cmd" || is_plugin_text "$(redir_targets "$cmd")"; }; then
    decide harness deny "The harness plugin's files are not edited from a session it guards; ask the user." "$cmd"
  fi
  while IFS= read -r s; do
    s=$(unwrap "$s")
    [ -n "$s" ] || continue
    first=${s%%[[:space:]]*}
    base=${first##*/}
    case "$base" in
      m2)
        # m2 runs PHP-side commands where they belong, but git through it is still git.
        inner=${s#"$first"}
        [ -n "${inner//[[:space:]]/}" ] && check_bash "$inner" 1 ;;
      bash|sh|zsh|dash|ksh)
        inner=$(shell_c "$s") && check_bash "$inner" "$in_env" ;;
      git) check_git "$s" ;;
      m2-verify)
        [[ " $s " == *[[:space:]]--baseline[[:space:]]* ]] && decide baseline ask "m2-verify --baseline records the current setup:di:compile and phpunit failures as pre-existing, so they stop failing verification. Only the user decides that; confirm only if these failures were there before this task." "$s" ;;
      php|php[0-9]*|composer|composer.phar|n98-magerun2|n98-magerun2.phar)
        [ "$in_env" = 1 ] || decide runtime deny "Run PHP-side commands through the wrapper: 'm2 $s'. It executes inside the project's PHP environment." "$s" ;;
    esac
    case "$first" in
      bin/magento|./bin/magento|vendor/bin/*|./vendor/bin/*)
        [ "$in_env" = 1 ] || decide runtime deny "Run PHP-side commands through the wrapper: 'm2 $s'. It executes inside the project's PHP environment." "$s" ;;
    esac
    # destructive Magento / magerun commands, whatever the prefix (m2, ddev exec, warden ...)
    if grep -qE '(^|[[:space:]])(module:uninstall|setup:rollback|setup:uninstall|setup:install|db:drop)([[:space:]]|$)|deploy:mode:set[[:space:]]+production' <<<"$s"; then
      decide destructive ask "Destructive Magento command: '$s'. Confirm only if you really want this." "$s"
    fi
    # core: in-place edits or copies into vendor/, generated/, pub/static/
    if grep -qE '(sed[[:space:]]+(-[a-zA-Z]*i|--in-place)|perl[[:space:]]+-[a-zA-Z]*i)[^|]*[[:space:]](\./)?(vendor|generated|pub/static)/|(>>?|tee([[:space:]]+-a)?)[[:space:]]*(\./)?(vendor|generated|pub/static)/|^(cp|mv|install|patch)[[:space:]].*[[:space:]](\./)?(vendor|pub/static)/[^[:space:]]*[[:space:]]*$' <<<"$s"; then
      decide core deny "vendor/, generated/ and pub/static/ are off limits. Use a plugin or preference, or a composer patch (ask first)." "$s"
    fi
    # core: deleting vendor/ or app/etc/ (generated/ and pub/static/ are caches: clearing them is normal)
    case "$base" in
      rm|rmdir|unlink|shred)
        local -a ws; read -ra ws <<<"${s#"$first"}"   # read -a: no pathname expansion of rm's globs
        for w in "${ws[@]}"; do
          w=${w#\"}; w=${w%\"}; w=${w#\'}; w=${w%\'}; w=${w#"$root"/}; w=${w#./}
          case "$w" in
            vendor|vendor/*|app/etc|app/etc/*)
              decide core deny "Deleting $w is not allowed: vendor/ is managed by composer, app/etc/ holds the installation's configuration. Ask the user." "$s" ;;
          esac
        done ;;
    esac
  done < <(segments "$cmd")
}

added_text() { # text a tool call adds to a file
  jq -r '.tool_input | (.new_string // .content // .new_source // ""), ((.edits // [])[] | .new_string // "")' <<<"$input"
}

check_debug() { # rel path
  case "$1" in app/code/*.php|app/code/*.phtml) ;; *) return ;; esac
  local hits
  hits=$(added_text | grep -nE '\b(var_dump|die|dd)[[:space:]]*\(|\bprint_r[[:space:]]*\(' | grep -vE 'print_r[[:space:]]*\(.*,[[:space:]]*true[[:space:]]*\)' | head -n 3)
  [ -n "$hits" ] && decide debug deny "Debug output (var_dump / print_r / die / dd) in app/code. Use the PSR logger (LoggerInterface) or Xdebug. Found: $hits" "$1"
}

# Tables with personal data or credentials (optional table prefix allowed). Metadata tables such as
# customer_eav_attribute or sales_order_status are not in the list.
PII_TABLES='(^|[^a-z0-9_])([a-z0-9]+_)?(customer_(entity|address_entity)[a-z0-9_]*|customer_(grid_flat|log|visitor)|sales_(order|invoice|shipment|creditmemo)(_grid|_item|_address|_payment|_comment|_track|_status_history)?|quote(_item|_address|_address_item|_payment|_id_mask|_item_option|_shipping_rate)?|newsletter_subscriber|admin_user(_session)?|admin_passwords|oauth_(token|consumer|nonce)|integration|vault_payment_token[a-z_]*|persistent_session|password_reset_request_event|login_as_customer[a-z_]*|wishlist(_item)?|review_detail)([^a-z0-9_]|$)'

# Bricklayer (MCP server "magento" of this plugin). $1 = Bricklayer tool name, $2 = its arguments (JSON).
check_bricklayer() {
  local t=$1 args=$2
  if [[ " $(tr '\n' ' ' <<<"$HARNESS_BRICKLAYER_WRITE_TOOLS") " == *" $t "* ]] && [[ "$t" != generate-* ]]; then
    decide mcpwrite deny "Bricklayer write tool '$t' is off: the harness changes data through code (data patches) and m2, not through MCP." "$t"
  fi
  case "$t" in
    generate-*)
      decide mcpwrite deny "Bricklayer code generators are off: write the code with Edit/Write so the per-edit checks and m2-verify see it." "$t" ;;
    database-query)
      # Raw SQL reaches the same data the pii tools hold. The whole argument object is scanned, so the
      # check does not depend on Bricklayer's parameter name.
      grep -qE "$PII_TABLES" <<<"$(tr '[:upper:]' '[:lower:]' <<<"$args")" && \
        decide pii deny "database-query on customer, order, quote, admin user or token tables is off: they hold personal data and credentials. It is enabled only on a GDPR-anonymised database (HARNESS_ALLOW_PII=1 set before the session). For structure use database-schema." "$t: $args"
      ;;
    customer-*|order-*|invoice-list|shipment-list|creditmemo-list)
      decide pii deny "Customer and order data tools are off. They are enabled only on a GDPR-anonymised database (HARNESS_ALLOW_PII=1 set before the session). For schema use database-schema / eav-attributes." "$t" ;;
    code-runner)
      [ "$(jq -r '.allow_write // false' <<<"$args")" = "true" ] && \
        decide mcpwrite deny "code-runner with allow_write is not allowed: DB changes go through data patches." "$t"
      decide coderunner ask "Bricklayer code-runner executes arbitrary PHP inside Magento (writes are rolled back). Code: $(jq -r '.code // ""' <<<"$args" | head -c 400)" "$t" ;;
    batch-execute)
      local op
      while IFS= read -r op; do
        [ -n "$op" ] && check_bricklayer "$(jq -r '.tool // empty' <<<"$op")" "$(jq -c '.arguments // .args // .params // {}' <<<"$op")"
      done < <(jq -r '.operations_json // "[]"' <<<"$args" | jq -c '.[]?' 2>/dev/null)
      ;;
  esac
}

# Reviewer prompts: the reviewers judge the diff against the task, so the prompt is the task description
# only. One that suggests the verdict, hands over a diff (possibly a curated one) or carries the author's
# reasoning at length would make SHIP worthless.
check_reviewer_prompt() { # subagent_type prompt
  case "$1" in *magento-reviewer|*magento-security-reviewer) ;; *) return ;; esac
  local p=$2 max=${HARNESS_REVIEW_PROMPT_MAX:-4000} hit
  hit=$(grep -oiE 'verdict|\bship\b|blockers?|lgtm|no (issues|problems|findings)|already (been )?(verified|reviewed|tested|checked|approved)|looks (good|fine|correct|ok)|(just|only) (confirm|say|reply|answer|approve)|(do not|don.t|no need to) (read|run|check|look|open|review)|skip (the )?(diff|checks?|review)' <<<"$p" | head -n 1)
  [ -n "$hit" ] && decide review deny "The reviewer prompt steers the verdict ('$hit'). Give the reviewer the task description only; it reads the diff and decides itself." "$1: ${p:0:200}"
  grep -qE '^(diff --git |@@ -[0-9]|\+\+\+ [ab]/)' <<<"$p" && decide review deny "Do not paste the diff into the reviewer prompt: the reviewer runs git diff itself, so it sees all of the change, not a selection. Give it the task description only." "$1: ${p:0:200}"
  [ "${#p}" -gt "$max" ] && decide review deny "The reviewer prompt has ${#p} characters (limit $max): give it the task description only, not your reasoning or the code. The spec, if any, it reads itself (m2-spec show)." "$1: ${p:0:200}"
}

# ---------------------------------------------------------------- dispatch

case "$tool" in
  Agent|Task)
    check_reviewer_prompt "$(jq -r '.tool_input.subagent_type // empty' <<<"$input")" "$(jq -r '.tool_input.prompt // empty' <<<"$input")"
    ;;
  mcp__plugin_magento-harness_magento__*)
    check_bricklayer "${tool#mcp__plugin_magento-harness_magento__}" "$(jq -c '.tool_input // {}' <<<"$input")"
    ;;
  Bash)
    check_bash "$(jq -r '.tool_input.command // empty' <<<"$input")"
    ;;
  Read|Grep|Edit|Write|NotebookEdit|MultiEdit)
    path=$(jq -r '.tool_input.file_path // .tool_input.path // .tool_input.notebook_path // empty' <<<"$input")
    [ -n "$path" ] || exit 0
    is_secret_path "$path" && decide secrets deny "Secrets file ($path). For config values use 'm2 bin/magento config:show <path>'; for credentials ask the user." "$path"
    case "$tool" in Read|Grep) exit 0 ;; esac
    is_settings_path "$path" && decide harness deny "Claude Code settings files are not edited from a session; ask the user." "$path"
    is_harness_path "$path" && decide harness deny "The verification state (.git/magento-harness) and the harness plugin's files are not edited from a session they guard; ask the user." "$path"
    rel=$(relpath "$path")
    case "$rel" in
      vendor/*|generated/*|pub/static/*|var/*)
        decide core deny "$rel is off limits. Use a plugin or preference, or a composer patch (ask first)." "$rel" ;;
    esac
    [ -n "$rel" ] && check_debug "$rel"
    ;;
esac
exit 0
