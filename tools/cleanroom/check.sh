#!/bin/zsh
# check.sh — clean-room, license-boundary, and reproducibility gate for blackwine (ADR 0001).
# Usage: zsh tools/cleanroom/check.sh [--repo-only | --strict-sources]
#
# Checks:
#   1. Zero proprietary Apple D3DMetal references in product sources.
#   2. Required open-source license & attribution files present (GPL-3.0 / LGPL-2.1+ / MIT).
#   3. Reproducibility manifest (sources.lock, Brewfile) present; external repos clean & pinned
#      (skipped with --repo-only; missing clones fail with --strict-sources).
#   4. Runtime binaries have no hardcoded /Users/ install_names (skipped with --repo-only).
set -uo pipefail

REPO_ROOT="${${(%):-%x}:A:h:h:h}"
BW_HOME="${BW_HOME:-$HOME/.blackwine}"
STRICT_SOURCES=0
REPO_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --strict-sources) STRICT_SOURCES=1 ;;
    --repo-only)      REPO_ONLY=1 ;;
    *)
      echo "cleanroom FAIL: unknown option: $arg" >&2
      exit 2
      ;;
  esac
done
if [[ "$STRICT_SOURCES" == "1" && "$REPO_ONLY" == "1" ]]; then
  echo "cleanroom FAIL: --repo-only and --strict-sources cannot be combined" >&2
  exit 2
fi

ISSUES=0
WARNS=0
fail() { echo "cleanroom FAIL: $*" >&2; ISSUES=$((ISSUES + 1)); }
warn() { echo "cleanroom WARN: $*" >&2; WARNS=$((WARNS + 1)); }
ok()   { echo "cleanroom OK:   $*"; }

# 1. Proprietary / clean-room IP check in active product code
scan_paths=()
for p in app/Sources app/Tests scripts tests/dx12-smoke; do
  [[ -e "$REPO_ROOT/$p" ]] && scan_paths+=("$REPO_ROOT/$p")
done
if [[ ${#scan_paths[@]} -gt 0 ]]; then
  hits="$(grep -rnIE 'D3DMetal\.framework|libD3DMetal' "${scan_paths[@]}" 2>/dev/null || true)"
  if [[ -n "$hits" ]]; then
    fail "forbidden proprietary reference in active sources:\n$hits"
  else
    ok "zero proprietary D3DMetal references in active code"
  fi
fi

# 2. License & attribution presence
for req in app/LICENSE app/NOTICE.md sources.lock Brewfile; do
  if [[ ! -f "$REPO_ROOT/$req" ]]; then
    fail "missing required file: $req"
  fi
done
ok "license, NOTICE.md, sources.lock, and Brewfile present"

# 3. External source repos pinned & clean
if [[ -f "$REPO_ROOT/sources.lock" ]]; then
  source "$REPO_ROOT/sources.lock"
  for pin_var in WINE_TAG FEX_TAG MULLION_TAG ALLOY_TAG; do
    if [[ -z "${(P)pin_var:-}" ]]; then
      fail "sources.lock missing required pin: $pin_var"
    fi
  done
  if [[ "$REPO_ONLY" == "1" ]]; then
    ok "sources.lock pins present (external BW_HOME checkouts skipped via --repo-only)"
  else
    check_src() {
      local name="$1" tag="$2"
      local dir="$BW_HOME/src/$name"
      if [[ ! -d "$dir/.git" ]]; then
        if [[ "$STRICT_SOURCES" == "1" ]]; then
          fail "$name not cloned at $dir"
        else
          warn "$name not cloned at $dir (run: zsh scripts/bootstrap.sh)"
        fi
        return
      fi
      local head expected dirty
      head="$(git -C "$dir" rev-parse HEAD 2>/dev/null || echo none)"
      expected="$(git -C "$dir" rev-parse --verify "refs/tags/${tag}^{commit}" 2>/dev/null || echo missing)"
      dirty="$(git -C "$dir" status --porcelain 2>/dev/null || true)"
      if [[ -n "$dirty" ]]; then
        fail "$name ($dir) has uncommitted local edits — commit & push to fork before releasing"
      elif [[ "$expected" == "missing" ]]; then
        fail "$name ($dir) missing pinned tag $tag from sources.lock"
      elif [[ "$head" != "$expected" ]]; then
        fail "$name ($dir) HEAD $head != tag $tag ($expected) in sources.lock"
      else
        ok "$name pinned & clean @ $tag (${head[1,10]})"
      fi
    }
    check_src wine    "$WINE_TAG"
    check_src fex     "$FEX_TAG"
    check_src mullion "$MULLION_TAG"
    check_src alloy   "$ALLOY_TAG"
  fi
fi

# 4. Runtime portability check (no /Users/ install_names in unixlibs)
RUNTIME="$BW_HOME/runtime"
if [[ "$REPO_ONLY" == "0" && -d "$RUNTIME/lib/wine/aarch64-unix" ]]; then
  bad_links="$(otool -L "$RUNTIME/lib/wine/aarch64-unix"/*.so "$RUNTIME/lib/frame-gen"/*.dylib 2>/dev/null \
    | grep -E '^\t' | grep '/Users/' || true)"
  if [[ -n "$bad_links" ]]; then
    fail "hardcoded /Users/ install_name in runtime:\n$bad_links"
  else
    ok "runtime unixlibs have zero hardcoded /Users/ install_names"
  fi
fi

echo "cleanroom summary: $ISSUES failure(s), $WARNS warning(s)"
[[ "$ISSUES" -eq 0 ]]
