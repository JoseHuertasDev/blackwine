#!/bin/zsh
# Common build environment for blackwine (native ARM64 macOS + ARM64EC/WoW64 PE cross-compilation).
# Usage: source scripts/env.sh

export BW_REPO="${BW_REPO:-${${(%):-%x}:A:h:h}}"
export BW_HOME="${BW_HOME:-$HOME/.blackwine}"
export BW_SRC="$BW_HOME/src"
export BW_BUILD="$BW_HOME/build"
export BW_RUNTIME="$BW_HOME/runtime"
export BW_LOGS="$BW_HOME/logs"
export MINGW="$BW_HOME/toolchain/llvm-mingw-20261020-ucrt-macos-universal"
export LLVM_MINGW="$MINGW"
export JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"

mkdir -p "$BW_SRC" "$BW_BUILD" "$BW_RUNTIME" "$BW_LOGS"

export MACOSX_DEPLOYMENT_TARGET=15.0
export SDKROOT="$(xcrun --show-sdk-path)"
export BW_HOST_CPU="${BW_HOST_CPU:-apple-m1}"

HB=/opt/homebrew
export CC="/usr/bin/clang -arch arm64"
export CXX="/usr/bin/clang++ -arch arm64"
export OBJC="/usr/bin/clang -arch arm64"
export CFLAGS="-O2 -mcpu=$BW_HOST_CPU -mmacosx-version-min=15.0"
export CXXFLAGS="$CFLAGS"
export OBJCFLAGS="$CFLAGS"
export CPPFLAGS="-I$HB/include -I$HB/opt/gettext/include -I$HB/opt/freetype/include/freetype2 -I$HB/opt/gnutls/include -I$HB/opt/sdl2/include"
export LDFLAGS="-L$HB/lib -L$HB/opt/gettext/lib -L$HB/opt/freetype/lib -L$HB/opt/gnutls/lib -L$HB/opt/sdl2/lib -mmacosx-version-min=15.0 -Wl,-headerpad_max_install_names -Wl,-rpath,$HB/lib"

export PKG_CONFIG="$HB/bin/pkg-config"
export PKG_CONFIG_PATH="$HB/lib/pkgconfig:$HB/share/pkgconfig:$HB/opt/freetype/lib/pkgconfig:$HB/opt/gnutls/lib/pkgconfig:$HB/opt/sdl2/lib/pkgconfig:$HB/opt/gettext/lib/pkgconfig"

# Target-prefixed llvm-mingw shims ahead of Homebrew so GNU mingw never shadows llvm-mingw,
# while keeping Apple's /usr/bin/clang as the host compiler.
SHIMS="$BW_HOME/toolchain/mingw-shims"
if [[ ! -d "$SHIMS" && -d "$MINGW/bin" ]]; then
  mkdir -p "$SHIMS"
  for t in "$MINGW/bin/"*-w64-mingw32-*; do
    ln -sf "$t" "$SHIMS/"
  done
fi

export PATH="$SHIMS:$HB/opt/bison/bin:$HB/opt/flex/bin:$HB/opt/gettext/bin:$HB/bin:/usr/bin:/bin:/usr/sbin:/sbin:$MINGW/bin"
export CONFIG_SITE="$BW_REPO/scripts/config.site"

# Resolve an annotated or lightweight tag in $BW_SRC/<name> to its peeled 40-char commit SHA.
bw_resolve_tag_sha() {
  local name="$1" tag="$2"
  local dir="$BW_SRC/$name"
  [[ -d "$dir/.git" && -n "$tag" ]] || return 1
  git -C "$dir" rev-parse --verify "refs/tags/${tag}^{commit}" 2>/dev/null
}
