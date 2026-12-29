#!/bin/zsh
# Clean-room bootstrapper for blackwine:
#   1. Verifies / installs Homebrew build dependencies from Brewfile
#   2. Fetches llvm-mingw (ARM64EC/aarch64/i686 PE cross-compiler) and verifies native ARM64 LLVM 23 (Homebrew llvm)
#   3. Clones / syncs pinned fork tags (Wine, FEX, Mullion, Alloy) from sources.lock
#
# Usage:
#   zsh scripts/bootstrap.sh [--check] [--ssh] [--skip-brew] [--skip-toolchains] [--skip-sources]
#
# Set BW_HOME to test a full clean-room bootstrap in an isolated directory, e.g.:
#   BW_HOME=/tmp/bw-cleanroom zsh scripts/bootstrap.sh
set -euo pipefail

REPO_ROOT="${${(%):-%x}:A:h:h}"
source "$REPO_ROOT/sources.lock"
source "$REPO_ROOT/scripts/env.sh"

CHECK_ONLY=0
USE_SSH="${BW_GIT_SSH:-0}"
SKIP_BREW=0
SKIP_TOOLCHAINS=0
SKIP_SOURCES=0

for arg in "$@"; do
  case "$arg" in
    --check) CHECK_ONLY=1 ;;
    --ssh) USE_SSH=1 ;;
    --skip-brew) SKIP_BREW=1 ;;
    --skip-toolchains) SKIP_TOOLCHAINS=1 ;;
    --skip-sources) SKIP_SOURCES=1 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *)
      echo "error: unknown flag: $arg" >&2
      exit 2
      ;;
  esac
done

FAILS=0
fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS + 1)); }
ok()   { echo "  OK: $*"; }

ensure_brew() {
  echo "==> Checking Homebrew dependencies (Brewfile)..."
  if ! command -v brew >/dev/null 2>&1; then
    fail "Homebrew not found in PATH"
    return
  fi
  if [[ "$CHECK_ONLY" == "1" ]]; then
    if brew bundle check --no-upgrade --file="$REPO_ROOT/Brewfile" >/dev/null 2>&1; then
      ok "Brewfile dependencies installed"
    else
      fail "Missing Homebrew dependencies (run: brew bundle --file=$REPO_ROOT/Brewfile)"
    fi
  else
    HOMEBREW_NO_AUTO_UPDATE=1 brew bundle --file="$REPO_ROOT/Brewfile" --no-upgrade
    ok "Brewfile dependencies ready"
  fi
}

ensure_llvm_mingw() {
  local dest="$BW_HOME/toolchain/$LLVM_MINGW_DIR"
  if [[ -x "$dest/bin/arm64ec-w64-mingw32-clang" ]]; then
    ok "llvm-mingw $LLVM_MINGW_VERSION present ($dest)"
  else
    if [[ "$CHECK_ONLY" == "1" ]]; then
      fail "llvm-mingw missing at $dest"
      return
    fi
    echo "==> Downloading llvm-mingw $LLVM_MINGW_VERSION..."
    mkdir -p "$BW_HOME/toolchain" "$BW_HOME/downloads"
    local archive="$BW_HOME/downloads/$LLVM_MINGW_DIR.tar.xz"
    if [[ ! -f "$archive" ]]; then
      curl -fL --retry 3 -o "$archive.tmp" "$LLVM_MINGW_URL"
      mv "$archive.tmp" "$archive"
    fi
    tar -xJf "$archive" -C "$BW_HOME/toolchain"
    ok "llvm-mingw extracted to $dest"
  fi

  local shims="$BW_HOME/toolchain/mingw-shims"
  if [[ "$CHECK_ONLY" == "0" && -d "$dest/bin" ]]; then
    mkdir -p "$shims"
    for t in "$dest/bin/"*-w64-mingw32-*; do
      ln -sf "$t" "$shims/"
    done
  fi
}

