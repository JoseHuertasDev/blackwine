#!/bin/zsh
# Build and install blackwine's DirectX 10/11/12 engine (Mullion base + blackwine/Alloy ports)
# into $BW_RUNTIME/lib/wine/{aarch64-windows,i386-windows,aarch64-unix}.
# Usage: JOBS=4 zsh scripts/build-dx12.sh [arm64ec|i386|install|framegen|all] [wine-prefix ...]
set -euo pipefail
JOBS="${JOBS:-4}"
source "${0:A:h}/env.sh"

SRC="$BW_SRC/mullion"
NATIVE_LLVM="${NATIVE_LLVM_PATH:-}"
if [[ -z "$NATIVE_LLVM" ]]; then
  if [[ -x "/opt/homebrew/opt/llvm/bin/llvm-config" ]] && \
     [[ "$(/opt/homebrew/opt/llvm/bin/llvm-config --version 2>/dev/null || true)" == 23.* ]]; then
    NATIVE_LLVM="/opt/homebrew/opt/llvm"
  elif [[ -f "$BW_HOME/toolchain/llvm-15.0.7/lib/libLLVMCore.a" ]]; then
    NATIVE_LLVM="$BW_HOME/toolchain/llvm-15.0.7"
  fi
fi
MESON_NATIVE_FILE=""
if [[ -n "$NATIVE_LLVM" && -x "$NATIVE_LLVM/bin/clang" ]] && \
   [[ "$("$NATIVE_LLVM/bin/llvm-config" --version 2>/dev/null || true)" == 23.* ]]; then
  MESON_NATIVE_FILE="$BW_BUILD/meson-native-llvm23.ini"
  cat > "$MESON_NATIVE_FILE" <<EOF
