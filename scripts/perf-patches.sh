#!/bin/zsh
# Check the entire series against sources.lock without changing the source trees.
# --apply is for clean, disposable checkouts after bootstrap, before building.
set -euo pipefail
root=${0:A:h:h}
source "$root/sources.lock"
mode=${1:---check}
case "$mode" in
  --check|--apply) ;;
  *) echo "usage: $0 [--check|--apply] [wine|fex|mullion ...]" >&2; exit 2 ;;
esac
if (( $# )); then shift; fi
if (( ! $# )); then set -- wine fex mullion; fi
src="${BW_HOME:-$HOME/.blackwine}/src"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for component in "$@"; do
  case "$component" in
    wine) pin=$WINE_COMMIT ;;
    fex) pin=$FEX_COMMIT ;;
    mullion) pin=$MULLION_COMMIT ;;
    *) echo "Unknown component $component" >&2; exit 2 ;;
  esac
  dir="$src/$component"
  series=("$root"/patches/"$component"/*.patch(N))
  (( $#series )) || { echo "Missing patches for $component" >&2; exit 1; }
  if [[ $mode == --apply ]]; then
    [[ $(git -C "$dir" rev-parse HEAD) == "$pin" && -z $(git -C "$dir" status --porcelain) ]] ||
      { echo "Expected clean $component checkout at $pin" >&2; exit 1; }
  fi
  (
    export GIT_INDEX_FILE="$tmp/$component"
    git -C "$dir" read-tree "$pin"
    for patch in "$series[@]"; do
      git -C "$dir" apply --cached --whitespace=error "$patch"
      echo "Checked $component/$patch:t"
    done
    git -C "$dir" diff --cached --check "$pin"
  )
done
if [[ $mode == --apply ]]; then
  for component in "$@"; do
    git -C "$src/$component" apply --index "$root"/patches/"$component"/*.patch
  done
fi
