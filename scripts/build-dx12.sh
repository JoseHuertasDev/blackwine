#!/bin/zsh
# Build and install blackwine's DirectX 10/11/12 engine (Mullion base + blackwine/Alloy ports)
# into $BW_RUNTIME/lib/wine/{aarch64-windows,i386-windows,aarch64-unix}.
# Usage: JOBS=4 zsh scripts/build-dx12.sh [arm64ec|i386|install|framegen|all] [wine-prefix ...]
set -euo pipefail
JOBS="${JOBS:-4}"
source "${0:A:h}/env.sh"

SRC="$BW_SRC/mullion"
LLVM15="$BW_HOME/toolchain/llvm-15.0.7"
STAGE="$BW_BUILD/dxmt-stage"
B_ARM64="$BW_BUILD/dxmt-arm64ec"
B_I386="$BW_BUILD/dxmt-i386"
STEP="${1:-all}"
shift || true
PREFIXES=("$@")

if [[ ! -f "$SRC/meson.build" ]]; then
  echo "error: Mullion source not found at $SRC" >&2
  exit 1
fi
if [[ ! -f "$LLVM15/lib/libLLVMCore.a" ]]; then
  echo "error: static ARM64 LLVM 15 not found at $LLVM15" >&2
  exit 1
fi
if [[ ! -x "$BW_RUNTIME/bin/winebuild" ]]; then
  echo "error: Wine runtime not found at $BW_RUNTIME" >&2
  exit 1
fi

run_meson_build() {
  local name="$1"
  local builddir="$2"
  local crossfile="$3"
  shift 3
  local extra=("$@")

  echo "==> Building DX12/DXMT ($name, -j$JOBS)..."
  (
    unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS OBJCFLAGS CC CXX OBJC SDKROOT MACOSX_DEPLOYMENT_TARGET CONFIG_SITE
    if [[ ! -f "$builddir/build.ninja" ]]; then
      meson setup "$builddir" "$SRC" \
        --cross-file "$crossfile" \
        -Dwine_install_path="$BW_RUNTIME" \
        -Dnative_llvm_path="$LLVM15" \
        --buildtype release \
        --strip \
        --prefix "$STAGE" \
        "${extra[@]}" \
        > "$BW_LOGS/dx12-$name-setup.log" 2>&1
    else
      meson configure "$builddir" \
        -Dwine_install_path="$BW_RUNTIME" \
        -Dnative_llvm_path="$LLVM15" \
        --prefix "$STAGE" \
        "${extra[@]}" \
        > "$BW_LOGS/dx12-$name-setup.log" 2>&1
    fi
    ninja -C "$builddir" -j"$JOBS" > "$BW_LOGS/dx12-$name-build.log" 2>&1
    meson install -C "$builddir" > "$BW_LOGS/dx12-$name-install.log" 2>&1
  ) || {
    echo "error: DX12 ($name) failed; tail of logs:" >&2
    tail -n 40 "$BW_LOGS/dx12-$name-setup.log" "$BW_LOGS/dx12-$name-build.log" 2>/dev/null >&2 || true
    exit 1
  }
  echo "==> DX12 ($name): ok"
}

build_arm64ec() {
  local extra=(-Denable_d3d12=true -Denable_nvapi=true -Denable_nvngx=true)
  if grep -q "option('enable_ffxapi'" "$SRC/meson.options" 2>/dev/null; then
    extra+=(-Denable_ffxapi=true)
  fi
  run_meson_build arm64ec "$B_ARM64" "$SRC/build-arm64ec.txt" "${extra[@]}"
}

build_i386() {
  run_meson_build i386 "$B_I386" "$SRC/build-win32.txt" -Denable_d3d12=false
}

install_runtime() {
  echo "==> Installing DX10/11/12 binaries into $BW_RUNTIME/lib/wine/..."
  mkdir -p \
    "$BW_RUNTIME/lib/wine/aarch64-windows" \
    "$BW_RUNTIME/lib/wine/i386-windows" \
    "$BW_RUNTIME/lib/wine/aarch64-unix"

  if [[ -d "$STAGE/aarch64-windows" ]]; then
    cp -f "$STAGE/aarch64-windows"/*.dll "$BW_RUNTIME/lib/wine/aarch64-windows/"
  fi
  if [[ -d "$STAGE/i386-windows" ]]; then
    cp -f "$STAGE/i386-windows"/*.dll "$BW_RUNTIME/lib/wine/i386-windows/"
  fi
  if [[ -f "$STAGE/aarch64-unix/winemetal.so" ]]; then
    cp -f "$STAGE/aarch64-unix/winemetal.so" "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so"
    codesign --force --sign - "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so" >/dev/null 2>&1 || true
  fi

  for pfx in "${PREFIXES[@]}"; do
    if [[ -d "$pfx/drive_c/windows/system32" && -d "$STAGE/aarch64-windows" ]]; then
      cp -f "$STAGE/aarch64-windows"/*.dll "$pfx/drive_c/windows/system32/"
    fi
    if [[ -d "$pfx/drive_c/windows/syswow64" && -d "$STAGE/i386-windows" ]]; then
      cp -f "$STAGE/i386-windows"/*.dll "$pfx/drive_c/windows/syswow64/"
    fi
  done
  echo "==> Installed into $BW_RUNTIME/lib/wine/:"
  ls -lh \
    "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so" \
    "$BW_RUNTIME/lib/wine/aarch64-windows/"{d3d12,d3d12core,d3d11,d3d10core,dxgi,winemetal}.dll 2>/dev/null || true
}

build_framegen() {
  # Separate GPL-3.0 dylibs (Alloy Frame Generation for DX10-12 via DYLD_INSERT_LIBRARIES).
  local fg_src="$BW_SRC/alloy/helpers/frame-gen"
  local fg_out="$BW_RUNTIME/lib/frame-gen"
  if [[ ! -f "$fg_src/AlloyFrameGen.m" || ! -f "$fg_src/AlloyFrameGenCore.m" ]]; then
    echo "error: Alloy frame-gen sources not found at $fg_src" >&2
    exit 1
  fi
  echo "==> Building generic Metal Frame Generation (arm64, GPL-3.0)..."
  mkdir -p "$fg_out"
  /usr/bin/clang -arch arm64 -mmacosx-version-min=15.0 -O2 -dynamiclib \
    -install_name "@rpath/libAlloyFrameGen.dylib" \
    -o "$fg_out/libAlloyFrameGen.dylib" \
    "$fg_src/AlloyFrameGen.m"
  /usr/bin/clang -arch arm64 -mmacosx-version-min=15.0 -O2 -dynamiclib -fobjc-arc \
    -install_name "@rpath/libAlloyFrameGenCore.dylib" \
    -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore -framework AppKit -framework CoreVideo -framework IOSurface \
    -o "$fg_out/libAlloyFrameGenCore.dylib" \
    "$fg_src/AlloyFrameGenCore.m"
  codesign --force --sign - "$fg_out/libAlloyFrameGen.dylib" "$fg_out/libAlloyFrameGenCore.dylib" >/dev/null 2>&1 || true
  echo "==> Frame Gen (arm64): ok ($fg_out)"
}

case "$STEP" in
  arm64ec)  build_arm64ec ;;
  i386)     build_i386 ;;
  install)  install_runtime ;;
  framegen) build_framegen ;;
  all)
    build_arm64ec
    build_i386
    install_runtime
    ;;
  *)
    echo "usage: $0 [arm64ec|i386|install|framegen|all] [wine-prefix ...]" >&2
    exit 2
    ;;
esac
