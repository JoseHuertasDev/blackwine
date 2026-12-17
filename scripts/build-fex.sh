#!/bin/zsh
# Build FEX as Wine ARM64EC + WoW64 PE DLLs and macOS unixlibs into $BW_RUNTIME.
# Usage: zsh scripts/build-fex.sh [arm64ec|wow64|unixlib|all]
set -euo pipefail
source "${0:A:h}/env.sh"

S="$BW_SRC/fex"
INST="$BW_RUNTIME"

build_pe() {
  local name="$1"
  local triple="$2"
  local B="$BW_BUILD/fex-$name"
  echo "==> Building FEX ($name / $triple)..."
  (
    unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS OBJCFLAGS CC CXX OBJC SDKROOT MACOSX_DEPLOYMENT_TARGET CONFIG_SITE
    cmake -S "$S" -B "$B" -G Ninja \
      -DCMAKE_TOOLCHAIN_FILE="$S/Data/CMake/toolchain_mingw.cmake" \
      -DMINGW_TRIPLE="$triple" \
      -DCMAKE_BUILD_TYPE=Release \
      -DENABLE_LTO=FALSE \
      -DENABLE_CCACHE=FALSE \
      -DBUILD_TESTING=FALSE \
      -DBUILD_FEXCONFIG=FALSE \
      -DENABLE_JEMALLOC_GLIBC_ALLOC=FALSE \
      -DENABLE_OFFLINE_TELEMETRY=FALSE \
      -DFMT_MODULE=OFF \
      -DCMAKE_CXX_SCAN_FOR_MODULES=OFF \
      -DTUNE_ARCH=generic \
      -DTUNE_CPU=none \
      -DRANGES_NATIVE=OFF \
      -DCMAKE_INSTALL_PREFIX="$BW_BUILD/fex-install" \
      > "$BW_LOGS/fex-$name-cmake.log" 2>&1
    ninja -C "$B" -j"$JOBS" > "$BW_LOGS/fex-$name-build.log" 2>&1
    ninja -C "$B" install > "$BW_LOGS/fex-$name-install.log" 2>&1
  )
  echo "==> FEX $name: ok"
}

build_unixlib() {
  echo "==> Building FEX macOS unixlibs..."
  mkdir -p "$INST/lib/wine/aarch64-unix"
  for n in arm64ecfex wow64fex; do
    /usr/bin/clang++ -std=c++20 -O2 -shared -fPIC -arch arm64 -mmacosx-version-min=15.0 \
      -Wl,-install_name,"@rpath/lib${n}.so" \
      -I"$S/Source/Windows/UnixLib" \
      "$S/Source/Windows/UnixLib/FEXUnixLib.cpp" \
      -o "$INST/lib/wine/aarch64-unix/lib${n}.so"
  done
  echo "==> FEX unixlib: ok"
}

target="${1:-all}"
case "$target" in
  arm64ec) build_pe arm64ec arm64ec-w64-mingw32 ;;
  wow64)   build_pe wow64 aarch64-w64-mingw32 ;;
  unixlib) build_unixlib ;;
  all)
    build_pe arm64ec arm64ec-w64-mingw32
    build_pe wow64 aarch64-w64-mingw32
    mkdir -p "$INST/lib/wine/aarch64-windows"
    cp "$BW_BUILD/fex-install/lib/libarm64ecfex.dll" "$BW_BUILD/fex-install/lib/libwow64fex.dll" \
      "$BW_BUILD/fex-install/bin/FEXOfflineCompiler64.exe" "$BW_BUILD/fex-install/bin/FEXOfflineCompiler32.exe" \
      "$INST/lib/wine/aarch64-windows/"
    build_unixlib
    ;;
  *)
    echo "usage: $0 [arm64ec|wow64|unixlib|all]" >&2
    exit 1
    ;;
esac