[binaries]
c = '$NATIVE_LLVM/bin/clang'
cpp = '$NATIVE_LLVM/bin/clang++'
objc = '$NATIVE_LLVM/bin/clang'
objcpp = '$NATIVE_LLVM/bin/clang++'
ar = '$NATIVE_LLVM/bin/llvm-ar'
strip = '$NATIVE_LLVM/bin/llvm-strip'
EOF
fi
STAGE="$BW_BUILD/dxmt-stage"
B_ARM64="$BW_BUILD/dxmt-arm64ec"
B_I386="$BW_BUILD/dxmt-i386"
STEP="${1:-all}"
(( $# > 0 )) && shift
PREFIXES=("$@")

if [[ ! -f "$SRC/meson.build" ]]; then
  echo "error: Mullion source not found at $SRC" >&2
  exit 1
fi
if [[ -z "$NATIVE_LLVM" || ! -f "$NATIVE_LLVM/lib/libLLVMCore.a" ]]; then
  echo "error: native ARM64 LLVM not found (install Homebrew llvm@23 or set NATIVE_LLVM_PATH)" >&2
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
    local native_args=()
    if [[ -n "$MESON_NATIVE_FILE" ]]; then
      native_args=(--native-file "$MESON_NATIVE_FILE")
    fi
    if [[ ! -f "$builddir/build.ninja" ]]; then
      meson setup "$builddir" "$SRC" \
        --cross-file "$crossfile" \
        "${native_args[@]}" \
        -Dwine_install_path="$BW_RUNTIME" \
        -Dnative_llvm_path="$NATIVE_LLVM" \
        --buildtype release \
        --strip \
        --prefix "$STAGE" \
        "${extra[@]}" \
        > "$BW_LOGS/dx12-$name-setup.log" 2>&1
    else
      meson configure "$builddir" \
        -Dwine_install_path="$BW_RUNTIME" \
        -Dnative_llvm_path="$NATIVE_LLVM" \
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
  local extra=(
    -Denable_d3d12=true
    -Denable_nvapi=true
    -Denable_nvngx=true
    "-Dc_args=['-marm64x','-march=armv8.5-a+crc+lse+dotprod+fp16+crypto']"
    "-Dcpp_args=['-marm64x','-march=armv8.5-a+crc+lse+dotprod+fp16+crypto']"
    "-Dbuild.c_args=['-mcpu=apple-m1']"
    "-Dbuild.cpp_args=['-mcpu=apple-m1']"
  )
  if grep -q "option('enable_d3d9'" "$SRC/meson.options" 2>/dev/null; then
    extra+=(-Denable_d3d9=true)
  fi
  if grep -q "option('enable_ffxapi'" "$SRC/meson.options" 2>/dev/null; then
    extra+=(-Denable_ffxapi=true)
  fi
  run_meson_build arm64ec "$B_ARM64" "$SRC/build-arm64ec.txt" "${extra[@]}"
}

build_i386() {
  local extra=(-Denable_d3d12=false)
  if grep -q "option('enable_d3d9'" "$SRC/meson.options" 2>/dev/null; then
    extra+=(-Denable_d3d9=true)
  fi
  run_meson_build i386 "$B_I386" "$SRC/build-win32.txt" "${extra[@]}"
}

refresh_stage_if_newer() {
  # If a direct `ninja -C $B_ARM64` or `ninja -C $B_I386` produced newer binaries than `$STAGE`,
  # re-run `meson install` automatically so `build-wine.sh install` never restores stale DLLs.
  if [[ -f "$B_ARM64/build.ninja" ]]; then
    if [[ ! -f "$STAGE/aarch64-windows/d3d12core.dll" ]] || \
       [[ -n "$(find "$B_ARM64/src" -maxdepth 3 \( -name '*.dll' -o -name 'winemetal.so' \) -newer "$STAGE/aarch64-windows/d3d12core.dll" 2>/dev/null | head -n 1)" ]]; then
      echo "==> Refreshing stale dxmt-stage from $B_ARM64..."
      meson install -C "$B_ARM64" --no-rebuild > "$BW_LOGS/dx12-arm64ec-install.log" 2>&1
    fi
  fi
  if [[ -f "$B_I386/build.ninja" ]]; then
    if [[ ! -f "$STAGE/i386-windows/d3d11.dll" ]] || \
       [[ -n "$(find "$B_I386/src" -maxdepth 3 -name '*.dll' -newer "$STAGE/i386-windows/d3d11.dll" 2>/dev/null | head -n 1)" ]]; then
      echo "==> Refreshing stale dxmt-stage from $B_I386..."
      meson install -C "$B_I386" --no-rebuild > "$BW_LOGS/dx12-i386-install.log" 2>&1
    fi
  fi
}

install_runtime() {
  refresh_stage_if_newer
  echo "==> Installing DX10/11/12 binaries into $BW_RUNTIME/lib/wine/..."
  mkdir -p \
    "$BW_RUNTIME/lib/wine/aarch64-windows" \
    "$BW_RUNTIME/lib/wine/i386-windows" \
    "$BW_RUNTIME/lib/wine/aarch64-unix"

  if [[ -d "$STAGE/aarch64-windows" ]]; then
    cp -f "$STAGE/aarch64-windows"/*.dll "$BW_RUNTIME/lib/wine/aarch64-windows/"
    # FSR 3.1.4+/3.1.5 games using the split FidelityFX SDK 2.0 loader load
    # amd_fidelityfx_upscaler_dx12.dll with the exact same ffx* exports.
    if [[ -f "$BW_RUNTIME/lib/wine/aarch64-windows/amd_fidelityfx_dx12.dll" ]]; then
      cp -f "$BW_RUNTIME/lib/wine/aarch64-windows/amd_fidelityfx_dx12.dll" \
            "$BW_RUNTIME/lib/wine/aarch64-windows/amd_fidelityfx_upscaler_dx12.dll"
    fi
  fi
  if [[ -d "$STAGE/i386-windows" ]]; then
    cp -f "$STAGE/i386-windows"/*.dll "$BW_RUNTIME/lib/wine/i386-windows/"
  fi
  if [[ -f "$STAGE/aarch64-unix/winemetal.so" ]]; then
    cp -f "$STAGE/aarch64-unix/winemetal.so" "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so"
    xattr -d com.apple.quarantine "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so" 2>/dev/null || true
    local sign_id
    sign_id="$(security find-identity -v -p codesigning 2>/dev/null \
      | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
    if [[ -n "$sign_id" && "${BLACKWINE_ADHOC_SIGN:-0}" != "1" ]]; then
      codesign --force --options runtime --sign "$sign_id" "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so" >/dev/null 2>&1 || true
    else
      codesign --force --sign - "$BW_RUNTIME/lib/wine/aarch64-unix/winemetal.so" >/dev/null 2>&1 || true
    fi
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
  local fg_stage="$BW_BUILD/frame-gen"
  local fg_out="$BW_RUNTIME/lib/frame-gen"
  if [[ ! -f "$fg_src/AlloyFrameGen.m" || ! -f "$fg_src/AlloyFrameGenCore.m" ]]; then
    echo "error: Alloy frame-gen sources not found at $fg_src" >&2
    exit 1
  fi
  echo "==> Building generic Metal Frame Generation (arm64, GPL-3.0)..."
  mkdir -p "$fg_stage" "$fg_out"
  cp -f "$fg_src/AlloyFrameGenCore.m" "$fg_stage/AlloyFrameGenCore.m"
  # macOS 27 Metal compiler rejects C++ lambda expressions in MSL shaders (`auto flush`/`auto add`).
  # Rewrite them into equivalent MSL macros in the staged build copy so upstream alloy stays unmodified.
  python3 - "$fg_stage/AlloyFrameGenCore.m" <<'PY'
import sys
path = sys.argv[1]
src = open(path, "r", encoding="utf-8").read()
old = (
    '"  float2 batch[8];\\n"\n'
    '"  int n = 0;\\n"\n'
    '"  auto flush = [&]() {\\n"\n'
    '"    for (int i = 0; i < 8; i++) {\\n"\n'
    '"      float d = i < n ? abs(va - float(b.sample(lin, (qc + batch[i]) * invB).r)) : 0.0;\\n"\n'
    '"      float s = simd_sum(d);\\n"\n'
    '"      if (lane == 0) partial[simd][i] = s;\\n"\n'
    '"    }\\n"\n'
    '"    threadgroup_barrier(mem_flags::mem_threadgroup);\\n"\n'
    '"    for (int i = 0; i < n; i++) {\\n"\n'
    '"      float total = 0.0;\\n"\n'
    '"      for (uint g = 0; g < simds; g++) total += partial[g][i];\\n"\n'
    '"      float2 dv = abs(batch[i] - pred);\\n"\n'
    '"      total += p.lambda * (dv.x + dv.y);\\n"\n'
    '"      if (total < bestCost) { bestCost = total; best = batch[i]; }\\n"\n'
    '"    }\\n"\n'
    '"    threadgroup_barrier(mem_flags::mem_threadgroup);\\n"\n'
    '"    n = 0;\\n"\n'
    '"  };\\n"\n'
    '"  auto add = [&](float2 v) { batch[n++] = v; if (n == 8) flush(); };\\n"\n'
    '"  for (int i = 0; i < nc; i++) add(cands[i]);\\n"\n'
    '"  if (n > 0) flush();\\n"\n'
    '"  // Nothing to find where a motion on offer already matches all but exactly (a still picture, a menu, a HUD).\\n"\n'
    '"  bool found = bestCost < p.exact * 64.0;\\n"\n'
    '"  float2 center = best;\\n"\n'
    '"  for (int dy = -p.radius; dy <= p.radius && !found; dy++)\\n"\n'
    '"    for (int dx = -p.radius; dx <= p.radius; dx++)\\n"\n'
    '"      if (dx != 0 || dy != 0) add(center + float2(dx, dy));\\n"\n'
    '"  if (n > 0) flush();\\n"\n'
    '"  if (p.subpixel && !found) {\\n"\n'
    '"    // Half a pixel each way: all eight around the best (1), or the four along the axes (2), which is within\\n"\n'
    '"    // 0.01 dB of the eight on recorded game frames.\\n"\n'
    '"    center = best;\\n"\n'
    '"    for (int dy = -1; dy <= 1; dy++)\\n"\n'
    '"      for (int dx = -1; dx <= 1; dx++)\\n"\n'
    '"        if ((dx != 0 || dy != 0) && (p.subpixel == 1 || dx == 0 || dy == 0)) add(center + 0.5 * float2(dx, dy));\\n"\n'
    '"    if (n > 0) flush();\\n"\n'
    '"  }\\n"'
)
new = (
    '"  float2 batch[8];\\n"\n'
    '"  int n = 0;\\n"\n'
    '"#define FG_FLUSH() do { \\\\\\n"\n'
    '"    for (int _fi = 0; _fi < 8; _fi++) { \\\\\\n"\n'
    '"      float _d = _fi < n ? abs(va - float(b.sample(lin, (qc + batch[_fi]) * invB).r)) : 0.0; \\\\\\n"\n'
    '"      float _s = simd_sum(_d); \\\\\\n"\n'
    '"      if (lane == 0) partial[simd][_fi] = _s; \\\\\\n"\n'
    '"    } \\\\\\n"\n'
    '"    threadgroup_barrier(mem_flags::mem_threadgroup); \\\\\\n"\n'
    '"    for (int _fi = 0; _fi < n; _fi++) { \\\\\\n"\n'
    '"      float _total = 0.0; \\\\\\n"\n'
    '"      for (uint _g = 0; _g < simds; _g++) _total += partial[_g][_fi]; \\\\\\n"\n'
    '"      float2 _dv = abs(batch[_fi] - pred); \\\\\\n"\n'
    '"      _total += p.lambda * (_dv.x + _dv.y); \\\\\\n"\n'
    '"      if (_total < bestCost) { bestCost = _total; best = batch[_fi]; } \\\\\\n"\n'
    '"    } \\\\\\n"\n'
    '"    threadgroup_barrier(mem_flags::mem_threadgroup); \\\\\\n"\n'
    '"    n = 0; \\\\\\n"\n'
    '"  } while (0)\\n"\n'
    '"#define FG_ADD(v) do { batch[n++] = (v); if (n == 8) FG_FLUSH(); } while (0)\\n"\n'
    '"  for (int i = 0; i < nc; i++) FG_ADD(cands[i]);\\n"\n'
    '"  if (n > 0) FG_FLUSH();\\n"\n'
    '"  // Nothing to find where a motion on offer already matches all but exactly (a still picture, a menu, a HUD).\\n"\n'
    '"  bool found = bestCost < p.exact * 64.0;\\n"\n'
    '"  float2 center = best;\\n"\n'
    '"  for (int dy = -p.radius; dy <= p.radius && !found; dy++)\\n"\n'
    '"    for (int dx = -p.radius; dx <= p.radius; dx++)\\n"\n'
    '"      if (dx != 0 || dy != 0) FG_ADD(center + float2(dx, dy));\\n"\n'
    '"  if (n > 0) FG_FLUSH();\\n"\n'
    '"  if (p.subpixel && !found) {\\n"\n'
    '"    // Half a pixel each way: all eight around the best (1), or the four along the axes (2), which is within\\n"\n'
    '"    // 0.01 dB of the eight on recorded game frames.\\n"\n'
    '"    center = best;\\n"\n'
    '"    for (int dy = -1; dy <= 1; dy++)\\n"\n'
    '"      for (int dx = -1; dx <= 1; dx++)\\n"\n'
    '"        if ((dx != 0 || dy != 0) && (p.subpixel == 1 || dx == 0 || dy == 0)) FG_ADD(center + 0.5 * float2(dx, dy));\\n"\n'
    '"    if (n > 0) FG_FLUSH();\\n"\n'
    '"  }\\n"\n'
    '"#undef FG_ADD\\n"\n'
    '"#undef FG_FLUSH\\n"'
)
if old in src:
    src = src.replace(old, new, 1)
    open(path, "w", encoding="utf-8").write(src)
elif "#define FG_FLUSH()" not in src:
    sys.exit("error: expected AlloyFrameGenCore.m lambda block not found")
PY
  /usr/bin/clang -arch arm64 -mmacosx-version-min=15.0 -O3 -mcpu=apple-m1 -dynamiclib \
    -install_name "@rpath/libAlloyFrameGen.dylib" \
    -o "$fg_out/libAlloyFrameGen.dylib" \
    "$fg_src/AlloyFrameGen.m"
  /usr/bin/clang -arch arm64 -mmacosx-version-min=15.0 -O3 -mcpu=apple-m1 -dynamiclib -fobjc-arc \
    -install_name "@rpath/libAlloyFrameGenCore.dylib" \
    -framework Foundation -framework Metal -framework MetalFX -framework QuartzCore -framework AppKit -framework CoreVideo -framework IOSurface \
    -o "$fg_out/libAlloyFrameGenCore.dylib" \
    "$fg_stage/AlloyFrameGenCore.m"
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
