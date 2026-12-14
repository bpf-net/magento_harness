#!/usr/bin/env bash
# Installs Bricklayer (inchoo/magento-bricklayer) once for all DDEV projects, without touching any
# project's composer.json: into DDEV's global homeadditions, which DDEV copies into the home directory
# of every project's web container on `ddev start`. Inside a container it is then at
#   ~/.bricklayer/vendor/bin/bricklayer
# which is where bin/m2-mcp looks for it (after the project's own vendor/bin/bricklayer).
#
# Usage: scripts/install-bricklayer.sh [--version X.Y.Z] [--php X.Y] [--target DIR]
#   default version: pinned below; default target: ~/.ddev/homeadditions/.bricklayer
#   --php: the lowest PHP among the containers that get this copy (default 8.1, the lowest Bricklayer
#          supports). One copy serves every DDEV project, so dependencies are resolved for the oldest
#          PHP: resolved for 8.3, symfony/console 7 would fail in an 8.1 / 8.2 container.
# Afterwards restart running DDEV projects (`ddev restart`) so their containers get the copy.
set -euo pipefail

version="1.18.0"     # pinned; bump only after the harness evaluation passes (eval/README.md)
php="8.1"
target="$HOME/.ddev/homeadditions/.bricklayer"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) version=$2; shift 2 ;;
    --php) php=$2; shift 2 ;;
    --target) target=$2; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

[[ "$php" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "--php expects a version like 8.1, got '$php'" >&2; exit 2; }
[[ "$php" =~ ^[0-9]+\.[0-9]+$ ]] && php="$php.0"
command -v composer >/dev/null 2>&1 || { echo "composer not found on the host" >&2; exit 1; }
mkdir -p "$target"

# Resolved for the containers' PHP, not the host's: platform php = the oldest container PHP, host extensions ignored
# (the packages are plain PHP; the container has every extension Magento needs).
cat > "$target/composer.json" <<JSON
{
  "name": "local/magento-harness-bricklayer",
  "description": "Bricklayer for the magento-harness plugin (installed by scripts/install-bricklayer.sh)",
  "require": { "inchoo/magento-bricklayer": "$version" },
  "config": { "platform": { "php": "$php" }, "optimize-autoloader": true, "sort-packages": true }
}
JSON

composer --working-dir="$target" update --no-dev --no-interaction --no-progress --ignore-platform-req='ext-*'
echo
echo "Bricklayer $version installed in $target ($(du -sh "$target" | cut -f1)), dependencies resolved for PHP >= ${php%.0}."
echo "Restart running DDEV projects (ddev restart) so their web containers receive it."