ensure_native_llvm() {
  local prefix="${NATIVE_LLVM_PATH:-/opt/homebrew/opt/llvm}"
  local ver=""
  if [[ -x "$prefix/bin/llvm-config" ]]; then
    ver="$("$prefix/bin/llvm-config" --version 2>/dev/null || true)"
  fi
  if [[ "$ver" == 23.* && -x "$prefix/bin/clang" && -f "$prefix/lib/libLLVMCore.a" ]]; then
    ok "native ARM64 LLVM $ver present ($prefix)"
    return
  fi
  if [[ "$CHECK_ONLY" == "1" ]]; then
    fail "native ARM64 LLVM 23 missing at $prefix (install with: brew install llvm, or set NATIVE_LLVM_PATH)"
    return
  fi
  if command -v brew >/dev/null 2>&1 && [[ "$prefix" == "/opt/homebrew/opt/llvm" ]]; then
    echo "==> Installing Homebrew LLVM 23..."
    HOMEBREW_NO_AUTO_UPDATE=1 brew install llvm
    ver="$("$prefix/bin/llvm-config" --version 2>/dev/null || true)"
    if [[ "$ver" == 23.* && -x "$prefix/bin/clang" && -f "$prefix/lib/libLLVMCore.a" ]]; then
      ok "native ARM64 LLVM $ver installed at $prefix"
      return
    fi
  fi
  fail "native ARM64 LLVM 23 required for Mullion (found '${ver:-none}' at $prefix; install Homebrew llvm 23 or set NATIVE_LLVM_PATH)"
}

sync_repo() {
  local name="$1" fork_https="$2" fork_ssh="$3" upstream_url="$4" tag="$5" submodules="$6"
  local dir="$BW_SRC/$name"
  local origin_url="$fork_https"
  [[ "$USE_SSH" == "1" ]] && origin_url="$fork_ssh"

  if [[ "$CHECK_ONLY" == "1" ]]; then
    if [[ ! -d "$dir/.git" ]]; then
      fail "$name missing at $dir"
      return
    fi
    local head expected dirty
    head="$(git -C "$dir" rev-parse HEAD 2>/dev/null || echo none)"
    expected="$(git -C "$dir" rev-parse --verify "refs/tags/${tag}^{commit}" 2>/dev/null || echo missing)"
    dirty="$(git -C "$dir" status --porcelain 2>/dev/null || true)"
    if [[ "$expected" == "missing" ]]; then
      fail "$name missing tag $tag at $dir (run: zsh scripts/bootstrap.sh)"
    elif [[ "$head" != "$expected" ]]; then
      fail "$name HEAD is $head, expected tag $tag ($expected)"
    elif [[ -n "$dirty" ]]; then
      fail "$name has uncommitted local changes at $dir"
    else
      ok "$name @ $tag (${head[1,10]}, clean)"
    fi
    return
  fi

  if [[ ! -d "$dir/.git" ]]; then
    echo "==> Cloning $name (tag $tag)..."
    mkdir -p "$dir"
    git -C "$dir" init -q
    git -C "$dir" remote add origin "$origin_url"
    if [[ "$upstream_url" != "$origin_url" ]]; then
      git -C "$dir" remote add upstream "$upstream_url"
    fi
    git -C "$dir" fetch --depth 1 --no-tags origin "refs/tags/${tag}:refs/tags/${tag}"
    git -C "$dir" checkout --detach "refs/tags/${tag}^{commit}"
  else
    # Keep existing origin URL if already configured, ensure upstream remote exists
    if ! git -C "$dir" remote get-url upstream >/dev/null 2>&1; then
      git -C "$dir" remote add upstream "$upstream_url"
    fi
    local dirty
    dirty="$(git -C "$dir" status --porcelain)"
    if [[ -n "$dirty" ]]; then
      fail "$name at $dir has uncommitted changes; commit/push or stash before bootstrapping"
      return
    fi
    local expected cur
    expected="$(git -C "$dir" rev-parse --verify "refs/tags/${tag}^{commit}" 2>/dev/null || true)"
    cur="$(git -C "$dir" rev-parse HEAD 2>/dev/null || true)"
    if [[ -z "$expected" ]]; then
      echo "==> Fetching $name (tag $tag)..."
      git -C "$dir" fetch --depth 1 --no-tags origin "refs/tags/${tag}:refs/tags/${tag}"
      expected="$(git -C "$dir" rev-parse --verify "refs/tags/${tag}^{commit}")"
    fi
    if [[ "$cur" != "$expected" ]]; then
      git -C "$dir" checkout --detach "$expected"
    fi
  fi

  local cur_after
  cur_after="$(git -C "$dir" rev-parse HEAD)"

  if [[ -n "$submodules" ]]; then
    echo "==> Updating submodules for $name..."
    if [[ "$submodules" == "ALL" ]]; then
      git -C "$dir" submodule update --init --recursive --depth 1
    else
      git -C "$dir" submodule update --init --depth 1 ${=submodules}
    fi
  fi
  ok "$name synced @ $tag (${cur_after[1,10]})"
}

