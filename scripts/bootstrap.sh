#!/bin/zsh
# Clean-room bootstrapper for blackwine:
#   1. Verifies / installs Homebrew build dependencies from Brewfile
#   2. Fetches llvm-mingw (ARM64EC/aarch64/i686 PE cross-compiler) and builds static ARM64 LLVM 15.0.7
#   3. Clones / syncs pinned forks (Wine, FEX, Mullion) + Alloy frame-gen tag from sources.lock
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

ensure_llvm15() {
  local prefix="$BW_HOME/toolchain/llvm-15.0.7"
  if [[ -f "$prefix/lib/libLLVMCore.a" && -f "$prefix/lib/libLLVMBitWriter.a" && -f "$prefix/include/llvm/IR/Module.h" ]]; then
    ok "static ARM64 LLVM 15.0.7 present ($prefix)"
    return
  fi
  if [[ "$CHECK_ONLY" == "1" ]]; then
    fail "static ARM64 LLVM 15.0.7 missing at $prefix"
    return
  fi
  echo "==> Building static ARM64 LLVM 15.0.7 ($LLVM15_TAG)..."
  local tmpdir
  tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/bw-llvm15.XXXXXX")"
  (
    trap 'rm -rf "$tmpdir"' EXIT
    git clone --depth 1 --branch "$LLVM15_TAG" "$LLVM15_REPO" "$tmpdir/llvm-project"
    cmake -B "$tmpdir/build" -S "$tmpdir/llvm-project/llvm" -G Ninja \
      -DCMAKE_INSTALL_PREFIX="$prefix" \
      -DCMAKE_OSX_ARCHITECTURES=arm64 \
      -DLLVM_HOST_TRIPLE=arm64-apple-darwin \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DCMAKE_C_FLAGS="-fvisibility=hidden" \
      -DCMAKE_CXX_FLAGS="-D_LIBCPP_KEEP_TRANSITIVE_INCLUDES_LLVM23 -fvisibility=hidden -fvisibility-inlines-hidden" \
      -DLLVM_TARGETS_TO_BUILD="" \
      -DLLVM_ENABLE_ASSERTIONS=Off \
      -DLLVM_ENABLE_ZSTD=Off \
      -DLLVM_BUILD_TOOLS=Off \
      -DLLVM_INCLUDE_TESTS=Off \
      -DLLVM_INCLUDE_EXAMPLES=Off \
      -DLLVM_INCLUDE_BENCHMARKS=Off \
      -DLLVM_VERSION_PRINTER_SHOW_HOST_TARGET_INFO=Off
    cmake --build "$tmpdir/build" -j "$JOBS"
    cmake --install "$tmpdir/build"
  )
  ok "static ARM64 LLVM 15.0.7 installed at $prefix"
}

sync_repo() {
  local name="$1" fork_https="$2" fork_ssh="$3" upstream_url="$4" branch="$5" commit="$6" submodules="$7"
  local dir="$BW_SRC/$name"
  local origin_url="$fork_https"
  [[ "$USE_SSH" == "1" ]] && origin_url="$fork_ssh"

  if [[ "$CHECK_ONLY" == "1" ]]; then
    if [[ ! -d "$dir/.git" ]]; then
      fail "$name missing at $dir"
      return
    fi
    local head dirty
    head="$(git -C "$dir" rev-parse HEAD 2>/dev/null || echo none)"
    dirty="$(git -C "$dir" status --porcelain 2>/dev/null || true)"
    if [[ "$head" != "$commit" ]]; then
      fail "$name HEAD is $head, expected $commit (sources.lock)"
    elif [[ -n "$dirty" ]]; then
      fail "$name has uncommitted local changes at $dir"
    else
      ok "$name @ ${head[1,10]} ($branch, clean)"
    fi
    return
  fi

  if [[ ! -d "$dir/.git" ]]; then
    echo "==> Cloning $name ($branch @ ${commit[1,10]})..."
    git clone --depth 1 --branch "$branch" "$origin_url" "$dir"
    if [[ "$upstream_url" != "$origin_url" ]]; then
      git -C "$dir" remote add upstream "$upstream_url"
    fi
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
    local cur
    cur="$(git -C "$dir" rev-parse HEAD)"
    if [[ "$cur" != "$commit" ]]; then
      echo "==> Fetching $name ($branch -> ${commit[1,10]})..."
      git -C "$dir" fetch --depth 1 origin "$branch"
      git -C "$dir" checkout -B "$branch" "$commit"
    fi
  fi

  local cur_after
  cur_after="$(git -C "$dir" rev-parse HEAD)"
  if [[ "$cur_after" != "$commit" ]]; then
    git -C "$dir" fetch --depth 1 origin "$commit"
    git -C "$dir" checkout -B "$branch" "$commit"
  fi

  if [[ -n "$submodules" ]]; then
    echo "==> Updating submodules for $name..."
    if [[ "$submodules" == "ALL" ]]; then
      git -C "$dir" submodule update --init --recursive --depth 1
    else
      git -C "$dir" submodule update --init --depth 1 ${=submodules}
    fi
  fi
  ok "$name synced @ ${commit[1,10]} ($branch)"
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
  ensure_llvm15
fi
if [[ "$SKIP_SOURCES" == "0" ]]; then
  echo "==> Checking / syncing pinned repositories in $BW_SRC..."
  sync_repo wine    "$WINE_FORK_HTTPS"    "$WINE_FORK_SSH"    "$WINE_UPSTREAM"    "$WINE_BRANCH"    "$WINE_COMMIT"    ""
  sync_repo fex     "$FEX_FORK_HTTPS"     "$FEX_FORK_SSH"     "$FEX_UPSTREAM"     "$FEX_BRANCH"     "$FEX_COMMIT"     "ALL"
  sync_repo mullion "$MULLION_FORK_HTTPS" "$MULLION_FORK_SSH" "$MULLION_UPSTREAM" "$MULLION_BRANCH" "$MULLION_COMMIT" "include/native/directx external/nvapi"
  sync_repo alloy   "$ALLOY_FORK_HTTPS"   "$ALLOY_FORK_SSH"   "$ALLOY_UPSTREAM"   "$ALLOY_BRANCH"   "$ALLOY_COMMIT"   ""
fi
ensure_wine_mono

if [[ "$FAILS" -gt 0 ]]; then
  echo "==> bootstrap finished with $FAILS issue(s)" >&2
  exit 1
fi
echo "==> bootstrap clean ($BW_HOME)"