ensure_wine_mono() {
  local mono_root="$BW_RUNTIME/share/wine/mono"
  local mono_dir="$mono_root/wine-mono-$WINE_MONO_VERSION"
  local compat_dir="$mono_root/wine-mono-$WINE_MONO_COMPAT_VERSION"

  if [[ -f "$mono_dir/bin/libmono-2.0-arm64.dll" && -f "$mono_dir/bin/libmono-2.0-x86_64.dll" && -f "$compat_dir/bin/libmono-2.0-arm64.dll" ]]; then
    ok "Wine Mono $WINE_MONO_VERSION present ($mono_dir)"
    return
  fi
  if [[ "$CHECK_ONLY" == "1" ]]; then
    fail "Wine Mono $WINE_MONO_VERSION (arm64 + x86_64 or $WINE_MONO_COMPAT_VERSION compat link) missing in $mono_root"
    return
  fi

  mkdir -p "$BW_HOME/downloads" "$mono_root"
  local archive="$BW_HOME/downloads/$WINE_MONO_ARCHIVE"
  local got_sha=""
  if [[ -f "$archive" ]]; then
    got_sha="$(shasum -a 256 "$archive" | awk '{print $1}')"
  fi
  if [[ "$got_sha" != "$WINE_MONO_SHA256" ]]; then
    echo "==> Downloading Wine Mono $WINE_MONO_VERSION..."
    curl -fL --retry 3 -o "$archive.tmp" "$WINE_MONO_URL"
    got_sha="$(shasum -a 256 "$archive.tmp" | awk '{print $1}')"
    if [[ "$got_sha" != "$WINE_MONO_SHA256" ]]; then
      rm -f "$archive.tmp"
      fail "Wine Mono SHA256 mismatch: expected $WINE_MONO_SHA256, got $got_sha"
      return
    fi
    mv "$archive.tmp" "$archive"
  fi

  tar -xJf "$archive" -C "$mono_root"
  ln -sfn "wine-mono-$WINE_MONO_VERSION" "$compat_dir"
  ok "Wine Mono $WINE_MONO_VERSION installed at $mono_dir (compat: $WINE_MONO_COMPAT_VERSION)"
}

[[ "$SKIP_BREW" == "0" ]] && ensure_brew
if [[ "$SKIP_TOOLCHAINS" == "0" ]]; then
  ensure_llvm_mingw
  ensure_native_llvm
fi
if [[ "$SKIP_SOURCES" == "0" ]]; then
  echo "==> Checking / syncing pinned repositories in $BW_SRC..."
  sync_repo wine    "$WINE_FORK_HTTPS"    "$WINE_FORK_SSH"    "$WINE_UPSTREAM"    "$WINE_TAG"    ""
  sync_repo fex     "$FEX_FORK_HTTPS"     "$FEX_FORK_SSH"     "$FEX_UPSTREAM"     "$FEX_TAG"     "ALL"
  sync_repo mullion "$MULLION_FORK_HTTPS" "$MULLION_FORK_SSH" "$MULLION_UPSTREAM" "$MULLION_TAG" "include/native/directx external/nvapi"
  sync_repo alloy   "$ALLOY_FORK_HTTPS"   "$ALLOY_FORK_SSH"   "$ALLOY_UPSTREAM"   "$ALLOY_TAG"   ""
fi
ensure_wine_mono

if [[ "$FAILS" -gt 0 ]]; then
  echo "==> bootstrap finished with $FAILS issue(s)" >&2
  exit 1
fi
echo "==> bootstrap clean ($BW_HOME)"
